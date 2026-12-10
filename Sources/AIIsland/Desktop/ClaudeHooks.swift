import Foundation

/// Claude Code's official hooks as the source of chats' status: Claude Code itself reports a prompt sent,
/// a tool used, a question for the user, a finished turn, a closed session. Only after the user turns it on
/// in Settings, which says what's added to `~/.claude/settings.json`; turning it off removes exactly that.
///
/// The hook is one shell line: it appends the event Claude Code hands it to a file of AI Island's and exits.
/// It never blocks or changes Claude Code, and it skips the chats AI Island runs itself (they report directly).
nonisolated enum ClaudeHooks {
    static let events = ["UserPromptSubmit", "PostToolUse", "Notification", "Stop", "SessionEnd"]

    static var configFolder: URL {
        ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
    }
    static var settingsFile: URL { configFolder.appendingPathComponent("settings.json") }

    /// Where the hook writes: one line per event, "<unix time>\t<Claude Code's JSON>".
    static var logFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/AI Island/claude-hooks.log")
    }

    /// Recognised by this file name, so only our own entries are ever removed.
    private static let marker = "/claude-hooks.log"
    static let command = #"[ -n "$AIISLAND_OWN" ] && exit 0; d="$HOME/Library/Application Support/AI Island"; "#
        + #"mkdir -p "$d" && { printf '%s\t' "$(date +%s)"; tr -d '\n'; echo; } >> "$d/claude-hooks.log" 2>/dev/null; exit 0"#

    enum Failure: LocalizedError {
        case unreadable
        var errorDescription: String? {
            "Claude Code's settings.json isn't plain JSON (maybe it has comments), so AI Island left it alone. Nothing was changed."
        }
    }

    static var isInstalled: Bool {
        guard let hooks = (try? load())?["hooks"] as? [String: Any] else { return false }
        return events.allSatisfy { event in entries(hooks[event]).contains(where: isOurs) }
    }

    /// Adds our hook to each event, keeping everything else in the file. The first time, the old file is
    /// kept next to it as settings.json.aiisland-backup.
    static func install() throws {
        var settings = try load() ?? [:]
        backUp()
        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        for event in events {
            var list = entries(hooks[event]).filter { !isOurs($0) }
            var entry: [String: Any] = ["hooks": [["type": "command", "command": command, "timeout": 5]]]
            if event == "PostToolUse" { entry["matcher"] = "*" }
            list.append(entry)
            hooks[event] = list
        }
        settings["hooks"] = hooks
        try save(settings)
    }

    /// Removes only our entries (and the lists they leave empty).
    static func uninstall() throws {
        guard var settings = try load(), var hooks = settings["hooks"] as? [String: Any] else { return }
        for event in events {
            let list = entries(hooks[event]).filter { !isOurs($0) }
            hooks[event] = list.isEmpty ? nil : list
        }
        settings["hooks"] = hooks.isEmpty ? nil : hooks
        try save(settings)
    }

    // MARK: - The file

    private static func entries(_ value: Any?) -> [[String: Any]] { value as? [[String: Any]] ?? [] }

    private static func isOurs(_ entry: [String: Any]) -> Bool {
        entries(entry["hooks"]).contains { ($0["command"] as? String)?.contains(marker) == true }
    }

    private static func load() throws -> [String: Any]? {
        guard let data = try? Data(contentsOf: settingsFile) else { return nil } // no file yet
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.unreadable }
        return obj
    }

    private static func save(_ settings: [String: Any]) throws {
        try FileManager.default.createDirectory(at: configFolder, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: settingsFile, options: .atomic)
    }

    private static func backUp() {
        let backup = settingsFile.appendingPathExtension("aiisland-backup")
        let fm = FileManager.default
        guard fm.fileExists(atPath: settingsFile.path), !fm.fileExists(atPath: backup.path) else { return }
        try? fm.copyItem(at: settingsFile, to: backup)
    }

    // MARK: - Reading the events

    struct Event: Equatable {
        let time: Date
        let session: String
        let name: String
        let message: String?
    }

    static func parse(_ line: Substring) -> Event? {
        guard let tab = line.firstIndex(of: "\t"), let seconds = Double(line[..<tab]),
              let data = line[line.index(after: tab)...].data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let session = obj["session_id"] as? String, let name = obj["hook_event_name"] as? String else { return nil }
        return Event(time: Date(timeIntervalSince1970: seconds), session: session, name: name, message: obj["message"] as? String)
    }

    /// A chat's status after `event`, from `old` ("busy", "waiting", "idle"; nil = gone).
    static func status(after event: Event, from old: String?) -> String? {
        switch event.name {
        case "UserPromptSubmit", "PostToolUse": "busy"
        // A question mid-turn waits for the user; the "still waiting for your input" reminder after a
        // finished turn doesn't make it busy again.
        case "Notification": old == "busy" || old == "waiting" ? "waiting" : old
        case "Stop": "idle"
        case "SessionEnd": nil
        default: old
        }
    }

    /// What a question is about, worded as the session list words it.
    static func reason(_ event: Event) -> String {
        event.message?.localizedCaseInsensitiveContains("permission") == true ? "permission" : "input needed"
    }
}
