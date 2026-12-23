import AppKit
import Observation

struct HotKeySpec: Codable, Equatable, Hashable {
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
            7: "X", 16: "Y", 6: "Z", 30: "]", 33: "[", 123: "←", 124: "→", 125: "↓", 126: "↑", 49: "Space", 36: "↩", 50: "`", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5",
            22: "6", 26: "7", 28: "8", 25: "9", 29: "0", 122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5",
            97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        ]
        return map[keyCode] ?? "#\(keyCode)"
    }
}

/// Shortcuts the user can set. "Global" ones work everywhere; the others while the island is open.
enum IslandShortcut: String, CaseIterable, Identifiable, Codable {
    case pin, nextTab, previousTab, notes, newChat
    var id: String { rawValue }

    var title: String {
        switch self {
        case .pin: "Pin / unpin the island"
        case .nextTab: "Next tab"
        case .previousTab: "Previous tab"
        case .notes: "Show / hide notes"
        case .newChat: "New Codex chat"
        }
    }

    var global: Bool { self == .pin }

    static let defaults: [IslandShortcut: HotKeySpec] = [
        .pin: HotKeySpec(keyCode: 35 /* P */, modifiers: NSEvent.ModifierFlags([.control, .option]).rawValue),
        // ⌥⌘→ / ⌥⌘←: the browsers' tab keys (and what mouse tools like LinearMouse send for a swipe).
        .nextTab: HotKeySpec(keyCode: 124 /* → */, modifiers: NSEvent.ModifierFlags([.command, .option]).rawValue),
        .previousTab: HotKeySpec(keyCode: 123 /* ← */, modifiers: NSEvent.ModifierFlags([.command, .option]).rawValue),
        .notes: HotKeySpec(keyCode: 45 /* N */, modifiers: NSEvent.ModifierFlags([.command, .shift]).rawValue),
        .newChat: HotKeySpec(keyCode: 45 /* N */, modifiers: NSEvent.ModifierFlags([.command]).rawValue),
    ]
}

extension HotKeySpec {
    func matches(_ event: NSEvent) -> Bool {
        UInt32(event.keyCode) == keyCode
            && event.modifierFlags.intersection([.command, .option, .control, .shift]).rawValue == modifiers
    }
}

/// Something the island can do, whatever triggers it (keys, a mouse button, a swipe).
enum IslandAction: String, CaseIterable, Identifiable {
    case none, openClose, pin, nextTab, previousTab, notes, newChat
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: "Nothing"
        case .openClose: "Open / close the island"
        case .pin: "Pin / unpin the island"
        case .nextTab: "Next tab"
        case .previousTab: "Previous tab"
        case .notes: "Show / hide notes"
        case .newChat: "New Codex chat"
        }
    }
}

enum MouseButton: String, CaseIterable, Identifiable {
    case wheel, back, forward
    var id: String { rawValue }
    var title: String {
        switch self {
        case .wheel: "Wheel button (click)"
        case .back: "Back button"
        case .forward: "Forward button"
        }
    }
    var number: Int { self == .wheel ? 2 : self == .back ? 3 : 4 }
    var defaultAction: IslandAction { self == .wheel ? .pin : self == .back ? .previousTab : .nextTab }
}

/// What opens the closed island. The shortcut always works too.
enum OpenTrigger: String, CaseIterable, Identifiable {
    case hover, click, scroll, hotkey
    var id: String { rawValue }
    var title: String {
        switch self {
        case .hover: "Hover"
        case .click: "Click"
        case .scroll: "Scroll"
        case .hotkey: "Hotkey"
        }
    }
}

/// How the notch moves when a chat finishes.
enum FinishAnimation: String, CaseIterable, Identifiable {
    case glow, orbit, pulse, shake
    var id: String { rawValue }
    var title: String {
        switch self {
        case .glow: "Glow"
        case .orbit: "Orbit"
        case .pulse: "Pulse"
        case .shake: "Shake"
        }
    }
}

