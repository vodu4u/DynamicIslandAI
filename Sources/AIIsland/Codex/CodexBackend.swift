import AppKit

/// How much Codex may do without asking — the same three modes as the Codex app.
enum CodexPermissions: String, CaseIterable {
    case readOnly, auto, full

    var approvalPolicy: String { self == .full ? "never" : "on-request" }

    var sandboxPolicy: [String: Any] {
        switch self {
        case .readOnly: ["type": "readOnly"]
        case .auto: ["type": "workspaceWrite"]
        case .full: ["type": "dangerFullAccess"]
        }
    }

    static let options: [ChatPermission] = [
        ChatPermission(id: "readOnly", label: "Read only", detail: "Reads files; asks before any edit or command", symbol: "eye"),
        ChatPermission(id: "auto", label: "Auto", detail: "Edits and runs commands in the project; asks for anything outside it",
                       symbol: "checkmark.shield"),
        ChatPermission(id: "full", label: "Full access", detail: "Edits anything and uses the network without asking",
                       symbol: "exclamationmark.shield", risky: true),
    ]
}

/// Codex chats run by AI Island on this Mac, through Codex's app-server (JSON-RPC over stdio).
final class CodexBackend: ChatBackend {
    let info = ChatEngineInfo(id: "codex", name: "Codex", defaultsPrefix: "codex",
                              permissions: CodexPermissions.options, defaultPermission: "auto",
                              accent: AIColor.codex, accountName: "ChatGPT",
                              runningHint: "↩ adds to the running task · ⌘↩ queues it")
    private weak var store: ChatStore?
    private let client = CodexClient()
    private var endedTurns: Set<String> = []
    private var reasoning: [String: String] = [:]
    /// Approval id → the JSON-RPC request to answer.
    private var requests: [String: RPCID] = [:]

    var isRunning: Bool { client.isRunning }

    func attach(_ store: ChatStore) {
        self.store = store
        client.onNotification = { [weak self] method, params in self?.handle(method, params) }
        client.onServerRequest = { [weak self] id, method, params in self?.handleRequest(id, method, params) }
        client.onExit = { [weak self] in
            self?.requests.removeAll()
            self?.reasoning.removeAll()
            self?.store?.backendStopped()
        }
    }

    func start() async throws { try await client.start() }

    func loadModels() async -> [ChatModel] {
        guard let data = try? await client.request("model/list", [:]) else { return [] }
        return (data.jsonObject["data"] as? [[String: Any]] ?? []).compactMap { m in
            guard let id = m["id"] as? String ?? m["model"] as? String, m["hidden"] as? Bool != true else { return nil }
            let efforts = (m["supportedReasoningEfforts"] as? [Any] ?? []).compactMap { e in
                (e as? String) ?? ((e as? [String: Any])?["reasoningEffort"] as? String) ?? ((e as? [String: Any])?["effort"] as? String)
            }
            return ChatModel(id: id, name: m["displayName"] as? String ?? id, efforts: efforts,
                             defaultEffort: m["defaultReasoningEffort"] as? String, isDefault: m["isDefault"] as? Bool ?? false)
        }
    }

    // MARK: - Account & limits

    func refreshAccount() async {
        guard let store else { return }
        if let data = try? await client.request("account/read", [:]) {
            let a = data.jsonObject["account"] as? [String: Any]
            switch a?["type"] as? String {
            case "chatgpt": store.setAccount(ChatAccount(email: a?["email"] as? String, plan: (a?["planType"] as? String ?? "chatgpt").capitalized))
            case "apiKey": store.setAccount(ChatAccount(email: nil, plan: "API key"))
            case .some(let other): store.setAccount(ChatAccount(email: nil, plan: other))
            case nil: store.setAccount(nil)
            }
        }
        if store.account != nil, let data = try? await client.request("account/rateLimits/read", [:]) {
            let json = data.jsonObject
            applyUsage(json)
            applyLimits(json["rateLimits"] as? [String: Any])
        }
    }

