import AppKit
import SwiftUI

/// The notebook's text: Markdown with lists, checkboxes ("- [ ] ") and pictures shown inline.
/// Pictures are `![](images/…)` lines in the file and previews on screen.
struct NotesEditor: NSViewRepresentable {
    let model: IslandViewModel
    /// Bump to reload the file (e.g. it was edited in another app).
    var reloadToken: Int
    /// Settings → Text size.
    var scale: CGFloat = ChatTheme.scale
    /// Over the whole island or beside the chat (switched from the right-click menu).
    var expanded = false
    var toggleExpanded: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> ComposerScrollView {
        let tv = NotesTextView()
        tv.delegate = context.coordinator
        tv.coordinator = context.coordinator
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.insertionPointColor = .ink
        tv.textContainerInset = NSSize(width: 14, height: 12)
        tv.textContainer?.lineFragmentPadding = 0
        tv.isVerticallyResizable = true
        tv.autoresizingMask = [.width]
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.registerForDraggedTypes([.fileURL, .png, .tiff])
        tv.typingAttributes = NotesStyle.typing
        let scroll = ComposerScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = tv
        context.coordinator.lastToken = reloadToken
        context.coordinator.load(into: tv)
        return scroll
    }

    func updateNSView(_ scroll: ComposerScrollView, context: Context) {
        context.coordinator.expanded = expanded
        context.coordinator.toggleExpanded = toggleExpanded
        if context.coordinator.lastScale != scale, let tv = scroll.documentView as? NotesTextView {
            context.coordinator.lastScale = scale
            NotesStyle.apply(to: tv)
        }
        guard context.coordinator.lastToken != reloadToken, let tv = scroll.documentView as? NotesTextView else { return }
        context.coordinator.lastToken = reloadToken
        context.coordinator.load(into: tv)
    }

    static func dismantleNSView(_ scroll: ComposerScrollView, coordinator: Coordinator) { NotesStore.shared.flush() }

    final class Coordinator: NSObject, NSTextViewDelegate {
        let model: IslandViewModel
        var lastToken = 0
        var lastScale = ChatTheme.scale
        var expanded = false
        var toggleExpanded: () -> Void = {}
        /// The notebook's own undo history (not the window's, which web pages also use).
        let undo = UndoManager()

        func undoManager(for view: NSTextView) -> UndoManager? { undo }
        init(model: IslandViewModel) { self.model = model }

        func load(into tv: NotesTextView) {
            tv.textStorage?.setAttributedString(NotesFormat.attributed(NotesStore.shared.load(), width: tv.imageWidth))
            NotesStyle.apply(to: tv)
            undo.removeAllActions()
            tv.wasEmpty = tv.string.isEmpty
            tv.needsDisplay = true
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NotesTextView, let storage = tv.textStorage else { return }
            model.lastKeystroke = Date()
            NotesStyle.apply(to: tv)
            NotesStore.shared.save(NotesFormat.markdown(storage))
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard let tv = textView as? NotesTextView, !tv.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                // A list (or checklist) goes on with the next item; an empty item ends it.
                return tv.perform(ListEditing.newline(tv.string, tv.selectedRange()))
            case #selector(NSResponder.insertTab(_:)): return tv.perform(ListEditing.indent(tv.string, tv.selectedRange(), out: false))
            case #selector(NSResponder.insertBacktab(_:)): return tv.perform(ListEditing.indent(tv.string, tv.selectedRange(), out: true))
            case #selector(NSResponder.deleteBackward(_:)): return tv.perform(ListEditing.backspace(tv.string, tv.selectedRange()))
            default: return false
            }
        }

        func textView(_ textView: NSTextView, clickedOn cell: any NSTextAttachmentCellProtocol, in cellFrame: NSRect, at charIndex: Int) {
            guard let attachment = cell.attachment as? NoteImage, let url = NotesStore.url(for: attachment.path) else { return }
            model.viewedImage = url
        }

