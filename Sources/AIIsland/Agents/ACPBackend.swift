import AppKit
import SwiftUI

/// Any Agent Client Protocol agent behind the shared chat screen (one per agent tab).
/// One process per tab, one ACP session per chat. Chats and what was said in them are kept by AI Island
/// (Application Support/AI Island/Agents/<tab>/), so they show at once, also when the agent isn't running.
@MainActor
final class ACPBackend: ChatBackend {
    let tab: WebTab
    let info: ChatEngineInfo
    private weak var store: ChatStore?
    private var client: ACPClient?
    private var started = false
    private var agentName: String?
    private var canLoad = false
    private var takesImages = false
    private var authMethods: [[String: Any]] = []

    private var chats: [String: AgentChat] = [:]
    /// ACP session → chat, for sessions open in the running agent.
    private var chatOfSession: [String: String] = [:]
    /// Chats whose history the agent is replaying (`session/load`): its updates aren't shown again.
    private var replaying: Set<String> = []
    /// The answer being written, per chat (a new one after each step).
    private var textItem: [String: String] = [:]
    /// Tool calls as last reported (updates send only what changed).
    private var tools: [String: [String: Any]] = [:]
    private var permissions: [String: (id: ACPClient.RequestID, chat: String, options: [[String: Any]])] = [:]

    init(tab: WebTab) {
        self.tab = tab
        info = ChatEngineInfo(
            id: "agent-" + tab.id, name: tab.title, defaultsPrefix: "agent-\(tab.id)-",
            permissions: [ChatPermission(id: "agent", label: "Ask first", detail: "The agent asks before it runs commands or edits files; you answer here.", symbol: "hand.raised")],
            defaultPermission: "agent", accent: AIColor.of(tab), accountName: tab.title,
            canSignOut: false, runningHint: "Add to the running turn…")
        chats = Self.readIndex(tab.id)
    }

    var isRunning: Bool { started && client?.isRunning == true }
    func attach(_ store: ChatStore) { self.store = store }

    // MARK: - The agent

    func start() async throws {
        if isRunning { return }
        let c = ACPClient()
        c.onNotification = { [weak self] method, params in self?.notification(method, params) }
        c.onRequest = { [weak self] id, method, params in self?.request(id, method, params) }
        c.onExit = { [weak self] _ in self?.exited() }
        guard let command = tab.agentCommand, !command.isEmpty else { throw ACPClient.Failure.notRunning("This tab has no agent command.") }
        try c.start(command: command, in: FileManager.default.homeDirectoryForCurrentUser)
        client = c
        do {
            let reply = try await c.request("initialize", [
                "protocolVersion": 1,
                "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false],
                "clientInfo": ["name": "ai-island", "title": "AI Island", "version": Updater.current],
            ])
            let caps = reply["agentCapabilities"] as? [String: Any] ?? [:]
            canLoad = caps["loadSession"] as? Bool ?? false
            takesImages = (caps["promptCapabilities"] as? [String: Any])?["image"] as? Bool ?? false
            authMethods = reply["authMethods"] as? [[String: Any]] ?? []
            let agent = reply["agentInfo"] as? [String: Any]
            agentName = agent?["title"] as? String ?? agent?["name"] as? String
            started = true
        } catch {
            c.stop()
            client = nil
            throw ACPClient.Failure.notRunning(Self.explain(c.exitReason, command: command))
        }
    }

    /// "command not found" in words a person can act on.
    private static func explain(_ said: String, command: String) -> String {
        let program = command.split(separator: " ").first.map(String.init) ?? command
        if said.contains("command not found") || said.contains("not found:") {
            let hint = program == "gemini" ? " Install it in Terminal with `brew install gemini-cli` (or `npm install -g @google/gemini-cli` if you have Node.js), run `gemini` once to sign in, then reopen this tab." : ""
            return "`\(program)` isn't installed on this Mac.\(hint)"
        }
        return "\(program) didn't start: \(said)"
    }

    private func exited() {
        started = false
        chatOfSession = [:]
        for chat in Set(permissions.values.map(\.chat)) { store?.removeApprovals { $0.threadID == chat } }
        permissions = [:]
        client = nil // running turns end with the agent's last words (their requests fail)
    }

    /// The tab was closed.
    func stop() { client?.stop() }

    func refreshAccount() async {
        store?.setAccount(ChatAccount(email: nil, plan: agentName ?? tab.title))
    }

    func loadModels() async -> [ChatModel] { [] }

