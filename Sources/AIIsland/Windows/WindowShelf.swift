import AppKit
import Observation

/// A window living in the island.
@Observable
final class WindowTab: Identifiable {
    let id = UUID()
    let window: AXWindow
    let windowID: CGWindowID?
    let appName: String
    let bundleID: String?
    let icon: NSImage
    /// Where the window was before it was added, so it can be put back.
    let originalFrame: CGRect
    /// The window's own title bar (with the traffic lights) — hidden under the island's header.
    let titleBarHeight: CGFloat
    /// Last still image of the window (for smooth animations).
    var snapshot: NSImage?
    /// Island body size that fits this window when the app limits its window size (e.g. a maximum width).
    var fittedBodySize: CGSize?

    init(window: AXWindow, windowID: CGWindowID?, originalFrame: CGRect) {
        self.window = window
        self.windowID = windowID
        self.originalFrame = originalFrame
        titleBarHeight = window.titleBarHeight
        let app = window.app
        appName = app?.localizedName ?? "App"
        bundleID = app?.bundleIdentifier
        icon = app?.icon ?? NSWorkspace.shared.icon(for: .application)
    }
}

/// The island's tabs: windows of other apps that were dragged onto the notch.
/// Hidden windows are parked in the bottom-right corner of the main display (a window can't be moved
/// fully off-screen; this is the standard approach of macOS window managers), not minimized or closed.
@Observable
final class WindowShelf {
    private(set) var tabs: [WindowTab] = []
    var selectedID: UUID?

    var selected: WindowTab? { tabs.first { $0.id == selectedID } ?? tabs.first }

    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init() {
        // Drop tabs whose app quit.
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated { self?.removeTabs { $0.window.pid == pid } }
        })
    }

    /// Adds a window (dragged to the notch). Returns the new tab.
    @discardableResult
    func adopt(_ window: AXWindow, originalFrame: CGRect) -> WindowTab? {
        if let existing = tabs.first(where: { CFEqual($0.window.element, window.element) }) {
            selectedID = existing.id
            return existing
        }
        let tab = WindowTab(window: window, windowID: window.findWindowID(), originalFrame: originalFrame)
        tabs.append(tab)
        selectedID = tab.id
        park(tab)
        persist()
        return tab
    }

    /// Puts the window back where it was and removes the tab.
    func release(_ tab: WindowTab) {
        if tab.window.isAlive {
            tab.window.setFrame(tab.originalFrame)
            tab.window.raise()
        }
        removeTabs { $0.id == tab.id }
    }

    func releaseAll() {
        for tab in tabs { release(tab) }
    }

    /// Moves the window into the island's content area (global top-left coordinates).
    func show(_ tab: WindowTab, in rect: CGRect) {
        guard tab.window.isAlive else { return removeTabs { $0.id == tab.id } }
        if tab.window.isMinimized { tab.window.isMinimized = false }
        tab.window.setFrame(rect)
        tab.window.raise()
    }

    /// Hides the window again (parks it in the corner).
    func park(_ tab: WindowTab) {
        guard tab.window.isAlive else { return }
        tab.window.setPosition(Self.parkingPoint)
    }

    /// Refreshes a tab's still image.
    func updateSnapshot(_ tab: WindowTab) async {
        guard let id = tab.windowID, let image = await WindowSnapshot.capture(id) else { return }
        tab.snapshot = image
    }

    func cleanUpDeadTabs() {
        removeTabs { !$0.window.isAlive }
    }

    private func removeTabs(where predicate: (WindowTab) -> Bool) {
        tabs.removeAll(where: predicate)
        if selected == nil || !tabs.contains(where: { $0.id == selectedID }) { selectedID = tabs.first?.id }
        persist()
    }

    // MARK: - Parking & recovery

    /// Bottom-right corner of the main display, in global top-left coordinates.
    static var parkingPoint: CGPoint {
        let f = NSScreen.screens.first?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return CGPoint(x: f.maxX - 1, y: f.height - 1)
    }

    private struct Parked: Codable { var pid: Int32; var frame: CGRect }

    /// Remembers what's parked, so a crash or forced quit can't leave windows stuck in the corner.
    private func persist() {
        let parked = tabs.map { Parked(pid: $0.window.pid, frame: $0.originalFrame) }
        UserDefaults.standard.set(try? JSONEncoder().encode(parked), forKey: "parkedWindows")
    }

    /// On launch: windows left in the corner by a previous run go back to where they were.
    static func recoverParkedWindows() {
        guard let data = UserDefaults.standard.data(forKey: "parkedWindows"),
              let parked = try? JSONDecoder().decode([Parked].self, from: data), !parked.isEmpty else { return }
        let corner = parkingPoint
        for (pid, entries) in Dictionary(grouping: parked, by: \.pid) where NSRunningApplication(processIdentifier: pid) != nil {
            let stuck = AXWindow.windows(of: pid).filter { w in
                guard let f = w.frame else { return false }
                return abs(f.minX - corner.x) < 4 && abs(f.minY - corner.y) < 4
            }
            for (window, entry) in zip(stuck, entries) { window.setFrame(entry.frame) }
        }
        UserDefaults.standard.removeObject(forKey: "parkedWindows")
    }
}
