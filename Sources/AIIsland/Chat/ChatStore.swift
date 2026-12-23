import AppKit
import Observation

/// Everything the chat screen shows, for one engine (Codex, later Claude Code). The engine
/// (`ChatBackend`) talks its own protocol and reports events here; the screen reads this.
@Observable
final class ChatStore {
    private(set) var threads: [ChatThread] = []
    var selectedID: String? {
        didSet {
            if let selectedID, selectedID != oldValue { UserDefaults.standard.set(selectedID, forKey: key("LastChat")) }
            if selectedID != oldValue, info.id == "claude" { modelID = selectedID.flatMap { chatModels[$0] } ?? pickedModel }
            if let selectedID, doneChats.contains(selectedID) { doneChats.remove(selectedID) } // looked at
            // A chat in another group: the row shows that group.
            if let selectedID, selectedID != oldValue, !groups.isEmpty, !isPinned(selectedID),
               let pin = pins.first(where: { $0.id == selectedID }) {
                currentGroup = pin.group
            }
        }
    }
    private(set) var entries: [String: [ChatEntry]] = [:]
    /// Thread → turn currently running.
    private(set) var activeTurns: [String: String] = [:]
    /// When each running turn began.
    private(set) var turnStarted: [String: Date] = [:]
    /// Chats whose history is being fetched.
    private(set) var loading: Set<String> = []
    private(set) var approvals: [ChatApproval] = []
    private(set) var lastError: String?
    private(set) var isConnected = false
    /// The account the engine runs under (nil = not signed in).
    private(set) var account: ChatAccount?
    private(set) var limits: [ChatLimit] = []
    /// The full picture for "See all limits".
    private(set) var limitGroups: [ChatLimitGroup] = []
    private(set) var resetCredits: [ChatResetCredit] = []
    private(set) var resetCreditCount = 0
    /// Paid credits: "Unlimited", a balance, or nil when the plan has none.
    private(set) var creditBalance: String?
    private(set) var limitsUpdated: Date?
    var showingLimits = false
    private(set) var tokenUsage: [String: ChatTokenUsage] = [:]
    /// A browser sign-in is in progress.
    private(set) var signingIn = false
    /// Draft per thread ("" key = new chat).
    var drafts: [String: String] = [:] {
        didSet { saveDrafts() }
    }
    /// Pictures in the message box, per chat ("" = new chat); kept while you switch chats, and across launches.
    var attachments: [String: [URL]] = [:] {
        didSet { UserDefaults.standard.set(attachments.mapValues { $0.map(\.path) }, forKey: key("Attachments")) }
    }
    /// The running turn's plan, per chat.
    private(set) var plans: [String: [ChatPlanStep]] = [:]
    /// Per chat: messages queued while a turn runs, sent one by one as turns finish.
    private(set) var queued: [String: [ChatQueued]] = [:]
    /// What the AI is doing right now (a short headline), per chat.
    private(set) var thinking: [String: String] = [:]
    /// Chats on Remote Control: their claude.ai/code page.
    private(set) var remoteURLs: [String: URL] = [:]
    func setRemoteURL(_ thread: String, _ url: URL?) { if remoteURLs[thread] != url { remoteURLs[thread] = url } }
    var newChatFolder: URL? {
        didSet { UserDefaults.standard.set(newChatFolder?.path, forKey: key("NewChatFolder")) }
    }
    /// Models this account can use.
    private(set) var models: [ChatModel] = []
    /// Chosen model / reasoning effort (nil = the engine's default); applied to the next message.
    var modelID: String? {
        didSet { UserDefaults.standard.set(modelID, forKey: key("Model")) }
    }
    /// The model last picked in the menu: what new chats start with, whatever older chats go on in.
    @ObservationIgnored private var pickedModel: String?
    /// The model each Claude chat goes on in.
    @ObservationIgnored private var chatModels: [String: String] = [:]

    /// Picked in the menu, for the open chat and new ones.
    func pickModel(_ m: ChatModel) {
        pickedModel = m.id
        UserDefaults.standard.set(m.id, forKey: key("PickedModel"))
        if let selectedID { chatModels[selectedID] = m.id }
        modelID = m.id
        if let e = effort, !m.efforts.contains(e) { effort = nil }
    }

    /// The model a chat's history says it uses.
    func setChatModel(_ thread: String, _ id: String) {
        chatModels[thread] = id
        if thread == selectedID { modelID = id }
    }

    var effort: String? {
        didSet { UserDefaults.standard.set(effort, forKey: key("Effort")) }
    }
    /// One of `info.permissions`.
    var permissionID: String {
        didSet { UserDefaults.standard.set(permissionID, forKey: key("Permissions")) }
    }
    /// Last chat that finished while nobody was looking (for the notch / jumping to it).
    private(set) var unseenFinished: ChatThread?

    @ObservationIgnored let backend: ChatBackend
    @ObservationIgnored private var loaded: Set<String> = []
    /// Streamed text waiting for the next screen update (thread → item → text).
    @ObservationIgnored private var pendingText: [String: [(item: String, text: String, output: Bool)]] = [:]
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var draftTask: Task<Void, Never>?
    /// The AI started waiting for a decision in a chat.
    @ObservationIgnored var onNeedsUser: ((ChatApproval, ChatThread?) -> Void)?
    /// Reports busy/idle to the notch.
    @ObservationIgnored var onBusyChanged: ((Bool) -> Void)?
    /// A chat's turn ended (finished, failed or stopped).
    @ObservationIgnored var onTurnFinished: ((ChatThread) -> Void)?
    /// A message couldn't be sent (or hasn't arrived): the chat, and why.
    @ObservationIgnored var onSendFailed: ((ChatThread?, String) -> Void)?
    /// A queued message went out by itself as the answer before it finished.
    @ObservationIgnored var onQueueSent: ((String) -> Void)?

    // MARK: - Composer helpers

