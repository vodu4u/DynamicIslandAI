import Foundation

/// Reads Claude Code's own chat files (`~/.claude/projects/<folder>/<session>.jsonl`) and turns its
/// messages — saved or live — into chat entries. The format is internal to Claude Code, so anything
/// unknown is skipped quietly.
nonisolated enum ClaudeHistory {
    static var projectsFolder: URL { URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/projects") }

    /// The file of a session, wherever its project folder is.
    static func file(for session: String) -> URL? {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: projectsFolder, includingPropertiesForKeys: nil)) ?? []
        return dirs.map { $0.appendingPathComponent(session + ".jsonl") }.first { fm.fileExists(atPath: $0.path) }
    }

    // MARK: - Chat list

    /// The most recent chats, newest first.
    static func threads(limit: Int = 60) -> [ChatThread] {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: projectsFolder, includingPropertiesForKeys: nil)) ?? []
        var files: [(url: URL, date: Date, size: Int)] = []
        for dir in dirs {
            let list = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? []
            for url in list where url.pathExtension == "jsonl" {
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                files.append((url, values?.contentModificationDate ?? .distantPast, values?.fileSize ?? 0))
            }
        }
        files.sort { $0.date > $1.date }
        var result: [ChatThread] = []
        for f in files where f.size > 0 {
            if let t = thread(f.url, updated: f.date, size: f.size) { result.append(t) }
            if result.count >= limit { break }
        }
        return result
    }

    private static func thread(_ url: URL, updated: Date, size: Int) -> ChatThread? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let head = records(handle.readData(ofLength: 96_000), dropFirst: false)
        let tail = size > 96_000 ? records(read(handle, last: 160_000, size: size), dropFirst: true) : []
        var cwd = "", firstText: String?, title: String?
        for r in head {
            if r["isSidechain"] as? Bool == true { return nil }
            if cwd.isEmpty, let c = r["cwd"] as? String { cwd = c }
            if firstText == nil, r["type"] as? String == "user", r["isMeta"] as? Bool != true,
               let text = userText(r["message"] as? [String: Any]), !text.isEmpty { firstText = text }
        }
        // The folder the chat works in now (a project can be renamed mid-chat): the latest one that still exists.
        let folders = (head + tail).compactMap { $0["cwd"] as? String }
        var isDir: ObjCBool = false
        if let live = folders.last(where: { FileManager.default.fileExists(atPath: $0, isDirectory: &isDir) && isDir.boolValue }) { cwd = live }
        for r in head + tail {
            switch r["type"] as? String {
            case "custom-title": title = r["customTitle"] as? String ?? title
            case "agent-name": title = title ?? r["agentName"] as? String
            case "summary": title = title ?? r["summary"] as? String
            default: break
            }
        }
        guard let name = title ?? firstText, !cwd.isEmpty else { return nil } // no conversation in it
        let line = name.split(separator: "\n").first.map(String.init) ?? name
        return ChatThread(id: url.deletingPathExtension().lastPathComponent, title: String(line.prefix(80)), cwd: cwd, updatedAt: updated)
    }

    // MARK: - History

    /// The conversation of a session file: the latest branch, from the last part of a long file.
    static func entries(_ url: URL, maxBytes: Int = 12_000_000) -> [ChatEntry] { load(url, maxBytes: maxBytes).mapper.entries }

    /// A loaded chat: its entries, where the file ended (to read what's added later), and its settings.
    struct Loaded: @unchecked Sendable {
        var mapper = Mapper()
        var offset: UInt64 = 0
        /// The model of the latest reply ("claude-opus-5-5") and the chat's permission mode ("auto").
        var model: String?
        var mode: String?
    }

    /// The record (its uuid) an answer on screen came from: entry ids are "<message id>-t<n>", its nth text.
    static func record(of entry: String, in url: URL) -> String? {
        guard let cut = entry.range(of: "-t", options: .backwards), let n = Int(entry[cut.upperBound...]) else { return nil }
        let message = String(entry[..<cut.lowerBound])
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var count = 0
        for r in records(handle.readDataToEndOfFile(), dropFirst: false) where r["type"] as? String == "assistant" && r["isSidechain"] as? Bool != true {
            guard let m = r["message"] as? [String: Any], m["id"] as? String == message else { continue }
            count += (m["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }.count
            if count >= n { return r["uuid"] as? String }
        }
        return nil
    }

    /// `through`: only up to this record (its uuid), for a fork from the middle of a chat.
    static func load(_ url: URL, maxBytes: Int = 12_000_000, through: String? = nil) -> Loaded {
        var loaded = Loaded()
        guard let handle = try? FileHandle(forReadingFrom: url) else { return loaded }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()).map(Int.init) ?? 0
        let data = size > maxBytes ? read(handle, last: maxBytes, size: size) : { try? handle.seek(toOffset: 0); return handle.readDataToEndOfFile() }()
        let all = records(data, dropFirst: size > maxBytes)
        // Messages form a tree (edits and rewinds branch it): follow the latest leaf back.
        var byID: [String: [String: Any]] = [:]
        var leaf: String?
        // A compaction starts a new tree and names the message before it, but that one isn't always in the file
        // (then everything before the compaction was missing): the last message written before it stands in.
        var before: [String: String] = [:]
        for r in all {
            guard let id = r["uuid"] as? String else { continue }
            byID[id] = r
            if r["subtype"] as? String == "compact_boundary", let leaf { before[id] = leaf }
            let type = r["type"] as? String
            if (type == "user" || type == "assistant"), r["isSidechain"] as? Bool != true { leaf = id }
        }
        if let through, byID[through] != nil { leaf = through }
        var chain: [[String: Any]] = []
        var seen: Set<String> = []
        var next = leaf
        while let id = next, let r = byID[id], seen.insert(id).inserted {
            chain.append(r)
            next = r["parentUuid"] as? String ?? r["logicalParentUuid"] as? String // past a compaction too
            if let earlier = before[id], next.map({ byID[$0] == nil }) ?? true { next = earlier }
        }
        for r in chain.reversed() { loaded.mapper.add(record: r) }
        loaded.mapper.touched.removeAll()
        loaded.offset = UInt64(size)
        for r in all.reversed() {
            if loaded.model == nil, r["type"] as? String == "assistant", let m = (r["message"] as? [String: Any])?["model"] as? String,
               m.hasPrefix("claude") { loaded.model = m }
            if loaded.mode == nil, let m = r["permissionMode"] as? String { loaded.mode = m }
            if loaded.model != nil, loaded.mode != nil { break }
        }
        return loaded
    }

    /// Lines added to the file since `offset` (whole lines only; a half-written one waits for next time).
    struct Appended: @unchecked Sendable {
        var records: [[String: Any]] = []
        var offset: UInt64
        /// The file got shorter: it was rewritten.
        var shrank = false
    }

    static func appended(_ url: URL, from offset: UInt64) -> Appended {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return Appended(offset: offset) }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        if size < offset { return Appended(offset: size, shrank: true) }
        try? handle.seek(toOffset: offset)
        let data = handle.readDataToEndOfFile()
        guard let last = data.lastIndex(of: 0x0A) else { return Appended(offset: offset) }
        let whole = data[data.startIndex...last]
        return Appended(records: records(Data(whole), dropFirst: false), offset: offset + UInt64(whole.count))
    }

    /// Builds entries from Claude Code messages in order; a tool's result updates its step.
    struct Mapper {
        var entries: [ChatEntry] = []
        /// How full the context was after the latest reply (tokens), and that reply's model.
        var contextTokens: Int?
        var contextModel: String?
        /// The task list of the latest turn (TodoWrite, or the Claude app's own list); nil when it has none.
        var plan: [ChatPlanStep]?
        /// Entries added or changed since this was last emptied.
        var touched: [String] = []
        private var index: [String: Int] = [:]
        private var textCount: [String: Int] = [:]

        mutating func add(record r: [String: Any]) {
            guard r["isSidechain"] as? Bool != true, let message = r["message"] as? [String: Any] else { return }
            let date = (r["timestamp"] as? String).flatMap(ClaudeHistory.date)
            switch r["type"] as? String {
            case "user":
                if r["isMeta"] as? Bool == true || r["isCompactSummary"] as? Bool == true { return }
                for (id, update) in ClaudeHistory.toolResults(message, extra: r["toolUseResult"]) {
                    if let i = index[id] { update(&entries[i]); touched.append(id) }
                }
                if var user = ClaudeHistory.userEntry(message, id: r["uuid"] as? String ?? UUID().uuidString) {
                    if user.kind == .user { plan = nil } // a new turn: its own list
                    user.date = date
                    append(user)
                }
            case "assistant":
                if let u = message["usage"] as? [String: Any] {
                    let total = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens", "output_tokens"]
                        .reduce(0) { $0 + (u[$1] as? Int ?? 0) }
                    if total > 0 { contextTokens = total; contextModel = message["model"] as? String ?? contextModel }
                }
                for var e in assistantEntries(message) { e.date = date; append(e) }
            default:
                break
            }
        }

        /// Text and tool steps of an assistant message (one content block per record, usually).
        mutating func assistantEntries(_ message: [String: Any]) -> [ChatEntry] {
            let msgID = message["id"] as? String ?? UUID().uuidString
            var out: [ChatEntry] = []
            for block in message["content"] as? [[String: Any]] ?? [] {
                switch block["type"] as? String {
                case "text":
                    let n = textCount[msgID, default: 0] + 1
                    textCount[msgID] = n
                    let text = block["text"] as? String ?? ""
                    if !text.isEmpty { out.append(ChatEntry(id: "\(msgID)-t\(n)", kind: .agent, text: text)) }
                case "tool_use" where (block["name"] as? String ?? "").hasSuffix("ccd_turn__wrap_up"):
                    updatePlan(block) // the turn's done, so is its task list
                    // The Claude app's "next step" box: what's done, the question, and buttons that answer it.
                    let input = block["input"] as? [String: Any] ?? [:]
                    let replies = (input["actions"] as? [[String: Any]] ?? [])
                        .filter { $0["action"] == nil } // app buttons (commit, PR…) belong to the Claude app
                        .compactMap { ($0["label"] as? String).flatMap { $0.isEmpty ? nil : $0 } }
                    let recap = input["recap"] as? String ?? ""
                    if !recap.isEmpty || !replies.isEmpty {
                        out.append(ChatEntry(id: block["id"] as? String ?? UUID().uuidString, kind: .nextStep, text: recap,
                                             title: input["ask"] as? String ?? "", detail: replies.joined(separator: "\n")))
                    }
                case "tool_use":
                    updatePlan(block)
                    if let e = ClaudeHistory.toolEntry(block) { out.append(e) }
                default:
                    break
                }
            }
            return out
        }

        /// TodoWrite sends the whole list; the Claude app's list comes as the whole list or as steps along it.
        private mutating func updatePlan(_ block: [String: Any]) {
            let name = block["name"] as? String ?? ""
            let input = block["input"] as? [String: Any] ?? [:]
            func status(_ s: Any?) -> ChatPlanStep.Status {
                s as? String == "completed" ? .completed : s as? String == "in_progress" ? .inProgress : .pending
            }
            switch name {
            case "TodoWrite":
                plan = (input["todos"] as? [[String: Any]] ?? []).compactMap { t in
                    (t["content"] as? String).map { ChatPlanStep(text: $0, status: status(t["status"])) }
                }
            case _ where name.hasSuffix("ccd_turn__update_plan"):
                if let items = input["items"] as? [[String: Any]] {
                    plan = items.compactMap { t in (t["content"] as? String).map { ChatPlanStep(text: $0, status: status(t["status"])) } }
                }
                guard var steps = plan else { return }
                if input["advance"] as? Bool == true {
                    if let i = steps.firstIndex(where: { $0.status == .inProgress }) { steps[i].status = .completed }
                    if let next = steps.firstIndex(where: { $0.status == .pending }) { steps[next].status = .inProgress }
                }
                for n in input["done"] as? [Int] ?? [] where steps.indices.contains(n - 1) { steps[n - 1].status = .completed }
                if let n = input["start"] as? Int, steps.indices.contains(n - 1) {
                    for i in steps.indices where steps[i].status == .inProgress { steps[i].status = .completed }
                    steps[n - 1].status = .inProgress
                }
                plan = steps
            case _ where name.hasSuffix("ccd_turn__wrap_up"): // the turn's done: every step checked off
                if var steps = plan { for i in steps.indices { steps[i].status = .completed }; plan = steps }
            default:
                break
            }
        }

        func entry(_ id: String) -> ChatEntry? { index[id].map { entries[$0] } }

        private mutating func append(_ e: ChatEntry) {
            touched.append(e.id)
            if let i = index[e.id] { entries[i] = e; return }
            index[e.id] = entries.count
            entries.append(e)
        }
    }

    // MARK: - Mapping

    /// The text a person typed (not tool results, slash-command echoes or reminders).
    static func userText(_ message: [String: Any]?) -> String? {
        guard let message else { return nil }
        let parts: [String]
        if let s = message["content"] as? String {
            parts = [s]
        } else {
            let blocks = message["content"] as? [[String: Any]] ?? []
            parts = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
        }
        // Reminders and notes Claude Code adds come as their own blocks; a slash command's echo is the whole message.
        let typed = parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { p in !["<system-reminder>", "<task-notification>", "Caveat:"].contains { p.hasPrefix($0) } }
        let text = typed.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if typed.isEmpty, !parts.isEmpty { return nil }
        for prefix in ["<command-", "<local-command", "<bash-"] where text.hasPrefix(prefix) { return nil }
        return text
    }

    static func userEntry(_ message: [String: Any], id: String) -> ChatEntry? {
        let blocks = message["content"] as? [[String: Any]] ?? []
        let pictures = blocks.filter { $0["type"] as? String == "image" }
        guard let text = userText(message), !text.isEmpty || !pictures.isEmpty else { return nil }
        if text.hasPrefix("[Request interrupted by user") { return ChatEntry(id: "stopped-" + id, kind: .stopped, text: "") }
        let files = pictures.compactMap(imageFile)
        return ChatEntry(id: id, kind: .user, text: text, images: files, otherImages: pictures.count - files.count)
    }

    /// Pictures are kept inside the chat file (base64): saved once to AI Island's cache so they can be shown.
    static func imageFile(_ block: [String: Any]) -> URL? {
        guard let source = block["source"] as? [String: Any], let base64 = source["data"] as? String, base64.count > 100 else { return nil }
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("AI Island/Claude images")
        let ext = (source["media_type"] as? String)?.components(separatedBy: "/").last ?? "png"
        // Same picture → same file: named after its size and a sample of its data.
        var hash: UInt64 = 0xcbf29ce484222325 // FNV-1a: the same on every launch (Swift's Hasher isn't)
        for byte in Array("\(base64.count)".utf8) + Array(base64.utf8.prefix(4000)) + Array(base64.utf8.suffix(4000)) {
            hash = (hash ^ UInt64(byte)) &* 0x100000001b3
        }
        let url = folder.appendingPathComponent(String(hash, radix: 36) + "." + ext)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        guard let data = Data(base64Encoded: base64) else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (try? data.write(to: url)) != nil ? url : nil
    }

    static func date(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }

    /// A tool call as a step: commands and file edits get their own look, the rest a short title.
    static func toolEntry(_ block: [String: Any]) -> ChatEntry? {
        guard let id = block["id"] as? String else { return nil }
        let name = block["name"] as? String ?? "tool"
        let input = block["input"] as? [String: Any] ?? [:]
        let path = input["file_path"] as? String ?? input["notebook_path"] as? String ?? ""
        let file = (path as NSString).lastPathComponent
        switch name {
        case "Bash":
            return ChatEntry(id: id, kind: .command, text: input["description"] as? String ?? "", title: input["command"] as? String ?? "command", finished: false)
        case "Edit", "MultiEdit":
            let edits = input["edits"] as? [[String: Any]] ?? [input]
            let diff = edits.map { e in
                "@@\n" + lines(e["old_string"], "-") + lines(e["new_string"], "+")
            }.joined(separator: "\n")
            return ChatEntry(id: id, kind: .fileChange, text: "", title: "Edited \(file)", finished: false,
                             files: [ChatFileChange(path: path, kind: .update, diff: diff)])
        case "Write":
            return ChatEntry(id: id, kind: .fileChange, text: "", title: "Wrote \(file)", finished: false,
                             files: [ChatFileChange(path: path, kind: .add, diff: input["content"] as? String ?? "")])
        case "TodoWrite", "ToolSearch":
            return nil
        case _ where name.hasPrefix("mcp__ccd_"): // the Claude app's own plumbing (task list, panes, sessions)
            return nil
        default:
            return ChatEntry(id: id, kind: .tool, text: "", title: toolTitle(name, input, file: file), finished: false)
        }
    }

    private static func lines(_ value: Any?, _ mark: String) -> String {
        let s = value as? String ?? ""
        guard !s.isEmpty else { return "" }
        return s.split(separator: "\n", omittingEmptySubsequences: false).map { mark + $0 }.joined(separator: "\n") + "\n"
    }

    static func toolTitle(_ name: String, _ input: [String: Any], file: String) -> String {
        switch name {
        case "Read": return "Read \(file)"
        case "NotebookEdit": return "Edited \(file)"
        case "Grep": return "Searched for “\(input["pattern"] as? String ?? "")”"
        case "Glob": return "Found files \(input["pattern"] as? String ?? "")"
        case "WebFetch": return "Read \(URL(string: input["url"] as? String ?? "")?.host ?? "a page")"
        case "WebSearch": return "Searched the web: \(input["query"] as? String ?? "")"
        case "Task", "Agent": return "Agent: \(input["description"] as? String ?? "task")"
        case "AskUserQuestion": return "Asked a question"
        case "ExitPlanMode": return "Proposed a plan"
        case "Skill": return "Skill: \(input["skill"] as? String ?? "")"
        default:
            if name.hasPrefix("mcp__") {
                let parts = name.dropFirst(5).components(separatedBy: "__")
                return parts.joined(separator: " · ")
            }
            return name
        }
    }

    /// Tool results in a user message: (tool id, how to update its step).
    static func toolResults(_ message: [String: Any], extra: Any?) -> [(String, (inout ChatEntry) -> Void)] {
        let blocks = message["content"] as? [[String: Any]] ?? []
        let structured = extra as? [String: Any]
        return blocks.compactMap { b -> (String, (inout ChatEntry) -> Void)? in
            guard b["type"] as? String == "tool_result", let id = b["tool_use_id"] as? String else { return nil }
            let failed = b["is_error"] as? Bool == true
            let output: String
            if let s = b["content"] as? String { output = s } else {
                output = (b["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
            }
            let patch = (structured?["structuredPatch"] as? [[String: Any]]).map(unifiedDiff)
            // Pictures the tool gave back (a screenshot, an image file it read).
            let pictures = (b["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "image" }.compactMap(imageFile)
            return (id, { e in
                e.finished = true
                if !pictures.isEmpty { e.images = pictures }
                e.failed = failed
                if e.kind == .command || failed { e.detail = String(output.suffix(20_000)) }
                if e.kind == .fileChange, let patch, !patch.isEmpty, let f = e.files.first {
                    e.files = [ChatFileChange(path: f.path, kind: structured?["type"] as? String == "create" ? .add : .update, diff: patch)]
                }
            })
        }
    }

    private static func unifiedDiff(_ hunks: [[String: Any]]) -> String {
        hunks.map { h in
            let head = "@@ -\(h["oldStart"] ?? 0),\(h["oldLines"] ?? 0) +\(h["newStart"] ?? 0),\(h["newLines"] ?? 0) @@"
            return ([head] + (h["lines"] as? [String] ?? [])).joined(separator: "\n")
        }.joined(separator: "\n")
    }

    // MARK: - Reading

    private static func read(_ handle: FileHandle, last bytes: Int, size: Int) -> Data {
        try? handle.seek(toOffset: UInt64(max(0, size - bytes)))
        return handle.readDataToEndOfFile()
    }

    /// JSON lines; the first is dropped when reading started mid-line.
    private static func records(_ data: Data, dropFirst: Bool) -> [[String: Any]] {
        var lines = data.split(separator: 0x0A)
        if dropFirst, !lines.isEmpty { lines.removeFirst() }
        return lines.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
}
