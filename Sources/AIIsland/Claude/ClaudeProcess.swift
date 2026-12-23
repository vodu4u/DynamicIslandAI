import Foundation

/// One running Claude Code (`claude -p` in stream-json mode) for one chat, in its project folder.
/// Messages are newline-delimited JSON over stdin/stdout; see docs/CLAUDE-CODE-PROTOCOL.md.
final class ClaudeProcess {
    enum ProcessError: Error, LocalizedError {
        case notInstalled, notRunning, failed(String)
        var errorDescription: String? {
            switch self {
            case .notInstalled: "Claude Code isn't installed. Install the Claude app (it includes Claude Code)."
            case .notRunning: "Claude Code stopped."
            case .failed(let message): message
            }
        }
    }

    /// Everything Claude Code sends except answers to our own control requests.
    var onMessage: (([String: Any]) -> Void)?
    var onExit: (() -> Void)?

    private var process: Process?
    private var stdin: FileHandle?
    private let writeQueue = DispatchQueue(label: "aiisland.claude.stdin")
    private var nextID = 1
    private var pending: [String: CheckedContinuation<Reply, Error>] = [:]

    private nonisolated struct Reply: @unchecked Sendable { let value: [String: Any] }

    var isRunning: Bool { process?.isRunning == true }
    /// AIISLAND_CLAUDE_DEBUG=1: print the traffic (self-check runs).
    private static let debug = ProcessInfo.processInfo.environment["AIISLAND_CLAUDE_DEBUG"] != nil

    /// The newest Claude Code inside the Claude app, or one installed on its own.
    static func executable() -> String? {
        let home = NSHomeDirectory()
        let fm = FileManager.default
        var candidates: [String] = []
        for base in ["\(home)/Library/Application Support/Claude/claude-code-fixed", "\(home)/Library/Application Support/Claude/claude-code"] {
            let dirs = (try? fm.contentsOfDirectory(atPath: base)) ?? []
            for dir in dirs.sorted(by: >) {
                candidates.append("\(base)/\(dir)/claude.app/Contents/MacOS/claude")
                for sub in ((try? fm.contentsOfDirectory(atPath: "\(base)/\(dir)")) ?? []).sorted(by: >) {
                    candidates.append("\(base)/\(dir)/\(sub)/claude.app/Contents/MacOS/claude")
                }
            }
        }
        // The Claude app keeps two copies side by side and updates them in turn: the newer one, whichever folder it's in
        // (an older one doesn't know the latest models). Same version: the order above.
        let versions = candidates.filter(fm.isExecutableFile(atPath:)).map { path -> (path: String, version: String) in
            let contents = URL(fileURLWithPath: path).deletingLastPathComponent().deletingLastPathComponent()
            let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist"))
            return (path, info?["CFBundleShortVersionString"] as? String ?? "0")
        }
        if let newest = versions.map(\.version).max(by: { $0.compare($1, options: .numeric) == .orderedAscending }) {
            return versions.first { $0.version == newest }?.path
        }
        candidates = ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    /// Starts Claude Code with these extra arguments in `folder` and returns its `initialize` answer.
    func start(in folder: URL, arguments: [String]) async throws -> [String: Any] {
        guard let exe = Self.executable() else { throw ProcessError.notInstalled }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                       "--include-partial-messages", "--permission-prompt-tool", "stdio"] + arguments
        p.currentDirectoryURL = folder
        var env = CodexClient.environment()
        // Nothing from a Claude Code session AI Island may have been started from: those would make the chat
        // a child of that session (its id, its host, its entry point). The config folder stays.
        for key in env.keys where (key.hasPrefix("CLAUDE") || key == "CLAUDECODE") && key != "CLAUDE_CONFIG_DIR" {
            env[key] = nil
        }
        env["AIISLAND_OWN"] = "1" // the status hooks skip AI Island's own chats: they report here directly
        p.environment = env
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] _ in
            Task { @MainActor in self?.didExit() }
        }
        try p.run()
        process = p
        stdin = inPipe.fileHandleForWriting
        let reader = LineReader { [weak self] message in
            Task { @MainActor in self?.receive(message) }
        }
        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { reader.add(data) }
        }
        return try await control(["subtype": "initialize"])
    }

    func stop() {
        try? stdin?.close()
        process?.terminate()
        process = nil
        stdin = nil
    }

    /// A control request ("initialize", "interrupt", "get_usage"…); returns its `response`.
    @discardableResult
    func control(_ request: [String: Any]) async throws -> [String: Any] {
        guard isRunning else { throw ProcessError.notRunning }
        let id = "req_\(nextID)"
        nextID += 1
        let reply = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Reply, Error>) in
            pending[id] = continuation
            send(["type": "control_request", "request_id": id, "request": request])
        }
        return reply.value
    }

    /// Answers a control request Claude Code sent (a permission prompt).
    func respond(_ requestID: String, _ response: [String: Any]) {
        send(["type": "control_response", "response": ["subtype": "success", "request_id": requestID, "response": response]])
    }

    func respondError(_ requestID: String, _ message: String) {
        send(["type": "control_response", "response": ["subtype": "error", "request_id": requestID, "error": message]])
    }

    /// A user message: text and pictures as content blocks.
    func sendUser(_ content: [[String: Any]]) {
        send(["type": "user", "message": ["role": "user", "content": content], "parent_tool_use_id": NSNull(), "session_id": ""])
    }

    private func send(_ object: [String: Any]) {
        guard let stdin, var data = try? JSONSerialization.data(withJSONObject: object) else { return }
        if Self.debug { print("→", String(decoding: data.prefix(300), as: UTF8.self)) }
        data.append(0x0A)
        let payload = data
        writeQueue.async { try? stdin.write(contentsOf: payload) }
    }

    private nonisolated struct Incoming: @unchecked Sendable {
        let object: [String: Any]
    }

    /// Splits the output into lines and parses them, off the main thread (one reader per process).
    private nonisolated final class LineReader: @unchecked Sendable {
        private var buffer = Data()
        private let lock = NSLock()
        private let deliver: @Sendable (Incoming) -> Void
        init(_ deliver: @escaping @Sendable (Incoming) -> Void) { self.deliver = deliver }

        func add(_ data: Data) {
            lock.lock()
            buffer.append(data)
            var lines: [Data] = []
            while let i = buffer.firstIndex(of: 0x0A) {
                lines.append(buffer[buffer.startIndex..<i])
                buffer.removeSubrange(buffer.startIndex...i)
            }
            lock.unlock()
            for line in lines {
                if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { deliver(Incoming(object: object)) }
            }
        }
    }

    private func receive(_ incoming: Incoming) {
        let message = incoming.object
        if Self.debug, message["type"] as? String != "stream_event" {
            print("←", String(decoding: ((try? JSONSerialization.data(withJSONObject: message)) ?? Data()).prefix(300), as: UTF8.self))
        }
        if message["type"] as? String == "control_response", let response = message["response"] as? [String: Any],
           let id = response["request_id"] as? String, let continuation = pending.removeValue(forKey: id) {
            if response["subtype"] as? String == "error" {
                continuation.resume(throwing: ProcessError.failed(response["error"] as? String ?? "Claude Code error"))
            } else {
                continuation.resume(returning: Reply(value: response["response"] as? [String: Any] ?? [:]))
            }
            return
        }
        onMessage?(message)
    }

    private func didExit() {
        process = nil
        stdin = nil
        for (_, c) in pending { c.resume(throwing: ProcessError.notRunning) }
        pending.removeAll()
        onExit?()
    }
}
