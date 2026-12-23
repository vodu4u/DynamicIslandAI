import AppKit
import SwiftUI

/// Clicking and dragging a tab, told apart the way a hand means it. The system's `onDrag` takes a click for a drag
/// after three points, and a tab clicked in passing moved instead of opening.
struct ClickOrDrag: NSViewRepresentable {
    let click: () -> Void
    /// The drag begins; returns the text it carries.
    let drag: () -> String

    func makeNSView(context: Context) -> ClickOrDragView { ClickOrDragView() }
    func updateNSView(_ view: ClickOrDragView, context: Context) { view.click = click; view.drag = drag }
}

final class ClickOrDragView: NSView, NSDraggingSource {
    /// How far the pointer goes before it's a drag.
    static let distance: CGFloat = 10
    var click: () -> Void = {}
    var drag: () -> String = { "" }
    private var down: (at: NSPoint, time: TimeInterval)?

    /// Only presses of the left button: hover, right-click and drops are for what's underneath.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let e = NSApp.currentEvent, e.type == .leftMouseDown, !e.modifierFlags.contains(.control) else { return nil }
        return super.hitTest(point)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        down = (event.locationInWindow, event.timestamp)
    }

    override func mouseUp(with event: NSEvent) {
        // Let go a little outside is still a click: it never became a drag.
        if down != nil { down = nil; click() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = down else { return }
        let p = event.locationInWindow
        guard hypot(p.x - start.at.x, p.y - start.at.y) >= Self.distance else { return }
        // A quick jerk that stays on the tab: a click, once the button is up.
        if event.timestamp - start.time < 0.15, bounds.contains(convert(p, from: nil)) { return }
        down = nil
        let item = NSDraggingItem(pasteboardWriter: drag() as NSString)
        item.setDraggingFrame(bounds, contents: picture())
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = false
    }

    /// The tab as it looks now.
    private func picture() -> NSImage? {
        guard let content = window?.contentView else { return nil }
        let rect = convert(bounds, to: content)
        guard let rep = content.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        content.cacheDisplay(in: rect, to: rep)
        let image = NSImage(size: rect.size)
        image.addRepresentation(rep)
        return image
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? [.copy, .move, .generic] : []
    }
}