    func signIn() async -> String? {
        guard let method = authMethods.first(where: { ($0["type"] as? String ?? "agent") == "agent" })?["id"] as? String else {
            return "Sign in from Terminal: run `\(tab.agentCommand?.split(separator: " ").first ?? "the agent")` once, then reopen this tab."
        }
        do { _ = try await client?.request("authenticate", ["methodId": method]); return nil }
        catch { return error.localizedDescription }
    }

    func signOut() async {}
    func useResetCredit(_ credit: ChatResetCredit?) async -> String { "This agent has no limit resets." }

    // MARK: - Chats

    func listThreads() async -> [ChatThread]? {
        chats.values.map { ChatThread(id: $0.id, title: $0.title, cwd: $0.cwd, updatedAt: $0.updated) }.sorted { $0.updatedAt > $1.updatedAt }
    }

    func loadHistory(_ id: String) async -> Bool {
        guard chats[id] != nil else { return false }
        let tabID = tab.id
        let saved = await Task.detached { Self.readTranscript(tabID, id) }.value
        store?.showHistory(id, saved)
        return true
    }

    func newChat(in folder: URL) async -> ChatThread? {
        let chat = AgentChat(id: UUID().uuidString.lowercased(), title: "New chat", cwd: folder.path, updated: Date(), session: nil)
        chats[chat.id] = chat
        saveIndex()
        return ChatThread(id: chat.id, title: chat.title, cwd: chat.cwd, updatedAt: chat.updated)
    }

    func fork(_ thread: String, through entry: String?) async -> ChatThread? { nil }

    func rename(_ thread: String, to name: String) async {
        chats[thread]?.title = name
        saveIndex()
    }

    func delete(_ thread: String) async {
        if let session = chats[thread]?.session { chatOfSession[session] = nil }
        chats[thread] = nil
        saveIndex()
        try? FileManager.default.removeItem(at: Self.folder(tab.id).appendingPathComponent(thread + ".json"))
    }

    func findFiles(_ query: String, in folder: String) async -> [ChatFileMatch] {
        await Task.detached { ClaudeBackend.search(query.lowercased(), in: folder) }.value
    }

    /// Sessions just started, not told about the project's notes yet.
    private var untold: Set<String> = []

    /// The chat's ACP session in the running agent: reopened (`session/load`) or started.
    private func session(for chat: String) async throws -> String {
        try await start()
        guard let client, var c = chats[chat] else { throw ACPClient.Failure.notRunning("This chat is gone.") }
        if let s = c.session, chatOfSession[s] == chat { return s }
        let cwd = FileManager.default.fileExists(atPath: c.cwd) ? c.cwd : NSHomeDirectory()
        if let s = c.session, canLoad {
            replaying.insert(chat)
            defer { replaying.remove(chat) }
            chatOfSession[s] = chat
            if (try? await client.request("session/load", ["sessionId": s, "cwd": cwd, "mcpServers": [Any]()])) != nil { return s }
            chatOfSession[s] = nil
        }
        let reply: [String: Any]
        do {
            reply = try await client.request("session/new", ["cwd": cwd, "mcpServers": [Any]()])
        } catch let e as ACPClient.Failure where e.code == -32000 {
            throw ACPClient.Failure.notRunning("\(tab.title) needs you to sign in. Run `\(tab.agentCommand?.split(separator: " ").first ?? "it")` once in Terminal, then send again.")
        }
        guard let id = reply["sessionId"] as? String else { throw ACPClient.Failure.notRunning("\(tab.title) didn't open a chat.") }
        if c.session != nil { // it couldn't reopen the old one
            store?.appendError(chat, "\(tab.title) couldn't reopen this chat, so it continues without the earlier messages.")
        }
        c.session = id
        chats[chat] = c
        chatOfSession[id] = chat
        untold.insert(id)
        saveIndex()
        return id
    }

    // MARK: - Turns

