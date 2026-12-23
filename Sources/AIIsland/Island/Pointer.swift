import AppKit
import SwiftUI

/// Something that decides the cursor over its own part of the island (a text field, the picture viewer).
protocol PointerCursorOwner: AnyObject {
    /// The cursor at this screen point, or nil if the point isn't its business.
    func pointerCursor(atScreen point: NSPoint) -> NSCursor?
}

/// Follows the mouse while the island is open: keeps the cursor visible over it, drives hover highlights, and is
/// the one place that decides the cursor. Tracking areas don't fire reliably in the non-activating panel; event
/// monitors do.
///
/// The cursor, first match wins: a cover (the picture viewer) → nothing at the resize edges (their own views) →
/// a hovered view that asked for one (the hand on clickables, resize on the notes divider) → a link under the
/// pointer → a text field's own answer → otherwise AppKit's (text views' I-beam). Whenever this decides, views
/// underneath asking for theirs (cursor-update events) are turned down, so nothing flickers.
final class Pointer {
    static let shared = Pointer()

    weak var panel: NSWindow?
    /// The pointer went over or off the island (while it's open).
    var onInsideChanged: ((Bool) -> Void)?
    private(set) var isInside = false
    private var monitors: [Any] = []
    private var wasInside = false
    private var wasActiveInside = false
    /// The cursor this last set (nil: AppKit's).
    private var owned: NSCursor?
    private let sensors = NSHashTable<HoverSensorView>.weakObjects()
    private let owners = NSHashTable<AnyObject>.weakObjects()
    private let handClaims = NSHashTable<AnyObject>.weakObjects()

    /// Covers the island (the picture viewer): it gets every move through `pointerCursor` and owns the cursor;
    /// what's underneath shows no hover and gets no moves.
    weak var cover: (any PointerCursorOwner)? {
        didSet { if cover != nil { sensors.allObjects.forEach { $0.set(false) } }; refresh() }
    }
    var isCovered: Bool { cover != nil }

    func register(_ sensor: HoverSensorView) { sensors.add(sensor) }
    func register(_ owner: any PointerCursorOwner) { owners.add(owner) }

    /// A view without its own NSView (SwiftUI text with links) asking for the hand while the pointer is on a link.
    func claimHand(_ on: Bool, by claimant: AnyObject) {
        guard on != handClaims.contains(claimant) else { return }
        if on { handClaims.add(claimant) } else { handClaims.remove(claimant) }
        refresh()
    }

    func start() {
        guard monitors.isEmpty else { return update() }
        let types: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseUp, .scrollWheel]
        if let m = NSEvent.addLocalMonitorForEvents(matching: types, handler: { [weak self] event in
            self?.update()
            if event.type == .scrollWheel, event.scrollingDeltaY > 0 {
                NotificationCenter.default.post(name: .aiislandScrolledUp, object: nil)
            }
            // Under a cover, moves don't reach the views underneath (a text view would put its I-beam back).
            if self?.cover != nil, event.type == .mouseMoved { return nil }
            return event
        }) { monitors.append(m) }
        // While the island is the active app, views under the pointer ask for their own cursor on cursor-update
        // events: when this has decided, they're turned down.
        if let m = NSEvent.addLocalMonitorForEvents(matching: .cursorUpdate, handler: { [weak self] event in
            guard let self, let panel = self.panel, event.window === panel, NSEvent.pressedMouseButtons == 0,
                  let cursor = self.decide(NSEvent.mouseLocation, panel) else { return event }
            cursor.set()
            self.owned = cursor
            return nil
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
        if owned != nil { NSCursor.arrow.set(); owned = nil }
        BackgroundCursor.setActive(false)
        sensors.allObjects.forEach { $0.set(false) }
    }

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
        if cover == nil, inside || wasInside {
            for sensor in sensors.allObjects { sensor.update(mouse: inside ? mouse : nil) }
        }
        if inside != wasInside {
            isInside = inside
            onInsideChanged?(inside)
            // Off the island: owners forget their hover (asked about a point outside them).
            if !inside { for case let owner as any PointerCursorOwner in owners.allObjects { _ = owner.pointerCursor(atScreen: mouse) } }
        }
        wasInside = inside
        if inside { apply(mouse, panel) }
        if !inside, !pressed {
            // Leaving: hand the app underneath a plain arrow once, then stop touching its cursor.
            if wasActiveInside { NSCursor.arrow.set() }
            owned = nil
            BackgroundCursor.setActive(false)
        }
        wasActiveInside = inside
    }

    /// Sets the cursor for where the pointer is now (after something under it changed).
    func refresh() {
        guard let panel, panel.frame.contains(NSEvent.mouseLocation) else { return }
        apply(NSEvent.mouseLocation, panel)
    }

    private func apply(_ mouse: NSPoint, _ panel: NSWindow) {
        guard NSEvent.pressedMouseButtons == 0 else { return }
        if let cursor = decide(mouse, panel) {
            cursor.set()
            owned = cursor
            // AppKit may put another cursor back while handling this same event; have the last word.
            DispatchQueue.main.async { [weak self] in
                guard let self, let panel = self.panel, self.owned === cursor, NSEvent.pressedMouseButtons == 0,
                      self.decide(NSEvent.mouseLocation, panel) === cursor else { return }
                cursor.set()
            }
        } else if owned != nil {
            // Leaving what this decided: back to the arrow, then AppKit's (text views put their I-beam on the next move).
            NSCursor.arrow.set()
            owned = nil
        }
    }

    private func decide(_ mouse: NSPoint, _ panel: NSWindow) -> NSCursor? {
        guard panel.frame.contains(mouse) else { return nil }
        if let cover { return cover.pointerCursor(atScreen: mouse) ?? .arrow }
        if overResizeEdge(mouse, panel) { return nil }
        if let cursor = sensors.allObjects.first(where: { $0.hovering && $0.cursor != nil })?.cursor { return cursor }
        if handClaims.count > 0 { return .pointingHand }
        for case let owner as any PointerCursorOwner in owners.allObjects {
            if let cursor = owner.pointerCursor(atScreen: mouse) { return cursor }
        }
        return nil
    }

    private func overResizeEdge(_ mouse: NSPoint, _ panel: NSWindow) -> Bool {
        panel.contentView?.hitTest(panel.convertPoint(fromScreen: mouse)) is ResizeHandleView
    }
}

final class HoverSensorView: NSView {
    var onChange: ((Bool) -> Void)?
    var clickable = false
    /// What the pointer shows over it: the hand when it's clickable, or one it asked for.
    var asked: NSCursor?
    var cursor: NSCursor? { asked ?? (clickable ? .pointingHand : nil) }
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
    var cursor: NSCursor?
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> HoverSensorView {
        let view = HoverSensorView()
        view.onChange = onChange
        view.clickable = clickable
        view.asked = cursor
        return view
    }

    func updateNSView(_ view: HoverSensorView, context: Context) {
        view.onChange = onChange
        view.clickable = clickable
        view.asked = cursor
    }
}

extension View {
    /// `onHover` that also works while another app is active; `clickable` also shows the pointing hand.
    func onPointerHover(clickable: Bool = false, cursor: NSCursor? = nil, _ action: @escaping (Bool) -> Void) -> some View {
        background(HoverSensor(clickable: clickable, cursor: cursor, onChange: action))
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
    @ViewState private var hovering = false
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
