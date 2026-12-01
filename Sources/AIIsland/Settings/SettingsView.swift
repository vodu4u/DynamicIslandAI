import AppKit
import ServiceManagement
import SwiftUI
import WebKit

final class SettingsWindowController {
    private var window: NSWindow?
    private let settings: AppSettings

    init(settings: AppSettings) {
        self.settings = settings
    }

    /// The settings window is a normal window, so opening it (explicitly) activates the app.
    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 500),
                             styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "AI Island Settings"
            w.isReleasedWhenClosed = false
            w.contentViewController = NSHostingController(rootView: SettingsView(settings: settings))
            w.center()
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @Bindable var settings: AppSettings

    var body: some View {
        TabView {
            GeneralSettings(settings: settings).tabItem { Label("General", systemImage: "gearshape") }
            AppearanceSettings(settings: settings).tabItem { Label("Appearance", systemImage: "paintbrush") }
            PrivacySettings().tabItem { Label("Privacy", systemImage: "lock") }
        }
        .padding(20)
        .frame(width: 520, height: 500)
    }
}

private struct GeneralSettings: View {
    @Bindable var settings: AppSettings
    @State private var loginError: String?

    var body: some View {
        Form {
            Section("Tabs in the island") {
                ForEach(WebTab.builtIns) { tab in
                    Toggle(tab.title, isOn: Binding(
                        get: { !settings.hiddenWebAppsRaw.contains(tab.id) },
                        set: { on in
                            if on { settings.hiddenWebAppsRaw.removeAll { $0 == tab.id } }
                            else { settings.hiddenWebAppsRaw.append(tab.id) }
                        }))
                }
                ForEach(settings.customTabs) { tab in
                    LabeledContent(tab.title) {
                        Text(tab.host).foregroundStyle(.secondary)
                        Button("Remove", role: .destructive) { settings.removeCustomTab(tab) }
                    }
                }
                Text("Add your own tabs (e.g. Discord) with + in the island's top bar. Claude Desktop chats appear in Claude Code when Remote Control is on for them.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section("Behaviour") {
                Toggle("Open on hover", isOn: $settings.openOnHover)
                LabeledContent("Activation delay") {
                    Slider(value: $settings.activationDelayMs, in: 0...1000, step: 50)
                    Text("\(Int(settings.activationDelayMs)) ms").monospacedDigit().frame(width: 64, alignment: .trailing)
                }
                LabeledContent("Closing delay") {
                    Slider(value: $settings.closingDelayMs, in: 0...2000, step: 50)
                    Text("\(Int(settings.closingDelayMs)) ms").monospacedDigit().frame(width: 64, alignment: .trailing)
                }
                LabeledContent("Global shortcut") { HotKeyRecorder(spec: $settings.hotKey) }
                Toggle("Show over full-screen apps", isOn: $settings.showInFullscreen)
                Toggle("Show in screenshots & screen recordings", isOn: $settings.showInScreenshots)
                Toggle("Notify me when a chat finishes or needs me", isOn: Binding(get: { settings.notifyWhenDone }, set: { on in
                    settings.notifyWhenDone = on
                    if on { Task { if await !Notifier.shared.requestPermission() { settings.notifyWhenDone = false } } }
                }))
                .help("A macOS notification when Claude, Codex or a web tab finishes, or Claude or Codex waits for your decision, while the island is closed. Click it to open that chat.")
                Toggle("Show Roblox Studio MCP status", isOn: $settings.showRobloxStatus)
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
            slider("Panel width", $settings.panelWidth, 520...1600, "pt")
            slider("Panel height", $settings.panelHeight, 360...1200, "pt")
            Section("Animation") {
                Picker("Opening", selection: $settings.openAnimationRaw) {
                    ForEach(IslandAnimation.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Picker("Closing", selection: $settings.closeAnimationRaw) {
                    ForEach(IslandAnimation.allCases) { Text($0.title).tag($0.rawValue) }
                }
                slider("Speed", $settings.animationSpeed, 0.5...2, "×", step: 0.1)
                Button("Preview") { NotificationCenter.default.post(name: .previewIslandAnimation, object: nil) }
            }
            slider("Corner radius", $settings.cornerRadius, 8...36, "pt")
            Toggle("Liquid Glass panel (macOS 26)", isOn: $settings.liquidGlass)
            Toggle("Compact status indicator", isOn: $settings.compactIndicator)
            Text("Tip: drag the panel's left, right or bottom edge to resize it.")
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
    @State private var importService: SessionImport.Service = .chatGPT
    @State private var cookieHeader = ""
    @State private var importResult: String?

    var body: some View {
        Form {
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