    func send(_ message: ChatMessage, to thread: String) async throws {
        guard store?.isRunning(thread) != true else {
            throw ACPClient.Failure.notRunning("\(tab.title) is still answering. Queue the message, or stop it first.")
        }
        let session = try await session(for: thread)
        guard let client else { return }
        var prompt: [[String: Any]] = []
        var text = message.text
        for url in message.images {
            if takesImages, let data = try? Data(contentsOf: url) {
                let type = ["jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp"][url.pathExtension.lowercased()] ?? "image/png"
                prompt.append(["type": "image", "data": data.base64EncodedString(), "mimeType": type])
            } else {
                text += (text.isEmpty ? "" : "\n") + "Picture: \(url.path)" // agents that can't take pictures get the file
            }
        }
        if !text.isEmpty { prompt.insert(["type": "text", "text": text], at: 0) }
        // The protocol has no place for instructions: a new session gets them with its first message.
        if untold.remove(session) != nil, let notes = ProjectNotes.instructions(chats[thread]?.cwd ?? "") {
            prompt.insert(["type": "text", "text": "<context from=\"AI Island, the app this chat runs in\">\n\(notes)\n</context>"], at: 0)
        }
        store?.setPlan(thread, nil)
        textItem[thread] = nil
        store?.upsert(thread, ChatEntry(id: UUID().uuidString, kind: .user, text: message.text, images: message.images, date: Date()))
        let turn = UUID().uuidString
        store?.setActive(thread, turn)
        chats[thread]?.updated = Date()
        Task { [weak self] in
            var stop = "end_turn", failure: String?
            do { stop = try await client.request("session/prompt", ["sessionId": session, "prompt": prompt])["stopReason"] as? String ?? "end_turn" }
            catch { failure = error.localizedDescription }
            self?.ended(thread, turn: turn, stop: stop, error: failure)
        }
    }

    private func ended(_ chat: String, turn: String, stop: String, error: String?) {
        guard let store else { return }
        // Steps the agent left open are over now.
        for (id, var t) in tools where t["_chat"] as? String == chat && !Self.isDone(t) {
            t["status"] = stop == "cancelled" ? "failed" : "completed"
            tools[id] = t
            store.upsert(chat, entry(t))
        }
        tools = tools.filter { $0.value["_chat"] as? String != chat }
        textItem[chat] = nil
        let note: String? = error ?? (stop == "refusal" ? "\(tab.title) declined to answer." : stop == "max_tokens" ? "The answer hit its length limit." : nil)
        store.turnEnded(chat, turn: turn, interrupted: stop == "cancelled", error: note)
        if let t = store.threads.first(where: { $0.id == chat }), chats[chat] != nil {
            chats[chat]?.title = t.title
            chats[chat]?.updated = Date()
        }
        saveIndex()
        saveTranscript(chat)
    }

    func interrupt(_ thread: String) async {
        guard let session = chats[thread]?.session else { return }
        for (key, p) in permissions where p.chat == thread {
            client?.respond(p.id, ["outcome": ["outcome": "cancelled"]])
            permissions[key] = nil
        }
        store?.removeApprovals { $0.threadID == thread }
        client?.notify("session/cancel", ["sessionId": session])
    }

    func answer(_ approval: ChatApproval, _ answer: ChatAnswer, values: [String: String]) {
        guard let p = permissions.removeValue(forKey: approval.requestID) else { return }
        let wanted: [String] = switch answer {
        case .allow: ["allow_once", "allow_always"]
        case .allowForChat: ["allow_always", "allow_once"]
        case .decline: ["reject_once", "reject_always"]
        }
        let option = wanted.lazy.compactMap { kind in p.options.first { $0["kind"] as? String == kind } }.first
        if let id = option?["optionId"] as? String {
            client?.respond(p.id, ["outcome": ["outcome": "selected", "optionId": id]])
        } else {
            client?.respond(p.id, ["outcome": ["outcome": "cancelled"]])
        }
    }

    // MARK: - What the agent sends

    private func notification(_ method: String, _ params: [String: Any]) {
        guard method == "session/update", let session = params["sessionId"] as? String, let chat = chatOfSession[session],
              !replaying.contains(chat), let u = params["update"] as? [String: Any], let store else { return }
        switch u["sessionUpdate"] as? String {
        case "agent_message_chunk":
            guard let text = (u["content"] as? [String: Any])?["text"] as? String, !text.isEmpty else { return }
            store.setThinking(chat, nil)
            let item = textItem[chat] ?? UUID().uuidString
            textItem[chat] = item
            store.buffer(text, item: item, thread: chat)
        case "agent_thought_chunk":
            store.setThinking(chat, "Thinking")
        case "tool_call", "tool_call_update":
            guard let id = u["toolCallId"] as? String else { return }
            var t = tools[id] ?? ["_chat": chat]
            for (k, v) in u where k != "sessionUpdate" { t[k] = v }
            tools[id] = t
            textItem[chat] = nil // text after a step is a new paragraph
            store.setThinking(chat, nil)
            store.upsert(chat, entry(t))
        case "plan":
            let steps = (u["entries"] as? [[String: Any]] ?? []).compactMap { e -> ChatPlanStep? in
                guard let text = e["content"] as? String else { return nil }
                let status: ChatPlanStep.Status = switch e["status"] as? String {
                case "completed": .completed
                case "in_progress": .inProgress
                default: .pending
                }
                return ChatPlanStep(text: text, status: status)
            }
            store.setPlan(chat, steps.isEmpty ? nil : steps)
        case "usage_update":
            if let used = u["used"] as? Int {
                store.setTokenUsage(chat, ChatTokenUsage(totalTokens: used, contextWindow: u["size"] as? Int, lastTokens: used))
            }
        default:
            break
        }
    }