    private func applyUsage(_ json: [String: Any]) {
        let buckets = json["rateLimitsByLimitId"] as? [String: [String: Any]]
            ?? (json["rateLimits"] as? [String: Any]).map { ["codex": $0] } ?? [:]
        let groups = buckets.sorted { ($0.key == "codex" ? "" : $0.key) < ($1.key == "codex" ? "" : $1.key) }.map { id, b in
            let name = (b["limitName"] as? String) ?? (id == "codex" ? "Codex" : (b["normalModelSlug"] as? String) ?? id)
            return ChatLimitGroup(id: id, name: name, limits: Self.windows(b), reached: b["rateLimitReachedType"] is String)
        }
        let credits = (json["rateLimits"] as? [String: Any])?["credits"] as? [String: Any]
        let balance = credits?["unlimited"] as? Bool == true ? "Unlimited"
            : credits?["hasCredits"] as? Bool == true ? (credits?["balance"] as? String) : nil
        let resets = json["rateLimitResetCredits"] as? [String: Any]
        let list = (resets?["credits"] as? [[String: Any]] ?? []).compactMap { c -> ChatResetCredit? in
            guard let id = c["id"] as? String, c["status"] as? String ?? "available" == "available" else { return nil }
            return ChatResetCredit(id: id, title: c["title"] as? String ?? "Limit reset", detail: c["description"] as? String,
                                   expiresAt: (c["expiresAt"] as? Double).map { Date(timeIntervalSince1970: $0) })
        }
        store?.setUsage(groups: groups, creditBalance: balance, resetCredits: list, resetCreditCount: resets?["availableCount"] as? Int ?? 0)
    }

    private func applyLimits(_ snapshot: [String: Any]?) {
        guard let snapshot else { return }
        store?.setLimits(Self.windows(snapshot), group: snapshot["limitId"] as? String ?? "codex",
                         reached: snapshot["rateLimitReachedType"] is String)
    }

    private static func windows(_ snapshot: [String: Any]) -> [ChatLimit] {
        ["primary", "secondary"].compactMap { key in
            guard let w = snapshot[key] as? [String: Any], let used = w["usedPercent"] as? Double ?? (w["usedPercent"] as? Int).map(Double.init)
            else { return nil }
            return ChatLimit(usedPercent: used, windowMinutes: w["windowDurationMins"] as? Int ?? 0,
                             resetsAt: (w["resetsAt"] as? Double).map { Date(timeIntervalSince1970: $0) })
        }
    }

    func useResetCredit(_ credit: ChatResetCredit?) async -> String {
        let params: [String: Any] = ["idempotencyKey": UUID().uuidString, "creditId": credit?.id ?? NSNull()]
        do {
            let data = try await client.request("account/rateLimitResetCredit/consume", params)
            let outcome = data.jsonObject["outcome"] as? String
            await refreshAccount()
            switch outcome {
            case "reset", "alreadyRedeemed": return "Limits reset."
            case "nothingToReset": return "Nothing to reset right now — the reset wasn't used."
            case "noCredit": return "No resets left."
            default: return "Done."
            }
        } catch {
            return "Couldn't reset: \(error.localizedDescription)"
        }
    }

    /// Official ChatGPT sign-in: Codex returns a sign-in page, opened in the user's browser.
    func signIn() async -> String? {
        guard let data = try? await client.request("account/login/start", ["type": "chatgpt"]),
              let url = (data.jsonObject["authUrl"] as? String).flatMap(URL.init(string:)) else {
            return "Couldn't start ChatGPT sign-in."
        }
        NSWorkspace.shared.open(url)
        return nil
    }

    func signOut() async { _ = try? await client.request("account/logout", [:]) }

    // MARK: - Chats

    func listThreads() async -> [ChatThread]? {
        guard let data = try? await client.request("thread/list", ["limit": 60, "sourceKinds": ["cli", "vscode", "exec", "appServer"]])
        else { return nil }
        return FolderMoves.apply("codex", (data.jsonObject["data"] as? [[String: Any]] ?? []).compactMap(Self.thread(from:)))
    }

    var canMoveFolder: Bool { true }

    /// Codex takes the folder with the next turn (and keeps it for the ones after).
    func moveFolder(_ thread: String, to folder: URL, trusted: Bool) async -> FolderMove {
        guard store?.activeTurns[thread] == nil else { return .failed("Wait until the answer is done, then change the folder.") }
        FolderMoves.set("codex", thread, folder.path)
        return .moved(folder.path)
    }

