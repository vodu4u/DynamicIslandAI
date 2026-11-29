import AppKit
import Observation

struct CodexThread: Identifiable, Hashable {
    var id: String
    var title: String
    var cwd: String
    var updatedAt: Date

    var folderName: String { (cwd as NSString).lastPathComponent }
}

/// One visible line of a conversation.
struct CodexEntry: Identifiable, Hashable {
    enum Kind: Hashable { case user, agent, command, fileChange, tool, plan, error }
    var id: String
    var kind: Kind
    var text: String
    /// Tools: a short title ("Ran `git status`", "Edited 2 files").
    var title = ""
    var detail = ""
    var finished = true
    var failed = false
    var imageCount = 0
    /// File changes: one per file, with its diff.
    var files: [CodexFileChange] = []
}

struct CodexFileChange: Hashable, Identifiable {
    enum Kind: Hashable { case add, delete, update }
    var path: String
    var kind: Kind
    var diff: String
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }

    /// Lines added / removed (an added file's diff is its content; a deleted one's, what was there).
    var counts: (added: Int, removed: Int) {
        let lines = diff.split(separator: "\n", omittingEmptySubsequences: false)
        guard diff.contains("@@") else {
            let n = diff.isEmpty ? 0 : lines.count
            return kind == .delete ? (0, n) : (n, 0)
        }
        var a = 0, r = 0
        for l in lines {
            if l.hasPrefix("+"), !l.hasPrefix("+++") { a += 1 }
            if l.hasPrefix("-"), !l.hasPrefix("---") { r += 1 }
        }
        return (a, r)
    }
}

struct CodexModel: Identifiable, Hashable {
    var id: String
    var name: String
    var efforts: [String]
    var defaultEffort: String?
    var isDefault: Bool
}

/// How much Codex may do without asking — the same three modes as the Codex app.
enum CodexPermissions: String, CaseIterable, Identifiable {
    case readOnly, auto, full
    var id: String { rawValue }

    var label: String {
        switch self {
        case .readOnly: "Read only"
        case .auto: "Auto"
        case .full: "Full access"
        }
    }

    var detail: String {
        switch self {
        case .readOnly: "Reads files; asks before any edit or command"
        case .auto: "Edits and runs commands in the project; asks for anything outside it"
        case .full: "Edits anything and uses the network without asking"
        }
    }

    var symbol: String {
        switch self {
        case .readOnly: "eye"
        case .auto: "checkmark.shield"
        case .full: "exclamationmark.shield"
        }
    }

    var approvalPolicy: String { self == .full ? "never" : "on-request" }

    var sandboxPolicy: [String: Any] {
        switch self {
        case .readOnly: ["type": "readOnly"]
        case .auto: ["type": "workspaceWrite"]
        case .full: ["type": "dangerFullAccess"]
        }
    }
}

struct CodexAccount: Hashable {
    var email: String?
    /// "plus", "pro", "team"… (ChatGPT plan), or "API key".
    var plan: String
}

/// One usage window of the ChatGPT plan (e.g. 5 hours, 1 week).
struct CodexLimit: Hashable, Identifiable {
    var usedPercent: Double
    var windowMinutes: Int
    var resetsAt: Date?
    var id: Int { windowMinutes }

    var label: String {
        switch windowMinutes {
        case 0..<120: "\(windowMinutes)m"
        case 120..<1440: "\(windowMinutes / 60)h"
        case 10080: "Week"
        default: "\(windowMinutes / 1440)d"
        }
    }
    var leftPercent: Int { max(0, 100 - Int(usedPercent.rounded())) }
}

struct CodexTokenUsage: Hashable {
    var totalTokens: Int
    var contextWindow: Int?
    /// Tokens of the latest turn — roughly how full the context is now.
    var lastTokens: Int
}

struct CodexApproval: Identifiable, Hashable {
    enum Kind: Hashable { case command, fileChange }
    var rpcID: RPCID
    var threadID: String
    var kind: Kind
    var title: String
    var detail: String
    var id: String { "\(rpcID)" }
}