    private func request(_ id: ACPClient.RequestID, _ method: String, _ params: [String: Any]) {
        guard method == "session/request_permission", let session = params["sessionId"] as? String, let chat = chatOfSession[session] else {
            client?.respondError(id, "AI Island doesn't handle \(method).")
            return
        }
        let call = params["toolCall"] as? [String: Any] ?? [:]
        let merged = (call["toolCallId"] as? String).flatMap { tools[$0] }?.merging(call) { $1 } ?? call
        let options = params["options"] as? [[String: Any]] ?? []
        let key = "acp-\(tab.id)-\(id.key)"
        let kind = merged["kind"] as? String
        var detail = Self.command(merged) ?? (merged["locations"] as? [[String: Any]])?.compactMap { $0["path"] as? String }.joined(separator: "\n") ?? ""
        if detail.isEmpty, let title = merged["title"] as? String { detail = title }
        let approval = ChatApproval(
            requestID: key, threadID: chat,
            kind: kind == "execute" ? .command : kind == "edit" || kind == "delete" || kind == "move" ? .fileChange : .mcp,
            title: kind == "execute" ? "Run this command?" : kind == "edit" ? "Edit this file?" : (merged["title"] as? String).map { "Allow: \($0)?" } ?? "Allow this step?",
            detail: detail,
            canRemember: options.contains { $0["kind"] as? String == "allow_always" })
        permissions[key] = (id, chat, options)
        store?.addApproval(approval)
    }

    // MARK: - Steps

    private static func isDone(_ t: [String: Any]) -> Bool { ["completed", "failed"].contains(t["status"] as? String ?? "") }

    private static func command(_ t: [String: Any]) -> String? {
        let input = t["rawInput"] as? [String: Any]
        if let c = input?["command"] as? String { return c }
        if let parts = input?["command"] as? [String] { return parts.joined(separator: " ") }
        return nil
    }

    /// A tool call as a line of the chat: a command, a file change with its diff, or another step.
    private func entry(_ t: [String: Any]) -> ChatEntry {
        let id = t["toolCallId"] as? String ?? UUID().uuidString
        let title = t["title"] as? String ?? "Step"
        let content = t["content"] as? [[String: Any]] ?? []
        var output = content.compactMap { c -> String? in
            guard c["type"] as? String == "content", let block = c["content"] as? [String: Any] else { return nil }
            return block["text"] as? String
        }.joined(separator: "\n")
        if output.isEmpty, let raw = t["rawOutput"] {
            output = (raw as? String) ?? (raw as? [String: Any]).flatMap { ($0["output"] ?? $0["stdout"]) as? String } ?? ""
        }
        let files = content.compactMap { c -> ChatFileChange? in
            guard c["type"] as? String == "diff", let path = c["path"] as? String else { return nil }
            let old = c["oldText"] as? String
            return ChatFileChange(path: path, kind: old == nil ? .add : .update, diff: Self.diff(old ?? "", c["newText"] as? String ?? ""))
        }
        var e = ChatEntry(id: id, kind: .tool, text: "", title: title, detail: String(output.suffix(20_000)),
                          finished: Self.isDone(t), failed: t["status"] as? String == "failed", date: Date())
        if !files.isEmpty {
            e.kind = .fileChange
            e.files = files
        } else if t["kind"] as? String == "execute" {
            e.kind = .command
            e.title = Self.command(t) ?? title
            e.text = Self.command(t) == nil ? "" : title // what it's for, when the agent says
        }
        return e
    }

