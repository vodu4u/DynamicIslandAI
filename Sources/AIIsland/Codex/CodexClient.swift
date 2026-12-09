import Foundation

/// JSON-RPC client for `codex app-server` — Codex's official local server (the one ChatGPT's own
/// Codex UI talks to). Runs Codex on this Mac, in the user's project folders, signed in with their
/// ChatGPT account. Messages are newline-delimited JSON over stdin/stdout.
final class CodexClient {
    enum ClientError: Error, LocalizedError {
        case notInstalled, notRunning, server(String)
        var errorDescription: String? {
            switch self {
            case .notInstalled: "Codex isn't installed. Install the ChatGPT app or the Codex CLI."
            case .notRunning: "Codex stopped."
            case .server(let message): message
            }
        }
    }

    /// Server → client notification (method, params).
    var onNotification: ((String, [String: Any]) -> Void)?
    /// Server → client request that needs an answer (e.g. an approval): (id, method, params).
    var onServerRequest: ((RPCID, String, [String: Any]) -> Void)?
    var onExit: (() -> Void)?

    private var process: Process?
    private var stdin: FileHandle?
    private let writeQueue = DispatchQueue(label: "aiisland.codex.stdin")
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<Data, Error>] = [:]

    var isRunning: Bool { process?.isRunning == true }

    static func executable() -> String? {
        let home = NSHomeDirectory()
        return ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
                "\(home)/.local/bin/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    func start() async throws {
        if isRunning { return }
        guard let exe = Self.executable() else { throw ClientError.notInstalled }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = ["app-server"]
        p.environment = Self.environment()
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
        let out = outPipe.fileHandleForReading
        Task.detached { [weak self] in
            do {
                for try await line in out.bytes.lines {
                    guard let message = Incoming(line) else { continue } // parsed off the main thread
                    await self?.receive(message)
                }
            } catch {}
        }
        _ = try await request("initialize", ["clientInfo": ["name": "ai-island", "title": "AI Island", "version": "1.0"],
                                             "capabilities": NSNull()])
        send(["method": "initialized"])
    }

    func stop() {
        try? stdin?.close()
        process?.terminate()
        process = nil
        stdin = nil
    }

    /// Sends a request and returns its `result` as JSON data (parse at the call site).
    @discardableResult
    func request(_ method: String, _ params: [String: Any]) async throws -> Data {
        guard isRunning || method == "initialize" else { throw ClientError.notRunning }
        let id = nextID
        nextID += 1
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            send(["id": id, "method": method, "params": params])
        }
    }

    func respond(_ id: RPCID, result: [String: Any]) {
        send(["id": id.json, "result": result])
    }

    func respondError(_ id: RPCID, message: String) {
        send(["id": id.json, "error": ["code": -32601, "message": message]])
    }

    private func send(_ object: [String: Any]) {
        guard let stdin, var data = try? JSONSerialization.data(withJSONObject: object) else { return }
        data.append(0x0A)
        let payload = data
        writeQueue.async { try? stdin.write(contentsOf: payload) }
    }

    /// One parsed message. Only plain JSON values, never changed after parsing, so safe to hand over.
    private nonisolated struct Incoming: @unchecked Sendable {
        let message: [String: Any]
        let result: Data?

        init?(_ line: String) {
            guard let data = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            message = object
            result = object["method"] == nil && object["error"] == nil
                ? try? JSONSerialization.data(withJSONObject: object["result"] ?? [String: Any](), options: .fragmentsAllowed) : nil
        }
    }

    private func receive(_ incoming: Incoming) {
        let message = incoming.message
        let method = message["method"] as? String
        let params = message["params"] as? [String: Any] ?? [:]
        if let method, let rawID = message["id"] {
            onServerRequest?(RPCID(rawID), method, params)
        } else if let method {
            onNotification?(method, params)
        } else if let id = message["id"] as? Int, let continuation = pending.removeValue(forKey: id) {
            if let error = message["error"] as? [String: Any] {
                continuation.resume(throwing: ClientError.server(error["message"] as? String ?? "Codex error"))
            } else {
                continuation.resume(returning: incoming.result ?? Data())
            }
        }
    }

    private func didExit() {
        process = nil
        stdin = nil
        for (_, c) in pending { c.resume(throwing: ClientError.notRunning) }
        pending.removeAll()
        onExit?()
    }

    /// Finder-launched apps get a minimal PATH; Codex's shell commands need the usual one.
    nonisolated static func environment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        let current = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        let extra = ["\(home)/.local/bin", "/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin",
                     "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        env["PATH"] = (current + extra.filter { !current.contains($0) }).joined(separator: ":")
        return env
    }
}

/// A JSON-RPC id (number or string), echoed back unchanged.
enum RPCID: Hashable {
    case int(Int), string(String)

    init(_ raw: Any) {
        if let i = raw as? Int { self = .int(i) } else { self = .string("\(raw)") }
    }

    var json: Any {
        switch self {
        case .int(let i): i
        case .string(let s): s
        }
    }
}

extension Data {
    /// Decodes a JSON object result.
    nonisolated var jsonObject: [String: Any] { (try? JSONSerialization.jsonObject(with: self)) as? [String: Any] ?? [:] }
}