/// Short system sounds to choose from (macOS's own, in /System/Library/Sounds).
enum FinishSound {
    static let names = ["Glass", "Ping", "Pop", "Purr", "Tink", "Hero", "Bottle", "Morse", "Submarine", "Blow", "Funk", "Frog"]
    static func play(_ name: String) { NSSound(named: NSSound.Name(name))?.play() }
}

/// How the island moves from one tab to the next.
enum TabAnimation: String, CaseIterable, Identifiable {
    case slide, fade, zoom, none
    var id: String { rawValue }
    var title: String {
        switch self {
        case .slide: "Slide"
        case .fade: "Fade"
        case .zoom: "Zoom"
        case .none: "None"
        }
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
    /// What opens the closed island: hover, a click, a scroll on the notch, or only the shortcut.
    var openTriggerRaw: String { didSet { d.set(openTriggerRaw, forKey: "openTrigger"); changed() } }
    var openTrigger: OpenTrigger { OpenTrigger(rawValue: openTriggerRaw) ?? .hover }
    var openOnHover: Bool { openTrigger == .hover }
    var activationDelayMs: Double { didSet { d.set(activationDelayMs, forKey: "activationDelayMs"); changed() } }
    var closingDelayMs: Double { didSet { d.set(closingDelayMs, forKey: "closingDelayMs"); changed() } }
    /// Opens and closes the island from anywhere (nil = no shortcut).
    var hotKey: HotKeySpec? {
        didSet {
            if let hotKey { d.set(try? JSONEncoder().encode(hotKey), forKey: "hotKey") }
            d.set(hotKey == nil, forKey: "hotKeyRemoved")
            changed()
        }
    }
    var showInFullscreen: Bool { didSet { d.set(showInFullscreen, forKey: "showInFullscreen"); changed() } }
    var showInScreenshots: Bool { didSet { d.set(showInScreenshots, forKey: "showInScreenshots"); changed() } }
    var selectedWebAppRaw: String { didSet { d.set(selectedWebAppRaw, forKey: "selectedWebApp"); changed() } }
    var hiddenWebAppsRaw: [String] { didSet { d.set(hiddenWebAppsRaw, forKey: "hiddenWebApps"); changed() } }

    /// Web tabs the user added (e.g. Discord), after the built-in Claude Code and ChatGPT.
    var customTabs: [WebTab] { didSet { d.set(try? JSONEncoder().encode(customTabs), forKey: "customTabs"); changed() } }
    /// Bumped when a downloaded tab icon arrives, so the tab bar redraws (not persisted).
    var iconsVersion = 0

    /// The tabs' order, as the user dragged them (ids). Tabs not in it keep their usual place, at the end.
    var tabOrder: [String] { didSet { d.set(tabOrder, forKey: "tabOrder"); changed() } }

    var visibleTabs: [WebTab] {
        let all = WebTab.builtIns.filter { !hiddenWebAppsRaw.contains($0.id) } + customTabs
        // Links opened from a page follow its tab, wherever that is.
        let ids = Set(all.map(\.id)), links = Dictionary(grouping: all.filter { $0.source.map(ids.contains) == true }, by: { $0.source! })
        return ordered(all.filter { $0.source.map(ids.contains) != true }).flatMap { [$0] + ordered(links[$0.id] ?? []) }
    }

    private func ordered(_ tabs: [WebTab]) -> [WebTab] {
        guard !tabOrder.isEmpty else { return tabs }
        let rank = Dictionary(tabOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return tabs.enumerated().sorted { a, b in
            (rank[a.element.id] ?? tabOrder.count + a.offset, a.offset) < (rank[b.element.id] ?? tabOrder.count + b.offset, b.offset)
        }.map(\.element)
    }

    /// Puts a dragged tab where `target` is (the others move over).
    func moveTab(_ id: String, to target: String) {
        var ids = visibleTabs.map(\.id)
        guard id != target, let from = ids.firstIndex(of: id), let to = ids.firstIndex(of: target) else { return }
        ids.remove(at: from)
        ids.insert(id, at: to)
        tabOrder = ids + tabOrder.filter { !ids.contains($0) } // hidden tabs keep their place for when they're back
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
        if tab.isAgent { AgentStores.shared.remove(tab.id) } else { RemoteWebViewPool.shared.release(tab) }
        TabIcons.remove(tab)
        customTabs.filter { $0.source == tab.id }.forEach(removeCustomTab) // the links opened from it
        if selectedWebAppRaw == tab.id { selectedTab = visibleTabs.first { $0.id == tab.source } ?? .claude }
    }

    // Appearance
    var panelWidth: Double { didSet { d.set(panelWidth, forKey: "panelWidth"); changed() } }
    var panelHeight: Double { didSet { d.set(panelHeight, forKey: "panelHeight"); changed() } }
    /// As big as the screen allows (double-click on a resize edge); the size above is kept to go back to.
    var panelFullSize: Bool { didSet { d.set(panelFullSize, forKey: "panelFullSize"); changed() } }
    var animationSpeed: Double { didSet { d.set(animationSpeed, forKey: "animationSpeed"); changed() } }
    var cornerRadius: Double { didSet { d.set(cornerRadius, forKey: "cornerRadius"); changed() } }
    var liquidGlass: Bool { didSet { d.set(liquidGlass, forKey: "liquidGlass"); changed() } }
    /// "dark", "light" or "system": the open island's colours (the notch itself always stays black).
    var theme: String { didSet { d.set(theme, forKey: "theme"); changed() } }
    /// Text in chats and notes, 1 = as designed.
    var textScale: Double { didSet { d.set(textScale, forKey: "textScale"); changed() } }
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

    /// Look for a newer release on GitHub once a day.
    var checkForUpdates: Bool { didSet { d.set(checkForUpdates, forKey: "checkForUpdates"); changed() } }

    // When a chat finishes: a sound and/or an animation of the notch ("Nothing" = off).
    var finishSound: Bool { didSet { d.set(finishSound, forKey: "finishSound"); changed() } }
    /// Claude chats: show what you'll likely write next in the empty message box (Tab takes it).
    /// Agents are told they can keep the project's short notes file (`ProjectNotes`).
    var agentNotes: Bool { didSet { d.set(agentNotes, forKey: "agentNotes"); changed() } }
    var claudeSuggestions: Bool { didSet { d.set(claudeSuggestions, forKey: "claudeSuggestions"); changed() } }
    /// While an answer is coming, ↩ queues the message (⌘↩ sends it right away) instead of the other way round.
    /// Above this share of the context window (%), a chat shows a warning with a Compact button.
    var contextWarning: Bool { didSet { d.set(contextWarning, forKey: "contextWarning"); changed() } }
    /// The closed notch shows a bar per chat at work, filling as its answer goes.
    var notchProgressBars: Bool { didSet { d.set(notchProgressBars, forKey: "notchProgressBars"); changed() } }
    var contextWarningLevel: Double { didSet { d.set(contextWarningLevel, forKey: "contextWarningLevel"); changed() } }
    var queueByDefault: Bool { didSet { d.set(queueByDefault, forKey: "queueByDefault"); changed() } }
    /// A queued message went out by itself: a quiet light in the notch (no sound, no notification).
    var queueAnimation: Bool { didSet { d.set(queueAnimation, forKey: "queueAnimation"); changed() } }
    var finishSoundName: String { didSet { d.set(finishSoundName, forKey: "finishSoundName"); changed() } }
    var finishAnimation: Bool { didSet { d.set(finishAnimation, forKey: "finishAnimation"); changed() } }
    var finishAnimationStyle: String { didSet { d.set(finishAnimationStyle, forKey: "finishAnimationStyle"); changed() } }
    var finishStyle: FinishAnimation { FinishAnimation(rawValue: finishAnimationStyle) ?? .glow } // the old "bounce" becomes the glow

    /// Claude Desktop chats' status (working / done / waiting) in the notch.
    var claudeStatus: Bool { didSet { d.set(claudeStatus, forKey: "claudeStatus"); changed() } }
    /// Open the chat that was open last time (in every AI tab) when the app starts.
    var reopenLastChat: Bool { didSet { d.set(reopenLastChat, forKey: "reopenLastChat"); changed() } }
    /// The Claude tab runs Claude Code on this Mac (AI Island's own chat screen); off = the claude.ai/code page.
    var claudeTabNative: Bool { didSet { d.set(claudeTabNative, forKey: "claudeTabNative"); changed() } }
    /// Chats AI Island runs also open on claude.ai/code and the Claude app (Remote Control).
    var claudeRemoteControl: Bool { didSet { d.set(claudeRemoteControl, forKey: "claudeRemoteControl"); changed() } }
    /// What each mouse button does over the island.
    var mouseActions: [String: String] { didSet { d.set(mouseActions, forKey: "mouseActions"); changed() } }
    func action(for button: MouseButton) -> IslandAction { mouseActions[button.rawValue].flatMap(IslandAction.init) ?? button.defaultAction }
    func setAction(_ action: IslandAction, for button: MouseButton) { mouseActions[button.rawValue] = action.rawValue }
    /// Hold this mouse button and move sideways over the island to switch tabs ("" = off).
    var mouseSwipeButton: String { didSet { d.set(mouseSwipeButton, forKey: "mouseSwipeButton"); changed() } }
    /// What that hold-and-move switches: "chats" (the chat tabs while a chat shows, else the top tabs) or "tabs".
    var mouseSwipeSwitches: String { didSet { d.set(mouseSwipeSwitches, forKey: "mouseSwipeSwitches"); changed() } }
    /// Three-finger swipes over the open island, from a gesture app (MacSwiper), switch chat tabs instead of desktops.
    var gestureAppSwipes: Bool { didSet { d.set(gestureAppSwipes, forKey: "gestureAppSwipes"); changed() } }
    /// What those swipes switch: "tabs" (the top tabs) or "chats" (the open agent's chat tabs; on a web page, the top tabs).
    var gestureSwipeSwitches: String { didSet { d.set(gestureSwipeSwitches, forKey: "gestureSwipeSwitches"); changed() } }
    /// Two-finger swipes: left/right on the top bar switch tabs; down on the notch opens; up on the top bar closes.
    var swipeTabs: Bool { didSet { d.set(swipeTabs, forKey: "swipeTabs"); changed() } }
    var swipeClose: Bool { didSet { d.set(swipeClose, forKey: "swipeClose"); changed() } }
    /// How switching tabs looks (its speed is the island's animation speed).
    var tabAnimationRaw: String { didSet { d.set(tabAnimationRaw, forKey: "tabAnimation"); changed() } }
    var tabAnimation: TabAnimation { TabAnimation(rawValue: tabAnimationRaw) ?? .slide }
    /// Shortcuts besides the one that opens the island (nil = not set).
    var shortcuts: [IslandShortcut: HotKeySpec] {
        didSet { d.set(try? JSONEncoder().encode(Dictionary(uniqueKeysWithValues: shortcuts.map { ($0.key.rawValue, $0.value) })), forKey: "shortcuts"); changed() }
    }

    func isEnabled(_ tab: WebTab) -> Bool { !hiddenWebAppsRaw.contains(tab.id) }

    func setEnabled(_ tab: WebTab, _ on: Bool) {
        if on { hiddenWebAppsRaw.removeAll { $0 == tab.id } }
        else if !hiddenWebAppsRaw.contains(tab.id) {
            hiddenWebAppsRaw.append(tab.id)
            customTabs.filter { $0.source == tab.id }.forEach(removeCustomTab)
        }
    }

    /// Keys of features that no longer exist; deleted once so nothing stale lingers.
    private static let obsoleteKeys = [
        "notificationSound", "showSystemNotifications", "sidebarWidth", "showSidebar", "fontSize",
        "enableClaudeCode", "enableCodex", "claudeExecutablePath", "codexExecutablePath",
        "defaultWorkingDirectoryPath", "defaultModel", "interfaceMode", "accounts", "collapsedGroups",
    ]

    private init() {
        // Nothing saved yet: the first launch ever.
        let defaults = UserDefaults.standard
        let firstLaunch = Bundle.main.bundleIdentifier.map { (defaults.persistentDomain(forName: $0) ?? [:]).isEmpty } ?? false
        for key in Self.obsoleteKeys { d.removeObject(forKey: key) }
        d.register(defaults: [
            "launchAtLogin": false, "showMenuBarIcon": true, "openOnHover": true,
            "activationDelayMs": 0.0, "closingDelayMs": 300.0, "showInFullscreen": true, "showInScreenshots": true,
            "selectedWebApp": WebTab.claude.id,
            "panelWidth": 800.0, "panelHeight": 600.0, "animationSpeed": 1.0, "cornerRadius": 22.0,
            "liquidGlass": false, "theme": "dark", "textScale": 1.0, "compactIndicator": false, "openAnimation": "island", "closeAnimation": "island",
            "notifyWhenDone": false, "checkForUpdates": true, "claudeStatus": true, "finishSound": false, "claudeSuggestions": true, "agentNotes": true, "queueByDefault": false, "contextWarning": true, "notchProgressBars": true, "contextWarningLevel": 80.0, "queueAnimation": true, "finishSoundName": "Glass", "finishAnimation": true, "finishAnimationStyle": "glow", "reopenLastChat": true, "claudeTabNative": true, "claudeRemoteControl": true, "swipeTabs": true, "mouseSwipeButton": "wheel", "mouseSwipeSwitches": "tabs", "gestureAppSwipes": true, "gestureSwipeSwitches": "tabs", "swipeClose": false, "tabAnimation": "slide",
        ])
        launchAtLogin = d.bool(forKey: "launchAtLogin")
        showMenuBarIcon = d.bool(forKey: "showMenuBarIcon")
        // Before there was a choice: "open on hover" on or off (off = click).
        openTriggerRaw = d.string(forKey: "openTrigger") ?? (d.bool(forKey: "openOnHover") ? OpenTrigger.hover.rawValue : OpenTrigger.click.rawValue)
        activationDelayMs = d.double(forKey: "activationDelayMs")
        closingDelayMs = d.double(forKey: "closingDelayMs")
        hotKey = d.bool(forKey: "hotKeyRemoved") ? nil
            : d.data(forKey: "hotKey").flatMap { try? JSONDecoder().decode(HotKeySpec.self, from: $0) } ?? .default
        showInFullscreen = d.bool(forKey: "showInFullscreen")
        showInScreenshots = d.bool(forKey: "showInScreenshots")
        selectedWebAppRaw = d.string(forKey: "selectedWebApp") ?? WebTab.claude.id
        tabOrder = d.stringArray(forKey: "tabOrder") ?? []
        customTabs = d.data(forKey: "customTabs").flatMap { try? JSONDecoder().decode([WebTab].self, from: $0) } ?? []
        // The first launch opens on the New tab page: you pick your AIs there (Claude and ChatGPT first).
        hiddenWebAppsRaw = d.stringArray(forKey: "hiddenWebApps") ?? (firstLaunch ? WebTab.builtIns.map(\.id) : [])
        panelWidth = d.double(forKey: "panelWidth")
        panelHeight = d.double(forKey: "panelHeight")
        panelFullSize = d.bool(forKey: "panelFullSize")
        animationSpeed = d.double(forKey: "animationSpeed")
        cornerRadius = d.double(forKey: "cornerRadius")
        liquidGlass = d.bool(forKey: "liquidGlass")
        theme = d.string(forKey: "theme").map { $0 == "gray" ? "dark" : $0 } ?? "dark" // "gray" was briefly a theme
        textScale = min(1.4, max(0.8, d.double(forKey: "textScale")))
        compactIndicator = d.bool(forKey: "compactIndicator")
        notifyWhenDone = d.bool(forKey: "notifyWhenDone")
        checkForUpdates = d.bool(forKey: "checkForUpdates")
        claudeStatus = d.bool(forKey: "claudeStatus")
        finishSound = d.bool(forKey: "finishSound")
        agentNotes = d.bool(forKey: "agentNotes")
        claudeSuggestions = d.bool(forKey: "claudeSuggestions")
        queueByDefault = d.bool(forKey: "queueByDefault")
        contextWarning = d.bool(forKey: "contextWarning")
        notchProgressBars = d.bool(forKey: "notchProgressBars")
        contextWarningLevel = d.double(forKey: "contextWarningLevel")
        queueAnimation = d.bool(forKey: "queueAnimation")
        finishSoundName = d.string(forKey: "finishSoundName") ?? "Glass"
        finishAnimation = d.bool(forKey: "finishAnimation")
        finishAnimationStyle = d.string(forKey: "finishAnimationStyle") ?? "glow"
        reopenLastChat = d.object(forKey: "claudeReopenLast") as? Bool ?? d.bool(forKey: "reopenLastChat")
        d.removeObject(forKey: "claudeReopenLast")
        claudeTabNative = d.bool(forKey: "claudeTabNative")
        claudeRemoteControl = d.bool(forKey: "claudeRemoteControl")
        tabAnimationRaw = d.string(forKey: "tabAnimation") ?? "slide"
        mouseActions = d.dictionary(forKey: "mouseActions") as? [String: String] ?? [:]
        swipeTabs = d.bool(forKey: "swipeTabs")
        mouseSwipeButton = d.string(forKey: "mouseSwipeButton") ?? "wheel"
        mouseSwipeSwitches = d.string(forKey: "mouseSwipeSwitches") ?? "tabs"
        gestureAppSwipes = d.bool(forKey: "gestureAppSwipes")
        gestureSwipeSwitches = d.string(forKey: "gestureSwipeSwitches") ?? "tabs"
        swipeClose = d.bool(forKey: "swipeClose")
        let saved = d.data(forKey: "shortcuts").flatMap { try? JSONDecoder().decode([String: HotKeySpec].self, from: $0) }
        shortcuts = saved.map { Dictionary(uniqueKeysWithValues: $0.compactMap { k, v in IslandShortcut(rawValue: k).map { ($0, v) } }) }
            ?? IslandShortcut.defaults
        openAnimationRaw = d.string(forKey: "openAnimation") ?? "island"
        // One style for opening and closing now (Settings → Appearance): closing follows opening.
        closeAnimationRaw = d.string(forKey: "openAnimation") ?? "island"
        if d.data(forKey: "shortcuts") != nil, !d.bool(forKey: "shortcutsNewChatAdded") { // added later: keep ⌘N working
            shortcuts[.newChat] = IslandShortcut.defaults[.newChat]
        }
        d.set(true, forKey: "shortcutsNewChatAdded")
        // The old tab keys (⇧⌘] / ⇧⌘[) move to ⌥⌘→ / ⌥⌘← unless the user chose their own.
        if !d.bool(forKey: "shortcutsArrowTabs") {
            let old: [IslandShortcut: UInt32] = [.nextTab: 30, .previousTab: 33]
            for (key, code) in old where shortcuts[key]?.keyCode == code
                && shortcuts[key]?.modifiers == NSEvent.ModifierFlags([.command, .shift]).rawValue {
                shortcuts[key] = IslandShortcut.defaults[key]
            }
            d.set(true, forKey: "shortcutsArrowTabs")
        }
    }
}