    /// What the engine expects you to write next, per chat (Claude Code's prompt suggestion).
    var suggestions: [String: String] = [:]

    /// Messages you sent and drafts you erased, newest last: ↑ and ↓ in the message box go through them.
    /// Each chat has its own (a chat not seen yet: the messages you wrote in it).
    func composerHistory(_ chat: String) -> [String] {
        let saved = (UserDefaults.standard.dictionary(forKey: historyKey) as? [String: [String]])?[chat] ?? []
        if !saved.isEmpty { return saved }
        return (entries[chat] ?? []).filter { $0.kind == .user && !$0.text.isEmpty }.map(\.text).suffix(50)
    }

    func remember(_ text: String, in chat: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        var all = UserDefaults.standard.dictionary(forKey: historyKey) as? [String: [String]] ?? [:]
        var list = all[chat] ?? composerHistory(chat)
        list.removeAll { $0 == t }
        list.append(t)
        if list.count > 50 { list.removeFirst(list.count - 50) }
        all[chat] = list
        if all.count > 150 { // forget the chats not written in for longest
            let recent = Set(threads.prefix(120).map(\.id) + [chat])
            all = all.filter { recent.contains($0.key) }
        }
        UserDefaults.standard.set(all, forKey: historyKey)
    }

    private var historyKey: String { info.defaultsPrefix + "ComposerHistoryByChat" }

    var info: ChatEngineInfo { backend.info }
    var currentModel: ChatModel? { models.first { $0.id == modelID } ?? models.first { $0.isDefault } ?? models.first }
    var permission: ChatPermission {
        info.permissions.first { $0.id == permissionID } ?? info.permissions.first { $0.id == info.defaultPermission } ?? info.permissions[0]
    }
    var selected: ChatThread? { threads.first { $0.id == selectedID } }
    var isBusy: Bool { !activeTurns.isEmpty }
    func isRunning(_ thread: String) -> Bool { activeTurns[thread] != nil }

    /// Chats open in another app (the Claude app, a terminal), by id: their status there ("busy", "waiting", "idle").
    private(set) var elsewhere: [String: ChatElsewhere] = [:]
    /// When a chat started working elsewhere.
    private(set) var elsewhereSince: [String: Date] = [:]
    func isWorkingElsewhere(_ thread: String) -> Bool { elsewhere[thread]?.isWorking == true }
    /// Open in the Claude app without Remote Control: nothing can be sent to it from here.
    func isLockedElsewhere(_ thread: String) -> Bool { elsewhere[thread] != nil && elsewhere[thread]?.bridge == nil && !isRunning(thread) }
    /// Working here or elsewhere: for spinners.
    func isWorking(_ thread: String) -> Bool { isRunning(thread) || isWorkingElsewhere(thread) }
    /// The chat waits for your decision: here, or in the Claude app.
    func isWaiting(_ thread: String) -> Bool {
        approvals.contains { $0.threadID == thread } || elsewhere[thread]?.status == "waiting"
    }
    /// Some chat of this AI waits for your decision.
    var hasWaiting: Bool { !approvals.isEmpty || elsewhere.values.contains { $0.status == "waiting" } }

    /// Chats that finished work while another one was open: lit in the tabs and the list until opened.
    private(set) var doneChats: Set<String> = []
    func markDone(_ thread: String) {
        if thread != selectedID, !doneChats.contains(thread) { doneChats.insert(thread) }
    }

    func setElsewhere(_ chats: [String: ChatElsewhere]) {
        guard chats != elsewhere else { return }
        // Done in the Claude app: lit here too.
        for (id, chat) in elsewhere where chat.isWorking && chats[id]?.isWorking != true && !isRunning(id) { markDone(id) }
        for (id, chat) in chats where chat.isWorking && elsewhereSince[id] == nil { elsewhereSince[id] = Date() }
        for id in elsewhereSince.keys where chats[id]?.isWorking != true { elsewhereSince[id] = nil }
        elsewhere = chats
    }

    // MARK: - Pinned chats

    /// Chats pinned to the bar above the conversation, in order. Each group has its own pins: one chat
    /// can be pinned in several groups, with its own place and colour in each.
    private(set) var pins: [ChatPin] = []

    /// The pin of a chat in the group the row shows.
    private func pinIndex(_ id: String) -> Int? { pins.firstIndex { $0.id == id && $0.group == currentGroup } }

    /// Pins a chat in the current group (or moves its pin there) before the current group's tab `before`
    /// (the end when nil).
    func pin(_ id: String, before: String? = nil) {
        guard threads.contains(where: { $0.id == id }) || pins.contains(where: { $0.id == id }) else { return } // only this engine's chats
        let title = threads.first { $0.id == id }?.title ?? pins.first { $0.id == id }?.title ?? "Chat"
        var list = pins
        var pin = ChatPin(id: id, title: title, group: currentGroup)
        if let old = pinIndex(id) { pin = list.remove(at: old) }
        let at = before.flatMap { b in list.firstIndex { $0.id == b && $0.group == currentGroup } }
            ?? (list.lastIndex { $0.group == currentGroup }.map { $0 + 1 } ?? list.count)
        list.insert(pin, at: at)
        savePins(list)
    }

    /// A chat being dragged (from the list or the tabs): the tabs show where it can go.
    var draggingChat: String?

    /// Starts dragging a chat; it stops when the mouse button comes up (dropped anywhere, or not at all).
    func startDragging(_ id: String) -> String {
        draggingChat = id
        Task { [weak self] in
            while NSEvent.pressedMouseButtons & 1 != 0 { try? await Task.sleep(for: .milliseconds(150)) }
            self?.draggingChat = nil
        }
        return id
    }

    /// Unpins a chat from the current group.
    func unpin(_ id: String) { savePins(pins.filter { !($0.id == id && $0.group == currentGroup) }) }

