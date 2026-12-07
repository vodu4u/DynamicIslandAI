import AppKit
import Darwin

/// What the island sees of the game engines on this Mac: Roblox Studio (its MCP bridge and who uses it,
/// Rojo) and Unity (the open project). Read-only looks at the process list, refreshed while the island is open.
nonisolated struct EngineSnapshot: Equatable, Sendable {
    struct Studio: Equatable, Sendable {
        var instances: Int
        var appPath: String
        /// The AI apps that have Studio's MCP bridge running (e.g. "Claude", "Codex").
        var mcpClients: [String]
        /// nil = Rojo isn't installed.
        var rojo: Rojo?
    }

    struct Rojo: Equatable, Sendable {
        var running: Bool
        var project: String?
    }

    struct Unity: Equatable, Sendable {
        var appPath: String
        var projects: [String]
    }

    var studio: Studio?
    var unity: Unity?
    /// Every MCP server the AI apps are set up with.
    var mcp: [MCPServer] = []

    static func read() async -> EngineSnapshot {
        let procs = Proc.all()
        var out = EngineSnapshot()
        // Processes started (directly or further down) by an AI app, with their arguments: for matching MCP servers.
        let clientOf = Proc.clients(procs)
        let started = procs.compactMap { p -> EngineProcess? in
            guard let client = clientOf[p.pid] else { return nil }
            return EngineProcess(path: p.path, arguments: Proc.arguments(of: p.pid), client: client)
        }
        out.mcp = MCPServer.all(processes: started)
        let studios = procs.filter { $0.name == "RobloxStudio" }
        if let first = studios.first {
            var clients: [String] = []
            for bridge in procs where bridge.name == "StudioMCP" {
                if let who = Proc.client(of: bridge.pid), !clients.contains(who) { clients.append(who) }
            }
            var rojo: Rojo?
            if Rojo.installed {
                let running = procs.contains { $0.name == "rojo" }
                rojo = Rojo(running: running, project: running ? await Rojo.project() : nil)
            }
            out.studio = Studio(instances: studios.count, appPath: Proc.appBundle(first.path) ?? first.path, mcpClients: clients.sorted(), rojo: rojo)
        }
        let editors = procs.filter { $0.name == "Unity" && $0.path.contains("/Unity.app/") }
        if let first = editors.first {
            let projects = editors.compactMap { Proc.argument(after: "-projectpath", of: $0.pid).map { ($0 as NSString).lastPathComponent } }
            out.unity = Unity(appPath: Proc.appBundle(first.path) ?? first.path, projects: projects)
        }
        return out
    }
}

extension EngineSnapshot.Rojo {
    nonisolated static var installed: Bool {
        let home = NSHomeDirectory()
        return ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.aftman/bin", "\(home)/.rokit/bin", "\(home)/.foreman/bin", "\(home)/.cargo/bin"]
            .contains { FileManager.default.isExecutableFile(atPath: $0 + "/rojo") }
    }

    /// The project `rojo serve` is serving (its local web endpoint; nothing leaves the Mac).
    nonisolated static func project() async -> String? {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:34872/api/rojo")!, timeoutInterval: 0.8)
        request.httpShouldHandleCookies = false
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        return ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["projectName"] as? String
    }
}

/// A process an AI app started, as MCP matching sees it.
nonisolated struct EngineProcess: Sendable {
    var path: String
    var arguments: [String]
    var client: String?
}

/// Process list helpers (libproc; no subprocess, no permissions needed).
private nonisolated enum Proc {
    struct Info { var pid: pid_t; var name: String; var path: String }

    static func all() -> [Info] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 32)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return pids.prefix(Int(max(n, 0))).compactMap { pid in
            guard pid > 0 else { return nil }
            let path = self.path(pid)
            let name = (path as NSString).lastPathComponent
            return name.isEmpty ? nil : Info(pid: pid, name: name, path: path)
        }
    }

    static func path(_ pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return "" }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static func parent(_ pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let ppid = pid_t(info.pbi_ppid)
        return ppid > 1 ? ppid : nil
    }

    /// For every process, the AI app it runs under (if any), from one pass over the parents.
    static func clients(_ procs: [Info]) -> [pid_t: String] {
        var parentOf: [pid_t: pid_t] = [:]
        var appOf: [pid_t: String] = [:]
        for p in procs {
            if let ppid = parent(p.pid) { parentOf[p.pid] = ppid }
            if let app = app(path: p.path) { appOf[p.pid] = app }
        }
        var out: [pid_t: String] = [:]
        for p in procs { // a helper inside an app (e.g. ChatGPT's node_repl) also counts, by its parent
            var current = parentOf[p.pid]
            for _ in 0..<8 {
                guard let c = current else { break }
                if let app = appOf[c] { out[p.pid] = app; break }
                current = parentOf[c]
            }
        }
        return out
    }

    private static func app(path: String) -> String? {
        if path.contains("AI Island.app") { return "Codex in AI Island" }
        if path.contains("ChatGPT.app") || path.hasSuffix("/codex") { return "Codex" }
        if path.contains("/Claude.app/") || path.contains("/claude-code/") || path.hasSuffix("/claude") { return "Claude" }
        if path.contains("/Cursor.app/") { return "Cursor" }
        if path.contains("/Visual Studio Code.app/") { return "VS Code" }
        return nil
    }

    /// Which AI app started an MCP bridge, from the processes above it.
    static func client(of pid: pid_t) -> String? {
        var current = parent(pid)
        for _ in 0..<6 {
            guard let p = current else { break }
            let path = self.path(p)
            if path.contains("AI Island.app") { return "Codex in AI Island" }
            if path.contains("ChatGPT.app") || path.hasSuffix("/codex") { return "Codex" }
            if path.contains("/Claude.app/") || path.contains("/claude-code/") || path.hasSuffix("/claude") { return "Claude" }
            if path.contains("/Cursor.app/") { return "Cursor" }
            if path.contains("/Visual Studio Code.app/") { return "VS Code" }
            current = parent(p)
        }
        return current.map { (path($0) as NSString).lastPathComponent }
    }

    static func appBundle(_ path: String) -> String? {
        path.range(of: ".app/").map { String(path[..<$0.lowerBound]) + ".app" }
    }

    /// A process's command-line arguments (own processes only; others come back empty).
    static func arguments(of pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &bytes, &size, nil, 0) == 0 else { return [] }
        let argc = bytes.withUnsafeBytes { $0.load(as: Int32.self) }
        let parts = bytes[4..<size].split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }
        return Array(parts.dropFirst().prefix(Int(argc)))
    }

    /// A command-line argument's value (e.g. Unity's -projectPath).
    static func argument(after flag: String, of pid: pid_t) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &bytes, &size, nil, 0) == 0 else { return nil }
        let argc = bytes.withUnsafeBytes { $0.load(as: Int32.self) }
        let parts = bytes[4..<size].split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }
        let args = Array(parts.dropFirst().prefix(Int(argc))) // after the executable path
        guard let i = args.firstIndex(where: { $0.caseInsensitiveCompare(flag) == .orderedSame }), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
}