/// Codex chats run by AI Island on this Mac. All state comes from Codex's own events.
@Observable
final class CodexStore {
    private(set) var threads: [CodexThread] = []
    var selectedID: String?
    private(set) var entries: [String: [CodexEntry]] = [:]
    /// Thread → turn currently running.
    private(set) var activeTurns: [String: String] = [:]
    private(set) var approvals: [CodexApproval] = []
    private(set) var lastError: String?
    private(set) var isConnected = false
    /// The ChatGPT account Codex runs under (nil = not signed in).
    private(set) var account: CodexAccount?
    private(set) var limits: [CodexLimit] = []
    private(set) var tokenUsage: [String: CodexTokenUsage] = [:]
    /// A browser sign-in is in progress.
    private(set) var signingIn = false
    /// Draft per thread ("" key = new chat).
    var drafts: [String: String] = [:]
    var newChatFolder: URL? = UserDefaults.standard.string(forKey: "codexNewChatFolder").map { URL(fileURLWithPath: $0) }
    /// Models this account can use (from Codex).
    private(set) var models: [CodexModel] = []
    /// Chosen model / reasoning effort (nil = Codex's default); applied to the next message.
    var modelID: String? = UserDefaults.standard.string(forKey: "codexModel") {
        didSet { UserDefaults.standard.set(modelID, forKey: "codexModel") }
    }
    var effort: String? = UserDefaults.standard.string(forKey: "codexEffort") {
        didSet { UserDefaults.standard.set(effort, forKey: "codexEffort") }
    }
    var permissions: CodexPermissions = UserDefaults.standard.string(forKey: "codexPermissions").flatMap(CodexPermissions.init) ?? .auto {
        didSet { UserDefaults.standard.set(permissions.rawValue, forKey: "codexPermissions") }
    }
    /// Last chat that finished while nobody was looking (for the notch / jumping to it).
    private(set) var unseenFinished: CodexThread?

    @ObservationIgnored private let client = CodexClient()
    @ObservationIgnored private var loaded: Set<String> = []
    /// Reports busy/idle to the notch (as the "codex" tab).
    @ObservationIgnored var onBusyChanged: ((Bool) -> Void)?
    /// A chat's turn ended (finished, failed or stopped).
    @ObservationIgnored var onTurnFinished: ((CodexThread) -> Void)?

    var currentModel: CodexModel? { models.first { $0.id == modelID } ?? models.first { $0.isDefault } ?? models.first }

    var selected: CodexThread? { threads.first { $0.id == selectedID } }
    var isBusy: Bool { !activeTurns.isEmpty }
    func isRunning(_ thread: String) -> Bool { activeTurns[thread] != nil }

    init() {
        client.onNotification = { [weak self] method, params in self?.handle(method, params) }
        client.onServerRequest = { [weak self] id, method, params in self?.handleRequest(id, method, params) }
        client.onExit = { [weak self] in
            guard let self else { return }
            self.isConnected = false
            self.loaded.removeAll()
            self.activeTurns.removeAll()
            self.approvals.removeAll()
            self.onBusyChanged?(false)
        }
    }

