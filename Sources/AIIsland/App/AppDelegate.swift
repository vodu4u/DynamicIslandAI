import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings = AppSettings.shared
    private let activity = DesktopActivity()
    private lazy var settingsWindow = SettingsWindowController(settings: settings)
    private var island: IslandController?
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        WindowShelf.recoverParkedWindows() // windows a previous run left in the corner go back
        activity.start()
        let island = IslandController(activity: activity, settings: settings)
        island.onOpenSettings = { [weak self] in self?.settingsWindow.show() }
        island.start()
        self.island = island
        NotificationCenter.default.addObserver(forName: .previewIslandAnimation, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.island?.previewAnimations() }
        }
        NotificationCenter.default.addObserver(forName: .releaseAllIslandWindows, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseAll() }
        }

        updateStatusItem()
        settings.addListener { [weak self] in self?.updateStatusItem() }
        if CommandLine.arguments.contains("--open") { // handy for testing (delayed so the animation is visible)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.openIsland() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        island?.releaseAllWindows() // never leave other apps' windows parked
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
        menu.addItem(NSMenuItem(title: "Put All Windows Back", action: #selector(releaseAll), keyEquivalent: ""))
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
    @objc private func releaseAll() { island?.collapse(); island?.releaseAllWindows() }
}