    /// Two steps, because a long chat's full history can be tens of megabytes (diffs, command output):
    /// first the conversation itself — the messages only, tiny and instant — then the full detail of
    /// the latest turns, parsed off the main thread.
    func loadHistory(_ id: String) async -> Bool {
        guard let store else { return false }
        let cwd = store.threads.first { $0.id == id }?.cwd ?? ""
        _ = try? await client.request("thread/resume", ["threadId": id, "excludeTurns": true].merging(await notes(cwd)) { a, _ in a })
        guard let summary = try? await client.request("thread/turns/list", ["threadId": id, "itemsView": "summary",
                                                                               "sortDirection": "desc", "limit": 100])
        else { return false }
        let older = await Task.detached { Self.turns(from: summary) }.value
        let before = store.entryIDs(id)
        store.showHistory(id, older.flatMap(\.entries))
        store.historyShown(id)
        guard let full = try? await client.request("thread/turns/list", ["threadId": id, "itemsView": "full",
                                                                            "sortDirection": "desc", "limit": Self.detailedTurns])
        else { return true }
        let latest = await Task.detached { Self.turns(from: full) }.value
        let detailed = Set(latest.map(\.id))
        store.showHistory(id, older.filter { !detailed.contains($0.id) }.flatMap(\.entries) + latest.flatMap(\.entries),
                          replacing: before)
        return true
    }

    private func turn(of entry: String, in thread: String) async -> String? {
        for view in ["summary", "full"] {
            guard let data = try? await client.request("thread/turns/list", ["threadId": thread, "itemsView": view, "sortDirection": "desc",
                                                                             "limit": view == "full" ? Self.detailedTurns : 100]) else { continue }
            let turns = await Task.detached { Self.turns(from: data) }.value
            if let hit = turns.first(where: { $0.entries.contains { $0.id == entry } }) { return hit.id }
        }
        return nil
    }

    /// How many of the latest turns are loaded with their steps (commands, edits, tools); earlier
    /// ones show their messages.
    private static let detailedTurns = 30

    /// A `thread/turns/list` page, oldest turn first.
    nonisolated private static func turns(from data: Data) -> [(id: String, entries: [ChatEntry])] {
        let list = (data.jsonObject["data"] as? [[String: Any]] ?? []).reversed()
        return list.map { turn in
            var items = (turn["items"] as? [[String: Any]] ?? []).compactMap(entry(from:))
            if turn["status"] as? String == "interrupted" { items.append(ChatStore.stopped(turn["id"] as? String)) }
            return (turn["id"] as? String ?? UUID().uuidString, items)
        }
    }

    /// Tells a chat about the project's notes, after whatever instructions the user's own Codex settings have
    /// (these would replace them).
    private func notes(_ folder: String) async -> [String: Any] {
        guard let notes = ProjectNotes.instructions(folder) else { return [:] }
        let config = (try? await client.request("config/read", ["includeLayers": false, "cwd": folder]))?.jsonObject["config"] as? [String: Any]
        let own = config?["developer_instructions"] as? String ?? ""
        return ["developerInstructions": own.isEmpty ? notes : own + "\n\n" + notes]
    }

    func newChat(in folder: URL) async -> ChatThread? {
        let params = await notes(folder.path).merging(["cwd": folder.path]) { a, _ in a }
        guard let data = try? await client.request("thread/start", params),
              let raw = data.jsonObject["thread"] as? [String: Any] else { return nil }
        return Self.thread(from: raw)
    }

    /// While a turn is running the message is added to it ("steer"); otherwise it starts a new turn.
    func send(_ message: ChatMessage, to threadID: String) async throws {
        var input: [[String: Any]] = []
        if !message.text.isEmpty { input.append(["type": "text", "text": message.text, "text_elements": []]) }
        for url in message.images { input.append(["type": "localImage", "path": url.path]) }
        if let turn = store?.activeTurns[threadID],
           (try? await client.request("turn/steer", ["threadId": threadID, "expectedTurnId": turn, "input": input])) != nil {
            return
        } // not running any more (or it just ended): a new turn
        let permissions = CodexPermissions(rawValue: message.permission) ?? .auto
        var params: [String: Any] = ["threadId": threadID, "input": input,
                                     "approvalPolicy": permissions.approvalPolicy, "sandboxPolicy": permissions.sandboxPolicy]
        if let model = message.model { params["model"] = model }
        if let effort = message.effort { params["effort"] = effort }
        if let moved = FolderMoves.all("codex")[threadID] { params["cwd"] = moved } // the chat was moved to another folder
        let data = try await client.request("turn/start", params)
        if let turn = data.jsonObject["turn"] as? [String: Any], let turnID = turn["id"] as? String {
            // A very short turn may already have ended by now.
            if turn["status"] as? String ?? "inProgress" == "inProgress", !endedTurns.contains(turnID) { store?.setActive(threadID, turnID) }
        }
    }

    /// Codex's own compaction (as /compact in the Codex app).
    func compact(_ thread: String) async -> Bool {
        (try? await client.request("thread/compact/start", ["threadId": thread])) != nil
    }

