import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Multi-line message field that behaves like a real text box inside the island:
/// I-beam cursor on hover, focus on click, grows with the text, Enter sends, Shift+Enter adds a line,
/// ⌘V of a screenshot or dropping image files attaches them.
struct ComposerField: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    @Binding var isFocused: Bool
    var placeholder: String
    /// Settings → Text size (read by the parent, so a change redraws the field).
    var scale: CGFloat = ChatTheme.scale
    /// The box grows with the text up to this, then scrolls.
    var maxHeight: CGFloat = ComposerGrip.standard
    /// The text's own height, reported up to the standard limit (more makes no difference).
    var onMeasure: (CGFloat) -> Void = { _ in }
    /// Bump to put the cursor in the field.
    var focusToken: Int
    var onSubmit: () -> Void
    /// ⌘↩ (queue the message while a task runs).
    var onQueue: () -> Void = {}
    var onAttachImages: ([URL]) -> Void
    var onType: () -> Void
    /// ↑ on the first line / ↓ on the last (true = up): go through earlier messages. Return true if handled.
    var onHistory: (Bool) -> Bool = { _ in false }
    /// Esc. Return true if handled (e.g. stopped a running task); otherwise the island closes.
    var onEscape: () -> Bool = { false }
    /// Keys taken by a popup above the field (↑ ↓ ↩ Tab Esc). Return true if handled.
    var onCommand: (Selector) -> Bool = { _ in false }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> ComposerScrollView {
        let tv = ComposerTextView()
        tv.coordinator = context.coordinator
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.font = DraftStyle.font
        tv.typingAttributes = DraftStyle.base
        tv.textColor = .ink
        tv.insertionPointColor = .ink
        tv.textContainerInset = NSSize(width: 0, height: 3)
        tv.textContainer?.lineFragmentPadding = 0
        tv.isVerticallyResizable = true
        tv.minSize = NSSize(width: 0, height: 22)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.autoresizingMask = [.width]
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.registerForDraggedTypes([.fileURL, .png, .tiff])
        tv.string = text
        DraftStyle.apply(to: tv)
        ComposerTextView.current = tv
        let scroll = ComposerScrollView()
        scroll.documentCursor = .iBeam
        scroll.drawsBackground = false
        scroll.scrollerStyle = .overlay
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = tv
        context.coordinator.lastFocusToken = focusToken
        DispatchQueue.main.async { context.coordinator.recalcHeight(tv) }
        return scroll
    }

    func updateNSView(_ scroll: ComposerScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? ComposerTextView else { return }
        if context.coordinator.lastScale != scale {
            context.coordinator.lastScale = scale
            tv.typingAttributes = DraftStyle.base
            DraftStyle.apply(to: tv)
            DispatchQueue.main.async { context.coordinator.recalcHeight(tv) }
        }
        if context.coordinator.lastMaxHeight != maxHeight {
            context.coordinator.lastMaxHeight = maxHeight
            DispatchQueue.main.async { context.coordinator.limitChanged(tv) }
        }
        if tv.string != text {
            context.coordinator.undo.removeAllActions() // its steps would point at text that's gone
            tv.string = text
            DraftStyle.apply(to: tv)
            tv.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            // Not from inside this update: SwiftUI drops state changed during it, and the box kept the
            // last chat's height (switching from a long draft to an empty chat).
            DispatchQueue.main.async { context.coordinator.recalcHeight(tv) }
        }
        if tv.placeholder != placeholder {
            tv.placeholder = placeholder
            tv.needsDisplay = true
        }
        if context.coordinator.lastFocusToken != focusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async { tv.focus() }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerField
        var lastFocusToken = 0
        var lastScale = ChatTheme.scale
        var lastMaxHeight = ComposerGrip.standard
        /// The field's own undo history. Shared with the window's, a web page's ⌘Z could replay these
        /// steps against text that has since changed — which crashed the app.
        let undo = UndoManager()

        func undoManager(for view: NSTextView) -> UndoManager? { undo }
        init(_ parent: ComposerField) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
            DraftStyle.apply(to: tv)
            parent.onType()
            recalcHeight(tv)
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if !textView.hasMarkedText(), parent.onCommand(selector) { return true }
            if selector == #selector(NSResponder.cancelOperation(_:)) || selector == #selector(NSTextView.complete(_:)) {
                if !parent.onEscape() { textView.window?.cancelOperation(nil) }
                return true
            }
            if selector == #selector(NSResponder.moveUp(_:)) || selector == #selector(NSResponder.moveDown(_:)),
               !textView.hasMarkedText(), textView.selectedRange().length == 0 {
                let text = textView.string as NSString, at = textView.selectedRange().location
                let up = selector == #selector(NSResponder.moveUp(_:))
                // Only from the first line going up, or the last going down: elsewhere the arrows move the cursor.
                let edge = up ? text.range(of: "\n", range: NSRange(location: 0, length: at)).location == NSNotFound
                    : text.range(of: "\n", range: NSRange(location: at, length: text.length - at)).location == NSNotFound
                if edge, parent.onHistory(up) {
                    textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
                    return true
                }
            }
            if let tv = textView as? ComposerTextView, !tv.hasMarkedText() {
                switch selector {
                case #selector(NSResponder.insertTab(_:)):
                    if tv.perform(ListEditing.indent(tv.string, tv.selectedRange(), out: false)) { return true }
                case #selector(NSResponder.insertBacktab(_:)):
                    if tv.perform(ListEditing.indent(tv.string, tv.selectedRange(), out: true)) { return true }
                case #selector(NSResponder.deleteBackward(_:)):
                    if tv.perform(ListEditing.backspace(tv.string, tv.selectedRange())) { return true }
                default: break
                }
            }
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            if textView.hasMarkedText() { return false } // let input methods commit
            if NSApp.currentEvent.map({ !$0.modifierFlags.isDisjoint(with: [.shift, .option]) }) ?? false {
                if let tv = textView as? ComposerTextView, tv.perform(ListEditing.newline(tv.string, tv.selectedRange())) { return true }
                textView.insertNewlineIgnoringFieldEditor(nil)
            } else {
                parent.onSubmit()
            }
            return true
        }

        func recalcHeight(_ tv: NSTextView) {
            guard let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            lm.ensureLayout(for: tc)
            guard tc.size.width > 20 else { return } // not laid out yet: no width to measure against
            let h = ceil(lm.usedRect(for: tc).height + tv.textContainerInset.height * 2)
            parent.onMeasure(min(h, ComposerGrip.standard))
            var clamped = min(max(h, 22), max(22, parent.maxHeight))
            guard abs(parent.height - clamped) > 0.5 else { return }
            // Swinging back to the height of a moment ago (anything whose width depends on the height, like a
            // scroller, can make it flip every frame): stay at the taller one.
            let now = Date()
            if let (back, at) = previousHeight, abs(back - clamped) < 0.5, now.timeIntervalSince(at) < 0.5 {
                flips += 1
                if flips >= 2 { clamped = max(clamped, parent.height) }
            } else { flips = 0 }
            previousHeight = (parent.height, now)
            if abs(parent.height - clamped) > 0.5 { parent.height = clamped }
        }
        /// Dragged taller or shorter: going back and forth is meant here, not the flip guarded against above.
        func limitChanged(_ tv: NSTextView) {
            previousHeight = nil
            flips = 0
            recalcHeight(tv)
        }
        private var previousHeight: (CGFloat, Date)?
        private var flips = 0

        func focusChanged(_ focused: Bool) {
            if parent.isFocused != focused { parent.isFocused = focused }
        }
    }
}