    /// Gives a chat's tab in the current group a colour (nil: none). A chat that isn't pinned there gets pinned,
    /// so the colour has a tab to stay on.
    func setColor(_ color: TabColor?, for id: String) {
        if !isPinned(id) { pin(id) }
        savePins(pins.map { var p = $0; if p.id == id && p.group == currentGroup { p.color = color?.rawValue }; return p })
    }

    /// The colour of a chat's tab in the current group.
    func tabColor(_ id: String) -> TabColor? { pinIndex(id).flatMap { pins[$0].color }.flatMap(TabColor.init(rawValue:)) }

    /// Pinned in the current group.
    func isPinned(_ id: String) -> Bool { pinIndex(id) != nil }

    // MARK: - Groups

    private(set) var groups: [ChatGroup] = []
    /// The group whose tabs the row shows (nil: the chats in no group).
    var currentGroup: String? {
        didSet { if currentGroup != oldValue { UserDefaults.standard.set(currentGroup, forKey: key("Group")) } }
    }
    /// The tabs as the row shows them: the open chat first when it isn't pinned here, then the group's pins.
    var rowTabs: [String] {
        var ids = visiblePins.map(\.id)
        if let open = selectedID, !ids.contains(open) { ids.insert(open, at: 0) }
        return ids
    }

    /// Opens the next / previous tab in the row, round and round.
    func stepTab(_ by: Int) {
        let ids = rowTabs
        guard ids.count > 1, let i = ids.firstIndex(of: selectedID ?? "") else { return }
        let next = ids[(i + by + ids.count) % ids.count]
        Task { await open(next) }
    }

    /// The pinned chats the row shows: the current group's (all of them while there are no groups).
    var visiblePins: [ChatPin] { pins.filter { $0.group == currentGroup } }

    /// A new group, at the end; returns its id.
    @discardableResult
    func addGroup(_ name: String = "New Group") -> String {
        let g = ChatGroup(id: UUID().uuidString, name: name)
        saveGroups(groups + [g])
        return g.id
    }

    func renameGroup(_ id: String, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        saveGroups(groups.map { var g = $0; if g.id == id { g.name = name }; return g })
    }

    func setGroupColor(_ color: TabColor?, for id: String) {
        saveGroups(groups.map { var g = $0; if g.id == id { g.color = color?.rawValue }; return g })
    }

    func groupColor(_ id: String?) -> TabColor? { groups.first { $0.id == id }?.color.flatMap(TabColor.init(rawValue:)) }

    /// Removes a group; its chats stay pinned, in no group (once).
    func deleteGroup(_ id: String) {
        let loose = Set(pins.filter { $0.group == nil }.map(\.id))
        savePins(pins.compactMap { pin in
            guard pin.group == id else { return pin }
            if loose.contains(pin.id) { return nil }
            var p = pin; p.group = nil; return p
        })
        saveGroups(groups.filter { $0.id != id })
        if currentGroup == id { currentGroup = nil }
    }

    /// Moves a chat's tab from the current group to another (nil: none), at its end, keeping its colour.
    /// The open chat takes the row with it.
    func move(_ chat: String, to group: String?) {
        guard group != currentGroup else { return }
        if !isPinned(chat) { pin(chat) }
        guard let i = pinIndex(chat) else { return }
        var list = pins
        var pin = list.remove(at: i)
        if !list.contains(where: { $0.id == chat && $0.group == group }) {
            pin.group = group
            list.insert(pin, at: list.lastIndex { $0.group == group }.map { $0 + 1 } ?? list.count)
        }
        savePins(list)
        if chat == selectedID { currentGroup = group }
    }

