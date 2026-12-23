import OSLog
import SwiftUI

/// Claude Code chats run by AI Island on this Mac: one `claude` process per open chat, in its project
/// folder, signed in the same way as the Claude app. Chats are Claude Code's own sessions, so they
/// also show up in `claude --resume` and the Claude app.
final class ClaudeBackend: ChatBackend {
    let info = ChatEngineInfo(id: "claude", name: "Claude", defaultsPrefix: "claude",
                              permissions: ClaudeBackend.modes, defaultPermission: "default",
                              accent: AIColor.claude, accountName: "Claude", canSignOut: false,
                              runningHint: "↩ sends it after this step · ⌘↩ queues it")

    static let modes: [ChatPermission] = [
        ChatPermission(id: "default", label: "Ask", detail: "Asks before every edit and command", symbol: "hand.raised"),
        ChatPermission(id: "auto", label: "Auto", detail: "Does routine steps without asking; asks before risky ones", symbol: "sparkles"),
        ChatPermission(id: "acceptEdits", label: "Accept edits", detail: "Edits files in the project without asking; asks before commands",
                       symbol: "checkmark.shield"),
        ChatPermission(id: "plan", label: "Plan", detail: "Only reads and proposes a plan; changes nothing", symbol: "list.bullet.clipboard"),
        ChatPermission(id: "bypassPermissions", label: "Full access", detail: "Edits anything and runs any command without asking",
                       symbol: "exclamationmark.shield", risky: true),
    ]

    /// A running chat.
    private final class Session {
        let process = ClaudeProcess()
        var cwd: String
        var model: String?
        var effort: String?
        var mode: String
        /// Messages sent whose turn hasn't ended (Claude Code queues them itself).
        var waiting = 0
        var interrupted = false
        var streamingText: String?
        var streamMessage = ""
        var streamTextCount = 0
        var mapper = ClaudeHistory.Mapper()
        var contextTokens = 0
        var idleTimer: Task<Void, Never>?
        /// On Remote Control: the chat's claude.ai/code page.
        var remoteURL: URL?
        init(cwd: String, model: String?, effort: String?, mode: String) {
            self.cwd = cwd
            self.model = model
            self.effort = effort
            self.mode = mode
        }
    }

    private weak var store: ChatStore?
    private var started = false
    private var sessions: [String: Session] = [:]
    private var folders: [String: String] = [:]
    /// Forks not yet saved by Claude Code: new chat → the chat it continues.
    private var forkedFrom: [String: ForkPoint] = [:]
    /// Where a fork continues from: a chat, and the record in it the fork ends with (nil: all of it).
    private struct ForkPoint { var thread: String; var record: String? }
    /// Permission prompts: approval id → (chat, tool input, suggested rules).
    private var prompts: [String: (thread: String, input: [String: Any], suggestions: Any?)] = [:]
    private var models: [ChatModel] = []
    private var accountInfo: [String: Any]?
    private var checked: Date?

    var isRunning: Bool { started }

    func attach(_ store: ChatStore) { self.store = store }

    /// Checks Claude Code is there and signed in (a short-lived process that sends nothing).
    func start() async throws {
        if started { return }
        try await probe()
        started = true
    }

    private func probe() async throws {
        let p = ClaudeProcess()
        let folder = Self.idleFolder
        defer { p.stop() }
        let reply = try await p.start(in: folder, arguments: [])
        models = Self.models(reply["models"] as? [[String: Any]] ?? [])
        accountInfo = reply["account"] as? [String: Any]
        if let usage = try? await p.control(["subtype": "get_usage"]) { applyUsage(usage) }
        checked = Date()
    }

    /// As the Claude app shows them: the newest of each family (Opus, Fable, Sonnet, Haiku), and earlier ones under
    /// "More models". "Default" isn't one of its own: it's the model it stands for.
    static func models(_ list: [[String: Any]]) -> [ChatModel] {
        let standard = list.first { $0["value"] as? String == "default" }?["resolvedModel"] as? String
        var families = Set<String>(), out: [ChatModel] = []
        for m in list {
            guard let id = m["value"] as? String, id != "default" || standard == nil else { continue }
            let name = m["displayName"] as? String ?? id, resolved = m["resolvedModel"] as? String
            let first = families.insert(name.components(separatedBy: " ")[0]).inserted
            out.append(ChatModel(id: id, name: name, efforts: m["supportedEffortLevels"] as? [String] ?? [], defaultEffort: nil,
                                 isDefault: id == "default" || (resolved != nil && resolved == standard && !out.contains { $0.isDefault }),
                                 resolved: resolved, older: m["overflow"] as? Bool == true || !first))
        }
        return out
    }

    /// The model a chat's last reply came from ("claude-opus-5-5"): that very version if it's offered, not just its family.
    static func match(_ model: String, in models: [ChatModel]) -> ChatModel? {
        models.first { $0.resolved == model } ?? models.first { $0.resolved.map(model.hasPrefix) == true && !$0.older }
            ?? models.first { $0.id != "default" && !$0.id.contains("-") && model.contains($0.id) }
    }

    /// Where account checks run: an empty folder of AI Island's own.
    private static var idleFolder: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AI Island/Claude", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func loadModels() async -> [ChatModel] { models }

    // MARK: - Account & limits

