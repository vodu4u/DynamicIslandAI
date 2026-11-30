import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings = AppSettings.shared
    private let activity = DesktopActivity()
    private let webActivity = WebActivity()
    private let codex = CodexStore()
    private lazy var settingsWindow = SettingsWindowController(settings: settings)
    private var island: IslandController?
    private var statusItem: NSStatusItem?
    /// Keeps App Nap from delaying hover and open/close timing (the Mac can still sleep).
    private let noAppNap = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                                 reason: "Responds to hovering the notch")

    func applicationDidFinishLaunching(_ notification: Notification) {
        BackgroundCursor.enable()
        activity.start()
        RemoteWebViewPool.shared.activity = webActivity
        codex.onBusyChanged = { [weak self] busy in self?.webActivity.update(tab: WebTab.codex.id, busy: busy) }
        let island = IslandController(activity: activity, web: webActivity, codex: codex, settings: settings)
        island.onOpenSettings = { [weak self] in self?.settingsWindow.show() }
        island.start()
        self.island = island
        wireCompletions(island)
        NotificationCenter.default.addObserver(forName: .previewIslandAnimation, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.island?.previewAnimations() }
        }

        updateStatusItem()
        settings.addListener { [weak self] in self?.updateStatusItem() }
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
        activity.onCompleted = { title, bridge in
            if shouldNotify() { notifier.post(source: "Claude", title: title, target: .claude(bridgeSessionID: bridge)) }
        }
        codex.onTurnFinished = { thread in
            if shouldNotify() { notifier.post(source: "Codex", title: thread.title, target: .codex(threadID: thread.id)) }
        }
        webActivity.onDone = { tab in
            // Claude and Codex report through their own sources (with the chat's name).
            guard tab != WebTab.claude.id, tab != WebTab.codex.id, shouldNotify(),
                  let t = settings.visibleTabs.first(where: { $0.id == tab }) else { return }
            notifier.post(source: t.title, title: nil, target: .tab(tab))
        }
    }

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
        statusItem?.menu?.item(withTag: 1)?.title = "Open Island (\(settings.hotKey.displayString))"
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        let open = NSMenuItem(title: "Open Island", action: #selector(openIsland), keyEquivalent: "")
        open.tag = 1
        menu.addItem(open)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(.separator())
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
    @objc private func openSettings() { settingsWindow.show() }
}