    func interrupt(_ thread: String) async {
        guard let turn = store?.activeTurns[thread] else { return }
        _ = try? await client.request("turn/interrupt", ["threadId": thread, "turnId": turn])
    }

    func fork(_ thread: String, through entry: String?) async -> ChatThread? {
        var params: [String: Any] = ["threadId": thread, "excludeTurns": true]
        if let entry {
            // Codex forks at whole turns: the one this answer belongs to.
            guard let turn = await turn(of: entry, in: thread) else { return nil }
            params["lastTurnId"] = turn
        }
        params.merge(await notes(store?.threads.first { $0.id == thread }?.cwd ?? "")) { a, _ in a }
        guard let data = try? await client.request("thread/fork", params),
              let raw = data.jsonObject["thread"] as? [String: Any] else { return nil }
        return Self.thread(from: raw)
    }

    func answer(_ approval: ChatApproval, _ answer: ChatAnswer, values: [String: String]) {
        guard let rpc = requests.removeValue(forKey: approval.requestID) else { return }
        client.respond(rpc, result: approval.response(answer, values: values))
    }

    func rename(_ thread: String, to name: String) async {
        _ = try? await client.request("thread/name/set", ["threadId": thread, "name": name])
    }

    func delete(_ thread: String) async {
        _ = try? await client.request("thread/delete", ["threadId": thread])
    }

    func findFiles(_ query: String, in folder: String) async -> [ChatFileMatch] {
        guard let data = try? await client.request("fuzzyFileSearch", ["query": query, "roots": [folder], "cancellationToken": "mention"])
        else { return [] }
        return (data.jsonObject["files"] as? [[String: Any]] ?? []).prefix(7).compactMap { f in
            (f["path"] as? String).map { ChatFileMatch(path: $0, isFolder: f["match_type"] as? String == "directory") }
        }
    }

    // MARK: - Events

    func handle(_ method: String, _ p: [String: Any]) {
        guard let store else { return }
        let threadID = p["threadId"] as? String ?? ""
        switch method {
        case "turn/started":
            store.setPlan(threadID, nil)
            if let turn = p["turn"] as? [String: Any], let id = turn["id"] as? String { store.setActive(threadID, id) }
        case "turn/plan/updated":
            store.setPlan(threadID, (p["plan"] as? [[String: Any]] ?? []).compactMap { s in
                guard let text = s["step"] as? String else { return nil }
                return ChatPlanStep(text: text, status: s["status"] as? String == "completed" ? .completed
                                    : s["status"] as? String == "inProgress" ? .inProgress : .pending)
            })
        case "item/reasoning/summaryPartAdded":
            reasoning[threadID] = ""
        case "item/reasoning/summaryTextDelta":
            reasoning[threadID, default: ""] += p["delta"] as? String ?? ""
            // Summaries start with a bold headline: "**Checking the scripts**".
            if let parts = reasoning[threadID]?.components(separatedBy: "**"), parts.count >= 3 {
                let headline = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                if !headline.isEmpty { store.setThinking(threadID, headline) }
            }
        case "item/commandExecution/outputDelta":
            guard let itemID = p["itemId"] as? String, let delta = p["delta"] as? String else { return }
            store.buffer(delta, item: itemID, thread: threadID, output: true)
        case "serverRequest/resolved":
            if let raw = p["requestId"] {
                let rpc = RPCID(raw)
                let ids = requests.filter { $0.value == rpc }.map(\.key)
                ids.forEach { requests[$0] = nil }
                store.removeApprovals { ids.contains($0.requestID) }
            }
        case "turn/completed":
            let turn = p["turn"] as? [String: Any]
            if let id = turn?["id"] as? String { endedTurns.insert(id) }
            reasoning[threadID] = nil
            for a in store.approvals where a.threadID == threadID { requests[a.requestID] = nil }
            store.turnEnded(threadID, turn: turn?["id"] as? String, interrupted: turn?["status"] as? String == "interrupted",
                            error: (turn?["error"] as? [String: Any])?["message"] as? String)
        case "item/started", "item/completed":
            guard let item = p["item"] as? [String: Any], var entry = Self.entry(from: item) else { return }
            if method == "item/started", entry.kind != .user, entry.kind != .agent { entry.finished = false }
            store.upsert(threadID, entry)
        case "item/agentMessage/delta":
            guard let itemID = p["itemId"] as? String, let delta = p["delta"] as? String else { return }
            store.buffer(delta, item: itemID, thread: threadID)
        case "thread/tokenUsage/updated":
            if let usage = p["tokenUsage"] as? [String: Any],
               let total = (usage["total"] as? [String: Any])?["totalTokens"] as? Int {
                store.setTokenUsage(threadID, ChatTokenUsage(totalTokens: total, contextWindow: usage["modelContextWindow"] as? Int,
                                                             lastTokens: (usage["last"] as? [String: Any])?["totalTokens"] as? Int ?? 0))
            }
        case "account/rateLimits/updated":
            applyLimits(p["rateLimits"] as? [String: Any])
        case "account/updated":
            Task { await refreshAccount() }
        case "account/login/completed":
            if p["success"] as? Bool == true {
                store.signInFinished(error: nil)
                Task { await refreshAccount(); await store.refreshThreads() }
            } else {
                store.signInFinished(error: p["error"] as? String)
            }
        case "thread/name/updated":
            if let name = p["threadName"] as? String { store.setThreadTitle(threadID, name) }
        case "error":
            if let error = p["error"] as? [String: Any], let message = error["message"] as? String,
               p["willRetry"] as? Bool != true {
                store.appendError(threadID, message)
            }
        default:
            break
        }
    }

