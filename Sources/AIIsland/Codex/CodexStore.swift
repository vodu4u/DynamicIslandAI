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
nonisolated struct CodexEntry: Identifiable, Hashable {
    enum Kind: Hashable { case user, agent, command, fileChange, tool, plan, error, stopped }
    var id: String
    var kind: Kind
    var text: String
    /// Tools: a short title ("Ran `git status`", "Edited 2 files").
    var title = ""
    var detail = ""
    var finished = true
    var failed = false
    /// Attached images that are files on this Mac, and how many others there are.
    var images: [URL] = []
    var otherImages = 0
    /// Shown right away, before Codex confirms it.
    var pending = false
    /// File changes: one per file, with its diff.
    var files: [CodexFileChange] = []
}

nonisolated struct CodexFileChange: Hashable, Identifiable {
    enum Kind: Hashable { case add, delete, update }
    var path: String
    var kind: Kind
    var diff: String
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }

    /// Lines added / removed.
    let added: Int
    let removed: Int
    var counts: (added: Int, removed: Int) { (added, removed) }

    /// Counted once; a huge diff (e.g. an encoded file) is kept only as far as it can be shown.
    init(path: String, kind: Kind, diff: String) {
        self.path = path
        self.kind = kind
        var a = 0, r = 0
        let unified = diff.contains("@@")
        for l in diff.utf8.split(separator: 10, omittingEmptySubsequences: false) where !diff.isEmpty {
            if !unified { if kind == .delete { r += 1 } else { a += 1 } }
            else if l.starts(with: "+".utf8), !l.starts(with: "+++".utf8) { a += 1 }
            else if l.starts(with: "-".utf8), !l.starts(with: "---".utf8) { r += 1 }
        }
        added = a
        removed = r
        self.diff = diff.utf8.count > 120_000 ? String(diff.prefix(120_000)) + "\n…" : diff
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

/// One step of Codex's current plan.
struct CodexPlanStep: Hashable {
    enum Status: Hashable { case pending, inProgress, completed }
    var text: String
    var status: Status
}

struct CodexFileMatch: Hashable, Identifiable {
    var path: String
    var isFolder: Bool
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
    var folder: String { (path as NSString).deletingLastPathComponent }
}

/// Codex chats run by AI Island on this Mac. All state comes from Codex's own events.
@Observable
final class CodexStore {
    private(set) var threads: [CodexThread] = []
    var selectedID: String? {
        didSet { if let selectedID, selectedID != oldValue { UserDefaults.standard.set(selectedID, forKey: "codexLastChat") } }
    }
    private(set) var entries: [String: [CodexEntry]] = [:]
    /// Thread → turn currently running.
    private(set) var activeTurns: [String: String] = [:]
    /// When each running turn began.
    private(set) var turnStarted: [String: Date] = [:]
    /// Chats whose history is being fetched.
    private(set) var loading: Set<String> = []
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
    var drafts: [String: String] = UserDefaults.standard.dictionary(forKey: "codexDrafts") as? [String: String] ?? [:] {
        didSet { saveDrafts() }
    }
    /// The running turn's plan, per chat.
    private(set) var plans: [String: [CodexPlanStep]] = [:]
    /// What Codex is thinking about right now (its reasoning headline), per chat.
    private(set) var thinking: [String: String] = [:]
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
    /// Streamed text waiting for the next screen update (thread → item → text).
    @ObservationIgnored private var pendingText: [String: [(item: String, text: String, output: Bool)]] = [:]
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var endedTurns: Set<String> = []
    @ObservationIgnored private var draftTask: Task<Void, Never>?
    @ObservationIgnored private var reasoning: [String: String] = [:]
    /// Codex started waiting for a decision in a chat.
    @ObservationIgnored var onNeedsUser: ((CodexApproval, CodexThread?) -> Void)?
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
            self.turnStarted.removeAll()
            self.plans.removeAll()
            self.thinking.removeAll()
            self.flushText()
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
        if selectedID == nil { // just started: the chat that was open last time
            let last = AppSettings.shared.reopenLastChat ? UserDefaults.standard.string(forKey: "codexLastChat") : nil
            selectedID = threads.first { $0.id == last }?.id ?? threads.first?.id
        }
        if let id = selectedID { await open(id) }
    }

    /// Loads a chat's history and attaches to it.
    func open(_ id: String) async {
        selectedID = id
        guard !loaded.contains(id) else { return }
        loaded.insert(id)
        loading.insert(id)
        defer { loading.remove(id) }
        _ = try? await client.request("thread/resume", ["threadId": id, "excludeTurns": true])
        // The latest turns, newest first; shown oldest first.
        guard let data = try? await client.request("thread/turns/list", ["threadId": id, "itemsView": "full", "sortDirection": "desc", "limit": 100])
        else { loaded.remove(id); return }
        let turns = (data.jsonObject["data"] as? [[String: Any]] ?? []).reversed()
        entries[id] = turns.flatMap { turn -> [CodexEntry] in
            var list = (turn["items"] as? [[String: Any]] ?? []).compactMap(Self.entry(from:))
            if turn["status"] as? String == "interrupted" { list.append(Self.stopped(turn["id"] as? String)) }
            return list
        }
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
    /// The message shows up immediately. Returns false if it couldn't be sent.
    @discardableResult
    func send(_ text: String, images: [URL]) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !images.isEmpty else { return false }
        let local = CodexEntry(id: "local-" + UUID().uuidString, kind: .user, text: trimmed, images: images, pending: true)
        if let id = selectedID { upsert(id, local) }
        await connect()
        var threadID = selectedID
        if threadID == nil, let folder = newChatFolder {
            threadID = await newChat(in: folder)
            if let threadID { upsert(threadID, local) }
        }
        guard let threadID else { lastError = "Choose a project folder for the new chat."; return false }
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
                // A very short turn may already have ended by now.
                if turn["status"] as? String ?? "inProgress" == "inProgress", !endedTurns.contains(turnID) { setActive(threadID, turnID) }
            }
            bump(threadID)
            // Until Codex names the chat, show its first message instead of "New chat".
            if let i = threads.firstIndex(where: { $0.id == threadID }), threads[i].title == "New chat", !trimmed.isEmpty {
                threads[i].title = String((trimmed.split(separator: "\n").first.map(String.init) ?? trimmed).prefix(80))
            }
            return true
        } catch {
            entries[threadID]?.removeAll { $0.id == local.id }
            appendError(threadID, "Not sent: \(error.localizedDescription)")
            return false
        }
    }

    /// Picks an interrupted turn back up.
    func continueTurn() async {
        let last = entries[selectedID ?? ""]?.last { $0.kind == .user }?.text ?? ""
        let cyrillic = last.unicodeScalars.contains { (0x400...0x4FF).contains($0.value) }
        await send(cyrillic ? "Продолжай" : "Continue", images: [])
    }

    /// Files of a chat's project matching what's typed after "@".
    func findFiles(_ query: String, in folder: String) async -> [CodexFileMatch] {
        guard !folder.isEmpty, let data = try? await client.request("fuzzyFileSearch", ["query": query, "roots": [folder], "cancellationToken": "mention"])
        else { return [] }
        return (data.jsonObject["files"] as? [[String: Any]] ?? []).prefix(7).compactMap { f in
            (f["path"] as? String).map { CodexFileMatch(path: $0, isFolder: f["match_type"] as? String == "directory") }
        }
    }

    private func saveDrafts() {
        draftTask?.cancel()
        draftTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, !Task.isCancelled else { return }
            UserDefaults.standard.set(self.drafts.filter { !$0.value.isEmpty }, forKey: "codexDrafts")
        }
    }

    func stop() async {
        guard let thread = selectedID, let turn = activeTurns[thread] else { return }
        _ = try? await client.request("turn/interrupt", ["threadId": thread, "turnId": turn])
    }

    func answer(_ approval: CodexApproval, _ answer: CodexAnswer, values: [String: String] = [:]) {
        client.respond(approval.rpcID, result: approval.response(answer, values: values))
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
            plans[threadID] = nil
            if let turn = p["turn"] as? [String: Any], let id = turn["id"] as? String { setActive(threadID, id) }
        case "turn/plan/updated":
            plans[threadID] = (p["plan"] as? [[String: Any]] ?? []).compactMap { s in
                guard let text = s["step"] as? String else { return nil }
                return CodexPlanStep(text: text, status: s["status"] as? String == "completed" ? .completed
                                     : s["status"] as? String == "inProgress" ? .inProgress : .pending)
            }
        case "item/reasoning/summaryPartAdded":
            reasoning[threadID] = ""
        case "item/reasoning/summaryTextDelta":
            reasoning[threadID, default: ""] += p["delta"] as? String ?? ""
            // Summaries start with a bold headline: "**Checking the scripts**".
            if let parts = reasoning[threadID]?.components(separatedBy: "**"), parts.count >= 3 {
                let headline = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                if !headline.isEmpty, thinking[threadID] != headline { thinking[threadID] = headline }
            }
        case "item/commandExecution/outputDelta":
            guard let itemID = p["itemId"] as? String, let delta = p["delta"] as? String else { return }
            buffer(delta, item: itemID, thread: threadID, output: true)
        case "serverRequest/resolved":
            if let id = p["requestId"] { approvals.removeAll { $0.rpcID == RPCID(id) } }
        case "turn/completed":
            flushText()
            if let id = (p["turn"] as? [String: Any])?["id"] as? String { endedTurns.insert(id) }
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
            } else if let turn = p["turn"] as? [String: Any], turn["status"] as? String == "interrupted" {
                upsert(threadID, Self.stopped(turn["id"] as? String))
            }
            bump(threadID)
        case "item/started", "item/completed":
            guard let item = p["item"] as? [String: Any], var entry = Self.entry(from: item) else { return }
            if method == "item/started", entry.kind != .user, entry.kind != .agent { entry.finished = false }
            upsert(threadID, entry)
        case "item/agentMessage/delta":
            guard let itemID = p["itemId"] as? String, let delta = p["delta"] as? String else { return }
            buffer(delta, item: itemID, thread: threadID)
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

    /// For the self-check: an event as if Codex had sent it.
    func simulateRequest(_ id: Int, _ method: String, _ params: [String: Any]) { handleRequest(.int(id), method, params) }
    func simulate(_ method: String, _ params: [String: Any]) { handle(method, params) }
    func simulateChat(_ id: String) {
        threads = [CodexThread(id: id, title: id, cwd: "", updatedAt: Date())]
        selectedID = id
    }

    private func handleRequest(_ id: RPCID, _ method: String, _ p: [String: Any]) {
        guard let approval = CodexApproval(id, method, p) else {
            // Not handled by this client: answer so Codex never waits forever.
            client.respondError(id, message: "Not supported by AI Island")
            return
        }
        approvals.append(approval)
        onNeedsUser?(approval, threads.first { $0.id == approval.threadID })
    }

    /// Replies stream many tiny pieces a second; show them in ~30 updates a second instead.
    private func buffer(_ text: String, item: String, thread: String, output: Bool = false) {
        if let last = pendingText[thread]?.indices.last, pendingText[thread]?[last].item == item {
            pendingText[thread]?[last].text += text
        } else {
            pendingText[thread, default: []].append((item, text, output))
        }
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(33))
            self?.flushText()
        }
    }

    private func flushText() {
        flushTask?.cancel()
        flushTask = nil
        let pending = pendingText
        pendingText = [:]
        for (thread, pieces) in pending {
            var list = entries[thread] ?? []
            for piece in pieces {
                if piece.output {
                    guard let i = list.lastIndex(where: { $0.id == piece.item }) else { continue }
                    list[i].detail = String((list[i].detail + piece.text).suffix(20_000))
                } else if let i = list.lastIndex(where: { $0.id == piece.item }) {
                    list[i].text += piece.text
                } else {
                    list.append(CodexEntry(id: piece.item, kind: .agent, text: piece.text))
                }
            }
            entries[thread] = list
        }
    }

    private func setActive(_ thread: String, _ turn: String?) {
        if turn == nil { turnStarted[thread] = nil; plans[thread] = nil; thinking[thread] = nil; reasoning[thread] = nil } else if turnStarted[thread] == nil { turnStarted[thread] = Date() }
        let wasBusy = isBusy
        if let turn { activeTurns[thread] = turn } else { activeTurns[thread] = nil }
        if wasBusy != isBusy { onBusyChanged?(isBusy) }
    }

    private func upsert(_ thread: String, _ entry: CodexEntry) {
        flushText() // keep the order: text streamed before this item comes first
        var list = entries[thread] ?? []
        if let i = list.firstIndex(where: { $0.id == entry.id }) {
            // Keep streamed text if the final item came without it.
            var e = entry
            if e.kind == .agent, e.text.isEmpty { e.text = list[i].text }
            if e.kind == .command, e.detail.isEmpty { e.detail = list[i].detail }
            list[i] = e
        } else if entry.kind == .user, !entry.pending, let i = list.firstIndex(where: { $0.pending && $0.text == entry.text }) {
            // Codex confirmed the message already on screen: keep its place.
            var e = entry
            if e.images.isEmpty { e.images = list[i].images }
            list[i] = e
        } else {
            list.append(entry)
        }
        entries[thread] = list
    }

    private func appendError(_ thread: String, _ message: String) {
        flushText()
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

    private static func stopped(_ turn: String?) -> CodexEntry {
        CodexEntry(id: "stopped-" + (turn ?? UUID().uuidString), kind: .stopped, text: "")
    }

    static func entry(from item: [String: Any]) -> CodexEntry? {
        guard let id = item["id"] as? String, let type = item["type"] as? String else { return nil }
        switch type {
        case "userMessage":
            let content = item["content"] as? [[String: Any]] ?? []
            let text = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
            let images = content.filter { ($0["type"] as? String ?? "").lowercased().contains("image") }
            let local = images.compactMap { $0["path"] as? String }.map { URL(fileURLWithPath: $0) }
            return CodexEntry(id: id, kind: .user, text: text, images: local, otherImages: images.count - local.count)
        case "agentMessage":
            return CodexEntry(id: id, kind: .agent, text: item["text"] as? String ?? "")
        case "commandExecution":
            let status = item["status"] as? String ?? ""
            let exit = item["exitCode"] as? Int
            return CodexEntry(id: id, kind: .command, text: "", title: item["command"] as? String ?? "command",
                              detail: String((item["aggregatedOutput"] as? String ?? "").suffix(20_000)),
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
