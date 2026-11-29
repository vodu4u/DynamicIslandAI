import AppKit
import SwiftUI

/// Shows a mirrored app window inside the island and passes the user's typing (and, experimentally,
/// clicks and scrolling) through to that app. Esc closes the island.
final class MirrorView: NSView {
    struct Target {
        var pid: pid_t
        var windowID: CGWindowID?
        /// The real window's frame (global top-left coordinates).
        var windowFrame: () -> CGRect?
        /// The window's title bar height, hidden under the island header.
        var titleBarHeight: CGFloat
    }

    var target: Target?
    var onEscape: (() -> Void)?
    var onKeystroke: (() -> Void)?
    private let displayLayer: CALayer

    init(displayLayer: CALayer) {
        self.displayLayer = displayLayer
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true
        layer?.cornerRadius = 10
        layer?.addSublayer(displayLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let scale = currentScale
        let size = target?.windowFrame()?.size ?? bounds.size
        displayLayer.frame = CGRect(x: 0, y: -(target?.titleBarHeight ?? 0) * scale,
                                    width: bounds.width, height: size.height * scale)
        CATransaction.commit()
    }

    /// View points per window point (the mirror is scaled to the view's width).
    private var currentScale: CGFloat {
        guard let w = target?.windowFrame()?.width, w > 0 else { return 1 }
        return bounds.width / w
    }

    /// View point → the matching point in the real window (global top-left coordinates).
    private func windowPoint(for event: NSEvent) -> CGPoint? {
        guard let target, let frame = target.windowFrame() else { return nil }
        let local = convert(event.locationInWindow, from: nil)
        let scale = currentScale
        return CGPoint(x: frame.minX + local.x / scale, y: frame.minY + local.y / scale + target.titleBarHeight)
    }

    // MARK: Keyboard — reliable

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape?(); return }
        guard let target else { return }
        onKeystroke?()
        InputForwarder.key(event, down: true, to: target.pid)
    }

    override func keyUp(with event: NSEvent) {
        guard let target, event.keyCode != 53 else { return }
        InputForwarder.key(event, down: false, to: target.pid)
    }

    override func flagsChanged(with event: NSEvent) {
        guard let target else { return }
        InputForwarder.flagsChanged(event, to: target.pid)
    }

    /// ⌘C/⌘V/⌘A… reach us as key equivalents: forward them to the app as well.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, let target, event.type == .keyDown else { return false }
        InputForwarder.key(event, down: true, to: target.pid)
        InputForwarder.key(event, down: false, to: target.pid)
        return true
    }

    // MARK: Mouse — experimental

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        forward(.leftMouseDown, event)
    }

    override func mouseDragged(with event: NSEvent) { forward(.leftMouseDragged, event) }
    override func mouseUp(with event: NSEvent) { forward(.leftMouseUp, event) }
    override func rightMouseDown(with event: NSEvent) { forward(.rightMouseDown, event) }
    override func rightMouseUp(with event: NSEvent) { forward(.rightMouseUp, event) }

    override func scrollWheel(with event: NSEvent) {
        guard let target, let p = windowPoint(for: event) else { return }
        let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        InputForwarder.scroll(dx: event.scrollingDeltaX * factor, dy: event.scrollingDeltaY * factor,
                              at: p, windowID: target.windowID, to: target.pid)
    }

    private func forward(_ type: CGEventType, _ event: NSEvent) {
        guard let target, let p = windowPoint(for: event) else { return }
        InputForwarder.mouse(type, at: p, clickCount: event.clickCount, windowID: target.windowID, to: target.pid)
    }
}

struct MirrorRepresentable: NSViewRepresentable {
    let view: MirrorView
    func makeNSView(context: Context) -> MirrorView { view }
    func updateNSView(_ nsView: MirrorView, context: Context) { nsView.needsLayout = true }
}