        /// Moving onto or off a line with ~~struck~~ text shows or hides its marks.
        private var caretLine = -1
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = notification.object as? NotesTextView, !tv.hasMarkedText() else { return }
            let s = tv.string as NSString
            let line = s.lineRange(for: NSRange(location: min(tv.selectedRange().location, s.length), length: 0))
            guard line.location != caretLine else { return }
            let wasStruck = caretLine >= 0 && caretLine < s.length && s.substring(with: s.lineRange(for: NSRange(location: caretLine, length: 0))).contains("~~")
            caretLine = line.location
            if wasStruck || s.substring(with: line).contains("~~") { NotesStyle.apply(to: tv) }
        }

        func focusChanged(_ focused: Bool) {
            model.composerFocused = focused
            if !focused { NotesStore.shared.flush() }
        }
    }
}

/// Draws a notebook picture: rounded, a fine outline, a little room above and below.
/// Draws a notebook picture as wide as the notebook allows (never enlarged), rounded with a fine outline
/// and a little room above and below. Resizes with the panel.
final class NoteImageCell: NSTextAttachmentCell {
    nonisolated static let gap: CGFloat = 8
    nonisolated static let maxHeight: CGFloat = 520
    nonisolated private let natural: NSSize

    init(image: NSImage) {
        natural = image.size
        super.init(imageCell: image)
    }

    required init(coder: NSCoder) { fatalError() }

    nonisolated private func fitted(width available: CGFloat) -> NSSize {
        guard natural.width > 0, natural.height > 0 else { return .zero }
        var w = min(natural.width, max(available, 40))
        var h = w * natural.height / natural.width
        if h > Self.maxHeight { h = Self.maxHeight; w = h * natural.width / natural.height }
        return NSSize(width: w.rounded(), height: h.rounded())
    }

    nonisolated override func cellSize() -> NSSize {
        let size = fitted(width: 360)
        return NSSize(width: size.width, height: size.height + Self.gap * 2)
    }

    nonisolated override func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect,
                                        glyphPosition position: NSPoint, characterIndex charIndex: Int) -> NSRect {
        let size = fitted(width: lineFrag.width - 2)
        return NSRect(x: 0, y: -Self.gap, width: size.width, height: size.height + Self.gap * 2)
    }

    nonisolated override func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: -Self.gap) }

    override func draw(withFrame frame: NSRect, in view: NSView?) {
        let rect = NSRect(x: frame.minX, y: frame.minY + Self.gap, width: frame.width, height: frame.height - Self.gap * 2)
        let shape = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        image?.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        NSGraphicsContext.restoreGraphicsState()
        let outline = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 7.5, yRadius: 7.5)
        outline.lineWidth = 1
        NSColor.ink.withAlphaComponent(0.14).setStroke()
        outline.stroke()
    }
}

/// A picture in the notebook (remembers its file for saving).
nonisolated final class NoteImage: NSTextAttachment, @unchecked Sendable {
    var path = ""
}

enum NotesFormat {
    private static let imageLine = try! NSRegularExpression(pattern: #"^!\[[^\]\n]*\]\(([^)\n]+)\)[ \t]*$"#, options: .anchorsMatchLines)

    /// File text → what the editor shows (picture lines become previews).
    static func attributed(_ text: String, width: CGFloat) -> NSAttributedString {
        let out = NSMutableAttributedString(string: text, attributes: DraftStyle.base)
        let ns = text as NSString
        for m in imageLine.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            let path = ns.substring(with: m.range(at: 1))
            guard let url = NotesStore.url(for: path), let image = NSImage(contentsOf: url) else { continue }
            out.replaceCharacters(in: m.range, with: preview(image, path: path, width: width))
        }
        return out
    }

    static func preview(_ image: NSImage, path: String, width: CGFloat) -> NSAttributedString {
        let attachment = NoteImage()
        attachment.path = path
        attachment.attachmentCell = NoteImageCell(image: image)
        let s = NSMutableAttributedString(attachment: attachment)
        s.addAttributes(DraftStyle.base, range: NSRange(location: 0, length: s.length))
        return s
    }

    /// Editor → file text.
    static func markdown(_ storage: NSAttributedString) -> String {
        let out = NSMutableString(string: storage.string)
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length), options: .reverse) { value, range, _ in
            guard let image = value as? NoteImage else { return }
            out.replaceCharacters(in: range, with: "![](\(image.path))")
        }
        return out as String
    }
}

