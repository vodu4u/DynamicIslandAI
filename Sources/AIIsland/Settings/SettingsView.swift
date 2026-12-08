import AppKit
import ServiceManagement
import SwiftUI
import WebKit

final class SettingsWindowController {
    private var window: NSWindow?
    private let settings: AppSettings
    private let codex: CodexStore

    init(settings: AppSettings, codex: CodexStore) {
        self.settings = settings
        self.codex = codex
    }

    /// The settings window is a normal window, so opening it (explicitly) activates the app.
    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
                             styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "AI Island Settings"
            w.isReleasedWhenClosed = false
            w.contentViewController = NSHostingController(rootView: SettingsView(settings: settings, codex: codex))
            w.center()
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @Bindable var settings: AppSettings
    let codex: CodexStore
    @State var tab = 0

    private static let sections: [(title: String, symbol: String)] = [
        ("General", "gearshape"), ("AI", "sparkles"), ("Shortcuts", "keyboard"), ("Appearance", "paintbrush"), ("Privacy", "lock"),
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
                case 1: AISettings(settings: settings, codex: codex)
                case 2: ShortcutSettings(settings: settings)
                case 3: AppearanceSettings(settings: settings)
                case 4: PrivacySettings()
                default: GeneralSettings(settings: settings)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 720, minHeight: 560)
    }
}

/// Which AI services the island has, and each one's options (shown only while it's on).
private struct AISettings: View {
    @Bindable var settings: AppSettings
    @Bindable var codex: CodexStore
    @State private var notifyBlocked = false

