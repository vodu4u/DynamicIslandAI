import AppKit
import Observation

struct HotKeySpec: Codable, Equatable {
    var keyCode: UInt32
    /// NSEvent.ModifierFlags raw value (command/option/control/shift only).
    var modifiers: UInt

    static let `default` = HotKeySpec(keyCode: 34 /* I */, modifiers: NSEvent.ModifierFlags([.control, .option]).rawValue)

    var displayString: String {
        let flags = NSEvent.ModifierFlags(rawValue: modifiers)
        var s = ""
        if flags.contains(.control) { s += "⌃" }
        if flags.contains(.option) { s += "⌥" }
        if flags.contains(.shift) { s += "⇧" }
        if flags.contains(.command) { s += "⌘" }
        return s + KeyNames.name(for: keyCode)
    }
}

enum KeyNames {
    static func name(for keyCode: UInt32) -> String {
        let map: [UInt32: String] = [
            0: "A", 11: "B", 8: "C", 2: "D", 14: "E", 3: "F", 5: "G", 4: "H", 34: "I", 38: "J", 40: "K", 37: "L",
            46: "M", 45: "N", 31: "O", 35: "P", 12: "Q", 15: "R", 1: "S", 17: "T", 32: "U", 9: "V", 13: "W",
            7: "X", 16: "Y", 6: "Z", 49: "Space", 36: "↩", 50: "`", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5",
            22: "6", 26: "7", 28: "8", 25: "9", 29: "0", 122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5",
            97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        ]
        return map[keyCode] ?? "#\(keyCode)"
    }
}

/// All user preferences, stored in UserDefaults and applied live.
@Observable
final class AppSettings {
    static let shared = AppSettings()

    @ObservationIgnored private let d = UserDefaults.standard
    @ObservationIgnored private var listeners: [() -> Void] = []

    func addListener(_ l: @escaping () -> Void) { listeners.append(l) }
    private func changed() { listeners.forEach { $0() } }

    // General
    var launchAtLogin: Bool { didSet { d.set(launchAtLogin, forKey: "launchAtLogin"); changed() } }
    var showMenuBarIcon: Bool { didSet { d.set(showMenuBarIcon, forKey: "showMenuBarIcon"); changed() } }
    var openOnHover: Bool { didSet { d.set(openOnHover, forKey: "openOnHover"); changed() } }
    var activationDelayMs: Double { didSet { d.set(activationDelayMs, forKey: "activationDelayMs"); changed() } }
    var closingDelayMs: Double { didSet { d.set(closingDelayMs, forKey: "closingDelayMs"); changed() } }
    var hotKey: HotKeySpec { didSet { d.set(try? JSONEncoder().encode(hotKey), forKey: "hotKey"); changed() } }
    var showInFullscreen: Bool { didSet { d.set(showInFullscreen, forKey: "showInFullscreen"); changed() } }
    var showInScreenshots: Bool { didSet { d.set(showInScreenshots, forKey: "showInScreenshots"); changed() } }
    var selectedWebAppRaw: String { didSet { d.set(selectedWebAppRaw, forKey: "selectedWebApp"); changed() } }
    var hiddenWebAppsRaw: [String] { didSet { d.set(hiddenWebAppsRaw, forKey: "hiddenWebApps"); changed() } }

    /// Web tabs the user added (e.g. Discord), after the built-in Claude Code and ChatGPT.
    var customTabs: [WebTab] { didSet { d.set(try? JSONEncoder().encode(customTabs), forKey: "customTabs"); changed() } }
    /// Bumped when a downloaded tab icon arrives, so the tab bar redraws (not persisted).
    var iconsVersion = 0

    var visibleTabs: [WebTab] {
        WebTab.builtIns.filter { !hiddenWebAppsRaw.contains($0.id) } + customTabs
    }

    var selectedTab: WebTab {
        get {
            // Older versions stored "claudeCode"/"chatGPT"/"codex".
            let id = ["claudeCode": "claude", "chatGPT": "codex", "chatgpt": "codex"][selectedWebAppRaw] ?? selectedWebAppRaw
            return visibleTabs.first { $0.id == id } ?? visibleTabs.first ?? .claude
        }
        set { selectedWebAppRaw = newValue.id }
    }

    func addCustomTab(_ tab: WebTab) {
        customTabs.append(tab)
        selectedTab = tab
    }

    func removeCustomTab(_ tab: WebTab) {
        customTabs.removeAll { $0.id == tab.id }
        TabIcons.remove(tab)
        if selectedWebAppRaw == tab.id { selectedTab = .claude }
    }