    /// Old and new text as a unified diff of the lines that changed.
    nonisolated static func diff(_ old: String, _ new: String) -> String {
        let a = old.isEmpty ? [] : old.components(separatedBy: "\n"), b = new.components(separatedBy: "\n")
        var start = 0
        while start < a.count, start < b.count, a[start] == b[start] { start += 1 }
        var endA = a.count, endB = b.count
        while endA > start, endB > start, a[endA - 1] == b[endB - 1] { endA -= 1; endB -= 1 }
        let removed = a[start..<endA].map { "-" + $0 }, added = b[start..<endB].map { "+" + $0 }
        return (["@@ -\(start + 1) +\(start + 1) @@"] + removed + added).joined(separator: "\n")
    }

    // MARK: - Kept on disk

    private struct AgentChat: Codable {
        var id: String
        var title: String
        var cwd: String
        var updated: Date
        /// The agent's own session id.
        var session: String?
    }

    private nonisolated struct Saved: Codable {
        var id: String
        var kind: String
        var text: String
        var title = ""
        var detail = ""
        var failed = false
        var images: [String] = []
        var files: [SavedFile] = []
        var date: Date?
    }

    private nonisolated struct SavedFile: Codable {
        var path: String
        var added: Bool
        var diff: String
    }

    private nonisolated static func folder(_ tab: String) -> URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AI Island/Agents/\(tab)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func readIndex(_ tab: String) -> [String: AgentChat] {
        guard let data = try? Data(contentsOf: folder(tab).appendingPathComponent("chats.json")),
              let list = try? JSONDecoder().decode([AgentChat].self, from: data) else { return [:] }
        return Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private func saveIndex() {
        guard let data = try? JSONEncoder().encode(Array(chats.values)) else { return }
        try? data.write(to: Self.folder(tab.id).appendingPathComponent("chats.json"), options: .atomic)
    }

    /// The chat as it's on screen, without the step-by-step output of long commands.
    private func saveTranscript(_ chat: String) {
        let kinds: [ChatEntry.Kind: String] = [.user: "user", .agent: "agent", .command: "command", .fileChange: "file", .tool: "tool", .error: "error", .stopped: "stopped"]
        let list = (store?.entries[chat] ?? []).filter { !$0.pending }.compactMap { e -> Saved? in
            guard let kind = kinds[e.kind] else { return nil }
            return Saved(id: e.id, kind: kind, text: e.text, title: e.title, detail: String(e.detail.suffix(4000)), failed: e.failed,
                         images: e.images.map(\.path), files: e.files.map { SavedFile(path: $0.path, added: $0.kind == .add, diff: $0.diff) }, date: e.date)
        }
        let url = Self.folder(tab.id).appendingPathComponent(chat + ".json")
        Task.detached { if let data = try? JSONEncoder().encode(list) { try? data.write(to: url, options: .atomic) } }
    }

    private nonisolated static func readTranscript(_ tab: String, _ chat: String) -> [ChatEntry] {
        guard let data = try? Data(contentsOf: folder(tab).appendingPathComponent(chat + ".json")),
              let list = try? JSONDecoder().decode([Saved].self, from: data) else { return [] }
        let kinds: [String: ChatEntry.Kind] = ["user": .user, "agent": .agent, "command": .command, "file": .fileChange, "tool": .tool, "error": .error, "stopped": .stopped]
        return list.compactMap { s in
            guard let kind = kinds[s.kind] else { return nil }
            return ChatEntry(id: s.id, kind: kind, text: s.text, title: s.title, detail: s.detail, failed: s.failed,
                             images: s.images.map { URL(fileURLWithPath: $0) },
                             files: s.files.map { ChatFileChange(path: $0.path, kind: $0.added ? .add : .update, diff: $0.diff) }, date: s.date)
        }
    }
}

/// The chat stores of agent tabs, made when a tab is first shown and dropped when it's closed.
@MainActor
final class AgentStores {
    static let shared = AgentStores()
    private var stores: [String: ChatStore] = [:]
    /// The tab's dot in the top bar while it works.
    var onBusyChanged: ((String, Bool) -> Void)?

    func store(for tab: WebTab) -> ChatStore {
        if let s = stores[tab.id] { return s }
        let s = ChatStore(backend: ACPBackend(tab: tab))
        let id = tab.id
        s.onBusyChanged = { [weak self] busy in self?.onBusyChanged?(id, busy) }
        stores[tab.id] = s
        return s
    }

    var isBusy: Bool { stores.values.contains { $0.isBusy } }
    /// The tab's store if it was ever opened (nothing is started for it).
    func existing(for tab: WebTab) -> ChatStore? { stores[tab.id] }

    func remove(_ tab: String) {
        guard let s = stores.removeValue(forKey: tab) else { return }
        (s.backend as? ACPBackend)?.stop()
        s.backendStopped()
    }
}
