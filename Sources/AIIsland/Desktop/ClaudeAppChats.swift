import Foundation

/// The Claude app's own chats, from its session records (read only). A chat the Claude app started is its
/// chat even while it has no process for it (after the app restarts it reopens chats lazily): resuming it
/// here would give it two processes writing one conversation.
nonisolated enum ClaudeAppChats {
    struct Record: Sendable { var host: String; var bridge: String? }

    private static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Claude/claude-code-sessions", isDirectory: true)
    }

    /// The Claude app's record for Claude Code session `id`, if the Claude app owns it.
    static func record(for id: String) -> Record? {
        let fm = FileManager.default
        guard let accounts = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return nil }
        for account in accounts {
            for org in (try? fm.contentsOfDirectory(at: account, includingPropertiesForKeys: nil)) ?? [] {
                for file in (try? fm.contentsOfDirectory(at: org, includingPropertiesForKeys: nil)) ?? []
                where file.pathExtension == "json" && file.lastPathComponent.hasPrefix("local_") {
                    // Cheap check first: the id is in the file at all.
                    guard let data = try? Data(contentsOf: file), data.range(of: Data(id.utf8)) != nil,
                          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          obj["cliSessionId"] as? String == id else { continue }
                    let bridges = obj["bridgeSessionIds"] as? [String] ?? []
                    return Record(host: obj["sessionId"] as? String ?? file.deletingPathExtension().lastPathComponent,
                                  bridge: bridges.last)
                }
            }
        }
        return nil
    }

    /// A question (AskUserQuestion) the chat asked and nobody has answered yet: its tool id and questions.
    /// Read from the end of the chat's file.
    /// `questions`: the tool's "questions" list as JSON.
    static func pendingQuestion(in file: URL) -> (id: String, questions: Data)? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > 600_000 ? size - 600_000 : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd(), let text = String(data: data, encoding: .utf8) else { return nil }
        var asked: [(id: String, questions: [[String: Any]])] = []
        var answered = Set<String>()
        for line in text.split(separator: "\n") where line.contains("AskUserQuestion") || line.contains("tool_result") {
            guard let r = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let blocks = (r["message"] as? [String: Any])?["content"] as? [[String: Any]] else { continue }
            for b in blocks {
                if b["type"] as? String == "tool_use", b["name"] as? String == "AskUserQuestion", let id = b["id"] as? String {
                    asked.append((id, (b["input"] as? [String: Any])?["questions"] as? [[String: Any]] ?? []))
                } else if b["type"] as? String == "tool_result", let id = b["tool_use_id"] as? String {
                    answered.insert(id)
                }
            }
        }
        guard let last = asked.last, !answered.contains(last.id), !last.questions.isEmpty,
              let json = try? JSONSerialization.data(withJSONObject: last.questions) else { return nil }
        return (last.id, json)
    }
}
