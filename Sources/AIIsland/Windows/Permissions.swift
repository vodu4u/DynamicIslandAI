import AppKit
@preconcurrency import ApplicationServices
import Observation

/// The two macOS permissions window mode uses.
/// - Accessibility: required — to find, move and show other apps' windows.
/// - Screen Recording: optional — a live snapshot of the window makes the open/close animation smooth.
@Observable
final class Permissions {
    static let shared = Permissions()

    private(set) var accessibility = AXIsProcessTrusted()
    private(set) var screenRecording = CGPreflightScreenCaptureAccess()

    func refresh() {
        let ax = AXIsProcessTrusted()
        let sr = CGPreflightScreenCaptureAccess()
        if ax != accessibility { accessibility = ax }
        if sr != screenRecording { screenRecording = sr }
    }

    /// Shows the system prompt (once) and opens the right pane in System Settings.
    func requestAccessibility() {
        // "AXTrustedCheckOptionPrompt" = kAXTrustedCheckOptionPrompt (a C global Swift 6 won't read directly).
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    func requestScreenRecording() {
        if !CGRequestScreenCaptureAccess() {
            open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        }
        refresh()
    }

    private func open(_ url: String) {
        if let u = URL(string: url) { NSWorkspace.shared.open(u) }
    }
}
