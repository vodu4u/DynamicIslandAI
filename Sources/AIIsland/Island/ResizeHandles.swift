import AppKit

/// Native-feeling resize: invisible zones along the left, right and bottom edges and the two bottom
/// corners, showing the system resize cursors. Width changes symmetrically so the panel stays centred
/// under the notch; the top edge is anchored to the menu bar.
final class ResizeHandleView: NSView {
    enum Edge { case left, right, bottom, bottomLeft, bottomRight }

    let edge: Edge
    /// (new width, new height) while dragging; the controller applies limits and the frame.
    var onResize: ((CGFloat, CGFloat) -> Void)?
    var onResizeStateChanged: ((Bool) -> Void)?
    var onDoubleClick: (() -> Void)?
    var currentSize: () -> CGSize = { .zero }

    private var startMouse: CGPoint = .zero
    private var startSize: CGSize = .zero
    private var trackingArea: NSTrackingArea?
    /// Past a few points of movement: a click's jitter must not resize anything.
    private var dragging = false
    private var doubleClick = false

    init(edge: Edge) {
        self.edge = edge
        super.init(frame: .zero)
        wantsLayer = true
        // Practically invisible, but non-zero so the window server delivers mouse events here
        // (fully transparent pixels of a borderless window can be click-through).
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.004).cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func cursorUpdate(with event: NSEvent) { cursor.set() }
    override func mouseEntered(with event: NSEvent) { cursor.set() }
    override func mouseExited(with event: NSEvent) {
        if NSEvent.pressedMouseButtons == 0 { NSCursor.arrow.set() }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        startMouse = NSEvent.mouseLocation
        startSize = currentSize()
        dragging = false
        doubleClick = event.clickCount == 2
        onResizeStateChanged?(true)
        cursor.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard !doubleClick else { return }
        let p = NSEvent.mouseLocation
        if !dragging {
            guard hypot(p.x - startMouse.x, p.y - startMouse.y) >= 3 else { return }
            dragging = true
            startMouse = p // from here, so it doesn't jump
        }
        let dx = p.x - startMouse.x
        let dy = p.y - startMouse.y
        var w = startSize.width
        var h = startSize.height
        switch edge {
        case .left, .bottomLeft: w = startSize.width - 2 * dx
        case .right, .bottomRight: w = startSize.width + 2 * dx
        case .bottom: break
        }
        switch edge {
        case .bottom, .bottomLeft, .bottomRight: h = startSize.height - dy
        default: break
        }
        onResize?(w, h)
        cursor.set()
    }

    override func mouseUp(with event: NSEvent) {
        if doubleClick { onDoubleClick?() }
        doubleClick = false
        onResizeStateChanged?(false)
        if !(window?.frame.contains(NSEvent.mouseLocation) ?? false) { NSCursor.arrow.set() }
    }

    private var cursor: NSCursor {
        if #available(macOS 15.0, *) {
            let position: NSCursor.FrameResizePosition = switch edge {
            case .left: .left
            case .right: .right
            case .bottom: .bottom
            case .bottomLeft: .bottomLeft
            case .bottomRight: .bottomRight
            }
            return NSCursor.frameResize(position: position, directions: .all)
        }
        return switch edge {
        case .left, .right: .resizeLeftRight
        case .bottom: .resizeUpDown
        case .bottomLeft, .bottomRight: .crosshair
        }
    }
}

extension IslandContainerView {
    /// Places the resize zones around the visible island shape (in this view's coordinates).
    func layoutResizeHandles(_ handles: [ResizeHandleView], shape: CGRect, cornerRadius: CGFloat, enabled: Bool) {
        let outer: CGFloat = 7   // reach outside the shape, in the shadow margin
        let inner: CGFloat = 3   // and a little inside it
        let corner: CGFloat = max(cornerRadius, 14)
        for handle in handles {
            handle.isHidden = !enabled
            guard enabled else { continue }
            let f: CGRect = switch handle.edge {
            case .left:
                CGRect(x: shape.minX - outer, y: shape.minY + corner, width: outer + inner, height: shape.height - corner - 40)
            case .right:
                CGRect(x: shape.maxX - inner, y: shape.minY + corner, width: outer + inner, height: shape.height - corner - 40)
            case .bottom:
                CGRect(x: shape.minX + corner, y: shape.minY - outer, width: shape.width - 2 * corner, height: outer + inner)
            case .bottomLeft:
                CGRect(x: shape.minX - outer, y: shape.minY - outer, width: corner + outer, height: corner + outer)
            case .bottomRight:
                CGRect(x: shape.maxX - corner, y: shape.minY - outer, width: corner + outer, height: corner + outer)
            }
            handle.frame = f
        }
    }
}
