import AppKit
import SwiftUI

/// The island's body drawn *behind* a live app window: the window sits on it like content inside the
/// island, while the island's header stays above. Click-through; ordered directly below the window.
final class WindowBackdrop {
    private let panel: NSPanel

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.level = .normal
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    }

    func show(frame: CGRect, cornerRadius: CGFloat, glass: Bool, below windowID: CGWindowID?) {
        panel.contentView = NSHostingView(rootView: BackdropShape(cornerRadius: cornerRadius, glass: glass))
        panel.setFrame(frame, display: true)
        if let windowID {
            panel.order(.below, relativeTo: Int(windowID))
        } else {
            panel.orderFront(nil)
        }
    }

    func hide() { panel.orderOut(nil) }

    var frame: CGRect? { panel.isVisible ? panel.frame : nil }
}

private struct BackdropShape: View {
    let cornerRadius: CGFloat
    let glass: Bool

    var body: some View {
        let shape = UnevenRoundedRectangle(bottomLeadingRadius: cornerRadius, bottomTrailingRadius: cornerRadius)
        ZStack {
            if #available(macOS 26.0, *), glass {
                Color.clear.glassEffect(.regular.tint(.black.opacity(0.25)), in: shape)
            } else {
                shape.fill(Color.black)
            }
        }
    }
}