    /// Starts Codex (once) and loads the chat list.
    func connect() async {
        guard !client.isRunning else { return }
        do {
            try await client.start()
            isConnected = true
            lastError = nil
            await refreshAccount()
            await loadModels()
            await refreshThreads()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func loadModels() async {
        guard let data = try? await client.request("model/list", [:]) else { return }
        models = (data.jsonObject["data"] as? [[String: Any]] ?? []).compactMap { m in
            guard let id = m["id"] as? String ?? m["model"] as? String, m["hidden"] as? Bool != true else { return nil }
            let efforts = (m["supportedReasoningEfforts"] as? [Any] ?? []).compactMap { e in
                (e as? String) ?? ((e as? [String: Any])?["reasoningEffort"] as? String) ?? ((e as? [String: Any])?["effort"] as? String)
            }
            return CodexModel(id: id, name: m["displayName"] as? String ?? id, efforts: efforts,
                              defaultEffort: m["defaultReasoningEffort"] as? String, isDefault: m["isDefault"] as? Bool ?? false)
        }
        if let modelID, !models.contains(where: { $0.id == modelID }) { self.modelID = nil }
    }

    func markFinishedSeen() { unseenFinished = nil }

    // MARK: - Account & limits

    func refreshAccount() async {
        if let data = try? await client.request("account/read", [:]) {
            let a = data.jsonObject["account"] as? [String: Any]
            switch a?["type"] as? String {
            case "chatgpt": account = CodexAccount(email: a?["email"] as? String, plan: (a?["planType"] as? String ?? "chatgpt").capitalized)
            case "apiKey": account = CodexAccount(email: nil, plan: "API key")
            case .some(let other): account = CodexAccount(email: nil, plan: other)
            case nil: account = nil
            }
        }
        if account != nil, let data = try? await client.request("account/rateLimits/read", [:]) {
            applyLimits(data.jsonObject["rateLimits"] as? [String: Any])
        } else if account == nil {
            limits = []
        }
    }

    /// Official ChatGPT sign-in: Codex returns a sign-in page, opened in the user's browser.
    func signIn() async {
        await connect()
        guard let data = try? await client.request("account/login/start", ["type": "chatgpt"]),
              let url = (data.jsonObject["authUrl"] as? String).flatMap(URL.init(string:)) else {
            lastError = "Couldn't start ChatGPT sign-in."
            return
        }
        signingIn = true
        NSWorkspace.shared.open(url)
    }

    func signOut() async {
        _ = try? await client.request("account/logout", [:])
        account = nil
        limits = []
    }

    private func applyLimits(_ snapshot: [String: Any]?) {
        guard let snapshot else { return }
        limits = ["primary", "secondary"].compactMap { key in
            guard let w = snapshot[key] as? [String: Any], let used = w["usedPercent"] as? Double ?? (w["usedPercent"] as? Int).map(Double.init)
            else { return nil }
            return CodexLimit(usedPercent: used, windowMinutes: w["windowDurationMins"] as? Int ?? 0,
                              resetsAt: (w["resetsAt"] as? Double).map { Date(timeIntervalSince1970: $0) })
        }
    }

    func refreshThreads() async {
        guard let data = try? await client.request("thread/list", ["limit": 60, "sourceKinds": ["cli", "vscode", "exec", "appServer"]])
        else { return }
        let list = data.jsonObject["data"] as? [[String: Any]] ?? []
        threads = list.compactMap(Self.thread(from:))
        if selectedID == nil { selectedID = threads.first?.id }
        if let id = selectedID { await open(id) }
    }

    /// Loads a chat's history and attaches to it.
    func open(_ id: String) async {
        selectedID = id
        guard !loaded.contains(id) else { return }
        loaded.insert(id)
        _ = try? await client.request("thread/resume", ["threadId": id, "excludeTurns": true])
        guard let data = try? await client.request("thread/turns/list", ["threadId": id, "itemsView": "full", "sortDirection": "asc", "limit": 100])
        else { return }
        let turns = data.jsonObject["data"] as? [[String: Any]] ?? []
        entries[id] = turns.flatMap { ($0["items"] as? [[String: Any]] ?? []).compactMap(Self.entry(from:)) }
    }

    /// New chat in a project folder.
    func newChat(in folder: URL) async -> String? {
        newChatFolder = folder
        UserDefaults.standard.set(folder.path, forKey: "codexNewChatFolder")
        await connect()
        guard let data = try? await client.request("thread/start", ["cwd": folder.path]),
              let raw = data.jsonObject["thread"] as? [String: Any], let thread = Self.thread(from: raw) else {
            lastError = "Couldn't start a Codex chat in \(folder.lastPathComponent)."
            return nil
        }
        threads.insert(thread, at: 0)
        loaded.insert(thread.id)
        entries[thread.id] = []
        selectedID = thread.id
        return thread.id
    }

    /// Sends a message; while a turn is running it's added to that turn (Codex "steers" it).
    func send(_ text: String, images: [URL]) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !images.isEmpty else { return }
        await connect()
        var threadID = selectedID
        if threadID == nil, let folder = newChatFolder { threadID = await newChat(in: folder) }
        guard let threadID else { lastError = "Choose a project folder for the new chat."; return }
        var input: [[String: Any]] = []
        if !trimmed.isEmpty { input.append(["type": "text", "text": trimmed, "text_elements": []]) }
        for url in images { input.append(["type": "localImage", "path": url.path]) }
        do {
            var params: [String: Any] = ["threadId": threadID, "input": input,
                                         "approvalPolicy": permissions.approvalPolicy, "sandboxPolicy": permissions.sandboxPolicy]
            if let modelID { params["model"] = modelID }
            if let effort { params["effort"] = effort }
            let data = try await client.request("turn/start", params)
            if let turn = data.jsonObject["turn"] as? [String: Any], let turnID = turn["id"] as? String {
                setActive(threadID, turnID)
            }
            bump(threadID)
            // Until Codex names the chat, show its first message instead of "New chat".
            if let i = threads.firstIndex(where: { $0.id == threadID }), threads[i].title == "New chat", !trimmed.isEmpty {
                threads[i].title = String((trimmed.split(separator: "\n").first.map(String.init) ?? trimmed).prefix(80))
            }
        } catch {
            appendError(threadID, error.localizedDescription)
        }
    }

    func stop() async {
        guard let thread = selectedID, let turn = activeTurns[thread] else { return }
        _ = try? await client.request("turn/interrupt", ["threadId": thread, "turnId": turn])
    }

    func answer(_ approval: CodexApproval, decision: String) {
        client.respond(approval.rpcID, result: ["decision": decision])
        approvals.removeAll { $0.id == approval.id }
    }

    func rename(_ thread: CodexThread, to name: String) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = threads.firstIndex(where: { $0.id == thread.id }) else { return }
        threads[i].title = name
        _ = try? await client.request("thread/name/set", ["threadId": thread.id, "name": name])
    }