    func refreshAccount() async {
        // Asked again at most every 20 s. Never asked yet (the first check failed) counts as due: before, a failed
        // first check left the limits as they were for good (Dec 2026, "limits full" after they had been reset).
        if checked.map({ Date().timeIntervalSince($0) > 20 }) ?? true {
            // A fresh check, as the Claude app does: a chat that has been running for hours answers with the numbers
            // it saw on its last turn, which miss a reset in between.
            do {
                try await probe()
            } catch {
                if let live = sessions.values.first(where: { $0.process.isRunning }),
                   let usage = try? await live.process.control(["subtype": "get_usage"]) {
                    applyUsage(usage)
                    self.checked = Date()
                }
            }
        }
        guard let a = accountInfo, a["email"] != nil || a["subscriptionType"] != nil else { store?.setAccount(nil); return }
        store?.setAccount(ChatAccount(email: a["email"] as? String, plan: a["subscriptionType"] as? String ?? "Claude"))
    }

    /// The last fresh numbers (plan, and each window's use and reset), to notice the account changing under us.
    private var lastPlan: String?
    private var lastWindows: [String: (used: Double, resets: Date?)] = [:]

    private func applyUsage(_ usage: [String: Any]) {
        let limits = usage["rate_limits"] as? [String: Any] ?? usage
        accountChanged(plan: usage["subscription_type"] as? String, limits: limits)
        func window(_ key: String, minutes: Int) -> ChatLimit? {
            guard let w = limits[key] as? [String: Any], let used = Self.number(w["utilization"]) else { return nil }
            return ChatLimit(usedPercent: used <= 1 ? used * 100 : used, windowMinutes: minutes, resetsAt: Self.date(w["resets_at"] ?? w["resetsAt"]))
        }
        let main = [window("five_hour", minutes: 300), window("seven_day", minutes: 10080)].compactMap { $0 }
        var groups = [ChatLimitGroup(id: "claude", name: "Claude", limits: main, reached: false)]
        for (key, name) in [("seven_day_opus", "Opus"), ("seven_day_sonnet", "Sonnet"), ("seven_day_fable", "Fable")] {
            if let w = window(key, minutes: 10080) { groups.append(ChatLimitGroup(id: key, name: name, limits: [w], reached: false)) }
        }
        store?.setUsage(groups: groups, creditBalance: nil, resetCredits: [], resetCreditCount: 0)
        store?.setLimits(main, group: "claude", reached: false)
    }

    /// A new plan, or limits that dropped before their reset time (an upgrade, a reset given by Anthropic):
    /// chats started before still act on the old state ("You've hit your weekly limit" after the upgrade, Dec 2026).
    /// The idle ones are closed; each starts afresh with its next message.
    private func accountChanged(plan: String?, limits: [String: Any]) {
        var dropped = false
        for key in ["five_hour", "seven_day"] {
            guard let w = limits[key] as? [String: Any], let used = Self.number(w["utilization"]) else { continue }
            let now = (used: used <= 1 ? used * 100 : used, resets: Self.date(w["resets_at"] ?? w["resetsAt"]))
            if let before = lastWindows[key], before.used - now.used >= 10, (before.resets ?? .distantFuture) > Date() { dropped = true }
            lastWindows[key] = now
        }
        let newPlan = plan.map { lastPlan != nil && lastPlan != $0 } ?? false
        if let plan { lastPlan = plan }
        guard dropped || newPlan else { return }
        Logger(subsystem: "local.aiisland.app", category: "claude").notice("Account changed (plan or early reset): restarting idle chats")
        restartIdleChats()
    }

    private func restartIdleChats() {
        for (thread, s) in sessions where s.waiting == 0 && store?.approvals.contains(where: { $0.threadID == thread }) != true {
            s.idleTimer?.cancel()
            sessions[thread] = nil
            store?.setRemoteURL(thread, nil)
            s.process.stop()
        }
    }

    /// `rate_limit_event`, sent during every turn.
    private func applyLimitEvent(_ e: [String: Any]) {
        let info = e["rate_limit_info"] as? [String: Any] ?? e
        let windows = info["unifiedWindows"] as? [String: Any] ?? info["unified_windows"] as? [String: Any] ?? [:]
        let list = [("five_hour", 300), ("seven_day", 10080)].compactMap { key, minutes -> ChatLimit? in
            guard let w = windows[key] as? [String: Any], let used = Self.number(w["utilization"]) else { return nil }
            return ChatLimit(usedPercent: used <= 1 ? used * 100 : used, windowMinutes: minutes, resetsAt: Self.date(w["resetsAt"] ?? w["resets_at"]))
        }
        let reached = (info["status"] as? String).map { $0 != "allowed" } ?? false
        if !list.isEmpty { store?.setLimits(list, group: "claude", reached: reached) }
        // Told "limit reached": check for real (maybe the plan changed since this chat started).
        if reached {
            checked = nil
            Task { [weak self] in
                guard let self else { return }
                await self.refreshAccount()
                // The account says there's room after all: the chats that said otherwise start afresh.
                if !self.lastWindows.isEmpty, self.lastWindows.values.allSatisfy({ $0.used < 100 }) { self.restartIdleChats() }
            }
        }
    }

    private static func number(_ v: Any?) -> Double? { (v as? Double) ?? (v as? Int).map(Double.init) ?? (v as? NSNumber)?.doubleValue }

