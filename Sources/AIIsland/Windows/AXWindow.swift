import AppKit
import ApplicationServices

/// Another app's window, via the public Accessibility API.
/// Frames are in "global top-left" coordinates (origin at the top-left of the primary display, y down),
/// the same space CGWindowList uses. `ScreenCoordinates` converts to/from AppKit's bottom-left space.
final class AXWindow {
    let element: AXUIElement
    let pid: pid_t

    init(element: AXUIElement, pid: pid_t) {
        self.element = element
        self.pid = pid
    }

    /// The window under a point (top-left coordinates), if it belongs to another app.
    static func at(_ point: CGPoint) -> AXWindow? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
              var element = hit else { return nil }
        for _ in 0..<32 {
            if (element.string(kAXRoleAttribute) ?? "") == kAXWindowRole { break }
            if let window: AXUIElement = element.value(kAXWindowAttribute) { element = window; break }
            guard let parent: AXUIElement = element.value(kAXParentAttribute) else { return nil }
            element = parent
        }
        guard (element.string(kAXRoleAttribute) ?? "") == kAXWindowRole else { return nil }
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        guard pid != ProcessInfo.processInfo.processIdentifier else { return nil }
        return AXWindow(element: element, pid: pid)
    }

    /// All windows of an app (used to recover windows parked by a previous run).
    static func windows(of pid: pid_t) -> [AXWindow] {
        let app = AXUIElementCreateApplication(pid)
        let list: [AXUIElement] = app.value(kAXWindowsAttribute) ?? []
        return list.map { AXWindow(element: $0, pid: pid) }
    }

    var frame: CGRect? {
        guard let pos: AXValue = element.value(kAXPositionAttribute), let size: AXValue = element.value(kAXSizeAttribute) else {
            return nil
        }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pos, .cgPoint, &p)
        AXValueGetValue(size, .cgSize, &s)
        return CGRect(origin: p, size: s)
    }

    func setFrame(_ rect: CGRect) {
        // Size → position → size: some apps clamp the size against the old position.
        setSize(rect.size)
        setPosition(rect.origin)
        setSize(rect.size)
    }

    func setPosition(_ p: CGPoint) {
        var p = p
        if let v = AXValueCreate(.cgPoint, &p) { AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, v) }
    }

    func setSize(_ s: CGSize) {
        var s = s
        if let v = AXValueCreate(.cgSize, &s) { AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, v) }
    }

    var title: String? { element.string(kAXTitleAttribute) }

    /// Height of the window's title bar area (down to just below the traffic-light buttons), measured
    /// from the close button. Used to tuck the title bar under the island's header.
    var titleBarHeight: CGFloat {
        guard let frame,
              let close: AXUIElement = element.value(kAXCloseButtonAttribute),
              let pos: AXValue = close.value(kAXPositionAttribute), let size: AXValue = close.value(kAXSizeAttribute)
        else { return 28 }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pos, .cgPoint, &p)
        AXValueGetValue(size, .cgSize, &s)
        let height = (p.y - frame.minY) * 2 + s.height // buttons sit vertically centred in the title bar
        return min(max(height.rounded(), 20), 64)
    }

    /// False once the window was closed or its app quit.
    var isAlive: Bool { element.string(kAXRoleAttribute) != nil }

    var isMinimized: Bool {
        get { (element.value(kAXMinimizedAttribute) as CFBoolean?).map(CFBooleanGetValue) ?? false }
        set { AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, newValue ? kCFBooleanTrue : kCFBooleanFalse) }
    }

    func raise() {
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
    }

    var app: NSRunningApplication? { NSRunningApplication(processIdentifier: pid) }

    /// Brings the window's app to the front (it must be active to receive typing).
    func activateApp() {
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }

    /// Matches this window in CGWindowList (for snapshots and window ordering) by owner and frame.
    func findWindowID() -> CGWindowID? {
        guard let frame else { return nil }
        let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let candidates = list.filter { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
        func bounds(_ d: [String: Any]) -> CGRect {
            guard let b = d[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b) else { return .null }
            return r
        }
        let best = candidates.min { a, b in
            distance(bounds(a), frame) < distance(bounds(b), frame)
        }
        guard let best, distance(bounds(best), frame) < 8 else { return nil }
        return best[kCGWindowNumber as String] as? CGWindowID
    }

    private func distance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        guard !a.isNull else { return .infinity }
        return abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.width - b.width) + abs(a.height - b.height)
    }
}

private extension AXUIElement {
    func value<T>(_ attribute: String) -> T? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, attribute as CFString, &ref) == .success, let ref else { return nil }
        return ref as? T
    }

    func string(_ attribute: String) -> String? { value(attribute) as String? }
}

/// AppKit (bottom-left origin) ↔ global top-left coordinates.
enum ScreenCoordinates {
    private static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    static func toTopLeft(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func toTopLeft(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    static func toAppKit(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}
