import AppKit
import SwiftUI

/// Follows the mouse while the island is open: keeps the cursor visible over it and drives hover
/// highlights. Tracking areas don't fire reliably in the non-activating panel; event monitors do.
final class Pointer {
    static let shared = Pointer()

    weak var panel: NSWindow?
    /// The pointer went over or off the island (while it's open).
    var onInsideChanged: ((Bool) -> Void)?
    private(set) var isInside = false
    private var monitors: [Any] = []
    private var wasInside = false
    private var showingHand = false
    private var wasActiveInside = false
    private let sensors = NSHashTable<HoverSensorView>.weakObjects()

    func start() {
        guard monitors.isEmpty else { return update() }
        let types: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseUp, .scrollWheel]
        if let m = NSEvent.addLocalMonitorForEvents(matching: types, handler: { [weak self] event in
            self?.update()
            if event.type == .scrollWheel, event.scrollingDeltaY > 0 {
                NotificationCenter.default.post(name: .aiislandScrolledUp, object: nil)
            }
            return event
        }) { monitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: types, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }) { monitors.append(m) }
        update()
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        wasInside = false
        wasActiveInside = false
        if isInside { isInside = false; onInsideChanged?(false) }
        if showingHand { NSCursor.arrow.set(); showingHand = false }
        BackgroundCursor.setActive(false)
        sensors.allObjects.forEach { $0.set(false) }
    }

    func register(_ sensor: HoverSensorView) { sensors.add(sensor) }

    private func update() {
        guard let panel else { return }
        let mouse = NSEvent.mouseLocation
        let inside = panel.frame.contains(mouse)
        let pressed = NSEvent.pressedMouseButtons != 0
        // Our cursor may show only over the island (or while dragging something that started there,
        // like a resize). Elsewhere the app in front owns it.
        if inside, !pressed {
            BackgroundCursor.setActive(true)
            // Coming from another app, its cursor (even an invisible one, e.g. over a video) would stay.
            if !wasInside, !overResizeEdge(mouse, panel) { NSCursor.arrow.set() }
            BackgroundCursor.reveal()
        }
        if inside || wasInside {
            for sensor in sensors.allObjects { sensor.update(mouse: inside ? mouse : nil) }
        }
        if inside != wasInside { isInside = inside; onInsideChanged?(inside) }
        wasInside = inside
        updateHand(mouse, panel)
        if !inside, !pressed {
            // Leaving: hand the app underneath a plain arrow once, then stop touching its cursor.
            if wasActiveInside { NSCursor.arrow.set() }
            BackgroundCursor.setActive(false)
        }
        wasActiveInside = inside
    }

    /// Pointing hand over anything clickable.
    private func updateHand(_ mouse: NSPoint, _ panel: NSWindow) {
        guard NSEvent.pressedMouseButtons == 0 else { return }
        let hand = overClickable && !overResizeEdge(mouse, panel)
        if hand {
            NSCursor.pointingHand.set()
            // AppKit may put the arrow back while handling this same event; have the last word.
            DispatchQueue.main.async { [weak self] in
                if let self, self.showingHand, self.overClickable { NSCursor.pointingHand.set() }
            }
        } else if showingHand {
            NSCursor.arrow.set()
        }
        showingHand = hand
    }

    private var overClickable: Bool { sensors.allObjects.contains { $0.clickable && $0.hovering } }

    private func overResizeEdge(_ mouse: NSPoint, _ panel: NSWindow) -> Bool {
        panel.contentView?.hitTest(panel.convertPoint(fromScreen: mouse)) is ResizeHandleView
    }
}

final class HoverSensorView: NSView {
    var onChange: ((Bool) -> Void)?
    var clickable = false
    private(set) var hovering = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { Pointer.shared.register(self) } else { set(false) }
    }

    func update(mouse: NSPoint?) {
        guard let mouse, let window, !isHiddenOrHasHiddenAncestor else { return set(false) }
        let inWindow = window.convertPoint(fromScreen: mouse)
        // Not `visibleRect`: since macOS 14 views don't clip, and it can reach far past the view's bounds.
        guard bounds.contains(convert(inWindow, from: nil)) else { return set(false) }
        if let clip = enclosingScrollView?.contentView, !clip.bounds.contains(clip.convert(inWindow, from: nil)) { return set(false) }
        set(true)
    }

    func set(_ value: Bool) {
        guard hovering != value else { return }
        hovering = value
        onChange?(value)
    }
}

private struct HoverSensor: NSViewRepresentable {
    let clickable: Bool
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> HoverSensorView {
        let view = HoverSensorView()
        view.onChange = onChange
        view.clickable = clickable
        return view
    }

    func updateNSView(_ view: HoverSensorView, context: Context) {
        view.onChange = onChange
        view.clickable = clickable
    }
}

extension View {
    /// `onHover` that also works while another app is active; `clickable` also shows the pointing hand.
    func onPointerHover(clickable: Bool = false, _ action: @escaping (Bool) -> Void) -> some View {
        background(HoverSensor(clickable: clickable, onChange: action))
    }
}

/// The app's button look: quiet at rest, highlighted under the pointer, a bit stronger when pressed.
struct SoftButtonStyle: ButtonStyle {
    var radius: CGFloat = 7
    var horizontal: CGFloat = 7
    var vertical: CGFloat = 4
    var base: Double = 0
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        SoftButtonBody(style: self, configuration: configuration)
    }
}

private struct SoftButtonBody: View {
    let style: SoftButtonStyle
    let configuration: ButtonStyleConfiguration
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let lit = hovering && enabled
        let fill = style.base + (configuration.isPressed ? 0.14 : lit ? 0.08 : style.selected ? 0.06 : 0)
        configuration.label
            .padding(.horizontal, style.horizontal).padding(.vertical, style.vertical)
            .foregroundStyle(lit || style.selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .background(RoundedRectangle(cornerRadius: style.radius, style: .continuous).fill(Color.white.opacity(fill)))
            .contentShape(RoundedRectangle(cornerRadius: style.radius))
            .opacity(enabled ? 1 : 0.4)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .onPointerHover(clickable: enabled) { hovering = $0 }
    }
}

extension View {
    /// A menu that looks and highlights like the other buttons.
    func softMenu(_ style: SoftButtonStyle = SoftButtonStyle()) -> some View {
        menuStyle(.button).buttonStyle(style).menuIndicator(.hidden).fixedSize()
    }
}

extension Notification.Name {
    /// The user scrolled up with the wheel or trackpad (somewhere in the island).
    static let aiislandScrolledUp = Notification.Name("aiislandScrolledUp")
}
