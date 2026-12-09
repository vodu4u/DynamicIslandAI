import Foundation

/// One AI agent that speaks the Agent Client Protocol (Gemini CLI `gemini --acp`, OpenCode `opencode acp`…),
/// started from the command the user gave its tab. JSON-RPC 2.0, one message per line over stdin/stdout.
/// See https://agentclientprotocol.com.
@MainActor
final class ACPClient {
    enum Failure: Error, LocalizedError {
        case notRunning(String)
        case rpc(code: Int, message: String)
        var errorDescription: String? {
            switch self {
            case .notRunning(let why): why
            case .rpc(_, let message): message
            }
        }
        var code: Int? { if case .rpc(let code, _) = self { return code }; return nil }
    }

    /// `session/update` and other notifications from the agent.
    var onNotification: ((String, [String: Any]) -> Void)?
    /// Requests from the agent (permission prompts…): answer with `respond` / `respondError`.
    var onRequest: ((RequestID, String, [String: Any]) -> Void)?
    var onExit: ((String) -> Void)?

    /// A request id as the agent sent it (number or string), echoed back unchanged.
    struct RequestID: @unchecked Sendable, Hashable {
        let raw: AnyHashable
        var json: Any { raw.base }
        var key: String { "\(raw)" }
    }

    private var process: Process?
    private var stdin: FileHandle?
    private let writeQueue = DispatchQueue(label: "aiisland.acp.stdin")
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<Box, Error>] = [:]
    /// The end of what the agent printed to stderr: the reason when it fails to start.
    private var errors = ""
    private nonisolated struct Box: @unchecked Sendable { let value: [String: Any] }
    private nonisolated static let debug = ProcessInfo.processInfo.environment["AIISLAND_ACP_DEBUG"] != nil

    var isRunning: Bool { process?.isRunning == true }

    /// Runs the command through the login shell, so tools installed with npm or Homebrew are found.
    func start(command: String, in folder: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "exec " + command]
        p.currentDirectoryURL = folder
        p.environment = CodexClient.environment()
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe
        p.terminationHandler = { [weak self] _ in Task { @MainActor in self?.didExit() } }
        try p.run()
        process = p
        stdin = inPipe.fileHandleForWriting
        let reader = Lines { [weak self] line in Task { @MainActor in self?.receive(line) } }
        outPipe.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil } else { reader.add(data) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            if Self.debug { FileHandle.standardError.write(data) }
            Task { @MainActor in self?.errors = String(((self?.errors ?? "") + text).suffix(2000)) }
        }
    }

    func stop() {
        try? stdin?.close()
        process?.terminate()
        process = nil
        stdin = nil
    }

    func request(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        guard isRunning else { throw Failure.notRunning(exitReason) }
        let id = nextID
        nextID += 1
        let box = try await withCheckedThrowingContinuation { (c: CheckedContinuation<Box, Error>) in
            pending[id] = c
            send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        }
        return box.value
    }

    func notify(_ method: String, _ params: [String: Any]) {
        send(["jsonrpc": "2.0", "method": method, "params": params])
    }

    func respond(_ id: RequestID, _ result: [String: Any]) {
        send(["jsonrpc": "2.0", "id": id.json, "result": result])
    }

    func respondError(_ id: RequestID, code: Int = -32601, _ message: String) {
        send(["jsonrpc": "2.0", "id": id.json, "error": ["code": code, "message": message]])
    }

    /// Why the agent isn't running, in its own words when it said something.
    var exitReason: String {
        let said = errors.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.suffix(3).joined(separator: "\n")
        return said.isEmpty ? "The agent stopped." : said
    }

    private func send(_ object: [String: Any]) {
        guard let stdin, var data = try? JSONSerialization.data(withJSONObject: object) else { return }
        if Self.debug { print("→", String(decoding: data.prefix(400), as: UTF8.self)) }
        data.append(0x0A)
        let payload = data
        writeQueue.async { try? stdin.write(contentsOf: payload) }
    }

    private func receive(_ line: Data) {
        // Login shells sometimes print a line of their own: only JSON objects are messages.
        guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return }
        if Self.debug { print("←", String(decoding: line.prefix(400), as: UTF8.self)) }
        let method = object["method"] as? String
        if let method {
            let params = object["params"] as? [String: Any] ?? [:]
            if let id = object["id"] as? AnyHashable { onRequest?(RequestID(raw: id), method, params) }
            else { onNotification?(method, params) }
            return
        }
        guard let id = (object["id"] as? Int) ?? (object["id"] as? String).flatMap(Int.init), let c = pending.removeValue(forKey: id) else { return }
        if let error = object["error"] as? [String: Any] {
            c.resume(throwing: Failure.rpc(code: error["code"] as? Int ?? 0, message: error["message"] as? String ?? "The agent refused."))
        } else {
            c.resume(returning: Box(value: object["result"] as? [String: Any] ?? [:]))
        }
    }

    private func didExit() {
        let why = exitReason
        for c in pending.values { c.resume(throwing: Failure.notRunning(why)) }
        pending = [:]
        process = nil
        stdin = nil
        onExit?(why)
    }

    /// Splits stdout into lines off the main thread.
    private nonisolated final class Lines: @unchecked Sendable {
        private var buffer = Data()
        private let lock = NSLock()
        private let deliver: @Sendable (Data) -> Void
        init(_ deliver: @escaping @Sendable (Data) -> Void) { self.deliver = deliver }

        func add(_ data: Data) {
            lock.lock()
            buffer.append(data)
            var lines: [Data] = []
            while let i = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<i]
                if !line.isEmpty { lines.append(Data(line)) }
                buffer.removeSubrange(buffer.startIndex...i)
            }
            lock.unlock()
            for line in lines { deliver(line) }
        }
    }
}
