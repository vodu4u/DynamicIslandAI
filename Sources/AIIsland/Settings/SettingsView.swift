import AppKit
import ServiceManagement
import SwiftUI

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
            PrivacySettings().tabItem { Label("Permissions", systemImage: "lock") }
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
            Section("Windows in the island") {
                Picker("Show the window", selection: $settings.windowModeRaw) {
                    Text("Real window (mirror over full-screen apps)").tag("auto")
                    Text("Always as a mirror").tag("always")
                }
                Text("Drag any window by its title bar up to the notch to add it as a tab. Right-click a tab icon to put the window back on the desktop. Windows can't be shown over apps in macOS full-screen mode — keep that app in a maximized window instead (double-click its title bar).")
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
            }
            Section("System") {
                Toggle("Launch at login", isOn: Binding(get: { settings.launchAtLogin }, set: { on in setLaunchAtLogin(on) }))
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
                Toggle("Show menu bar icon", isOn: $settings.showMenuBarIcon)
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
    private let permissions = Permissions.shared

    var body: some View {
        Form {
            Section("Permissions") {
                LabeledContent("Accessibility") {
                    if permissions.accessibility {
                        Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button("Allow…") { permissions.requestAccessibility() }
                    }
                }
                Text("Required: finds, moves and shows the windows you add to the island.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Screen Recording") {
                    if permissions.screenRecording {
                        Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button("Allow…") { permissions.requestScreenRecording() }
                    }
                }
                Text("Optional: a still image of the window makes opening and closing smooth. Nothing is recorded or saved.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Windows") {
                Button("Put all windows back on the desktop") {
                    NotificationCenter.default.post(name: .releaseAllIslandWindows, object: nil)
                }
            }
            Section("What AI Island uses") {
                LabeledContent("Claude Desktop", value: "Reads ~/.claude/sessions (read-only) for the notch indicator")
                LabeledContent("Network", value: "None")
                LabeledContent("Telemetry / analytics", value: "None")
            }
        }
        .formStyle(.grouped)
        .onAppear { permissions.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions.refresh()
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
    static let releaseAllIslandWindows = Notification.Name("AIIslandReleaseAllWindows")
}

enum AppLifecycle {
    /// Starts a fresh copy of the app right after this one quits.
    static func relaunch() {
        let path = Bundle.main.bundlePath
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 0.6; /usr/bin/open \"$0\"", path] // path passed as an argument, not interpolated
        try? p.run()
        NSApp.terminate(nil)
    }
}