    func handleRequest(_ id: RPCID, _ method: String, _ p: [String: Any]) {
        guard let approval = ChatApproval(id, method, p) else {
            // Not handled by this client: answer so Codex never waits forever.
            client.respondError(id, message: "Not supported by AI Island")
            return
        }
        requests[approval.requestID] = id
        store?.addApproval(approval)
    }

    // MARK: - Mapping Codex items

    nonisolated static func thread(from t: [String: Any]) -> ChatThread? {
        guard let id = t["id"] as? String else { return nil }
        let preview = (t["preview"] as? String ?? "").split(separator: "\n").first.map(String.init) ?? ""
        let title = (t["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (preview.isEmpty ? "New chat" : preview)
        let updated = (t["updatedAt"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? Date()
        return ChatThread(id: id, title: String(title.prefix(80)), cwd: t["cwd"] as? String ?? "", updatedAt: updated)
    }

    nonisolated static func entry(from item: [String: Any]) -> ChatEntry? {
        guard let id = item["id"] as? String, let type = item["type"] as? String else { return nil }
        switch type {
        case "userMessage":
            let content = item["content"] as? [[String: Any]] ?? []
            let text = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
            let images = content.filter { ($0["type"] as? String ?? "").lowercased().contains("image") }
            let local = images.compactMap { $0["path"] as? String }.map { URL(fileURLWithPath: $0) }
            return ChatEntry(id: id, kind: .user, text: text, images: local, otherImages: images.count - local.count)
        case "agentMessage":
            return ChatEntry(id: id, kind: .agent, text: item["text"] as? String ?? "")
        case "commandExecution":
            let status = item["status"] as? String ?? ""
            let exit = item["exitCode"] as? Int
            return ChatEntry(id: id, kind: .command, text: "", title: item["command"] as? String ?? "command",
                              detail: String((item["aggregatedOutput"] as? String ?? "").suffix(20_000)),
                              finished: status != "inProgress", failed: status == "failed" || (exit ?? 0) != 0)
        case "fileChange":
            let changes = item["changes"] as? [[String: Any]] ?? []
            let files = changes.compactMap { c -> ChatFileChange? in
                guard let path = c["path"] as? String else { return nil }
                let kind: ChatFileChange.Kind = switch (c["kind"] as? [String: Any])?["type"] as? String {
                case "add": .add
                case "delete": .delete
                default: .update
                }
                return ChatFileChange(path: path, kind: kind, diff: c["diff"] as? String ?? "")
            }
            let status = item["status"] as? String ?? ""
            return ChatEntry(id: id, kind: .fileChange, text: "",
                              title: files.isEmpty ? "Edited files" : "Edited " + files.map(\.name).joined(separator: ", "),
                              finished: status != "inProgress", failed: status == "failed" || status == "declined", files: files)
        case "mcpToolCall", "dynamicToolCall":
            let server = item["server"] as? String ?? item["namespace"] as? String
            let tool = item["tool"] as? String ?? "tool"
            let status = item["status"] as? String ?? ""
            return ChatEntry(id: id, kind: .tool, text: "", title: [server, tool].compactMap { $0 }.joined(separator: " · "),
                              finished: status != "inProgress", failed: status == "failed")
        case "webSearch":
            return ChatEntry(id: id, kind: .tool, text: "", title: "Searched the web")
        case "plan":
            return ChatEntry(id: id, kind: .plan, text: item["text"] as? String ?? "")
        default:
            return nil
        }
    }
}
