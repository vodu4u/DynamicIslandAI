import AppKit
import UniformTypeIdentifiers

/// Floating, non-activating panel: it can take keyboard focus for the composer while
/// Roblox Studio stays the active application, so no app/Space switch ever happens.
final class IslandPanel: NSPanel {
    var onEscape: (() -> Void)?
    /// In-island shortcuts (next tab, notes…) and what to do with them.
    var shortcuts: [IslandShortcut: HotKeySpec] = [:]
    var onShortcut: ((IslandShortcut) -> Void)?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .statusBar // above the menu bar, so it can cover the notch area
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false // the SwiftUI shape draws its own
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = false
        acceptsMouseMovedEvents = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) { onEscape?() }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape?() } else { super.keyDown(with: event) }
    }

    /// An accessory app has no Edit menu, which is what normally turns ⌘C/⌘V/… into actions.
    /// Match by physical key code so it also works on non-Latin layouts (e.g. Russian).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let hit = shortcuts.first(where: { $0.value.matches(event) })?.key {
            onShortcut?(hit)
            return true
        }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let shift = flags == [.command, .shift]
        guard flags == .command || shift else { return super.performKeyEquivalent(with: event) }
        let action: Selector? = switch (event.keyCode, shift) {
        case (8, false): #selector(NSText.copy(_:))           // C
        case (9, false): #selector(NSText.paste(_:))          // V
        case (7, false): #selector(NSText.cut(_:))            // X
        case (0, false): #selector(NSResponder.selectAll(_:)) // A
        case (6, false): Selector(("undo:"))                  // Z
        case (6, true): Selector(("redo:"))                   // ⇧Z
        default: nil
        }
        if let field = firstResponder as? NSTextView, field is ComposerTextView || field is NotesTextView {
            switch (event.keyCode, shift) {
            case (11, false): field.wrap("**"); return true           // B
            case (34, false): field.wrap("*"); return true            // I
            case (14, false): field.wrap("`"); return true            // E
            case (26, true): field.toggleList(numbered: true); return true  // ⇧7
            case (28, true): field.toggleList(numbered: false); return true // ⇧8
            case (40, false) where field is NotesTextView: (field as? NotesTextView)?.addLink(); return true // K
            case (7, true) where field is NotesTextView: field.toggleStrikethroughMarkdown(nil); return true // ⇧X
            case (37, true) where field is NotesTextView: (field as? NotesTextView)?.toggleCheckmark(nil); return true // ⇧L
            case (36, false) where field is ComposerTextView:                                                  // ↩
                (field as? ComposerTextView)?.coordinator?.parent.onQueue(); return true
            default: break
            }
        }
        if let action, NSApp.sendAction(action, to: nil, from: self) { return true }
        return super.performKeyEquivalent(with: event)
    }
}

/// Root view of the panel: hover tracking (works while another app is active), and dragging a
/// file onto the collapsed notch opens the island — the file is then dropped onto the page itself.
final class IslandContainerView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    var onDragStateChanged: ((Bool) -> Void)?
    private var trackingArea: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL, .png, .tiff])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { onHoverChanged?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChanged?(false) }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        onDragStateChanged?(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func draggingExited(_ sender: NSDraggingInfo?) { onDragStateChanged?(false) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { false }
}

extension Notification.Name {
    static let aiislandNewChat = Notification.Name("aiislandNewChat")
    /// A chat was handed to its own app (Claude, ChatGPT): the island gets out of its way.
    static let aiislandOpenedInApp = Notification.Name("aiislandOpenedInApp")
}