    func delete(_ thread: CodexThread) async {
        _ = try? await client.request("thread/delete", ["threadId": thread.id])
        threads.removeAll { $0.id == thread.id }
        entries[thread.id] = nil
        if selectedID == thread.id { selectedID = threads.first?.id }
    }

    // MARK: - Events

    private func handle(_ method: String, _ p: [String: Any]) {
        let threadID = p["threadId"] as? String ?? ""
        switch method {
        case "turn/started":
            if let turn = p["turn"] as? [String: Any], let id = turn["id"] as? String { setActive(threadID, id) }
        case "turn/completed":
            let wasRunning = isRunning(threadID)
            setActive(threadID, nil)
            if wasRunning, let thread = threads.first(where: { $0.id == threadID }) {
                unseenFinished = thread
                onTurnFinished?(thread)
            }
            approvals.removeAll { $0.threadID == threadID }
            if let turn = p["turn"] as? [String: Any], let error = turn["error"] as? [String: Any],
               let message = error["message"] as? String {
                appendError(threadID, message)
            }
            bump(threadID)
        case "item/started", "item/completed":
            guard let item = p["item"] as? [String: Any], var entry = Self.entry(from: item) else { return }
            if method == "item/started", entry.kind != .user, entry.kind != .agent { entry.finished = false }
            upsert(threadID, entry)
        case "item/agentMessage/delta":
            guard let itemID = p["itemId"] as? String, let delta = p["delta"] as? String else { return }
            var list = entries[threadID] ?? []
            if let i = list.firstIndex(where: { $0.id == itemID }) {
                list[i].text += delta
            } else {
                list.append(CodexEntry(id: itemID, kind: .agent, text: delta))
            }
            entries[threadID] = list
        case "thread/tokenUsage/updated":
            if let usage = p["tokenUsage"] as? [String: Any],
               let total = (usage["total"] as? [String: Any])?["totalTokens"] as? Int {
                tokenUsage[threadID] = CodexTokenUsage(totalTokens: total, contextWindow: usage["modelContextWindow"] as? Int,
                                                       lastTokens: (usage["last"] as? [String: Any])?["totalTokens"] as? Int ?? 0)
            }
        case "account/rateLimits/updated":
            applyLimits(p["rateLimits"] as? [String: Any])
        case "account/updated":
            Task { await refreshAccount() }
        case "account/login/completed":
            signingIn = false
            if p["success"] as? Bool == true { Task { await refreshAccount(); await refreshThreads() } }
            else if let error = p["error"] as? String { lastError = error }
        case "thread/name/updated":
            if let name = p["threadName"] as? String, let i = threads.firstIndex(where: { $0.id == threadID }) {
                threads[i].title = name
            }
        case "error":
            if let error = p["error"] as? [String: Any], let message = error["message"] as? String,
               p["willRetry"] as? Bool != true {
                appendError(threadID, message)
            }
        default:
            break
        }
    }

    private func handleRequest(_ id: RPCID, _ method: String, _ p: [String: Any]) {
        let threadID = p["threadId"] as? String ?? ""
        switch method {
        case "item/commandExecution/requestApproval":
            let command = p["command"] as? String ?? "a command"
            approvals.append(CodexApproval(rpcID: id, threadID: threadID, kind: .command, title: "Run a command?",
                                           detail: [command, p["reason"] as? String].compactMap { $0 }.joined(separator: "\n\n")))
        case "item/fileChange/requestApproval":
            approvals.append(CodexApproval(rpcID: id, threadID: threadID, kind: .fileChange, title: "Apply file changes?",
                                           detail: p["reason"] as? String ?? "Codex wants to edit files in this project."))
        default:
            // Not handled by this client: answer so Codex never waits forever.
            client.respondError(id, message: "Not supported by AI Island")
        }
    }

