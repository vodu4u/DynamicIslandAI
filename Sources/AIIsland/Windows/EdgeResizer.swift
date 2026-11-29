import AppKit

/// While an app window is live in the island, thin invisible zones sit over its edges (above the
/// window) so dragging an edge resizes the *island* — the window follows — and the window's own
/// resize edges are never reached.
final class EdgeResizer {
    let handles: [ResizeHandleView] = [.left, .right, .bottom, .bottomLeft, .bottomRight].map { ResizeHandleView(edge: $0) }
    private lazy var panels: [NSPanel] = handles.map { handle in
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.level = .floating // above the app window, below the island header
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.animationBehavior = .none
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        p.contentView = handle
        return p
    }

    /// `body` = visible island body below the header (AppKit coordinates).
    func show(around body: CGRect, cornerRadius: CGFloat) {
        let outer: CGFloat = 10, inner = IslandLayout.border + 3
        let corner = max(cornerRadius, 16)
        for (panel, handle) in zip(panels, handles) {
            let f: CGRect = switch handle.edge {
            case .left: CGRect(x: body.minX - outer, y: body.minY + corner, width: outer + inner, height: body.height - corner)
            case .right: CGRect(x: body.maxX - inner, y: body.minY + corner, width: outer + inner, height: body.height - corner)
            case .bottom: CGRect(x: body.minX + corner, y: body.minY - outer, width: body.width - 2 * corner, height: outer + inner)
            case .bottomLeft: CGRect(x: body.minX - outer, y: body.minY - outer, width: corner + outer, height: corner + outer)
            case .bottomRight: CGRect(x: body.maxX - corner, y: body.minY - outer, width: corner + outer, height: corner + outer)
            }
            panel.setFrame(f, display: false)
            panel.orderFrontRegardless()
        }
    }

    func hide() { panels.forEach { $0.orderOut(nil) } }
}
