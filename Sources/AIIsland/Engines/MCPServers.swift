import Foundation

/// The MCP servers the AI apps on this Mac are set up with, and which of them are running for whom.
/// Only names are read from the settings (never keys, tokens or arguments, which those files may hold),
/// and nothing is changed.
nonisolated struct MCPServer: Equatable, Sendable, Identifiable {
    var name: String
    /// The apps whose settings list it ("Codex", "Claude", "Claude Code").
    var configuredIn: [String]
    /// Runs over the internet: its state can't be seen from here.
    var remote: Bool
    /// The apps it's running for right now.
    var runningFor: [String] = []
    var id: String { name.lowercased() }

    /// What a running copy looks like in the process list (lowercased).
    fileprivate var signatures: [String] = []

    static func all(processes: [EngineProcess]) -> [MCPServer] {
        var servers: [String: MCPServer] = [:]
        func add(_ name: String, app: String, remote: Bool, signatures: [String]) {
            var s = servers[name.lowercased()] ?? MCPServer(name: name, configuredIn: [], remote: remote)
            if !s.configuredIn.contains(app) { s.configuredIn.append(app) }
            s.remote = s.remote && remote
            s.signatures = Array(Set(s.signatures + signatures))
            servers[name.lowercased()] = s
        }
        for c in codex() { add(c.name, app: "Codex", remote: c.remote, signatures: c.signatures) }
        for c in claudeDesktop() { add(c.name, app: "Claude", remote: c.remote, signatures: c.signatures) }
        for c in claudeCode() { add(c.name, app: "Claude Code", remote: c.remote, signatures: c.signatures) }

        for process in processes where process.client != nil {
            let text = ([process.path] + process.arguments).joined(separator: " ").lowercased()
            for key in servers.keys where !(servers[key]!.signatures.isEmpty) {
                if servers[key]!.signatures.contains(where: { text.contains($0) }), let client = process.client,
                   !servers[key]!.runningFor.contains(client) {
                    servers[key]!.runningFor.append(client)
                }
            }
        }
        return servers.values.map { var s = $0; s.runningFor.sort(); s.configuredIn.sort(); return s }
            .sorted { ($0.runningFor.isEmpty ? 1 : 0, $0.name.lowercased()) < ($1.runningFor.isEmpty ? 1 : 0, $1.name.lowercased()) }
    }

    // MARK: - Settings of each app (names and how they start; nothing else is kept)

    private struct Entry { var name: String; var remote: Bool; var signatures: [String] }

    /// Recognisable parts of a start command: the program (unless it's a generic runner) and package-like
    /// arguments ("@figma/mcp", "server.py"), never flags or values that could be secrets.
    private static func signatures(command: String?, args: [String]) -> [String] {
        let generic: Set<String> = ["node", "npx", "npm", "pnpm", "bunx", "bun", "deno", "python", "python3", "uv", "uvx", "pipx",
                                    "sh", "bash", "zsh", "docker", "env", "java", "dotnet", "ruby", "go"]
        var out: [String] = []
        if let command, !command.isEmpty {
            let base = (command as NSString).lastPathComponent.lowercased()
            if !generic.contains(base) { out.append(command.hasPrefix("/") ? command.lowercased() : base) }
        }
        for a in args where !a.hasPrefix("-") && a.count >= 4 && a.count <= 120 && !a.contains("=") && !a.contains(" ") {
            let looksLikePackage = a.contains("/") || a.contains("@") || a.hasSuffix(".py") || a.hasSuffix(".js") || a.contains("mcp")
            if looksLikePackage { out.append(a.lowercased()) }
        }
        return out
    }

    private static func json(_ path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: (path as NSString).expandingTildeInPath) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func entries(_ servers: Any?) -> [Entry] {
        guard let servers = servers as? [String: Any] else { return [] }
        return servers.compactMap { name, value in
            guard let v = value as? [String: Any] else { return nil }
            let remote = v["url"] != nil || (v["type"] as? String).map { ["http", "sse", "streamable-http"].contains($0) } ?? false
            return Entry(name: name, remote: remote, signatures: signatures(command: v["command"] as? String, args: v["args"] as? [String] ?? []))
        }
    }

    private static func claudeDesktop() -> [Entry] {
        var out = entries(json("~/Library/Application Support/Claude/claude_desktop_config.json")?["mcpServers"])
        // Desktop extensions: one folder each, named in its manifest.
        let dir = ("~/Library/Application Support/Claude/Claude Extensions" as NSString).expandingTildeInPath
        for folder in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] {
            guard let m = json(dir + "/" + folder + "/manifest.json") else { continue }
            let name = m["display_name"] as? String ?? m["name"] as? String ?? folder
            out.append(Entry(name: name, remote: false, signatures: [(dir + "/" + folder).lowercased()]))
        }
        return out
    }

    private static func claudeCode() -> [Entry] {
        guard let config = json("~/.claude.json") else { return [] }
        var out = entries(config["mcpServers"])
        for project in (config["projects"] as? [String: Any] ?? [:]).values {
            out += entries((project as? [String: Any])?["mcpServers"])
        }
        return out
    }

    /// `[mcp_servers.<name>]` tables in Codex's config.toml (read line by line, values other than the
    /// start command are skipped).
    private static func codex() -> [Entry] {
        guard let text = try? String(contentsOfFile: ("~/.codex/config.toml" as NSString).expandingTildeInPath, encoding: .utf8) else { return [] }
        var out: [Entry] = []
        var current: Entry?
        var command: String?
        var args: [String] = []
        func close() {
            if var e = current { e.signatures = signatures(command: command, args: args); out.append(e) }
            current = nil; command = nil; args = []
        }
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                guard let m = line.firstMatch(of: /^\[mcp_servers\.("([^"]+)"|([A-Za-z0-9_\-]+))\]$/) else {
                    if !line.hasPrefix("[mcp_servers.") { close() }
                    continue // sub-tables like [mcp_servers.x.env] belong to x
                }
                close()
                current = Entry(name: String(m.output.2 ?? m.output.3 ?? ""), remote: false, signatures: [])
                continue
            }
            guard current != nil, let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "command": command = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            case "args": args = value.matches(of: /"([^"]*)"/).map { String($0.output.1) }
            case "url": current?.remote = true
            default: break
            }
        }
        close()
        return out
    }
}