    // Appearance
    var panelWidth: Double { didSet { d.set(panelWidth, forKey: "panelWidth"); changed() } }
    var panelHeight: Double { didSet { d.set(panelHeight, forKey: "panelHeight"); changed() } }
    var animationSpeed: Double { didSet { d.set(animationSpeed, forKey: "animationSpeed"); changed() } }
    var cornerRadius: Double { didSet { d.set(cornerRadius, forKey: "cornerRadius"); changed() } }
    var liquidGlass: Bool { didSet { d.set(liquidGlass, forKey: "liquidGlass"); changed() } }
    var openAnimationRaw: String { didSet { d.set(openAnimationRaw, forKey: "openAnimation"); changed() } }
    var closeAnimationRaw: String { didSet { d.set(closeAnimationRaw, forKey: "closeAnimation"); changed() } }
    var openAnimation: IslandAnimation {
        get { IslandAnimation(rawValue: openAnimationRaw) ?? .island }
        set { openAnimationRaw = newValue.rawValue }
    }
    var closeAnimation: IslandAnimation {
        get { IslandAnimation(rawValue: closeAnimationRaw) ?? .island }
        set { closeAnimationRaw = newValue.rawValue }
    }
    var compactIndicator: Bool { didSet { d.set(compactIndicator, forKey: "compactIndicator"); changed() } }
    /// macOS notification when a chat finishes while the island is closed.
    var notifyWhenDone: Bool { didSet { d.set(notifyWhenDone, forKey: "notifyWhenDone"); changed() } }
    /// Roblox Studio MCP status in the island's top bar.
    var showRobloxStatus: Bool { didSet { d.set(showRobloxStatus, forKey: "showRobloxStatus"); changed() } }

    /// Look for a newer release on GitHub once a day.
    var checkForUpdates: Bool { didSet { d.set(checkForUpdates, forKey: "checkForUpdates"); changed() } }

    /// Keys of features that no longer exist; deleted once so nothing stale lingers.
    private static let obsoleteKeys = [
        "notificationSound", "showSystemNotifications", "sidebarWidth", "showSidebar", "fontSize",
        "enableClaudeCode", "enableCodex", "claudeExecutablePath", "codexExecutablePath",
        "defaultWorkingDirectoryPath", "defaultModel", "interfaceMode", "accounts", "collapsedGroups",
    ]

    private init() {
        for key in Self.obsoleteKeys { d.removeObject(forKey: key) }
        d.register(defaults: [
            "launchAtLogin": false, "showMenuBarIcon": true, "openOnHover": true,
            "activationDelayMs": 0.0, "closingDelayMs": 300.0, "showInFullscreen": true, "showInScreenshots": true,
            "selectedWebApp": WebTab.claude.id,
            "panelWidth": 800.0, "panelHeight": 600.0, "animationSpeed": 1.0, "cornerRadius": 22.0,
            "liquidGlass": false, "compactIndicator": false, "openAnimation": "island", "closeAnimation": "island",
            "notifyWhenDone": false, "showRobloxStatus": true, "checkForUpdates": true,
        ])
        launchAtLogin = d.bool(forKey: "launchAtLogin")
        showMenuBarIcon = d.bool(forKey: "showMenuBarIcon")
        openOnHover = d.bool(forKey: "openOnHover")
        activationDelayMs = d.double(forKey: "activationDelayMs")
        closingDelayMs = d.double(forKey: "closingDelayMs")
        hotKey = d.data(forKey: "hotKey").flatMap { try? JSONDecoder().decode(HotKeySpec.self, from: $0) } ?? .default
        showInFullscreen = d.bool(forKey: "showInFullscreen")
        showInScreenshots = d.bool(forKey: "showInScreenshots")
        selectedWebAppRaw = d.string(forKey: "selectedWebApp") ?? WebTab.claude.id
        customTabs = d.data(forKey: "customTabs").flatMap { try? JSONDecoder().decode([WebTab].self, from: $0) } ?? []
        hiddenWebAppsRaw = d.stringArray(forKey: "hiddenWebApps") ?? []
        panelWidth = d.double(forKey: "panelWidth")
        panelHeight = d.double(forKey: "panelHeight")
        animationSpeed = d.double(forKey: "animationSpeed")
        cornerRadius = d.double(forKey: "cornerRadius")
        liquidGlass = d.bool(forKey: "liquidGlass")
        compactIndicator = d.bool(forKey: "compactIndicator")
        notifyWhenDone = d.bool(forKey: "notifyWhenDone")
        checkForUpdates = d.bool(forKey: "checkForUpdates")
        showRobloxStatus = d.bool(forKey: "showRobloxStatus")
        openAnimationRaw = d.string(forKey: "openAnimation") ?? "island"
        closeAnimationRaw = d.string(forKey: "closeAnimation") ?? "island"
    }
}
