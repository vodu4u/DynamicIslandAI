import AppKit

/// Where the physical notch is. Falls back to a notch-sized pill under the menu bar on
/// screens without one (external displays, older Macs).
struct NotchGeometry: Equatable {
    var screenFrame: CGRect
    var notchWidth: CGFloat
    var notchHeight: CGFloat
    var hasNotch: Bool

    var centerX: CGFloat { screenFrame.midX }
    var top: CGFloat { screenFrame.maxY }

    static func current() -> NotchGeometry {
        let screen = preferredScreen()
        let frame = screen?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        if let screen, screen.safeAreaInsets.top > 0,
           let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            return NotchGeometry(screenFrame: frame,
                                 notchWidth: frame.width - left.width - right.width,
                                 notchHeight: screen.safeAreaInsets.top,
                                 hasNotch: true)
        }
        let menuBar = screen.map { $0.frame.maxY - $0.visibleFrame.maxY } ?? 24
        return NotchGeometry(screenFrame: frame, notchWidth: 190, notchHeight: max(menuBar, 24), hasNotch: false)
    }

    /// Prefer the built-in display with a notch; otherwise the main screen.
    private static func preferredScreen() -> NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens.first
    }
}
