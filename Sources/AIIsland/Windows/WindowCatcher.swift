import AppKit

/// Notices when the user drags another app's window by its title bar up to the notch, and hands the
/// window over on release. Uses global mouse monitors (they observe, never alter, other apps' events)
/// plus Accessibility to identify the window under the cursor.
final class WindowCatcher {
    /// Cursor (AppKit coordinates) is inside the drop zone while dragging a window — or left it.
    var onTargetChanged: ((Bool) -> Void)?
    /// A window was released over the drop zone; `originalFrame` is where it was before the drag.
    var onDrop: ((AXWindow, CGRect) -> Void)?
    /// Drop zone in AppKit coordinates, provided by the island (around the notch).
    var dropZone: () -> CGRect = { .zero }

    private var monitors: [Any] = []
    private var candidate: (window: AXWindow, frame: CGRect, start: CGPoint)?
    private var dragging = false
    private var targeted = false

    func start() {
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseDown() }
        } as Any)
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseDragged() }
        } as Any)
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseUp() }
        } as Any)
    }

    private func mouseDown() {
        reset()
        Permissions.shared.refresh() // the user may have just granted it in System Settings
        guard Permissions.shared.accessibility else { return }
        let p = NSEvent.mouseLocation
        let topLeft = ScreenCoordinates.toTopLeft(p)
        guard let window = AXWindow.at(topLeft), let frame = window.frame else { return }
        // Only title-bar drags (the top strip of the window) — not drags inside its content.
        guard topLeft.y - frame.minY <= 52 else { return }
        candidate = (window, frame, p)
    }

    private func mouseDragged() {
        guard let candidate else { return }
        let p = NSEvent.mouseLocation
        if !dragging, hypot(p.x - candidate.start.x, p.y - candidate.start.y) > 12 { dragging = true }
        guard dragging else { return }
        let inside = dropZone().contains(p)
        if inside != targeted {
            targeted = inside
            onTargetChanged?(inside)
        }
    }

    private func mouseUp() {
        defer { reset() }
        guard let candidate, dragging, targeted else { return }
        onTargetChanged?(false)
        // Let macOS finish its own drag handling (e.g. edge tiling) before taking the window.
        let window = candidate.window, frame = candidate.frame
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.onDrop?(window, frame)
        }
    }

    private func reset() {
        if targeted { onTargetChanged?(false) }
        candidate = nil
        dragging = false
        targeted = false
    }
}
