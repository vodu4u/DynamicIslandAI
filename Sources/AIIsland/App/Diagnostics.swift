import AppKit
import ScreenCaptureKit

/// Headless checks for the mirror mode, run from Terminal against the built app:
///   "AI Island.app/Contents/MacOS/AIIsland" --diag-type <bundle id> "<text>"   (typing into a background app)
///   "AI Island.app/Contents/MacOS/AIIsland" --diag-mirror <bundle id>          (frames from a window stream)
enum Diagnostics {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--diag-type"), i + 2 < args.count {
            Task { await typeText(bundleID: args[i + 1], text: args[i + 2]); exit(0) }
            return true
        }
        if let i = args.firstIndex(of: "--diag-top"), i + 1 < args.count {
            Task { topPlacement(bundleID: args[i + 1]); exit(0) }
            return true
        }
        if let i = args.firstIndex(of: "--diag-mirror"), i + 1 < args.count {
            Task { await mirrorFrames(bundleID: args[i + 1]); exit(0) }
            return true
        }
        return false
    }

    private static func app(_ bundleID: String) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    }

    private static func typeText(bundleID: String, text: String) async {
        print("accessibility trusted:", AXIsProcessTrusted())
        guard let app = app(bundleID) else { return print("app not running") }
        print("target active:", app.isActive)
        for ch in text {
            let s = String(ch)
            guard let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                              context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: 0),
                  let up = NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                            context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: 0)
            else { continue }
            InputForwarder.key(down, down: true, to: app.processIdentifier)
            InputForwarder.key(up, down: false, to: app.processIdentifier)
            try? await Task.sleep(for: .milliseconds(15))
        }
        print("sent \(text.count) characters")
    }

    /// Can another app's window be placed under the menu bar (top edge at y = 0)?
    private static func topPlacement(bundleID: String) {
        guard let app = app(bundleID), let w = AXWindow.windows(of: app.processIdentifier).first else { return print("no window") }
        print("before:", w.frame ?? .null, "title bar:", w.titleBarHeight)
        w.setFrame(CGRect(x: 300, y: 0, width: 600, height: 400))
        print("asked y=0 → got:", w.frame ?? .null)
        w.setFrame(CGRect(x: 300, y: 10, width: 600, height: 400))
        print("asked y=10 → got:", w.frame ?? .null)
        w.setSize(CGSize(width: 3000, height: 400))
        print("asked width 3000 → got:", w.frame ?? .null)
    }

    private static func mirrorFrames(bundleID: String) async {
        print("screen recording (preflight):", CGPreflightScreenCaptureAccess())
        do {
            let c = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            print("ScreenCaptureKit OK, windows:", c.windows.count)
        } catch {
            print("ScreenCaptureKit error:", error.localizedDescription)
        }
        guard let app = app(bundleID), let window = AXWindow.windows(of: app.processIdentifier).first,
              let id = window.findWindowID() else { return print("no window") }
        let mirror = WindowMirror()
        let ok = await mirror.start(windowID: id)
        print("stream started:", ok)
        try? await Task.sleep(for: .seconds(2))
        print("renderer status:", mirror.displayLayer.sampleBufferRenderer.status.rawValue, "(1 = rendering)")
        await mirror.stop()
    }
}