    private func setActive(_ thread: String, _ turn: String?) {
        let wasBusy = isBusy
        if let turn { activeTurns[thread] = turn } else { activeTurns[thread] = nil }
        if wasBusy != isBusy { onBusyChanged?(isBusy) }
    }

    private func upsert(_ thread: String, _ entry: CodexEntry) {
        var list = entries[thread] ?? []
        if let i = list.firstIndex(where: { $0.id == entry.id }) {
            // Keep streamed text if the final item came without it.
            var e = entry
            if e.kind == .agent, e.text.isEmpty { e.text = list[i].text }
            list[i] = e
        } else {
            list.append(entry)
        }
        entries[thread] = list
    }

    private func appendError(_ thread: String, _ message: String) {
        entries[thread, default: []].append(CodexEntry(id: UUID().uuidString, kind: .error, text: message))
    }

    private func bump(_ thread: String) {
        guard let i = threads.firstIndex(where: { $0.id == thread }) else { return }
        threads[i].updatedAt = Date()
        threads.sort { $0.updatedAt > $1.updatedAt }
    }

    // MARK: - Mapping Codex items

    static func thread(from t: [String: Any]) -> CodexThread? {
        guard let id = t["id"] as? String else { return nil }
        let preview = (t["preview"] as? String ?? "").split(separator: "\n").first.map(String.init) ?? ""
        let title = (t["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (preview.isEmpty ? "New chat" : preview)
        let updated = (t["updatedAt"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? Date()
        return CodexThread(id: id, title: String(title.prefix(80)), cwd: t["cwd"] as? String ?? "", updatedAt: updated)
    }

    static func entry(from item: [String: Any]) -> CodexEntry? {
        guard let id = item["id"] as? String, let type = item["type"] as? String else { return nil }
        switch type {
        case "userMessage":
            let content = item["content"] as? [[String: Any]] ?? []
            let text = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
            let images = content.filter { ($0["type"] as? String ?? "").lowercased().contains("image") }.count
            return CodexEntry(id: id, kind: .user, text: text, imageCount: images)
        case "agentMessage":
            return CodexEntry(id: id, kind: .agent, text: item["text"] as? String ?? "")
        case "commandExecution":
            let status = item["status"] as? String ?? ""
            let exit = item["exitCode"] as? Int
            return CodexEntry(id: id, kind: .command, text: "", title: item["command"] as? String ?? "command",
                              detail: item["aggregatedOutput"] as? String ?? "",
                              finished: status != "inProgress", failed: status == "failed" || (exit ?? 0) != 0)
        case "fileChange":
            let changes = item["changes"] as? [[String: Any]] ?? []
            let files = changes.compactMap { c -> CodexFileChange? in
                guard let path = c["path"] as? String else { return nil }
                let kind: CodexFileChange.Kind = switch (c["kind"] as? [String: Any])?["type"] as? String {
                case "add": .add
                case "delete": .delete
                default: .update
                }
                return CodexFileChange(path: path, kind: kind, diff: c["diff"] as? String ?? "")
            }
            let status = item["status"] as? String ?? ""
            return CodexEntry(id: id, kind: .fileChange, text: "",
                              title: files.isEmpty ? "Edited files" : "Edited " + files.map(\.name).joined(separator: ", "),
                              finished: status != "inProgress", failed: status == "failed" || status == "declined", files: files)
        case "mcpToolCall", "dynamicToolCall":
            let server = item["server"] as? String ?? item["namespace"] as? String
            let tool = item["tool"] as? String ?? "tool"
            let status = item["status"] as? String ?? ""
            return CodexEntry(id: id, kind: .tool, text: "", title: [server, tool].compactMap { $0 }.joined(separator: " · "),
                              finished: status != "inProgress", failed: status == "failed")
        case "webSearch":
            return CodexEntry(id: id, kind: .tool, text: "", title: "Searched the web")
        case "plan":
            return CodexEntry(id: id, kind: .plan, text: item["text"] as? String ?? "")
        default:
            return nil
        }
    }
}