    private func saveGroups(_ list: [ChatGroup]) {
        guard list != groups else { return }
        groups = list
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: key("Groups"))
    }

    private func savePins(_ list: [ChatPin]) {
        guard list != pins else { return }
        pins = list
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: key("Pinned"))
    }

    /// Every picture in a chat, top to bottom: attached ones and those in answers (`![](…)`).
    func pictures(in chat: String) -> [URL] {
        let folder = threads.first { $0.id == chat }?.cwd ?? ""
        let md = try! NSRegularExpression(pattern: #"!\[[^\]\n]*\]\(<?([^)>\n]+)>?\)"#)
        var out: [URL] = []
        for entry in entries[chat] ?? [] {
            out += entry.images
            let ns = entry.text as NSString
            for m in md.matches(in: entry.text, range: NSRange(location: 0, length: ns.length)) {
                let path = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
                if let web = URL(string: path), let scheme = web.scheme, ["http", "https", "file"].contains(scheme) { out.append(web); continue }
                let expanded = (path as NSString).expandingTildeInPath
                if expanded.hasPrefix("/") { out.append(URL(fileURLWithPath: expanded)) }
                else if !folder.isEmpty { out.append(URL(fileURLWithPath: folder).appendingPathComponent(expanded)) }
            }
        }
        var seen = Set<URL>()
        return out.filter { seen.insert($0.standardizedFileURL).inserted }
    }

    /// The desktop app that opens this engine's chats (Claude → the Claude app, Codex → the ChatGPT/Codex app),
    /// if it's installed: its name and location.
    var desktopApp: (name: String, url: URL)? {
        let bundle = info.id == "claude" ? "com.anthropic.claudefordesktop" : info.id == "codex" ? "com.openai.codex" : nil
        guard let bundle, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { return nil }
        return (FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""), url)
    }

    /// Opens a chat in its desktop app, at that chat.
    func openInDesktopApp(_ thread: String) {
        NotificationCenter.default.post(name: .aiislandOpenedInApp, object: nil)
        if info.id == "codex" {
            if let url = URL(string: "codex://threads/\(thread)") { NSWorkspace.shared.open(url) }
            return
        }
        if elsewhere[thread] == nil, let url = URL(string: "claude://resume?session=\(thread)"),
           NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
            NSWorkspace.shared.open(url) // a chat from here: the app takes it in as a Claude Code session
            return
        }
        openInClaudeApp(thread)
    }

    /// Opens a chat in the Claude app.
    func openInClaudeApp(_ thread: String) {
        NotificationCenter.default.post(name: .aiislandOpenedInApp, object: nil)
        if let host = elsewhere[thread]?.host, let url = URL(string: "claude://code/continue?session=\(host)"),
           NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
            NSWorkspace.shared.open(url)
        } else if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop") {
            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    init(backend: ChatBackend) {
        self.backend = backend
        let info = backend.info
        let d = UserDefaults.standard
        func key(_ name: String) -> String { info.defaultsPrefix + name }
        drafts = d.dictionary(forKey: key("Drafts")) as? [String: String] ?? [:]
        attachments = (d.dictionary(forKey: key("Attachments")) as? [String: [String]] ?? [:])
            .mapValues { $0.filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) } }
            .filter { !$0.value.isEmpty }
        newChatFolder = d.string(forKey: key("NewChatFolder")).map { URL(fileURLWithPath: $0) }
        modelID = d.string(forKey: key("Model"))
        let picked = d.string(forKey: key("PickedModel")) ?? d.string(forKey: key("Model"))
        pickedModel = picked
        if let picked { d.set(picked, forKey: key("PickedModel")) } // "Model" follows the open chat
        effort = d.string(forKey: key("Effort"))
        pins = d.data(forKey: key("Pinned")).flatMap { try? JSONDecoder().decode([ChatPin].self, from: $0) } ?? []
        forks = d.data(forKey: key("Forks")).flatMap { try? JSONDecoder().decode([String: ChatFork].self, from: $0) } ?? [:]
        let groups = d.data(forKey: key("Groups")).flatMap { try? JSONDecoder().decode([ChatGroup].self, from: $0) } ?? []
        self.groups = groups
        currentGroup = d.string(forKey: key("Group")).flatMap { id in groups.contains { $0.id == id } ? id : nil }
        permissionID = d.string(forKey: key("Permissions")).flatMap { id in info.permissions.contains { $0.id == id } ? id : nil }
            ?? info.defaultPermission
        backend.attach(self)
    }

    private func key(_ name: String) -> String { info.defaultsPrefix + name }

    // MARK: - Connecting

    /// Starts the engine (once) and loads the account, models and chat list.
    func connect() async {
        guard !backend.isRunning else { return }
        do {
            try await backend.start()
            isConnected = true
            lastError = nil
            await backend.refreshAccount()
            await loadModels()
            await refreshThreads()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func loadModels() async {
        models = await backend.loadModels()
        guard !models.isEmpty else { return }
        func gone(_ id: String) -> Bool { !models.contains { $0.id == id } }
        if let pickedModel, gone(pickedModel) { self.pickedModel = nil }
        chatModels = chatModels.filter { !gone($0.value) }
        if let modelID, gone(modelID) { self.modelID = nil }
    }

    func refreshAccount() async {
        await backend.refreshAccount()
        // The check asks Claude Code for its models too: new ones show up without restarting the island.
        if info.id == "claude", isConnected {
            let fresh = await backend.loadModels()
            if !fresh.isEmpty, fresh != models { await loadModels() }
        }
    }

    func refreshThreads() async {
        guard let list = await backend.listThreads() else { return }
        newForks.subtract(list.map(\.id))
        threads = threads.filter { newForks.contains($0.id) } + list
        // Forks nothing was ever sent to: Claude Code didn't save them.
        for (id, fork) in forks where fork.first == nil && !threads.contains(where: { $0.id == id }) { saveFork(id, nil) }
        let folders = list.map(\.cwd)
        Task.detached(priority: .utility) { FolderTracker.remember(folders) } // to follow them if renamed or moved
        // Pinned chats keep their current names.
        savePins(pins.map { pin in var p = pin; p.title = list.first { $0.id == pin.id }?.title ?? pin.title; return p })
        if selectedID == nil { // just started: the chat that was open last time
            let last = AppSettings.shared.reopenLastChat ? UserDefaults.standard.string(forKey: key("LastChat")) : nil
            selectedID = threads.first { $0.id == last }?.id ?? threads.first?.id
        }
        if let id = selectedID { await open(id) }
    }

    func markFinishedSeen() { unseenFinished = nil }

    func signIn() async {
        await connect()
        if let error = await backend.signIn() { lastError = error } else { signingIn = true }
    }

    func signOut() async {
        await backend.signOut()
        account = nil
        limits = []
    }

    func useResetCredit(_ credit: ChatResetCredit?) async -> String { await backend.useResetCredit(credit) }

    // MARK: - Chats

    /// Loads a chat's history (once) and attaches to it.
    func open(_ id: String) async {
        selectedID = id
        await checkFolder(id)
        guard !loaded.contains(id) else { return }
        loaded.insert(id)
        loading.insert(id)
        defer { loading.remove(id) }
        if await !backend.loadHistory(id) { loaded.remove(id) }
    }

    /// New chat in a project folder.
    func newChat(in folder: URL) async -> String? {
        newChatFolder = folder
        await connect()
        guard let thread = await backend.newChat(in: folder) else {
            lastError = "Couldn't start a \(info.name) chat in \(folder.lastPathComponent)."
            return nil
        }
        threads.insert(thread, at: 0)
        let path = folder.path
        Task.detached(priority: .utility) { FolderTracker.remember([path]) }
        loaded.insert(thread.id)
        entries[thread.id] = []
        selectedID = thread.id
        return thread.id
    }

    /// Compacts a chat: the engine's own way if it has one, else Claude Code's /compact as a message.
    func compact(_ thread: String) async {
        if await backend.compact(thread) { return }
        _ = await send("/compact", images: [], to: thread)
    }

    /// Sends a message (to the open chat unless `thread` is given); while a turn is running the engine
    /// adds it to that turn. The message shows up immediately. Returns false if it couldn't be sent.
    @discardableResult
    func send(_ text: String, images: [URL], to thread: String? = nil) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !images.isEmpty else { return false }
        if let id = thread ?? selectedID { suggestions[id] = nil }
        // Another app holds this chat (resuming it here would quietly start a copy): go through its Remote Control page.
        // The Claude app's own chat, even with no process for it right now: through its Remote Control too
        // (the message waits there until the Claude app opens the chat again), never a second process here.
        var owner = (thread ?? selectedID).flatMap { elsewhere[$0] }
        if owner == nil, let id = thread ?? selectedID, !isRunning(id), info.id == "claude",
           let record = await Task.detached(operation: { ClaudeAppChats.record(for: id) }).value {
            owner = ChatElsewhere(status: "idle", bridge: record.bridge, host: record.host)
        }
        if let id = thread ?? selectedID, let chat = owner, !isRunning(id) {
            guard let bridge = chat.bridge else {
                appendError(id, "Not sent: this chat is open in the Claude app. Turn on Remote Control for it there to write from here.")
                return false
            }
            let local = ChatEntry(id: "rc-" + UUID().uuidString, kind: .user, text: trimmed, images: images, pending: true)
            upsert(id, local)
            do {
                _ = try await RemoteControlSender.shared.send(trimmed, images: images, bridge: bridge)
                // The chat's file brings the message back once the Claude app has taken it (upsert replaces this one).
                // Until then it stays, dimmed: before, it went away after 4 s, and a message the Claude app hadn't
                // taken (closed, or the chat not open there) looked as if it had never been sent (Dec 2026).
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(25))
                    guard let self, self.entries[id]?.contains(where: { $0.id == local.id }) == true else { return }
                    self.appendNotice(id, "Sent to the Claude app, but it hasn't taken it yet. If the Claude app is closed "
                                      + "or this chat isn't open there, it goes through once you open the chat in the Claude app.",
                                      about: local.id)
                }
                return true
            } catch {
                entries[id]?.removeAll { $0.id == local.id }
                appendError(id, "Not sent: \(error.localizedDescription)")
                return false
            }
        }
        let local = ChatEntry(id: "local-" + UUID().uuidString, kind: .user, text: trimmed, images: images, pending: true)
        if let id = thread ?? selectedID { upsert(id, local) }
        await connect()
        var threadID = thread ?? selectedID
        if threadID == nil, let folder = newChatFolder {
            threadID = await newChat(in: folder)
            if let threadID { upsert(threadID, local) }
        }
        guard let threadID else {
            lastError = "Choose a project folder for the new chat."
            onSendFailed?(nil, "Not sent: choose a project folder for the new chat first.")
            return false
        }
        do {
            let model = chatModels[threadID] ?? modelID
            // Haiku 4.5 and the like have no effort to set.
            let known = models.first { $0.id == model }
            let effort = known.map { m in self.effort.flatMap { m.efforts.contains($0) ? $0 : nil } } ?? self.effort
            try await backend.send(ChatMessage(text: trimmed, images: images, model: model, effort: effort, permission: permissionID),
                                   to: threadID)
            bump(threadID)
            if var fork = forks[threadID], fork.first == nil, !trimmed.isEmpty {
                fork.first = String((trimmed.split(separator: "\n").first.map(String.init) ?? trimmed).prefix(80))
                saveFork(threadID, fork)
            }
            if unnamedForks.remove(threadID) != nil, let title = threads.first(where: { $0.id == threadID })?.title {
                Task { await backend.rename(threadID, to: title) }
            }
            // Until the engine names the chat, show its first message instead of "New chat".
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

    /// Queues a message to send once the running turn finishes (sent right away if nothing runs).
    func queue(_ text: String, images: [URL]) async -> Bool {
        guard let thread = selectedID, isRunning(thread) else { return await send(text, images: images) }
        queued[thread, default: []].append(ChatQueued(text: text, images: images))
        return true
    }

    func unqueue(_ item: ChatQueued, in thread: String) {
        queued[thread]?.removeAll { $0.id == item.id }
    }

    /// Sends a queued message now: into the running turn, or as a new one.
    func sendNow(_ item: ChatQueued, in thread: String) {
        unqueue(item, in: thread)
        Task { await send(item.text, images: item.images, to: thread) }
    }

    /// A new chat that continues from this one, starting with this message; the original stays as it was.
    func fork(with text: String, images: [URL]) async -> Bool {
        guard let source = selectedID else { return await send(text, images: images) }
        guard let id = await fork(source) else { return false }
        return await send(text, images: images, to: id)
    }

    /// Whether this engine can fork chats (other agents have no such thing).
    var canFork: Bool { info.id == "claude" || info.id == "codex" }

    /// A copy of a chat (all it holds so far, or up to and including one answer), opened and ready to go its own
    /// way; the original stays as it was.
    @discardableResult
    func fork(_ source: String, through entry: String? = nil) async -> String? {
        await connect()
        guard var thread = await backend.fork(source, through: entry) else {
            appendError(source, entry == nil ? "Couldn't fork this chat." : "Couldn't fork from this message.")
            return nil
        }
        let original = threads.first { $0.id == source }?.title ?? thread.title
        thread.title = original.hasSuffix(ChatFork.suffix) ? original : original + ChatFork.suffix
        var link = ChatFork(parent: source, parentTitle: original, entry: entry)
        link.text = String((entries[source]?.last { $0.id == entry }?.text ?? "").prefix(200))
        saveFork(thread.id, link)
        threads.removeAll { $0.id == thread.id }
        threads.insert(thread, at: 0)
        newForks.insert(thread.id)
        unnamedForks.insert(thread.id)
        await backend.rename(thread.id, to: thread.title) // Claude's isn't saved yet: named after its first message
        await open(thread.id)
        if entry == nil, let last = entries[thread.id]?.last(where: { $0.kind == .agent }) { // all of the chat: up to its last answer
            link.entry = last.id
            link.text = String(last.text.prefix(200))
            saveFork(thread.id, link)
        }
        return thread.id
    }

    /// Which chat each fork came from, and where in it.
    private(set) var forks: [String: ChatFork] = [:]
    /// A chat to show at the answer a fork starts from (the transcript scrolls there, then clears it).
    var jump: ChatJump?

    struct ChatJump: Equatable { var chat: String; var fork: ChatFork }

    private func saveFork(_ id: String, _ fork: ChatFork?) {
        guard forks[id] != fork else { return }
        // A fork that's gone: the ones made from it belong to the chat it came from.
        if fork == nil, let gone = forks[id] {
            for (child, var link) in forks where link.parent == id {
                link.parent = gone.parent
                link.parentTitle = gone.parentTitle
                forks[child] = link
            }
        }
        forks[id] = fork
        UserDefaults.standard.set(try? JSONEncoder().encode(forks), forKey: key("Forks"))
    }

    /// A chat's name here: a fork that wasn't renamed goes by its first message, under the chat it came from.
    func name(of thread: ChatThread) -> String {
        guard let fork = forks[thread.id], thread.title.hasSuffix(ChatFork.suffix) else { return thread.title }
        return fork.first ?? String(thread.title.dropLast(ChatFork.suffix.count))
    }

    /// The forks made from a chat, oldest last.
    func branches(of chat: String) -> [ChatThread] { threads.filter { forks[$0.id]?.parent == chat } }

    /// Opens the chat a fork came from, at the answer they share.
    func openSource(of fork: ChatFork) async {
        jump = ChatJump(chat: fork.parent, fork: fork)
        await open(fork.parent)
    }

    /// Forks the engine doesn't list yet (Claude Code saves one with its first message): kept in the list till it does.
    @ObservationIgnored private var newForks: Set<String> = []
    /// Forks to name in the engine too, once their first message is on its way.
    @ObservationIgnored private var unnamedForks: Set<String> = []

    /// Picks an interrupted turn back up.
    func continueTurn() async {
        let last = entries[selectedID ?? ""]?.last { $0.kind == .user }?.text ?? ""
        let cyrillic = last.unicodeScalars.contains { (0x400...0x4FF).contains($0.value) }
        await send(cyrillic ? "Продолжай" : "Continue", images: [])
    }

    /// Files of a chat's project matching what's typed after "@".
    func findFiles(_ query: String, in folder: String) async -> [ChatFileMatch] {
        guard !folder.isEmpty else { return [] }
        return await backend.findFiles(query, in: folder)
    }

    func stop() async {
        guard let thread = selectedID, isRunning(thread) else { return }
        await backend.interrupt(thread)
    }

    func answer(_ approval: ChatApproval, _ answer: ChatAnswer, values: [String: String] = [:]) {
        backend.answer(approval, answer, values: values)
        approvals.removeAll { $0.id == approval.id }
    }

    func rename(_ thread: ChatThread, to name: String) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = threads.firstIndex(where: { $0.id == thread.id }) else { return }
        // Open in the Claude app right now: renaming from here would start a second copy of the chat.
        if elsewhere[thread.id] != nil {
            appendError(thread.id, "This chat is open in the Claude app: rename it there.")
            return
        }
        threads[i].title = name
        savePins(pins.map { var p = $0; if p.id == thread.id { p.title = name }; return p })
        await backend.rename(thread.id, to: name)
    }

    var canMoveFolder: Bool { backend.canMoveFolder }

    /// Chats whose folder is gone, with where it probably is now.
    private(set) var lostFolders: [String: LostFolder] = [:]

    /// The chat's folder is gone (renamed, moved, deleted): follow it if it's surely the same folder
    /// moved elsewhere; otherwise say so above the message box, with the likely new place to pick.
    func checkFolder(_ id: String) async {
        guard canMoveFolder, let cwd = threads.first(where: { $0.id == id })?.cwd, !cwd.isEmpty else { return }
        guard !FolderTracker.isFolder(cwd) else { lostFolders[id] = nil; return }
        guard lostFolders[id]?.old != cwd, elsewhere[id] == nil else { return }
        if info.id == "claude", await Task.detached(operation: { ClaudeAppChats.record(for: id) != nil }).value { return } // the Claude app's own
        let transcript = backend.transcript(id)
        let (sure, likely) = await Task.detached(priority: .userInitiated) {
            let sure = FolderTracker.follow(cwd)
            return (sure, sure ?? FolderTracker.guess(cwd, transcript: transcript))
        }.value
        if let sure, await moveFolder(id, to: URL(fileURLWithPath: sure), ask: false) == nil,
           FolderTracker.isFolder(threads.first(where: { $0.id == id })?.cwd ?? "") {
            lostFolders[id] = nil
            return
        }
        lostFolders[id] = LostFolder(old: cwd, likely: likely)
    }

    /// Moves a chat to another folder. Claude Code asks first about a folder it hasn't worked in
    /// (`ask: false`: leave it as it was then). Returns an error to show, or nil.
    func moveFolder(_ id: String, to folder: URL, ask: Bool = true) async -> String? {
        let ownedByApp = info.id == "claude" ? await Task.detached(operation: { ClaudeAppChats.record(for: id) != nil }).value : false
        if elsewhere[id] != nil || ownedByApp { return "This chat belongs to the Claude app: change its folder there." }
        var result = await backend.moveFolder(id, to: folder, trusted: false)
        if case .needsTrust(let dir) = result {
            guard ask else { return "Needs your OK to work in \((dir as NSString).lastPathComponent)." }
            let alert = NSAlert()
            alert.messageText = "Let \(info.name) work in “\((dir as NSString).lastPathComponent)”?"
            alert.informativeText = "\((dir as NSString).abbreviatingWithTildeInPath)\n\n\(info.name) hasn't worked in this folder before. It will be able to read and change the files in it, and run commands there."
            alert.addButton(withTitle: "Trust and Move")
            alert.addButton(withTitle: "Cancel")
            alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1) // above the island
            NSApp.activate()
            guard alert.runModal() == .alertFirstButtonReturn else { return nil }
            result = await backend.moveFolder(id, to: URL(fileURLWithPath: dir), trusted: true)
        }
        switch result {
        case .moved(let path):
            if let i = threads.firstIndex(where: { $0.id == id }) {
                threads[i].cwd = path
            }
            lostFolders[id] = nil
            Task.detached(priority: .utility) { FolderTracker.remember([path]) }
            return nil
        case .needsTrust: return "Claude Code still didn't trust the folder."
        case .failed(let message): return message
        }
    }

    func delete(_ thread: ChatThread) async {
        await backend.delete(thread.id)
        threads.removeAll { $0.id == thread.id }
        newForks.remove(thread.id)
        unnamedForks.remove(thread.id)
        saveFork(thread.id, nil)
        savePins(pins.filter { $0.id != thread.id }) // from every group
        entries[thread.id] = nil
        if selectedID == thread.id { selectedID = threads.first?.id }
    }

    private func saveDrafts() {
        draftTask?.cancel()
        draftTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, !Task.isCancelled else { return }
            UserDefaults.standard.set(self.drafts.filter { !$0.value.isEmpty }, forKey: self.key("Drafts"))
        }
    }

    // MARK: - Reported by the engine

    /// The engine process ended: nothing is running or waiting any more.
    func backendStopped() {
        isConnected = false
        loaded.removeAll()
        activeTurns.removeAll()
        turnStarted.removeAll()
        plans.removeAll()
        thinking.removeAll()
        flushText()
        approvals.removeAll()
        onBusyChanged?(false)
    }

    func setAccount(_ account: ChatAccount?) {
        self.account = account
        if account == nil {
            limits = []
            limitGroups = []
            resetCredits = []
            resetCreditCount = 0
        }
    }

    /// The main bucket's windows (live updates); the detailed view follows.
    func setLimits(_ limits: [ChatLimit], group: String, reached: Bool) {
        self.limits = limits
        scheduleLimitsRefresh()
        if let i = limitGroups.firstIndex(where: { $0.id == group }) {
            limitGroups[i].limits = limits
            limitGroups[i].reached = reached
        }
    }

    private var limitsRefresh: Task<Void, Never>?
    /// When a window resets, the rings redraw and the engine is asked for fresh numbers.
    private func scheduleLimitsRefresh() {
        limitsRefresh?.cancel()
        guard let next = limits.compactMap(\.resetsAt).filter({ $0 > Date() }).min() else { return }
        limitsRefresh = Task { [weak self] in
            try? await Task.sleep(for: .seconds(next.timeIntervalSinceNow + 5))
            guard !Task.isCancelled, let self else { return }
            self.limits = self.limits // redraw: the reset window now reads 0% used
            await self.refreshAccount()
        }
    }

    /// The full usage picture for "See all limits".
    func setUsage(groups: [ChatLimitGroup], creditBalance: String?, resetCredits: [ChatResetCredit], resetCreditCount: Int) {
        limitGroups = groups
        self.creditBalance = creditBalance
        self.resetCredits = resetCredits
        self.resetCreditCount = resetCreditCount
        limitsUpdated = Date()
    }

    func signInFinished(error: String?) {
        signingIn = false
        if let error { lastError = error }
    }

    func setThreadTitle(_ thread: String, _ title: String) {
        if let i = threads.firstIndex(where: { $0.id == thread }) { threads[i].title = title }
    }

    func setPlan(_ thread: String, _ steps: [ChatPlanStep]?) { plans[thread] = steps }

    func setThinking(_ thread: String, _ headline: String?) {
        if thinking[thread] != headline { thinking[thread] = headline }
    }

    func setTokenUsage(_ thread: String, _ usage: ChatTokenUsage) { tokenUsage[thread] = usage }

    func entryIDs(_ thread: String) -> Set<String> { Set((entries[thread] ?? []).map(\.id)) }

    /// A chat's history (or part of it) arrived. Entries already on screen that aren't in it stay,
    /// except those listed in `replacing` (shown before this load and now superseded).
    func showHistory(_ thread: String, _ list: [ChatEntry], replacing: Set<String> = []) {
        let ids = Set(list.map(\.id))
        let written = list.filter { $0.kind == .user }.suffix(20).map(\.text)
        entries[thread] = list + (entries[thread] ?? []).filter { e in
            guard !ids.contains(e.id), !replacing.contains(e.id) else { return false }
            // A message sent through the Claude app that its file now has: shown once.
            if e.pending, e.id.hasPrefix("rc-"), written.contains(where: { Self.sameText(e.text, $0) }) { return false }
            return true
        }
    }

    /// The history's messages are on screen; the rest may still be loading.
    func historyShown(_ thread: String) { loading.remove(thread) }

    func addApproval(_ approval: ChatApproval) {
        approvals.append(approval)
        onNeedsUser?(approval, threads.first { $0.id == approval.threadID })
    }

    func removeApprovals(where match: (ChatApproval) -> Bool) { approvals.removeAll(where: match) }

    /// A turn ended: report it, send the next queued message (unless it was stopped on purpose),
    /// and show an error or the "stopped" mark.
    func turnEnded(_ thread: String, turn: String?, interrupted: Bool, error: String?) {
        flushText()
        let wasRunning = isRunning(thread)
        setActive(thread, nil)
        let next = interrupted || error != nil ? nil : queued[thread]?.first
        if wasRunning, let t = threads.first(where: { $0.id == thread }) {
            if next != nil {
                onQueueSent?(thread) // not finished: your queued message goes on with it (quietly)
            } else {
                unseenFinished = t
                markDone(thread)
                onTurnFinished?(t)
            }
        }
        approvals.removeAll { $0.threadID == thread }
        if let next { sendNow(next, in: thread) }
        if let error { appendError(thread, error) } else if interrupted { upsert(thread, Self.stopped(turn)) }
        bump(thread)
    }

    nonisolated static func stopped(_ turn: String?) -> ChatEntry {
        ChatEntry(id: "stopped-" + (turn ?? UUID().uuidString), kind: .stopped, text: "")
    }

    /// Replies stream many tiny pieces a second; show them in ~30 updates a second instead.
    func buffer(_ text: String, item: String, thread: String, output: Bool = false) {
        if let last = pendingText[thread]?.indices.last, pendingText[thread]?[last].item == item {
            pendingText[thread]?[last].text += text
        } else {
            pendingText[thread, default: []].append((item, text, output))
        }
        guard flushTask == nil else { return }
        // Each update lays the whole growing answer out again: a long one updates less often.
        let long = (entries[thread]?.last { $0.id == item }?.text.utf8.count ?? 0) > 2500
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(long ? 100 : 33))
            self?.flushText()
        }
    }

    func flushText() {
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
                    list.append(ChatEntry(id: piece.item, kind: .agent, text: piece.text, date: Date()))
                }
            }
            entries[thread] = list
        }
    }

    /// A turn started (`turn` given) or ended (nil).
    func setActive(_ thread: String, _ turn: String?) {
        if turn == nil { turnStarted[thread] = nil; thinking[thread] = nil } // the task list stays, checked off else if turnStarted[thread] == nil { turnStarted[thread] = Date() }
        let wasBusy = isBusy
        if let turn { activeTurns[thread] = turn } else { activeTurns[thread] = nil }
        if wasBusy != isBusy { onBusyChanged?(isBusy) }
    }

    func upsert(_ thread: String, _ entry: ChatEntry) {
        flushText() // keep the order: text streamed before this item comes first
        var list = entries[thread] ?? []
        if let i = list.firstIndex(where: { $0.id == entry.id }) {
            // Keep streamed text if the final item came without it.
            var e = entry
            if e.kind == .agent, e.text.isEmpty { e.text = list[i].text }
            if e.kind == .command, e.detail.isEmpty { e.detail = list[i].detail }
            if e.date == nil { e.date = list[i].date }
            list[i] = e
        } else if entry.kind == .user, !entry.pending,
                  // The newest copy: the same message sent again (e.g. after turning Remote Control on) is the one that went.
                  let i = list.lastIndex(where: { $0.pending && $0.text == entry.text })
                    ?? list.lastIndex(where: { $0.pending && $0.id.hasPrefix("rc-")
                        && Self.sameText($0.text, entry.text) }) {
            // The engine confirmed the message already on screen: keep its place.
            var e = entry
            if e.images.isEmpty { e.images = list[i].images }
            if e.date == nil { e.date = list[i].date }
            let replaced = list[i].id
            list[i] = e
            // Earlier copies of it that never went (and their notices): one message, shown once.
            let stale = Set(list.filter { $0.pending && $0.id.hasPrefix("rc-") && Self.sameText($0.text, entry.text) }.map(\.id) + [replaced])
            list.removeAll { ($0.pending && stale.contains($0.id)) || ($0.id.hasPrefix("note-") && stale.contains(String($0.id.dropFirst(5)))) }
        } else {
            var e = entry
            if e.date == nil, [.user, .agent, .plan].contains(e.kind) { e.date = Date() } // live: written now
            list.append(e)
        }
        entries[thread] = list
    }

    /// The same message, give or take spacing (the Claude app may write it back a little differently).
    nonisolated static func sameText(_ a: String, _ b: String) -> Bool {
        func norm(_ s: String) -> String { s.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let x = norm(a), y = norm(b)
        return x == y || (!x.isEmpty && (y.hasPrefix(x) || y.hasSuffix(x)))
    }

    func appendError(_ thread: String, _ message: String) {
        flushText()
        entries[thread, default: []].append(ChatEntry(id: UUID().uuidString, kind: .error, text: message))
        // A message that didn't go out: also said in the notch (and a notification), you may not be looking at this chat.
        if message.hasPrefix("Not sent") || message.hasPrefix("Sent to the Claude app") {
            onSendFailed?(threads.first { $0.id == thread }, message)
        }
    }

    /// Something to know about a message, not a failure (shown like an error, in the chat).
    /// `about`: the message it's about; the notice goes when that message arrives.
    func appendNotice(_ thread: String, _ message: String, about: String) {
        flushText()
        entries[thread, default: []].append(ChatEntry(id: "note-" + about, kind: .error, text: message))
        onSendFailed?(threads.first { $0.id == thread }, message)
    }

    func bump(_ thread: String) {
        guard let i = threads.firstIndex(where: { $0.id == thread }) else { return }
        threads[i].updatedAt = Date()
        threads.sort { $0.updatedAt > $1.updatedAt }
    }

    // MARK: - Self-check

    /// For the self-check: an event as if the engine had sent it (Codex only).
    func simulate(_ method: String, _ params: [String: Any]) { (backend as? CodexBackend)?.handle(method, params) }
    func simulateRequest(_ id: Int, _ method: String, _ params: [String: Any]) {
        (backend as? CodexBackend)?.handleRequest(.int(id), method, params)
    }
    func simulateChat(_ id: String) {
        threads = [ChatThread(id: id, title: id, cwd: "", updatedAt: Date())]
        selectedID = id
    }

    /// Self-check: these chats exist (none open).
    func simulateChats(_ ids: [String]) {
        threads = ids.map { ChatThread(id: $0, title: $0, cwd: "", updatedAt: Date()) }
        selectedID = nil
    }
}