    private static func date(_ v: Any?) -> Date? {
        if let n = number(v) { return Date(timeIntervalSince1970: n > 1e11 ? n / 1000 : n) }
        if let s = v as? String { return ISO8601DateFormatter().date(from: s) ?? { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f.date(from: s) }() }
        return nil
    }

    func useResetCredit(_ credit: ChatResetCredit?) async -> String { "Claude has no limit resets." }

    /// Claude Code shares the Claude app's sign-in; AI Island never signs in or out for it.
    func signIn() async -> String? {
        "Claude Code uses the Claude app's account. Sign in in the Claude app (or run `claude` in Terminal), then reopen this tab."
    }

    func signOut() async {}

    // MARK: - Chats

    func listThreads() async -> [ChatThread]? {
        let list = FolderMoves.apply("claude", await Task.detached { ClaudeHistory.threads() }.value)
        for t in list { folders[t.id] = t.cwd }
        return list
    }

    func loadHistory(_ id: String) async -> Bool {
        let source = forkedFrom[id]?.thread ?? id, through = forkedFrom[id]?.record
        let found: (url: URL, loaded: ClaudeHistory.Loaded)? = await Task.detached {
            guard let url = ClaudeHistory.file(for: id) ?? ClaudeHistory.file(for: source) else { return nil }
            return (url, ClaudeHistory.load(url, through: through))
        }.value
        guard let store else { return false }
        store.showHistory(id, found?.loaded.mapper.entries ?? [])
        store.setPlan(id, found?.loaded.mapper.plan)
        if let mapper = found?.loaded.mapper { showContext(id, mapper) }
        guard let found else { return true }
        // New messages go on in this chat's model and mode (as in the Claude app).
        if let model = found.loaded.model,
           let match = Self.match(model, in: store.models) { store.setChatModel(id, match.id) }
        if let mode = found.loaded.mode, info.permissions.contains(where: { $0.id == mode }) { store.permissionID = mode }
        if found.url.deletingPathExtension().lastPathComponent == id { follow(id, found.url, found.loaded) }
        return true
    }

    /// How full a chat's context is, from its file (for chats this app isn't running right now).
    private func showContext(_ thread: String, _ mapper: ClaudeHistory.Mapper) {
        guard let tokens = mapper.contextTokens, sessions[thread]?.process.isRunning != true else { return }
        let usage = ChatTokenUsage(totalTokens: tokens, contextWindow: Self.contextWindow(mapper.contextModel, tokens: tokens), lastTokens: tokens)
        if store?.tokenUsage[thread] != usage { store?.setTokenUsage(thread, usage) }
    }

    /// A model's context size: as Claude Code last reported it here, else a guess from how much is in use.
    static func contextWindow(_ model: String?, tokens: Int) -> Int {
        if let model, let known = UserDefaults.standard.object(forKey: "claudeContextWindow." + model) as? Int, known >= tokens { return known }
        return tokens > 200_000 ? 1_000_000 : 200_000
    }

    // MARK: - Following chats that run elsewhere

    /// A chat's file being watched: what's added to it (by the Claude app, a terminal…) shows up here too.
    private final class Follow {
        let url: URL
        var loaded: ClaudeHistory.Loaded
        var source: DispatchSourceFileSystemObject?
        var pending: Task<Void, Never>?
        init(url: URL, loaded: ClaudeHistory.Loaded) { self.url = url; self.loaded = loaded }
        deinit { source?.cancel() }
    }

    private var follows: [String: Follow] = [:]

