import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings = AppSettings.shared
    private let activity = DesktopActivity()
    private let webActivity = WebActivity()
    private let codex = ChatStore(backend: CodexBackend())
    private let claude = ChatStore(backend: ClaudeBackend())
    private lazy var settingsWindow = SettingsWindowController(settings: settings, codex: codex, claude: claude)
    private var island: IslandController?
    private var statusItem: NSStatusItem?
    /// Keeps App Nap from delaying hover and open/close timing (the Mac can still sleep).
    private let noAppNap = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                                 reason: "Responds to hovering the notch")

    func applicationDidFinishLaunching(_ notification: Notification) {
        BackgroundCursor.enable()
        SpinWatch.shared.start()
        activity.onStatuses = { [weak claude] in claude?.setElsewhere($0) }
        activity.start()
        RemoteWebViewPool.shared.activity = webActivity
        codex.onBusyChanged = { [weak self] busy in self?.webActivity.update(tab: WebTab.codex.id, busy: busy) }
        claude.onBusyChanged = { [weak self] busy in self?.webActivity.update(tab: WebTab.claude.id, busy: busy) }
        AgentStores.shared.onBusyChanged = { [weak self] tab, busy in self?.webActivity.update(tab: tab, busy: busy) }
        let island = IslandController(activity: activity, web: webActivity, codex: codex, claude: claude, settings: settings)
        SignInPrompt.shared.reveal = { [weak island] in island?.expand(focusComposer: false) }
        island.onOpenSettings = { [weak self] in self?.settingsWindow.show() }
        NotificationCenter.default.addObserver(forName: .aiislandOpenSettings, object: nil, queue: .main) { [weak self] note in
            let page = note.object as? Int
            MainActor.assumeIsolated { self?.settingsWindow.show(page: page) }
        }
        island.start()
        self.island = island
        wireCompletions(island)
        NotificationCenter.default.addObserver(forName: .previewFinishFeedback, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.island?.playFinishFeedback(preview: true) }
        }
        NotificationCenter.default.addObserver(forName: .previewIslandAnimation, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.island?.previewAnimations() }
        }

        Updater.shared.onChange = { [weak self] in self?.updateStatusItem() }
        Updater.shared.start(settings: settings)
        updateStatusItem()
        settings.addListener { [weak self] in self?.updateStatusItem() }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-tabs"), i + 1 < CommandLine.arguments.count {
            Task { await Diagnostics.tabs(island: island, settings: settings, log: CommandLine.arguments[i + 1]); exit(0) }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--settings"), i + 1 < CommandLine.arguments.count, let page = Int(CommandLine.arguments[i + 1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.settingsWindow.show(page: page) } // self-check: a settings page
        }
        if CommandLine.arguments.contains("--try-finish") { // self-check: the "done" feedback a few seconds after launch
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.island?.playFinishFeedback(preview: true) }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--try-chat"), i + 3 < CommandLine.arguments.count {
            // Self-check: a message in a new chat (engine "claude"/"codex", folder, text), as if typed.
            let args = CommandLine.arguments
            let store = args[i + 1] == "codex" ? codex : claude
            Task {
                try? await Task.sleep(for: .seconds(3))
                guard await store.newChat(in: URL(fileURLWithPath: args[i + 2])) != nil else { return }
                await store.send(args[i + 3], images: [])
            }
        }
        if CommandLine.arguments.contains("--open") { // handy for testing (delayed so the animation is visible)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.openIsland() }
        }
    }

    /// "Finished" notifications (when enabled and the island is closed); clicking one opens that chat.
    private func wireCompletions(_ island: IslandController) {
        let notifier = Notifier.shared
        notifier.start()
        notifier.open = { [weak island] target in island?.open(target) }
        let settings = self.settings
        let shouldNotify = { [weak island] in settings.notifyWhenDone && island?.model.isExpanded == false }
        let claudeOn = { settings.claudeStatus && settings.isEnabled(.claude) }
        activity.onCompleted = { [weak island] title, bridge in
            if claudeOn() {
                island?.playFinishFeedback(finished: IslandIndicator(kind: .completed, title: title, target: .claude(bridgeSessionID: bridge)))
                self.webActivity.markDone(WebTab.claude.id)
            }
            if shouldNotify(), settings.claudeStatus, settings.isEnabled(.claude) { notifier.post(source: "Claude", title: title, target: .claude(bridgeSessionID: bridge)) }
        }
        codex.onTurnFinished = { [weak island] thread in
            island?.playFinishFeedback(finished: IslandIndicator(kind: .completed, source: WebTab.codex.id, title: thread.title, target: .codex(threadID: thread.id)))
            if shouldNotify() { notifier.post(source: "Codex", title: thread.title, target: .codex(threadID: thread.id)) }
        }
        claude.onTurnFinished = { [weak island] thread in
            island?.playFinishFeedback(finished: IslandIndicator(kind: .completed, source: WebTab.claude.id, title: thread.title,
                                                                 target: .claudeCode(threadID: thread.id)))
            if shouldNotify() { notifier.post(source: "Claude", title: thread.title, target: .claudeCode(threadID: thread.id)) }
        }
        // A queued message went out as the answer before it ended: a quiet light, no sound, no notification.
        codex.onQueueSent = { [weak island] _ in island?.playQueueFeedback() }
        claude.onQueueSent = { [weak island] _ in island?.playQueueFeedback() }
        // A message that didn't go out: the notch shows that chat for a moment (no sound), and a notification if wanted.
        for (store, name, tab) in [(claude, "Claude", WebTab.claude.id), (codex, "Codex", WebTab.codex.id)] {
            store.onSendFailed = { [weak island] thread, message in
                let target: IslandTarget = name == "Claude" ? .claudeCode(threadID: thread?.id ?? "") : .codex(threadID: thread?.id ?? "")
                island?.flashAttention(IslandIndicator(kind: .attention, source: tab, title: thread?.title ?? "Message not sent", target: target))
                if shouldNotify() { notifier.post(source: name, title: (thread.map { "\($0.title): " } ?? "") + message, target: target, waiting: true) }
            }
        }
        claude.onNeedsUser = { approval, thread in
            if shouldNotify() {
                notifier.post(source: "Claude", title: thread.map { "\($0.title): \(approval.title)" } ?? approval.title,
                              target: .claudeCode(threadID: approval.threadID), waiting: true)
            }
        }
        activity.onWaiting = { chat in
            if shouldNotify(), settings.claudeStatus, settings.isEnabled(.claude) {
                let what = chat.reason == "input needed" ? "a question for you" : "needs your permission"
                notifier.post(source: "Claude", title: chat.title.map { "\($0): \(what)" }, target: .claude(bridgeSessionID: chat.bridgeSessionID), waiting: true)
            }
        }
        codex.onNeedsUser = { approval, thread in
            if shouldNotify() {
                notifier.post(source: "Codex", title: thread.map { "\($0.title): \(approval.title)" } ?? approval.title,
                              target: .codex(threadID: approval.threadID), waiting: true)
            }
        }
        webActivity.onDone = { tab in
            // Claude and Codex report through their own sources (with the chat's name).
            guard tab != WebTab.claude.id, tab != WebTab.codex.id,
                  let t = settings.visibleTabs.first(where: { $0.id == tab }) else { return }
            island.playFinishFeedback(finished: IslandIndicator(kind: .completed, source: tab, target: .tab(tab)))
            guard shouldNotify() else { return }
            notifier.post(source: t.title, title: nil, target: .tab(tab))
        }
    }

    /// Codex runs inside AI Island: quitting stops its work, so ask first (not on logout or restart).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let whyQuit = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))
        guard codex.isBusy || claude.isBusy || AgentStores.shared.isBusy, whyQuit == nil else { return .terminateNow }
        let alert = NSAlert()
        let busy = [codex.isBusy ? "Codex" : nil, claude.isBusy ? "Claude" : nil, AgentStores.shared.isBusy ? "An agent" : nil].compactMap { $0 }
        alert.messageText = busy.count > 1 ? "\(busy.dropLast().joined(separator: ", ")) and \(busy.last!) are still working" : "\(busy[0]) is still working"
        alert.informativeText = "Quitting AI Island stops it. You can continue the chat later."
        alert.addButton(withTitle: "Keep Working")
        alert.addButton(withTitle: "Quit Anyway").hasDestructiveAction = true
        alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) { AppLifecycle.willTerminate() }

    // MARK: - Menu bar

    private func updateStatusItem() {
        if settings.showMenuBarIcon, statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = Self.menuBarIcon
            item.menu = makeMenu()
            statusItem = item
        } else if !settings.showMenuBarIcon, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
        if let update = statusItem?.menu?.item(withTag: 2) {
            update.isHidden = Updater.shared.available == nil
            update.title = "Update to \(Updater.shared.available ?? "")…"
        }
        statusItem?.menu?.item(withTag: 1)?.title = settings.hotKey.map { "Open Island (\($0.displayString))" } ?? "Open Island"
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        let open = NSMenuItem(title: "Open Island", action: #selector(openIsland), keyEquivalent: "")
        open.tag = 1
        menu.addItem(open)
        menu.addItem(.separator())
        let update = NSMenuItem(title: "", action: #selector(openUpdate), keyEquivalent: "")
        update.tag = 2
        update.isHidden = true
        menu.addItem(update)
        menu.addItem(NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Relaunch", action: #selector(relaunch), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Quit AI Island", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        for item in menu.items where item.action != #selector(NSApplication.terminate(_:)) { item.target = self }
        return menu
    }

    /// Template image (adapts to light/dark menu bars): the island pill with a status dot cut out.
    private static let menuBarIcon: NSImage = {
        let image = NSImage(size: NSSize(width: 20, height: 16), flipped: false) { rect in
            let pill = NSRect(x: 1.5, y: 4.5, width: 17, height: 7)
            let path = NSBezierPath(roundedRect: pill, xRadius: 3.5, yRadius: 3.5)
            path.append(NSBezierPath(ovalIn: NSRect(x: pill.maxX - 5.6, y: pill.midY - 1.6, width: 3.2, height: 3.2)))
            path.windingRule = .evenOdd
            NSColor.black.setFill()
            path.fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "AI Island"
        return image
    }()

    @objc private func openIsland() { island?.expand(focusComposer: true); island?.model.isPinned = true }
    @objc private func openUpdate() { Updater.shared.openPage() }
    @objc private func openSettings() { settingsWindow.show() }
    @objc private func relaunch() { AppLifecycle.relaunch() }
}