/// The field's frame as SwiftUI lays it out. Owns the cursor: an I-beam over the whole field.
/// Tracking areas don't fire reliably inside the island's masked, non-activating panel, so the
/// pointer is followed with event monitors instead (BackgroundCursor lets an inactive app set it).
final class ComposerScrollView: NSScrollView, PointerCursorOwner {
    private var measuredWidth: CGFloat = 0

    /// Always the thin overlay scroller: a classic one takes width from the text, the text wraps onto
    /// another line, the box grows, the scroller goes, the line fits again… every frame (Dec 2026).
    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }

    /// The height is measured against the field's width, which is only known after layout: measured
    /// earlier, text wraps at a too-narrow width and the box starts out too tall.
    /// Also after any other layout (the island opening, a hidden tab shown again, another chat's text):
    /// a measure taken without the real width wraps every few letters and the box stayed tall.
    /// At most once per pass; it only sets the height when it differs, so it settles at once.
    override func layout() {
        super.layout()
        let width = contentView.bounds.width
        guard width > 0, let tv = documentView as? ComposerTextView else { return }
        if abs(width - measuredWidth) > 0.5 || abs(tv.frame.width - width) > 0.5 { measuredWidth = width }
        remeasure()
    }

    private var remeasurePending = false
    private func remeasure() {
        guard !remeasurePending, let tv = documentView as? ComposerTextView else { return }
        remeasurePending = true
        DispatchQueue.main.async { [weak self] in // not from inside layout
            self?.remeasurePending = false
            tv.coordinator?.recalcHeight(tv)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        remeasure()
        Pointer.shared.register(self)
    }

    /// The I-beam over the field (the hand over a notebook picture or checkbox).
    func pointerCursor(atScreen point: NSPoint) -> NSCursor? {
        guard let window, window.isVisible, !isHiddenOrHasHiddenAncestor,
              window.convertToScreen(convert(bounds, to: nil)).contains(point) else {
            (documentView as? NotesTextView)?.pointerLeft()
            return nil
        }
        return (documentView as? NotesTextView)?.cursor(atScreen: point) ?? .iBeam
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if let tv = documentView as? NSTextView { // the composer or the notebook
            window?.makeKey()
            window?.makeFirstResponder(tv)
        }
        super.mouseDown(with: event)
    }
}

final class ComposerTextView: NSTextView {
    weak var coordinator: ComposerField.Coordinator?
    var placeholder = ""
    /// The island panel doesn't activate the app; take key focus ourselves when clicked or asked.
    func focus() {
        window?.makeKey()
        window?.makeFirstResponder(self)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        super.mouseDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { coordinator?.focusChanged(true) }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { coordinator?.focusChanged(false) }
        return ok
    }

    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        let types = pb.types ?? []
        // Screenshots (an image without text) become attachments; everything else pastes as plain text.
        if !types.contains(.string), pb.canReadObject(forClasses: [NSImage.self], options: nil),
           let images = pb.readObjects(forClasses: [NSImage.self]) as? [NSImage] {
            let urls = images.compactMap(Self.saveTemporary)
            if !urls.isEmpty { coordinator?.parent.onAttachImages(urls); return }
        }
        pasteAsPlainText(sender)
    }

    // Dropped image files attach; other drops behave as usual.
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty {
            coordinator?.parent.onAttachImages(urls)
            return true
        }
        return super.performDragOperation(sender)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        (placeholder as NSString).draw(at: NSPoint(x: 0, y: textContainerInset.height),
                                       withAttributes: [.font: DraftStyle.font,
                                                        .foregroundColor: NSColor.tertiaryLabelColor])
    }

    /// Codex attaches images by file path; pasted ones are written to a private temp folder.
    static func saveTemporary(_ image: NSImage) -> URL? {
        guard let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { return nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("AIIsland-paste", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(UUID().uuidString + ".png")
        return (try? png.write(to: url)) != nil ? url : nil
    }
}