    private func follow(_ thread: String, _ url: URL, _ loaded: ClaudeHistory.Loaded) {
        follows[thread]?.source?.cancel()
        let f = Follow(url: url, loaded: loaded)
        follows[thread] = f
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self, weak f] in
            MainActor.assumeIsolated {
                guard let self, let f, let source = f.source else { return }
                if !source.data.intersection([.delete, .rename]).isEmpty { // replaced or moved: stop; reopening the chat starts again
                    source.cancel()
                    self.follows[thread] = nil
                    return
                }
                f.pending?.cancel()
                f.pending = Task { [weak self] in // a burst of writes → one read
                    try? await Task.sleep(for: .milliseconds(200))
                    guard !Task.isCancelled else { return }
                    await self?.readMore(thread, f)
                }
            }
        }
        source.setCancelHandler { close(fd) }
        f.source = source
        source.resume()
        // Lines written between reading the file and watching it raise no event: read them now.
        Task { [weak self, weak f] in
            guard let self, let f else { return }
            await self.readMore(thread, f)
        }
    }

    private func readMore(_ thread: String, _ f: Follow) async {
        let (url, offset) = (f.url, f.loaded.offset)
        let added = await Task.detached { ClaudeHistory.appended(url, from: offset) }.value
        guard follows[thread] === f, let store else { return }
        if added.shrank { // rewritten (e.g. compacted): load it again
            follows[thread] = nil
            _ = await loadHistory(thread)
            return
        }
        f.loaded.offset = added.offset
        // While AI Island itself runs this chat, its messages already arrive live from the process.
        if let s = sessions[thread], s.process.isRunning, s.waiting > 0 { return }
        for r in added.records { f.loaded.mapper.add(record: r) }
        let ids = f.loaded.mapper.touched
        f.loaded.mapper.touched.removeAll()
        var seen: Set<String> = []
        for id in ids where seen.insert(id).inserted {
            if let e = f.loaded.mapper.entry(id) { store.upsert(thread, e) }
        }
        if !ids.isEmpty { store.bump(thread) }
        if store.plans[thread] != f.loaded.mapper.plan { store.setPlan(thread, f.loaded.mapper.plan) }
        showContext(thread, f.loaded.mapper)
        await showRemoteQuestion(thread, f.url)
    }

    /// A Claude app chat asked a question: shown here too, answered through its Remote Control page
    /// (before, only the Claude app could answer it, Dec 2026). Gone once it's answered anywhere.
    private func showRemoteQuestion(_ thread: String, _ url: URL) async {
        guard let store, sessions[thread]?.process.isRunning != true else { return }
        let pending = await Task.detached { ClaudeAppChats.pendingQuestion(in: url) }.value
        let id = pending.map { "rcq-" + $0.id }
        store.removeApprovals { $0.threadID == thread && $0.requestID.hasPrefix("rcq-") && $0.requestID != id }
        guard let pending, let id, !store.approvals.contains(where: { $0.requestID == id }), !hiddenQuestions.contains(id) else { return }
        var approval = ChatApproval(requestID: id, threadID: thread, kind: .question, title: "Claude asks", detail: "")
        approval.remote = true
        approval.fields = Self.fields((try? JSONSerialization.jsonObject(with: pending.questions)) as? [[String: Any]] ?? [])
        store.addApproval(approval)
    }

    /// Questions hidden here (they stay open in the Claude app).
    private var hiddenQuestions: Set<String> = []

    private static func fields(_ questions: [[String: Any]]) -> [ChatField] {
        questions.compactMap { q in
            guard let text = q["question"] as? String else { return nil }
            let options = (q["options"] as? [[String: Any]] ?? []).compactMap { o -> ChatField.Option? in
                guard let label = o["label"] as? String else { return nil }
                return ChatField.Option(value: label, label: label, detail: o["description"] as? String ?? "")
            }
            return ChatField(id: text, title: text, detail: q["header"] as? String ?? "", kind: options.isEmpty ? .text : .choice,
                             options: options, allowsOther: true, multiple: q["multiSelect"] as? Bool == true)
        }
    }

    private func answerRemote(_ approval: ChatApproval, _ answer: ChatAnswer, values: [String: String]) {
        // Hidden while it's being sent too: the page takes a few seconds, and meanwhile the chat's history still shows
        // the question open, which put the card right back (it looked as if the click did nothing, Dec 2026).
        hiddenQuestions.insert(approval.requestID)
        guard answer != .decline else { return }
        let thread = approval.threadID
        let answers: [[String: Any]] = approval.fields.map { f in
            let v = (values[f.id] ?? f.initial).trimmingCharacters(in: .whitespacesAndNewlines)
            let labels = Set(f.options.map(\.value))
            let picks = f.multiple ? v.split(separator: ",").map(String.init).filter(labels.contains) : (labels.contains(v) ? [v] : [])
            return ["question": f.title, "picks": picks, "other": picks.isEmpty ? v : ""]
        }
        Task { [weak self] in
            guard let self, let store = self.store else { return }
            var bridge = store.elsewhere[thread]?.bridge ?? Self.bridges[thread]
            if bridge == nil { bridge = await Task.detached { ClaudeAppChats.record(for: thread) }.value?.bridge }
            guard let bridge else {
                store.appendError(thread, "Not sent: turn on Remote Control for this chat in the Claude app to answer from here.")
                self.hiddenQuestions.remove(approval.requestID)
                if let url = ClaudeHistory.file(for: thread) { await self.showRemoteQuestion(thread, url) }
                return
            }
            do {
                try await RemoteControlSender.shared.answer(answers, bridge: bridge)
                Logger(subsystem: "local.aiisland.app", category: "claude").notice("Remote question answered")
            } catch {
                Logger(subsystem: "local.aiisland.app", category: "claude").error("Remote question not answered: \(error.localizedDescription, privacy: .public)")
                store.appendError(thread, "Not sent: \(error.localizedDescription) Answer it in the Claude app.")
                self.hiddenQuestions.remove(approval.requestID)
                if let url = ClaudeHistory.file(for: thread) { await self.showRemoteQuestion(thread, url) } // back, to try again
            }
        }
    }

    func newChat(in folder: URL) async -> ChatThread? {
        let id = UUID().uuidString.lowercased()
        folders[id] = folder.path
        return ChatThread(id: id, title: "New chat", cwd: folder.path, updatedAt: Date())
    }

    func fork(_ thread: String, through entry: String?) async -> ChatThread? {
        guard let cwd = folders[thread] else { return nil }
        // A fork of a fork nothing was sent to yet: from the same chat.
        var point = forkedFrom[thread] ?? ForkPoint(thread: thread)
        if let entry {
            let source = point.thread
            guard let record = await Task.detached(operation: {
                ClaudeHistory.file(for: source).flatMap { ClaudeHistory.record(of: entry, in: $0) }
            }).value else { return nil }
            point.record = record
        }
        let id = UUID().uuidString.lowercased()
        folders[id] = cwd
        forkedFrom[id] = point
        let title = store?.threads.first { $0.id == thread }?.title ?? "New chat"
        return ChatThread(id: id, title: title, cwd: cwd, updatedAt: Date())
    }

    /// Starts the chat's process when needed: new, resumed, or continuing another chat (fork).
    private func session(for thread: String, _ message: ChatMessage) async throws -> Session {
        if let s = sessions[thread], s.process.isRunning {
            // A different effort needs a restart; only between turns.
            if s.waiting > 0 || (message.effort ?? s.effort) == s.effort { return s }
            s.process.stop()
        }
        guard let cwd = folders[thread] else { throw ClaudeProcess.ProcessError.failed("Unknown chat folder.") }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: cwd, isDirectory: &isDir), isDir.boolValue else {
            throw ClaudeProcess.ProcessError.failed("This chat's folder “\((cwd as NSString).lastPathComponent)” is gone (moved, renamed or deleted). "
                + "Click the folder name under the message box → Change folder… and choose where it is now.")
        }
        var args: [String] = []
        if let model = message.model { args += ["--model", model] }
        if let effort = message.effort { args += ["--effort", effort] }
        args += ["--permission-mode", message.permission]
        if AppSettings.shared.claudeSuggestions { args.append("--prompt-suggestions") } // what you'll likely write next
        if let notes = ProjectNotes.instructions(cwd) { args += ["--append-system-prompt", notes] }
        let saved = await Task.detached { ClaudeHistory.file(for: thread) != nil }.value
        if saved {
            args += ["--resume", thread]
        } else if let source = forkedFrom[thread] {
            args += ["--resume", source.thread, "--fork-session", "--session-id", thread]
            if let record = source.record { args += ["--resume-session-at", record] }
        } else {
            args += ["--session-id", thread]
        }
        let s = Session(cwd: cwd, model: message.model, effort: message.effort, mode: message.permission)
        s.process.onMessage = { [weak self, weak s] m in
            guard let self, let s else { return }
            self.handle(m, thread: thread, session: s)
        }
        s.process.onExit = { [weak self, weak s] in
            guard let self, let s else { return }
            self.exited(thread: thread, session: s)
        }
        sessions[thread] = s
        let reply = try await s.process.start(in: URL(fileURLWithPath: cwd), arguments: args)
        if let a = reply["account"] as? [String: Any] { accountInfo = a }
        // Remote Control, the way the Claude app turns it on for its own chats: the chat also opens on
        // claude.ai/code and in the Claude app on a phone. Not waited for: the message goes out right away.
        if AppSettings.shared.claudeRemoteControl, reply["remote_control_available"] as? Bool != false {
            // Named as the chat is named here (claude.ai's own title would differ), kept when the process quits
            // (it quits when idle, and when AI Island does; otherwise the chat would be archived in the Claude app),
            // and the same Remote Control chat again when this one is resumed later.
            let known = store?.threads.first { $0.id == thread }?.title
            let name = known.flatMap { $0 == "New chat" ? nil : $0 } ?? Self.title(from: message.text)
            Task { [weak self, weak s] in
                guard let s else { return }
                var request: [String: Any] = ["subtype": "remote_control", "enabled": true, "keep_session_on_exit": true]
                if let name, !name.isEmpty { request["name"] = name }
                var r: [String: Any]?
                if let old = Self.bridges[thread] {
                    var again = request
                    again["reattach_session_id"] = old
                    r = try? await s.process.control(again)
                }
                if r?["session_url"] == nil { r = try? await s.process.control(request) }
                guard let r, let url = (r["session_url"] as? String).flatMap(URL.init(string:)) else { return }
                if let id = r["bridge_session_id"] as? String { Self.bridges[thread] = id }
                s.remoteURL = url
                self?.store?.setRemoteURL(thread, url)
            }
        }
        return s
    }

    /// A new chat's name: the first line of its first message, as the chat list shows it.
    private static func title(from text: String) -> String? {
        let line = text.split(separator: "\n").first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
        return line.isEmpty ? nil : String(line.prefix(80))
    }

    /// Each chat's Remote Control session, so a resumed chat goes on in the same one.
    private static var bridges: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "claudeRemoteSessions") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "claudeRemoteSessions") }
    }

    func send(_ message: ChatMessage, to thread: String) async throws {
        let s = try await session(for: thread, message)
        s.idleTimer?.cancel()
        if s.waiting == 0 { s.mapper.plan = nil; store?.setPlan(thread, nil) } // a new turn: a new task list
        if let model = message.model, model != s.model, (try? await s.process.control(["subtype": "set_model", "model": model])) != nil {
            s.model = model
        }
        if message.permission != s.mode, (try? await s.process.control(["subtype": "set_permission_mode", "mode": message.permission])) != nil {
            s.mode = message.permission
        }
        var content: [[String: Any]] = []
        for url in message.images {
            guard let data = try? Data(contentsOf: url) else { continue }
            let type = switch url.pathExtension.lowercased() {
            case "jpg", "jpeg": "image/jpeg"
            case "gif": "image/gif"
            case "webp": "image/webp"
            default: "image/png"
            }
            content.append(["type": "image", "source": ["type": "base64", "media_type": type, "data": data.base64EncodedString()]])
        }
        if !message.text.isEmpty { content.append(["type": "text", "text": message.text]) }
        s.process.sendUser(content)
        s.waiting += 1
        forkedFrom[thread] = nil
        // Claude Code doesn't echo messages back: confirm the one on screen now.
        store?.upsert(thread, ChatEntry(id: UUID().uuidString, kind: .user, text: message.text, images: message.images))
        if store?.isRunning(thread) == false { store?.setActive(thread, UUID().uuidString) }
    }

    func interrupt(_ thread: String) async {
        guard let s = sessions[thread] else { return }
        s.interrupted = true
        _ = try? await s.process.control(["subtype": "interrupt"])
    }

    func answer(_ approval: ChatApproval, _ answer: ChatAnswer, values: [String: String]) {
        if approval.remote { answerRemote(approval, answer, values: values); return }
        guard let prompt = prompts.removeValue(forKey: approval.requestID), let s = sessions[prompt.thread] else { return }
        var response: [String: Any]
        switch answer {
        case .decline:
            response = ["behavior": "deny", "message": approval.kind == .question ? "The user skipped the question." : "The user declined."]
        case .allow, .allowForChat:
            var input = prompt.input
            if approval.kind == .question {
                var answers: [String: String] = [:]
                for f in approval.fields { answers[f.id] = values[f.id] ?? f.initial }
                input["answers"] = answers
            }
            response = ["behavior": "allow", "updatedInput": input]
            if answer == .allowForChat, let suggestions = prompt.suggestions { response["updatedPermissions"] = suggestions }
        }
        Logger(subsystem: "local.aiisland.app", category: "claude").notice("Answered \(approval.title, privacy: .public): \(response["behavior"] as? String ?? "?", privacy: .public)")
        s.process.respond(approval.requestID, response)
    }

    func transcript(_ thread: String) -> URL? { ClaudeHistory.file(for: thread) }

    /// Renames the chat here, on claude.ai and in the Claude app. A running chat with Remote Control on passes the
    /// new name on by itself. One that isn't running is opened for a moment and joined to its Remote Control chat
    /// first: renamed without it, only this Mac would know the new name (tried, Dec 2026).
    func rename(_ thread: String, to name: String) async {
        let rename: [String: Any] = ["subtype": "rename_session", "title": name, "source": "host"]
        if let s = sessions[thread], s.process.isRunning {
            _ = try? await s.process.control(rename)
            return
        }
        guard await Task.detached(operation: { ClaudeHistory.file(for: thread) != nil }).value else { return }
        var bridge = Self.bridges[thread]
        if bridge == nil { bridge = await Task.detached(operation: { ClaudeAppChats.record(for: thread) }).value?.bridge }
        // It finds the chat from any folder; a gone folder can't be started in.
        let folder = folders[thread].flatMap { FolderTracker.isFolder($0) ? $0 : nil } ?? NSHomeDirectory()
        let p = ClaudeProcess()
        defer { p.stop() }
        guard (try? await p.start(in: URL(fileURLWithPath: folder), arguments: ["--resume", thread])) != nil else { return }
        if let bridge, AppSettings.shared.claudeRemoteControl {
            _ = try? await p.control(["subtype": "remote_control", "enabled": true, "keep_session_on_exit": true,
                                      "reattach_session_id": bridge, "name": name])
        }
        _ = try? await p.control(rename)
        if bridge != nil { try? await Task.sleep(for: .seconds(2)) } // let the new name reach claude.ai before quitting
    }

    var canMoveFolder: Bool { true }

    /// Claude Code's own move (like /cd): the chat, its history file and its next commands go to the new folder.
    func moveFolder(_ thread: String, to folder: URL, trusted: Bool) async -> FolderMove {
        let path = folder.path
        var request: [String: Any] = ["subtype": "set_cwd", "path": path]
        if trusted { request["trust_accepted"] = true; request["trusted_directory"] = path }
        let reply: [String: Any]
        if let s = sessions[thread], s.process.isRunning {
            guard s.waiting == 0 else { return .failed("Wait until the answer is done, then change the folder.") }
            guard let r = try? await s.process.control(request) else { return .failed("Claude Code didn't change the folder.") }
            reply = r
        } else if let cwd = folders[thread], await Task.detached(operation: { ClaudeHistory.file(for: thread) != nil }).value {
            // Not running: open it for a moment, the way renaming does. If its folder is gone (moved, renamed),
            // from the new one: Claude Code finds the chat from any folder.
            let p = ClaudeProcess()
            defer { p.stop() }
            let from = FileManager.default.fileExists(atPath: cwd) ? cwd : path
            guard (try? await p.start(in: URL(fileURLWithPath: from), arguments: ["--resume", thread])) != nil,
                  let r = try? await p.control(request) else { return .failed("Claude Code didn't change the folder.") }
            reply = r
        } else {
            // Nothing written yet: it simply starts in the new folder.
            folders[thread] = path
            return .moved(path)
        }
        switch reply["status"] as? String {
        case "ok":
            let cwd = reply["cwd"] as? String ?? path
            folders[thread] = cwd
            sessions[thread]?.cwd = cwd
            FolderMoves.set("claude", thread, cwd)
            return .moved(cwd)
        case "needs_trust":
            return .needsTrust(reply["directory"] as? String ?? path)
        default:
            return .failed(reply["message"] as? String ?? reply["error"] as? String ?? "Claude Code didn't change the folder.")
        }
    }

    /// Moves the chat's file to the Trash (it can be put back from there).
    func delete(_ thread: String) async {
        sessions.removeValue(forKey: thread)?.process.stop()
        follows[thread] = nil
        if let url = ClaudeHistory.file(for: thread) { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
    }

    func findFiles(_ query: String, in folder: String) async -> [ChatFileMatch] {
        await Task.detached { Self.search(query.lowercased(), in: folder) }.value
    }

    nonisolated static func search(_ query: String, in folder: String) -> [ChatFileMatch] {
        let root = URL(fileURLWithPath: folder)
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        let skip: Set<String> = ["node_modules", "build", ".build", "dist", "DerivedData", "Pods", "target", "venv", "__pycache__"]
        var found: [(ChatFileMatch, Int)] = []
        var scanned = 0
        while let url = walker.nextObject() as? URL, scanned < 30_000 {
            scanned += 1
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            if isDir, skip.contains(url.lastPathComponent) { walker.skipDescendants(); continue }
            let path = String(url.path.dropFirst(root.path.count + 1))
            let name = url.lastPathComponent.lowercased()
            let score = query.isEmpty ? path.count : name.hasPrefix(query) ? 0 : name.contains(query) ? 1 : path.lowercased().contains(query) ? 2 : -1
            if score >= 0 { found.append((ChatFileMatch(path: path, isFolder: isDir), score * 1000 + path.count)) }
        }
        return found.sorted { $0.1 < $1.1 }.prefix(7).map(\.0)
    }

    // MARK: - Events

    private func handle(_ m: [String: Any], thread: String, session s: Session) {
        guard let store else { return }
        // A turn going on after the last one ended (a queued message started its own): working again.
        if s.waiting == 0, s.process.isRunning, ["stream_event", "assistant"].contains(m["type"] as? String) {
            s.waiting = 1
            s.idleTimer?.cancel()
            store.setActive(thread, m["uuid"] as? String ?? UUID().uuidString)
        }
        switch m["type"] as? String {
        case "prompt_suggestion":
            // Comes after the turn: shown in the empty message box, Tab takes it.
            if s.waiting == 0, let text = m["suggestion"] as? String, !text.isEmpty { store.suggestions[thread] = text }
        case "stream_event":
            let e = m["event"] as? [String: Any] ?? [:]
            switch e["type"] as? String {
            case "message_start":
                s.streamMessage = (e["message"] as? [String: Any])?["id"] as? String ?? UUID().uuidString
                s.streamTextCount = 0
            case "content_block_start":
                let block = e["content_block"] as? [String: Any]
                if block?["type"] as? String == "text" {
                    s.streamTextCount += 1
                    s.streamingText = "\(s.streamMessage)-t\(s.streamTextCount)"
                } else {
                    s.streamingText = nil
                    if block?["type"] as? String == "thinking" { store.setThinking(thread, "Thinking") }
                }
            case "content_block_delta":
                let delta = e["delta"] as? [String: Any]
                if delta?["type"] as? String == "text_delta", let id = s.streamingText, let text = delta?["text"] as? String {
                    store.buffer(text, item: id, thread: thread)
                }
            default:
                break
            }
        case "assistant":
            guard let message = m["message"] as? [String: Any] else { return }
            if m["parent_tool_use_id"] as? String != nil { return } // a sub-agent's own steps
            if let u = message["usage"] as? [String: Any] {
                s.contextTokens = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens", "output_tokens"]
                    .reduce(0) { $0 + (u[$1] as? Int ?? 0) }
            }
            for var e in s.mapper.assistantEntries(message) { e.date = Date(); store.upsert(thread, e) }
            if store.plans[thread] != s.mapper.plan { store.setPlan(thread, s.mapper.plan) }
        case "user":
            guard let message = m["message"] as? [String: Any], m["parent_tool_use_id"] as? String == nil else { return }
            // Written on claude.ai or a phone (Remote Control): shown here too, and the chat is working.
            if s.remoteURL != nil, ClaudeHistory.toolResults(message, extra: nil).isEmpty,
               let text = ClaudeHistory.userText(message), !text.isEmpty,
               store.entries[thread]?.last(where: { $0.kind == .user })?.text != text, // not our own, echoed
               let entry = ClaudeHistory.userEntry(message, id: m["uuid"] as? String ?? UUID().uuidString) {
                var e = entry
                e.date = Date()
                store.upsert(thread, e)
                if s.waiting == 0 { s.waiting = 1; s.idleTimer?.cancel(); store.setActive(thread, m["uuid"] as? String ?? "remote") }
                return
            }
            for (id, update) in ClaudeHistory.toolResults(message, extra: m["tool_use_result"] ?? m["toolUseResult"]) {
                guard var e = store.entries[thread]?.last(where: { $0.id == id }) else { continue }
                update(&e)
                store.upsert(thread, e)
            }
        case "system":
            switch m["subtype"] as? String {
            case "task_summary": // "Writing hello.txt"
                if let text = m["detail"] as? String, !text.isEmpty { store.setThinking(thread, text) }
            default:
                break
            }
        case "rate_limit_event":
            applyLimitEvent(m)
        case "control_request":
            guard let id = m["request_id"] as? String, let request = m["request"] as? [String: Any] else { return }
            if request["subtype"] as? String == "can_use_tool" {
                prompt(id, request, thread: thread)
            } else {
                s.process.respondError(id, "Not supported by AI Island")
            }
        case "result":
            let models = m["modelUsage"] as? [String: [String: Any]] ?? [:]
            let window = models.values.compactMap { $0["contextWindow"] as? Int }.max()
            for (model, u) in models { // remembered for chats read from their files
                if let w = u["contextWindow"] as? Int { UserDefaults.standard.set(w, forKey: "claudeContextWindow." + model) }
            }
            if s.contextTokens > 0 {
                store.setTokenUsage(thread, ChatTokenUsage(totalTokens: s.contextTokens, contextWindow: window, lastTokens: s.contextTokens))
            }
            // The turn is over. Not counted down per message: a message sent mid-turn usually joins the running
            // turn (one result for both), and counting left the chat "working" for good (Dec 2026). If a queued
            // message does start a turn of its own, its first event lights the chat up again (below).
            let stopped = s.interrupted
            s.waiting = 0
            s.interrupted = false
            for (key, p) in prompts where p.thread == thread { prompts[key] = nil }
            let failed = m["is_error"] as? Bool == true && !stopped
            let error = failed ? (m["result"] as? String ?? (m["errors"] as? [String])?.joined(separator: "\n") ?? "Claude Code stopped with an error.") : nil
            store.turnEnded(thread, turn: m["uuid"] as? String, interrupted: stopped, error: error)
            scheduleIdleStop(thread, s)
        default:
            break
        }
    }

    private func prompt(_ id: String, _ r: [String: Any], thread: String) {
        let tool = r["tool_name"] as? String ?? "tool"
        let input = r["input"] as? [String: Any] ?? [:]
        let reason = r["decision_reason"] as? String ?? r["description"] as? String
        var approval: ChatApproval
        switch tool {
        case "Bash":
            let command = input["command"] as? String ?? "a command"
            approval = ChatApproval(requestID: id, threadID: thread, kind: .command, title: "Run this command?",
                                    detail: [command, input["description"] as? String].compactMap { $0 }.joined(separator: "\n\n"))
        case "Edit", "MultiEdit", "Write", "NotebookEdit":
            let path = input["file_path"] as? String ?? input["notebook_path"] as? String ?? "a file"
            approval = ChatApproval(requestID: id, threadID: thread, kind: .fileChange,
                                    title: tool == "Write" ? "Write this file?" : "Edit this file?", detail: path)
        case "AskUserQuestion":
            let questions = input["questions"] as? [[String: Any]] ?? []
            approval = ChatApproval(requestID: id, threadID: thread, kind: .question, title: "Claude asks", detail: "")
            approval.fields = questions.compactMap { q in
                guard let text = q["question"] as? String else { return nil }
                let options = (q["options"] as? [[String: Any]] ?? []).compactMap { o -> ChatField.Option? in
                    guard let label = o["label"] as? String else { return nil }
                    return ChatField.Option(value: label, label: label, detail: o["description"] as? String ?? "")
                }
                return ChatField(id: text, title: text, detail: q["header"] as? String ?? "", kind: options.isEmpty ? .text : .choice,
                                 options: options, allowsOther: true, multiple: q["multiSelect"] as? Bool == true)
            }
        case "ExitPlanMode":
            approval = ChatApproval(requestID: id, threadID: thread, kind: .mcp, title: "Start on this plan?",
                                    detail: input["plan"] as? String ?? "")
        default:
            let title = ClaudeHistory.toolTitle(tool, input, file: ((input["file_path"] as? String ?? "") as NSString).lastPathComponent)
            approval = ChatApproval(requestID: id, threadID: thread, kind: tool.hasPrefix("mcp__") ? .mcp : .command,
                                    title: "Allow \(title)?", detail: reason ?? Self.summary(input))
        }
        approval.canRemember = r["permission_suggestions"] != nil && approval.kind != .question
        prompts[id] = (thread, input, r["permission_suggestions"])
        store?.addApproval(approval)
    }

    private static func summary(_ input: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: input, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        return String((String(data: data, encoding: .utf8) ?? "").prefix(1500))
    }

    private func exited(thread: String, session s: Session) {
        guard sessions[thread] === s else { return }
        sessions[thread] = nil
        store?.setRemoteURL(thread, nil)
        for (key, p) in prompts where p.thread == thread { prompts[key] = nil }
        store?.removeApprovals { $0.threadID == thread }
        if s.waiting > 0 { store?.turnEnded(thread, turn: nil, interrupted: false, error: "Claude Code stopped.") }
    }

    /// An idle chat's process quits after a while; the chat resumes from its file next time.
    private func scheduleIdleStop(_ thread: String, _ s: Session) {
        s.idleTimer?.cancel()
        s.idleTimer = Task { [weak self, weak s] in
            // On Remote Control it stays longer, so the chat can be continued from a phone.
            try? await Task.sleep(for: .seconds(s?.remoteURL == nil ? 15 * 60 : 2 * 3600))
            guard !Task.isCancelled, let self, let s, s.waiting == 0, self.store?.approvals.contains(where: { $0.threadID == thread }) != true
            else { return }
            self.sessions[thread] = nil
            self.store?.setRemoteURL(thread, nil)
            s.process.stop()
        }
    }
}
