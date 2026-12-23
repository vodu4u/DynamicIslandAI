import AppKit
import ServiceManagement
import SwiftUI
import WebKit

final class SettingsWindowController {
    private var window: NSWindow?
    private let settings: AppSettings
    private let codex: ChatStore
    private let claude: ChatStore
    private var page = 0

    init(settings: AppSettings, codex: ChatStore, claude: ChatStore) {
        self.settings = settings
        self.codex = codex
        self.claude = claude
    }

    /// The settings window is a normal window, so opening it (explicitly) activates the app.
    func show(page: Int? = nil) {
        if let page { window?.close(); window = nil; self.page = page }
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
                             styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "AI Island Settings"
            w.isReleasedWhenClosed = false
            w.contentViewController = NSHostingController(rootView: SettingsView(settings: settings, codex: codex, claude: claude, tab: self.page))
            w.center()
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @Bindable var settings: AppSettings
    let codex: ChatStore
    let claude: ChatStore
    @ViewState var tab = 0

    private static let sections: [(title: String, symbol: String)] = [
        ("General", "gearshape"), ("Tabs & AI", "sparkles"), ("Notifications", "bell.badge"),
        ("Shortcuts", "keyboard"), ("Appearance", "paintbrush"), ("Privacy", "lock"),
    ]

    /// Sections in a sidebar, like System Settings: room for more without a crowded tab bar.
    var body: some View {
        HStack(spacing: 0) {
            List(selection: Binding(get: { tab }, set: { if let v = $0 { tab = v } })) {
                ForEach(Array(Self.sections.enumerated()), id: \.offset) { i, section in
                    Label(section.title, systemImage: section.symbol).tag(i)
                }
            }
            .listStyle(.sidebar)
            .frame(width: 180)
            Divider()
            Group {
                switch tab {
                case 1: TabsSettings(settings: settings, codex: codex, claude: claude)
                case 2: NotificationSettings(settings: settings)
                case 3: ShortcutSettings(settings: settings)
                case 4: AppearanceSettings(settings: settings)
                case 5: PrivacySettings()
                default: GeneralSettings(settings: settings)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 720, minHeight: 560)
    }
}

/// Settings shared by every AI, then those only one AI has. Which AIs are open is chosen with the island's tabs.
private struct TabsSettings: View {
    @Bindable var settings: AppSettings
    @Bindable var codex: ChatStore
    @Bindable var claude: ChatStore

    var body: some View {
        Form {
            Section("Every AI") {
                Picker("Permissions for new chats", selection: Binding(get: { Access.of(claude: claude.permissionID) }, set: { a in
                    claude.permissionID = a.claude
                    codex.permissionID = a.codex
                })) {
                    ForEach(Access.allCases) { Text($0.title).tag($0) }
                }
                Text(Access.of(claude: claude.permissionID).detail + " Change it for one chat with the picker under its message box. Other agents always ask.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Toggle("Reopen the last chat when AI Island starts", isOn: $settings.reopenLastChat)
            }
            Section("Claude") {
                Picker("Claude tab shows", selection: $settings.claudeTabNative) {
                    Text("AI Island chat").tag(true)
                    Text("claude.ai website").tag(false)
                }
                Text(settings.claudeTabNative
                     ? (ClaudeProcess.executable() == nil ? "Needs the Claude app (it includes Claude Code)."
                        : "Runs Claude Code on this Mac with the Claude app's account. Chats are Claude Code's own: they also appear in the Claude app and `claude --resume`.")
                     : "The claude.ai/code website in the tab: the chats of Claude Desktop and your phone, as on the site.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if settings.claudeTabNative {
                    Toggle(isOn: $settings.claudeRemoteControl) {
                        Text("Remote Control for chats started here")
                        Text("They also open on claude.ai/code and in the Claude app on your phone, as when you turn on Remote Control in Claude Code. The chat keeps running on this Mac.")
                    }
                }
                Toggle("Suggest my next message", isOn: $settings.claudeSuggestions)
                    .help("After an answer, Claude Code guesses what you'll write next. It shows in the empty message box; Tab takes it. Starts with the chat's next message.")
                Toggle("Show Claude Desktop chats' status in the notch", isOn: $settings.claudeStatus)
                    .help("Working, done, or waiting for you — read from Claude Code's own session list, never changed.")
                if settings.claudeStatus { ClaudeHooksRow() }
            }
            Section("Chats") {
                Toggle(isOn: $settings.agentNotes) {
                    Text("Agents keep short project notes")
                    Text("Chats here know they can write your tasks, stages and deadlines into ISLAND.md in the project's folder. You see it in Notes, under This project. Applies when a chat starts.")
                }
                Toggle(isOn: $settings.contextWarning) {
                    Text("Warn when the context fills up")
                    Text("Under the chat: how full it is, with a button to compact it (summarise the chat so far, so it can go on).")
                }
                if settings.contextWarning {
                    LabeledContent("From") {
                        Slider(value: $settings.contextWarningLevel, in: 50...95, step: 5)
                        Text("\(Int(settings.contextWarningLevel)) %").monospacedDigit().frame(width: 64, alignment: .trailing)
                    }
                }
            }
            Section("Your tabs") {
                if !settings.customTabs.contains(where: { $0.source == nil }) { Text("None yet").foregroundStyle(.secondary) }
                ForEach(settings.customTabs.filter { $0.source == nil }) { tab in
                    LabeledContent(tab.title) {
                        Text(tab.agentCommand ?? tab.host).foregroundStyle(.secondary).lineLimit(1)
                        Button("Remove", role: .destructive) { settings.removeCustomTab(tab) }
                    }
                }
                Text("Open an AI (Claude, ChatGPT, Gemini CLI…) or a web page with + in the island's top bar. Right-click a tab to reload, close it or open its settings.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }
}

/// One permission level for every AI, in each one's own modes.
private enum Access: String, CaseIterable, Identifiable {
    case ask, auto, full
    var id: String { rawValue }
    var title: String { switch self { case .ask: "Ask first"; case .auto: "Auto"; case .full: "Full access" } }
    var claude: String { switch self { case .ask: "default"; case .auto: "auto"; case .full: "bypassPermissions" } }
    var codex: String { switch self { case .ask: "readOnly"; case .auto: "auto"; case .full: "full" } }
    var detail: String {
        switch self {
        case .ask: "The AI asks before editing files or running commands."
        case .auto: "The AI edits and runs routine steps in the project on its own, and asks before risky ones or anything outside it."
        case .full: "The AI edits anything and runs any command without asking."
        }
    }
    static func of(claude id: String) -> Access {
        switch id { case "auto", "acceptEdits": .auto; case "bypassPermissions": .full; default: .ask }
    }
}

/// What happens when a chat finishes or needs you: sound and notch animation (island closed), macOS notifications.
private struct NotificationSettings: View {
    @Bindable var settings: AppSettings
    @ViewState private var notifyBlocked = false

    var body: some View {
        Form {
            Section {
                Picker("Play sound", selection: Binding(get: { settings.finishSound ? settings.finishSoundName : "" }, set: { name in
                    settings.finishSound = !name.isEmpty
                    if !name.isEmpty { settings.finishSoundName = name; FinishSound.play(name) } // hear it while choosing
                })) {
                    Text("Nothing").tag("")
                    Divider()
                    ForEach(FinishSound.names, id: \.self) { Text($0).tag($0) }
                }
                Picker("Animate the notch", selection: Binding(get: { settings.finishAnimation ? settings.finishStyle.rawValue : "" }, set: { style in
                    settings.finishAnimation = !style.isEmpty
                    if !style.isEmpty { settings.finishAnimationStyle = style }
                })) {
                    Text("Nothing").tag("")
                    Divider()
                    ForEach(FinishAnimation.allCases) { Text($0.title).tag($0.rawValue) }
                }
                HStack {
                    Text("While the island is closed. The AI that finished shows in the notch with a check mark for a moment.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Try it") { NotificationCenter.default.post(name: .previewFinishFeedback, object: nil) }
                }
                Toggle("Soft light when a queued message goes out", isOn: $settings.queueAnimation)
                    .help("The answer ended and your queued message was sent on its own: the notch glows softly once, with no sound and no notification.")
            } header: { Text("When a chat finishes") }
            Section("macOS notifications") {
                Toggle("Notify me when a chat finishes or needs me", isOn: Binding(get: { settings.notifyWhenDone }, set: { on in
                    settings.notifyWhenDone = on
                    notifyBlocked = false
                    // Keep the choice even when macOS says no: the switch stays on and a hint says where to allow it.
                    if on { Task { notifyBlocked = !(await Notifier.shared.requestPermission()) } }
                }))
                .help("A macOS notification when Claude, Codex or a web tab finishes, or Claude or Codex waits for your decision, while the island is closed. Click it to open that chat.")
                .task { if settings.notifyWhenDone { notifyBlocked = !(await Notifier.shared.isAllowed()) } }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                    if settings.notifyWhenDone { Task { notifyBlocked = !(await Notifier.shared.isAllowed()) } }
                }
                if settings.notifyWhenDone && notifyBlocked {
                    LabeledContent {
                        Button("Open Notification Settings") { Notifier.openSystemSettings() }
                    } label: {
                        Text("macOS has notifications turned off for AI Island. Allow them in System Settings → Notifications.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// Shortcuts: click one and press the new keys; × clears it.
private struct ShortcutSettings: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Form {
            Section("Keyboard · anywhere") {
                ShortcutRow(title: "Open / close the island", spec: $settings.hotKey, fallback: .default)
                row(.pin)
            }
            Section("Keyboard · while the island is open") {
                ForEach(IslandShortcut.allCases.filter { !$0.global }) { row($0) }
            }
            Section {
                ForEach(MouseButton.allCases) { button in
                    Picker(button.title, selection: Binding(get: { settings.action(for: button) }, set: { settings.setAction($0, for: button) })) {
                        ForEach(IslandAction.allCases) { Text($0.title).tag($0) }
                    }
                }
                Picker(selection: $settings.mouseSwipeButton) {
                    Text("Off").tag("")
                    ForEach(MouseButton.allCases) { Text($0.title.replacingOccurrences(of: " (click)", with: "")).tag($0.rawValue) }
                } label: {
                    Text("Hold and move left or right to switch")
                    Text("A click without moving still does the button's action above. Another app that already uses this button (e.g. LinearMouse) may catch it first; MacSwiper hands it on to the island.")
                }
                if !settings.mouseSwipeButton.isEmpty {
                    Picker("Swipes switch", selection: $settings.mouseSwipeSwitches) {
                        Text("Top tabs").tag("tabs")
                        Text("Chat tabs in the agent").tag("chats")
                    }
                    .help("Top tabs: AIs among AIs, web pages among web pages. Chat tabs: the open agent's chat tabs (on a web page, the top tabs).")
                }
            } header: { Text("Mouse · over the island") } footer: {
                Text("Right-click a tab to reload or close it.").font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle(isOn: $settings.swipeTabs) {
                    Text("Swipe left or right on the top bar to switch tabs")
                    Text("Only on the top bar, so pages and chats scroll as usual")
                }
                Toggle("Swipe up on the top bar to close the island", isOn: $settings.swipeClose)
            } header: { Text("Trackpad · two fingers") }
            Section {
                Toggle(isOn: $settings.gestureAppSwipes) {
                    Text("Over the open island, switch tabs instead of desktops")
                    Text("Needs MacSwiper, which catches the swipe. Anywhere else it still switches desktops.")
                }
                if settings.gestureAppSwipes {
                    Picker(selection: $settings.gestureSwipeSwitches) {
                        Text("Top tabs").tag("tabs")
                        Text("Chat tabs in the agent").tag("chats")
                    } label: {
                        Text("Swipes switch")
                        Text("Top tabs: AIs among AIs, web pages among web pages. Chat tabs: the open agent's chat tabs (on a web page, the top tabs).")
                    }
                }
            } header: { Text("Trackpad · three fingers") }
            Button("Restore defaults") {
                settings.shortcuts = IslandShortcut.defaults
                settings.hotKey = .default
                settings.mouseActions = [:]
                settings.mouseSwipeButton = "wheel"
                settings.mouseSwipeSwitches = "tabs"
                settings.gestureAppSwipes = true
                settings.gestureSwipeSwitches = "tabs"
                settings.swipeTabs = true
                settings.swipeClose = false
            }
        }
        .formStyle(.grouped)
    }

    private func row(_ shortcut: IslandShortcut) -> some View {
        ShortcutRow(title: shortcut.title, spec: Binding(get: { settings.shortcuts[shortcut] }, set: { settings.shortcuts[shortcut] = $0 }),
                    fallback: IslandShortcut.defaults[shortcut] ?? .default)
    }
}

private struct GeneralSettings: View {
    @Bindable var settings: AppSettings
    @ViewState private var loginError: String?

    var body: some View {
        Form {
            Section("Behaviour") {
                Picker("Open the island on", selection: $settings.openTriggerRaw) {
                    ForEach(OpenTrigger.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                if settings.openOnHover {
                    LabeledContent("Activation delay") {
                        Slider(value: $settings.activationDelayMs, in: 0...1000, step: 50)
                        Text("\(Int(settings.activationDelayMs)) ms").monospacedDigit().frame(width: 64, alignment: .trailing)
                    }
                }
                LabeledContent("Closing delay") {
                    Slider(value: $settings.closingDelayMs, in: 0...2000, step: 50)
                    Text("\(Int(settings.closingDelayMs)) ms").monospacedDigit().frame(width: 64, alignment: .trailing)
                }
                Text(openHint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section("System") {
                Toggle("Launch at login", isOn: Binding(get: { settings.launchAtLogin }, set: { on in setLaunchAtLogin(on) }))
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
                Toggle("Show menu bar icon", isOn: $settings.showMenuBarIcon)
            }
            Section("Updates") {
                let updater = Updater.shared
                LabeledContent("AI Island \(Updater.current)") {
                    if let version = updater.available {
                        Text("\(version) is available").foregroundStyle(.secondary)
                        Button("Get it…") { updater.openPage() }
                    } else {
                        switch updater.state {
                        case .checking: ProgressView().controlSize(.small)
                        case .upToDate: Text("Up to date").foregroundStyle(.secondary)
                        case .failed: Text("Couldn't reach GitHub").foregroundStyle(.secondary)
                        case .idle: EmptyView()
                        }
                        Button("Check now") { Task { await updater.check() } }.disabled(updater.state == .checking)
                    }
                }
                Toggle("Check once a day", isOn: $settings.checkForUpdates)
            }
            Section {
                HStack {
                    Spacer()
                    Button("Quit AI Island", role: .destructive) { NSApp.terminate(nil) }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var openHint: String {
        let key = (settings.hotKey ?? .default).displayString
        switch settings.openTrigger {
        case .hover: return "Point at the notch. A click opens it right away, without the delay. \(key) works too."
        case .click: return "Click the notch. \(key) works too. The island closes when the pointer leaves it."
        case .scroll: return "Scroll or swipe down on the notch, with a mouse wheel or two fingers on a trackpad. A click and \(key) work too."
        case .hotkey: return "Only \(key) (change it under Shortcuts). The notch ignores the pointer, so it never opens by accident."
        }
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            settings.launchAtLogin = on
            loginError = nil
        } catch {
            loginError = "Couldn't change login item: \(error.localizedDescription)"
        }
    }
}

private struct AppearanceSettings: View {
    @Bindable var settings: AppSettings

    var body: some View {
        Form {
            Section {
                Picker("Theme", selection: $settings.theme) {
                    Text("Black").tag("black")
                    Text("Dark").tag("dark")
                    Text("Light").tag("light")
                    Text("Match macOS").tag("system")
                }
                LabeledContent("Text size") {
                    HStack(spacing: 8) {
                        Text("A").font(.system(size: 10))
                        Slider(value: $settings.textScale, in: 0.8...1.4, step: 0.05).frame(width: 160)
                        Text("A").font(.system(size: 15))
                        Text("\(Int((settings.textScale * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                    }
                }
                slider("Corner radius", $settings.cornerRadius, 8...36, "pt")
                Toggle("Liquid Glass panel (macOS 26)", isOn: $settings.liquidGlass)
                Toggle("Compact status indicator", isOn: $settings.compactIndicator)
            } header: { Text("Island") } footer: {
                Text("Resize the island by dragging its left, right or bottom edge. Double-click the edge for full size; again to go back.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Animations") {
                // One style for opening and closing: closing plays it backwards.
                Picker("Opening and closing", selection: Binding(get: { settings.openAnimationRaw }, set: {
                    settings.openAnimationRaw = $0
                    settings.closeAnimationRaw = $0
                })) {
                    ForEach(IslandAnimation.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Picker("Switching tabs", selection: $settings.tabAnimationRaw) {
                    ForEach(TabAnimation.allCases) { Text($0.title).tag($0.rawValue) }
                }
                slider("Speed", $settings.animationSpeed, 0.5...2, "×", step: 0.1)
                Button("Preview") { NotificationCenter.default.post(name: .previewIslandAnimation, object: nil) }
            }
            Section("Where it shows") {
                Toggle(isOn: $settings.notchProgressBars) {
                    Text("Progress bars for answers")
                    Text("In the closed notch: a bar per chat at work, filling as the answer goes.")
                }
                Toggle("Over full-screen apps", isOn: $settings.showInFullscreen)
                Toggle("In screenshots & screen recordings", isOn: $settings.showInScreenshots)
            }
        }
        .formStyle(.grouped)
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ unit: String,
                        step: Double = 1) -> some View {
        LabeledContent(title) {
            Slider(value: value, in: range, step: step)
            Text(step < 1 ? String(format: "%.1f %@", value.wrappedValue, unit) : "\(Int(value.wrappedValue)) \(unit)")
                .monospacedDigit().frame(width: 64, alignment: .trailing)
        }
    }
}

private struct PrivacySettings: View {
    @ViewState private var confirmSignOut = false
    @ViewState private var done = false

    var body: some View {
        Form {
            Section("Sign-ins") {
                Text("AI Island hosts the official web apps (claude.ai, chatgpt.com). Their sign-ins and site data live in AI Island's own web storage, separate from your browsers.")
                    .font(.caption).foregroundStyle(.secondary)
                Button(done ? "Signed out" : "Sign out of all services…", role: .destructive) { confirmSignOut = true }
                    .disabled(done)
                SessionImportRow()
            }
            Section("What AI Island reads") {
                LabeledContent("Claude Desktop", value: "~/.claude/sessions, read-only, for the status in the notch")
                LabeledContent("Claude Code chats", value: "~/.claude/projects, for the Claude tab's chat list and history. Deleting a chat moves its file to the Trash")
                LabeledContent("MCP servers", value: "Only their names, from ~/.codex/config.toml, ~/.claude.json and Claude Desktop's config")
                LabeledContent("Game engines", value: "Whether Roblox Studio or Unity is running (process names)")
                LabeledContent("Notes", value: "~/Documents/AI Island Notes")
            }
            Section("What AI Island uses") {
                LabeledContent("Codex", value: "Runs the Codex app on this Mac; it talks to OpenAI with your ChatGPT account")
                LabeledContent("Claude Code", value: "Runs the Claude Code that comes with the Claude app; it talks to Anthropic with the Claude app's account")
                LabeledContent("AI agents", value: "Runs the command of each agent tab you add (e.g. gemini --acp); it talks to its own service")
                LabeledContent("Network", value: "The services you use, and GitHub once a day to check for updates. Details: PRIVACY.md on GitHub")
                LabeledContent("Accessibility", value: "Not used")
                LabeledContent("Full Disk Access", value: "Not used")
                LabeledContent("Telemetry / analytics", value: "None")
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Sign out of Claude, ChatGPT and Codex in AI Island? Your accounts and chats aren't affected.",
                            isPresented: $confirmSignOut) {
            Button("Sign out", role: .destructive) {
                RemoteWebViewPool.shared.clearAll()
                WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                                                        modifiedSince: .distantPast) { done = true }
            }
        }
    }
}

/// Sign-in carried over from the user's browser, for sites whose sign-in can't run inside the island.
/// Rarely needed, so it stays folded.
/// Claude Code's hooks as the status source: asks first, says exactly what goes into settings.json.
private struct ClaudeHooksRow: View {
    @ViewState private var on = ClaudeHooks.isInstalled
    @ViewState private var asking = false
    @ViewState private var error: String?

    var body: some View {
        Toggle(isOn: Binding(get: { on }, set: { want in want ? (asking = true) : change(false) })) {
            Text("Get the status from Claude Code's hooks")
            Text("More reliable: Claude Code itself reports each prompt, question and finished turn. Names still come from its session list.")
        }
        .alert("Add AI Island's hook to Claude Code?", isPresented: $asking) {
            Button("Add Hook") { change(true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("""
            AI Island will add one hook to \(ClaudeHooks.settingsFile.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")) for these events: \(ClaudeHooks.events.joined(separator: ", ")).

            The hook is a single shell line: it appends the event (chat id, event name, message) to ~/Library/Application Support/AI Island/claude-hooks.log and exits. It doesn't change or slow down Claude Code, and nothing leaves this Mac.

            Your other settings stay as they are; a copy of the file is kept as settings.json.aiisland-backup. Turning this off removes only AI Island's hook.
            """)
        }
        .alert("Couldn't change Claude Code's settings", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") {}
        } message: { Text(error ?? "") }
    }

    private func change(_ install: Bool) {
        do {
            if install { try ClaudeHooks.install() } else { try ClaudeHooks.uninstall() }
        } catch {
            self.error = error.localizedDescription
        }
        on = ClaudeHooks.isInstalled
        NotificationCenter.default.post(name: .aiislandClaudeHooksChanged, object: nil)
    }
}

private struct SessionImportRow: View {
    @ViewState private var site = SessionImport.Service.claude.host
    @ViewState private var other = ""
    private static let otherTag = "other"

    private var service: SessionImport.Service? {
        if site == Self.otherTag {
            let s = SessionImport.Service(host: other)
            return s.host.contains(".") ? s : nil
        }
        return SessionImport.Service.choices.first { $0.host == site }
    }

    var body: some View {
        Picker(selection: $site) {
            ForEach(SessionImport.Service.choices) { Text($0.title).tag($0.host) }
            Divider()
            Text("Other site…").tag(Self.otherTag)
        } label: {
            Text("Sign in from your browser")
            Text("For when passkeys or Google can't run in the island. Copies the sign-in from Chrome, Firefox, Arc, Brave, Edge and others, or from cookies you paste (Safari and any browser). Always asks first.")
        }
        if site == Self.otherTag {
            TextField("Site", text: $other, prompt: Text("example.com"))
        }
        HStack {
            Spacer()
            Button("Paste Cookies…") { if let service { Task { await BrowserSignIn.paste(for: service) } } }
            Button("Sign In from Browser…") { if let service { Task { await BrowserSignIn.run(for: service) } } }
        }
        .disabled(service == nil)
    }
}

/// One shortcut: click to record new keys, × to have none, "Set shortcut" to bring one back.
private struct ShortcutRow: View {
    let title: String
    @Binding var spec: HotKeySpec?
    let fallback: HotKeySpec

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                if let current = spec {
                    HotKeyRecorder(spec: Binding(get: { current }, set: { spec = $0 }))
                    Button { spec = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("No shortcut")
                } else {
                    Button("Set shortcut") { spec = fallback }
                }
            }
        }
    }
}

/// Click, then press the new shortcut (must include ⌘, ⌥ or ⌃).
struct HotKeyRecorder: View {
    @Binding var spec: HotKeySpec
    @ViewState private var recording = false
    @ViewState private var monitor: Any?

    var body: some View {
        Button(recording ? "Press shortcut…" : spec.displayString) {
            recording ? stop() : start()
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let keyCode = event.keyCode
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            MainActor.assumeIsolated {
                if keyCode == 53 { stop(); return } // Esc cancels
                guard !mods.intersection([.command, .option, .control]).isEmpty else { return }
                spec = HotKeySpec(keyCode: UInt32(keyCode), modifiers: mods.rawValue)
                stop()
            }
            return nil // swallow keys while recording
        }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

extension Notification.Name {
    /// Opens the settings window (object: the page number).
    static let aiislandOpenSettings = Notification.Name("AIIslandOpenSettings")
    static let previewIslandAnimation = Notification.Name("AIIslandPreviewAnimation")
    static let previewFinishFeedback = Notification.Name("AIIslandPreviewFinishFeedback")
}

enum AppLifecycle {
    private static var relaunching = false

    /// Quits and starts a fresh copy of the app (unless quitting is cancelled).
    static func relaunch() {
        relaunching = true
        NSApp.terminate(nil)
        relaunching = false // only reached if the quit was cancelled
    }

    /// Called when the app really is quitting.
    static func willTerminate() {
        guard relaunching else { return }
        let path = Bundle.main.bundlePath
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 0.6; /usr/bin/open \"$0\"", path] // path passed as an argument, not interpolated
        try? p.run()
    }
}