/// Draft styling plus checkboxes: ticked items fade and are struck through.
enum NotesStyle {
    private static let box = try! NSRegularExpression(pattern: #"^[ \t]*[-*+] +\[([ xX])\] "#, options: .anchorsMatchLines)
    private static let heading = try! NSRegularExpression(pattern: #"^(#{1,3}) +.*$"#, options: .anchorsMatchLines)
    private static let struck = try! NSRegularExpression(pattern: #"(~~)(?=\S)([^\n]+?)(?<=\S)(~~)"#)

    /// Notes read in the regular weight (the chat's light text blends in on a dark panel).
    static var font: NSFont { NSFont.systemFont(ofSize: ChatTheme.s(14), weight: .regular) }
    static var typing: [NSAttributedString.Key: Any] {
        var a = DraftStyle.base
        a[.font] = font
        (a[.paragraphStyle] as? NSParagraphStyle).map { p in
            let m = p.mutableCopy() as! NSMutableParagraphStyle
            m.lineSpacing = 3 * ChatTheme.scale; m.paragraphSpacing = 5 * ChatTheme.scale
            a[.paragraphStyle] = m
        }
        return a
    }

    static func apply(to view: NSTextView) {
        guard !view.hasMarkedText(), let storage = view.textStorage else { return }
        DraftStyle.apply(to: view)
        let s = storage.string as NSString
        let all = NSRange(location: 0, length: s.length)
        let scale = ChatTheme.scale
        let caretLine = view.window?.firstResponder === view
            ? s.lineRange(for: NSRange(location: min(view.selectedRange().location, s.length), length: 0))
            : NSRange(location: NSNotFound, length: 0)
        storage.beginEditing()
        // Regular weight, airier lines, a little room between items.
        let light = DraftStyle.font
        storage.enumerateAttribute(.font, in: all) { value, range, _ in
            if let f = value as? NSFont, f.fontName == light.fontName, f.pointSize == light.pointSize { storage.addAttribute(.font, value: font, range: range) }
        }
        storage.enumerateAttribute(.paragraphStyle, in: all) { value, range, _ in
            let p = ((value as? NSParagraphStyle) ?? .default).mutableCopy() as! NSMutableParagraphStyle
            p.lineSpacing = 3 * scale
            p.paragraphSpacing = 5 * scale
            storage.addAttribute(.paragraphStyle, value: p, range: range)
        }
        // List numbers and bullets quieter than the text, wrapped lines under the text (measured in the new weight);
        // a short line that opens a list ("Tasks", "Extras:") is its title.
        var position = 0
        while position < s.length {
            let line = s.lineRange(for: NSRange(location: position, length: 0))
            let text = s.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines)
            if let i = ListEditing.item(s, at: position) {
                let prefix = NSRange(location: i.line.location, length: i.contentStart - i.line.location)
                let p = NSMutableParagraphStyle()
                p.lineSpacing = 3 * scale
                p.paragraphSpacing = 5 * scale
                p.firstLineHeadIndent = 6
                p.headIndent = 6 + (s.substring(with: prefix) as NSString).size(withAttributes: [.font: font]).width
                storage.addAttribute(.paragraphStyle, value: p, range: line)
                storage.addAttribute(.foregroundColor, value: NSColor.ink.withAlphaComponent(0.45), range: prefix)
            } else if !text.isEmpty, text.count <= 40, !text.hasPrefix("#"), !text.hasPrefix("!["), !".!?".contains(text.last!),
                      NSMaxRange(line) < s.length, ListEditing.item(s, at: NSMaxRange(line)) != nil {
                storage.addAttribute(.font, value: NSFont.systemFont(ofSize: ChatTheme.s(14.5), weight: .semibold), range: line)
                let p = NSMutableParagraphStyle()
                p.lineSpacing = 3 * scale
                p.paragraphSpacing = 6 * scale
                p.paragraphSpacingBefore = line.location == 0 ? 0 : 6 * scale
                storage.addAttribute(.paragraphStyle, value: p, range: line)
            }
            position = NSMaxRange(line)
        }
        for m in box.matches(in: s as String, range: NSRange(location: 0, length: s.length)) {
            let done = s.substring(with: m.range(at: 1)) != " "
            let mark = NSRange(location: m.range(at: 1).location - 1, length: 3)
            storage.addAttribute(.foregroundColor, value: done ? NSColor.systemGreen : ChatTheme.accentNS, range: mark)
            if done {
                let line = s.lineRange(for: m.range)
                let rest = NSRange(location: NSMaxRange(m.range), length: max(0, NSMaxRange(line) - NSMaxRange(m.range)))
                storage.addAttributes([.foregroundColor: NSColor.ink.withAlphaComponent(0.4), .strikethroughStyle: NSUnderlineStyle.single.rawValue], range: rest)
            }
        }
        // ~~Done~~: faded and struck through. The marks hide unless the cursor is on that line.
        for m in struck.matches(in: s as String, range: NSRange(location: 0, length: s.length)) {
            storage.addAttributes([.foregroundColor: NSColor.ink.withAlphaComponent(0.35), .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                                   .strikethroughColor: NSColor.ink.withAlphaComponent(0.3)], range: m.range(at: 2))
            let editing = NSIntersectionRange(caretLine, m.range).length > 0 || NSLocationInRange(m.range.location, caretLine)
            for i in [1, 3] {
                if editing { storage.addAttribute(.foregroundColor, value: NSColor.ink.withAlphaComponent(0.25), range: m.range(at: i)) }
                else { storage.addAttributes([.foregroundColor: NSColor.clear, .font: NSFont.systemFont(ofSize: 1)], range: m.range(at: i)) }
            }
            // A struck-through item: its number fades too.
            if let item = ListEditing.item(s, at: m.range.location), item.contentStart == m.range.location {
                storage.addAttribute(.foregroundColor, value: NSColor.ink.withAlphaComponent(0.22),
                                     range: NSRange(location: item.line.location, length: item.contentStart - item.line.location))
            }
        }
        for m in heading.matches(in: s as String, range: NSRange(location: 0, length: s.length)) {
            let level = m.range(at: 1).length
            storage.addAttribute(.font, value: NSFont.systemFont(ofSize: ChatTheme.s(level == 1 ? 18 : level == 2 ? 16 : 14.5), weight: .semibold), range: m.range)
            storage.addAttribute(.foregroundColor, value: NSColor.ink.withAlphaComponent(0.35), range: m.range(at: 1))
        }
        storage.endEditing()
        view.typingAttributes = typing
    }

    /// The "[ ]" of a checkbox at a character, if any.
    static func checkbox(in text: String, at index: Int) -> NSRange? {
        let s = text as NSString
        guard index <= s.length else { return nil }
        let line = s.lineRange(for: NSRange(location: min(index, max(s.length - 1, 0)), length: 0))
        guard let m = box.firstMatch(in: text, range: line) else { return nil }
        let mark = NSRange(location: m.range(at: 1).location - 1, length: 3)
        return NSLocationInRange(index, NSRange(location: mark.location - 1, length: mark.length + 2)) ? mark : nil
    }
}

final class NotesTextView: NSTextView {
    weak var coordinator: NotesEditor.Coordinator?
    var imageWidth: CGFloat { max(160, bounds.width - textContainerInset.width * 2) }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // The hint covers more than the typed text redraws: repaint it all when it appears or goes.
    var wasEmpty = true
    override func didChangeText() {
        super.didChangeText()
        if string.isEmpty != wasEmpty { wasEmpty = string.isEmpty; needsDisplay = true }
    }

    /// The hand over a picture (it opens on click), the text cursor elsewhere.
    func cursor(atScreen point: NSPoint) -> NSCursor { picture(atScreen: point) == nil ? .iBeam : .pointingHand }

    private func picture(atScreen point: NSPoint) -> NoteImage? {
        guard let window, let lm = layoutManager, let tc = textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let local = convert(window.convertPoint(fromScreen: point), from: nil)
        let p = NSPoint(x: local.x - textContainerOrigin.x, y: local.y - textContainerOrigin.y)
        let glyph = lm.glyphIndex(for: p, in: tc)
        let index = lm.characterIndexForGlyph(at: glyph)
        guard index < storage.length, let image = storage.attribute(.attachment, at: index, effectiveRange: nil) as? NoteImage,
              lm.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: tc).contains(p) else { return nil }
        return image
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty else { return }
        ("Tasks, ideas, screenshots…\n- [ ] starts a checkbox · paste or drop a picture" as NSString)
            .draw(at: NSPoint(x: textContainerInset.width, y: textContainerInset.height),
                  withAttributes: [.font: DraftStyle.font, .foregroundColor: NSColor.tertiaryLabelColor])
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        // Clicking a picture opens it; it isn't selected like a letter (that painted the selection to the edge).
        if let picture = picture(atScreen: NSEvent.mouseLocation), let url = NotesStore.url(for: picture.path) {
            window?.makeFirstResponder(self)
            coordinator?.model.viewedImage = url
            return
        }
        // Clicking a checkbox ticks it.
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount == 1, let lm = layoutManager, let tc = textContainer {
            let inContainer = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
            var fraction: CGFloat = 0
            let index = lm.characterIndex(for: inContainer, in: tc, fractionOfDistanceBetweenInsertionPoints: &fraction)
            if let mark = NotesStyle.checkbox(in: string, at: index) {
                let done = (string as NSString).substring(with: mark) != "[ ]"
                if perform(ListEditing.Edit(range: mark, text: done ? "[ ]" : "[x]", selection: selectedRange())) { return }
            }
        }
        super.mouseDown(with: event)
    }

    /// Right-click: Strikethrough first (to mark a task done), then the usual text menu.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let item = NSMenuItem(title: "Strikethrough", action: #selector(toggleStrikethroughMarkdown(_:)), keyEquivalent: "x")
        item.keyEquivalentModifierMask = [.command, .shift]
        item.target = self
        menu.insertItem(item, at: 0)
        menu.insertItem(.separator(), at: 1)
        // What the notes header used to hold.
        menu.addItem(.separator())
        let size = NSMenuItem(title: coordinator?.expanded == true ? "Back Beside the Chat" : "Use the Whole Island",
                              action: #selector(toggleNotesSize(_:)), keyEquivalent: "")
        size.target = self
        menu.addItem(size)
        let reveal = NSMenuItem(title: "Show Notes File in Finder", action: #selector(revealNotesFile(_:)), keyEquivalent: "")
        reveal.target = self
        menu.addItem(reveal)
        return menu
    }

    @objc private func toggleNotesSize(_ sender: Any?) { coordinator?.toggleExpanded() }
    @objc private func revealNotesFile(_ sender: Any?) { NSWorkspace.shared.activateFileViewerSelecting([NotesStore.file]) }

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
        if !(pb.types ?? []).contains(.string), let images = pb.readObjects(forClasses: [NSImage.self]) as? [NSImage], !images.isEmpty {
            insertImages(images.compactMap { NotesStore.shared.addImage($0) })
            return
        }
        pasteAsPlainText(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let images = urls.filter(NotesStore.isImage)
        if !images.isEmpty {
            insertImages(images.compactMap { NotesStore.shared.addImage(file: $0) })
            return true
        }
        return super.performDragOperation(sender)
    }

    /// Each picture on its own line, where the cursor is.
    private func insertImages(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        let out = NSMutableAttributedString()
        let s = string as NSString
        let at = selectedRange()
        if at.location > 0, s.character(at: at.location - 1) != 10 { out.append(NSAttributedString(string: "\n", attributes: DraftStyle.base)) }
        for path in paths {
            guard let url = NotesStore.url(for: path), let image = NSImage(contentsOf: url) else { continue }
            out.append(NotesFormat.preview(image, path: path, width: imageWidth))
            out.append(NSAttributedString(string: "\n", attributes: DraftStyle.base))
        }
        guard shouldChangeText(in: at, replacementString: out.string) else { return }
        textStorage?.replaceCharacters(in: at, with: out)
        didChangeText()
        setSelectedRange(NSRange(location: at.location + out.length, length: 0))
    }
}