    var body: some View {
        Form {
            Section {
                toggle(.claude, detail: "claude.ai/code — the same chats as Claude Desktop (Remote Control)")
                if settings.isEnabled(.claude) {
                    Toggle("Show Claude Desktop chats' status in the notch", isOn: $settings.claudeStatus)
                        .help("Working, done, or waiting for you — read from Claude Code's own session list, never changed.")
                }
            }
            Section {
                toggle(.codex, detail: CodexClient.executable() == nil ? "Needs the ChatGPT app or the Codex CLI" : "Runs Codex on this Mac with your ChatGPT account")
                if settings.isEnabled(.codex) {
                    Picker("Permissions for new messages", selection: $codex.permissions) {
                        ForEach(CodexPermissions.allCases) { Text($0.label).tag($0) }
                    }
                    Text(codex.permissions.detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Chats") {
                Toggle("Reopen the last chat when AI Island starts", isOn: $settings.reopenLastChat)
                    .help("In every AI tab: Claude, Codex.")
            }
            Section("When a chat finishes") {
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
                Toggle("Also while the island is open", isOn: $settings.finishFeedbackWhenOpen)
                Button("Try it") { NotificationCenter.default.post(name: .previewFinishFeedback, object: nil) }
                    .help("Plays the sound and the notch animation now (the animation shows while the island is closed)")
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
            SessionImportSection()
        }
        .formStyle(.grouped)
    }

    private func toggle(_ tab: WebTab, detail: String) -> some View {
        Toggle(isOn: Binding(get: { settings.isEnabled(tab) }, set: { settings.setEnabled(tab, $0) })) {
            Text(tab.title)
            Text(detail)
        }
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
            Section("Mouse · over the island") {
                ForEach(MouseButton.allCases) { button in
                    Picker(button.title, selection: Binding(get: { settings.action(for: button) }, set: { settings.setAction($0, for: button) })) {
                        ForEach(IslandAction.allCases) { Text($0.title).tag($0) }
                    }
                }
                Picker(selection: $settings.mouseSwipeButton) {
                    Text("Off").tag("")
                    ForEach(MouseButton.allCases) { Text($0.title.replacingOccurrences(of: " (click)", with: "")).tag($0.rawValue) }
                } label: {
                    Text("Hold and move left or right to switch tabs")
                    Text("A click without moving still does the button's action above. Another app that already uses this button (e.g. LinearMouse) may catch it first.")
                }
                LabeledContent("Right click on a tab", value: "Reload · Close")
            }
            Section {
                Toggle(isOn: $settings.swipeTabs) {
                    Text("Swipe left or right on the top bar to switch tabs")
                    Text("Only on the top bar, so pages and chats scroll as usual")
                }
                Toggle("Swipe up on the top bar to close the island", isOn: $settings.swipeClose)
            } header: { Text("Trackpad · two fingers") }
            Button("Restore defaults") {
                settings.shortcuts = IslandShortcut.defaults
                settings.hotKey = .default
                settings.mouseActions = [:]
                settings.mouseSwipeButton = "wheel"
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
    @State private var loginError: String?

    var body: some View {
        Form {
            Section("Your tabs") {
                if settings.customTabs.isEmpty { Text("None yet").foregroundStyle(.secondary) }
                ForEach(settings.customTabs) { tab in
                    LabeledContent(tab.title) {
                        Text(tab.host).foregroundStyle(.secondary)
                        Button("Remove", role: .destructive) { settings.removeCustomTab(tab) }
                    }
                }
                Text("Add your own tabs (e.g. Discord) with + in the island's top bar. Claude and Codex are turned on or off under AI.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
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
                    Button("Relaunch") { AppLifecycle.relaunch() }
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
            Section("Opening and closing") {
                Picker("Opening", selection: $settings.openAnimationRaw) {
                    ForEach(IslandAnimation.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Picker("Closing", selection: $settings.closeAnimationRaw) {
                    ForEach(IslandAnimation.allCases) { Text($0.title).tag($0.rawValue) }
                }
                slider("Speed", $settings.animationSpeed, 0.5...2, "×", step: 0.1)
                Button("Preview") { NotificationCenter.default.post(name: .previewIslandAnimation, object: nil) }
            }
            Section("Switching tabs") {
                Picker("Animation", selection: $settings.tabAnimationRaw) {
                    ForEach(TabAnimation.allCases) { Text($0.title).tag($0.rawValue) }
                }
                if settings.tabAnimation != .none {
                    slider("Speed", $settings.tabAnimationSpeed, 0.5...2, "×", step: 0.1)
                }
            }
            Section("Where it shows") {
                Toggle("Over full-screen apps", isOn: $settings.showInFullscreen)
                Toggle("In screenshots & screen recordings", isOn: $settings.showInScreenshots)
            }
            slider("Corner radius", $settings.cornerRadius, 8...36, "pt")
            Toggle("Liquid Glass panel (macOS 26)", isOn: $settings.liquidGlass)
            Toggle("Compact status indicator", isOn: $settings.compactIndicator)
            Text("Resize the island by dragging its left, right or bottom edge.")
                .font(.caption).foregroundStyle(.secondary)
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
    @State private var confirmSignOut = false
    @State private var done = false

    var body: some View {
        Form {
            Section("Sign-ins") {
                Text("AI Island hosts the official web apps (claude.ai, chatgpt.com). Their sign-ins and site data live in AI Island's own web storage, separate from your browsers.")
                    .font(.caption).foregroundStyle(.secondary)
                Button(done ? "Signed out" : "Sign out of all services…", role: .destructive) { confirmSignOut = true }
                    .disabled(done)
            }
            Section("What AI Island uses") {
                LabeledContent("Claude Desktop", value: "Reads ~/.claude/sessions (read-only) for the notch indicator")
                LabeledContent("Accessibility", value: "Not used")
                LabeledContent("Full Disk Access", value: "Not used")
                LabeledContent("Network", value: "Only the hosted services themselves")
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
private struct SessionImportSection: View {
    @State private var importService: SessionImport.Service = .claude
    @State private var cookieHeader = ""
    @State private var importResult: String?

    var body: some View {
        Section("Import session from your browser") {
            Text("For services whose sign-in can't run inside the island (passkeys, Google): sign in in your browser, open DevTools → Network → any request to the site → Request Headers, copy the value of “cookie”, and paste it here. It works like a normal sign-in and is stored only in AI Island's web storage. Never share this text — it gives access to your account.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Picker("Service", selection: $importService) {
                ForEach(SessionImport.Service.allCases) { Text($0.title).tag($0) }
            }
            SecureField("Paste the cookie header", text: $cookieHeader)
            HStack {
                if let importResult { Text(importResult).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Import") {
                    let header = cookieHeader
                    cookieHeader = "" // don't keep it around
                    Task {
                        let n = await SessionImport.importSession(header, for: importService)
                        importResult = n > 0 ? "Imported \(n) cookies — the page reloaded." : "Nothing to import — check the copied text."
                    }
                }
                .disabled(cookieHeader.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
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
    @State private var recording = false
    @State private var monitor: Any?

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
