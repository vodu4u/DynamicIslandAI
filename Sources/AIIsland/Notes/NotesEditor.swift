import AppKit
import SwiftUI

/// The notebook's text: Markdown with lists, checkboxes ("- [ ] ") and pictures shown inline.
/// Pictures are `![](images/…)` lines in the file and previews on screen.
struct NotesEditor: NSViewRepresentable {
    let model: IslandViewModel
    var store: NotesStore = .shared
    /// A heading to scroll to (a link in a chat).
    var jump: ProjectNotebook.Jump?
    /// The project's notes can be started from the right-click menu (it has none yet).
    var startProject: (() -> Void)?
    /// Bump to reload the file (e.g. it was edited in another app).
    var reloadToken: Int
    /// Settings → Text size.
    var scale: CGFloat = ChatTheme.scale
    /// Over the whole island or beside the chat (switched from the right-click menu).
    var expanded = false
    var toggleExpanded: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(model: model, store: store) }

    func makeNSView(context: Context) -> ComposerScrollView {
        let tv = NotesTextView()
        tv.delegate = context.coordinator
        tv.coordinator = context.coordinator
        context.coordinator.textView = tv
        tv.layoutManager?.delegate = HiddenMarks.shared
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
        tv.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .cursor: NSCursor.pointingHand]
        let scroll = ComposerScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = tv
        context.coordinator.lastToken = reloadToken
        context.coordinator.startProject = startProject
        context.coordinator.load(into: tv)
        context.coordinator.jump(to: jump, in: tv, after: 0.45) // once the panel is in
        return scroll
    }

    func updateNSView(_ scroll: ComposerScrollView, context: Context) {
        context.coordinator.expanded = expanded
        context.coordinator.toggleExpanded = toggleExpanded
        context.coordinator.startProject = startProject
        defer { if let tv = scroll.documentView as? NotesTextView { context.coordinator.jump(to: jump, in: tv, after: 0.05) } }
        if context.coordinator.lastScale != scale, let tv = scroll.documentView as? NotesTextView {
            context.coordinator.lastScale = scale
            NotesStyle.apply(to: tv)
        }
        guard context.coordinator.lastToken != reloadToken, let tv = scroll.documentView as? NotesTextView else { return }
        context.coordinator.lastToken = reloadToken
        context.coordinator.reload(tv)
    }

    static func dismantleNSView(_ scroll: ComposerScrollView, coordinator: Coordinator) { coordinator.store.flush() }

    final class Coordinator: NSObject, NSTextViewDelegate {
        let model: IslandViewModel
        let store: NotesStore
        var startProject: (() -> Void)?
        weak var textView: NotesTextView?
        var lastToken = 0
        var lastScale = ChatTheme.scale
        var expanded = false
        var toggleExpanded: () -> Void = {}
        /// The notebook's own undo history (not the window's, which web pages also use).
        let undo = UndoManager()

        func undoManager(for view: NSTextView) -> UndoManager? { undo }
        init(model: IslandViewModel, store: NotesStore) { self.model = model; self.store = store }

        func load(into tv: NotesTextView) {
            tv.textStorage?.setAttributedString(NotesFormat.attributed(store.load(), width: tv.imageWidth, store: store))
            NotesStyle.apply(to: tv)
            undo.removeAllActions()
            tv.wasEmpty = tv.string.isEmpty
            tv.needsDisplay = true
        }

        /// The file changed under the editor: the new text, with the cursor and the scroll where they were.
        func reload(_ tv: NotesTextView) {
            let caret = tv.selectedRange(), top = tv.enclosingScrollView?.contentView.bounds.origin
            load(into: tv)
            tv.setSelectedRange(NSRange(location: min(caret.location, (tv.string as NSString).length), length: 0))
            if let top, let scroll = tv.enclosingScrollView { scroll.contentView.scroll(to: top); scroll.reflectScrolledClipView(scroll.contentView) }
        }

        private var jumped: UUID?
        /// Shows a heading at the top and lights it up for a moment.
        func jump(to jump: ProjectNotebook.Jump?, in tv: NotesTextView, after delay: Double) {
            guard let jump, jump.id != jumped else { return }
            jumped = jump.id
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak tv] in
                if ProjectNotebook.shared.jump == jump { ProjectNotebook.shared.jump = nil }
                guard let tv, let range = ProjectNotes.range(of: jump.heading, in: tv.string), let layout = tv.layoutManager,
                      let container = tv.textContainer, let scroll = tv.enclosingScrollView else { return }
                layout.ensureLayout(for: container)
                let rect = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: container)
                let lowest = max(0, tv.frame.height - scroll.contentView.bounds.height)
                scroll.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, rect.minY + tv.textContainerOrigin.y - 12), lowest)))
                scroll.reflectScrolledClipView(scroll.contentView)
                tv.showFindIndicator(for: range)
            }
        }

        /// What the coming change touches (in the text after it), so only those lines are restyled.
        private var pending: NSRange?
        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            let after = NSRange(location: range.location, length: (replacementString ?? "").utf16.count)
            pending = pending.map { NSUnionRange($0, after) } ?? after
            return true
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NotesTextView, let storage = tv.textStorage else { return }
            model.lastKeystroke = Date()
            NotesStyle.apply(to: tv, around: pending)
            pending = nil
            store.save(NotesFormat.markdown(storage))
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
            guard let attachment = cell.attachment as? NoteImage, let url = store.url(for: attachment.path) else { return }
            model.viewedGallery = (textView as? NotesTextView)?.pictures ?? []
            model.viewedImage = url
        }

        /// Moving onto or off a line with Markdown marks shows or hides them.
        private var caretLine = -1
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = notification.object as? NotesTextView else { return }
            caretMoved(in: tv)
        }

        /// Not while the mouse is down: the text would shift under it, and the click select something else.
        private func caretMoved(in tv: NotesTextView) {
            guard !tv.hasMarkedText(), !tv.mouseIsDown else { return }
            let s = tv.string as NSString
            let line = s.lineRange(for: NSRange(location: min(tv.selectedRange().location, s.length), length: 0))
            guard line.location != caretLine else { return }
            func marked(_ text: String) -> Bool { text.contains("~~") || text.contains("](") || text.hasPrefix("#") || text.contains("`") || text.contains("*") }
            let old = caretLine >= 0 && caretLine < s.length ? s.lineRange(for: NSRange(location: caretLine, length: 0)) : nil
            let wasMarked = old.map { marked(s.substring(with: $0)) } ?? false
            caretLine = line.location
            if wasMarked { NotesStyle.apply(to: tv, around: old) }
            if marked(s.substring(with: line)) { NotesStyle.apply(to: tv, around: line) }
        }

        func open(_ url: URL) {
            if url.isFileURL { _ = LinkOpener.open(url, folder: store.folder.path) } else { LinkOpener.leave(for: url) }
        }

        /// A link: a file or folder opens (scripts and apps show in Finder instead), a web address in the browser.
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let url = link as? URL else { return false }
            open(url)
            return true
        }

        func focusChanged(_ focused: Bool) {
            model.composerFocused = focused
            // The line with the cursor shows its marks only while it's being edited. (The window names its new
            // first responder after this.)
            DispatchQueue.main.async { [weak textView] in
                guard let textView, !textView.mouseIsDown else { return } // then once it's up
                NotesStyle.apply(to: textView, around: NSRange(location: textView.selectedRange().location, length: 0))
            }
            if !focused { store.flush() }
        }

        func mouseReleased(in tv: NotesTextView) {
            caretMoved(in: tv)
            NotesStyle.apply(to: tv, around: NSRange(location: tv.selectedRange().location, length: 0)) // the click may also have given it the focus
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
    static func attributed(_ text: String, width: CGFloat, store: NotesStore) -> NSAttributedString {
        let out = NSMutableAttributedString(string: text, attributes: DraftStyle.base)
        let ns = text as NSString
        for m in imageLine.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            let path = ns.substring(with: m.range(at: 1))
            guard let url = store.url(for: path), let image = NSImage(contentsOf: url) else { continue }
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

extension NSAttributedString.Key {
    /// Markdown marks that take no room on screen (they stay in the text).
    nonisolated static let hiddenMark = NSAttributedString.Key("aiisland.hiddenMark")
    /// The "-" of a list, drawn as a dot (it stays "-" in the text).
    nonisolated static let listDot = NSAttributedString.Key("aiisland.listDot")
}

/// Draws lists' dashes as dots, and leaves out the glyphs of hidden marks: made tiny and clear instead, a link's long address was still a gap.
nonisolated final class HiddenMarks: NSObject, NSLayoutManagerDelegate {
    @MainActor static let shared = HiddenMarks()

    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties props: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes: UnsafePointer<Int>,
                       font: NSFont, forGlyphRange range: NSRange) -> Int {
        guard let storage = layoutManager.textStorage else { return 0 }
        var out = Array(UnsafeBufferPointer(start: props, count: range.length)), drawn = Array(UnsafeBufferPointer(start: glyphs, count: range.length)), any = false
        for i in 0..<range.length where characterIndexes[i] < storage.length {
            if storage.attribute(.hiddenMark, at: characterIndexes[i], effectiveRange: nil) != nil { out[i] = .null; any = true }
            else if storage.attribute(.listDot, at: characterIndexes[i], effectiveRange: nil) != nil {
                var dot: UniChar = 0x2022, glyph: CGGlyph = 0
                if CTFontGetGlyphsForCharacters(font, &dot, &glyph, 1) { drawn[i] = glyph; any = true }
            }
        }
        guard any else { return 0 }
        layoutManager.setGlyphs(drawn, properties: out, characterIndexes: characterIndexes, font: font, forGlyphRange: range)
        return range.length
    }
}

/// Draft styling plus checkboxes: ticked items fade and are struck through.
enum NotesStyle {
    private static let box = try! NSRegularExpression(pattern: #"^[ \t]*[-*+] +\[([ xX])\] "#, options: .anchorsMatchLines)
    private static let heading = try! NSRegularExpression(pattern: #"^(#{1,3}) +.*$"#, options: .anchorsMatchLines)
    private static let struck = try! NSRegularExpression(pattern: #"(~~)(?=\S)([^\n]+?)(?<=\S)(~~)"#)
    /// [text](address): the text shows as a link; the marks and the address hide off the cursor's line.
    private static let mdLink = try! NSRegularExpression(pattern: #"(?<!!)(\[)([^\]\n]+)(\]\((<[^>\n]+>|[^)\s]+)\))"#)
    /// A bare web address.
    private static let bareURL = try! NSRegularExpression(pattern: #"https?://[^\s<>()\[\]]+[^\s<>()\[\].,;:!?'"]"#)
    /// A bare path ("/Users/me/x", "~/Projects") — a link when it exists.
    private static let barePath = try! NSRegularExpression(pattern: #"(?<![\w/(\]<.])~?/[^\s()\[\]<>]+"#)

    /// Endings that name a document, not a web site ("Notes.md" isn't Moldova's).
    private static let documents: Set<String> = ["md", "markdown", "txt", "rtf", "pdf", "doc", "docx", "xls", "xlsx", "csv", "ppt", "pptx", "pages", "numbers", "key",
                                                 "png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "json", "yaml", "yml", "html", "swift", "py", "js", "ts", "lua", "luau"]

    /// What a link's address points at: a file (paths, file://, one beside the notes in `folder`) or a web page.
    static func url(forAddress raw: String, folder: URL? = nil) -> URL? {
        var a = raw.trimmingCharacters(in: .whitespaces)
        if a.hasPrefix("<"), a.hasSuffix(">") { a = String(a.dropFirst().dropLast()) }
        if a.hasPrefix("/") || a.hasPrefix("~") { return URL(fileURLWithPath: (a as NSString).expandingTildeInPath) }
        if let url = URL(string: a), url.scheme != nil { return url }
        if let folder, !a.isEmpty {
            // "Drafts.md", "docs/plan.md#may": a file beside the notes; "#may": a heading of the project's own notes.
            let parts = a.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            let own = parts[0].isEmpty, path = own ? ProjectNotes.fileName : parts[0].removingPercentEncoding ?? parts[0]
            let file = folder.appendingPathComponent(path)
            let first = path.components(separatedBy: "/")[0]
            let named = documents.contains((path as NSString).pathExtension.lowercased()) && (first == path || !first.dropFirst().contains("."))
            if FileManager.default.fileExists(atPath: file.path) || (named && !own) {
                guard parts.count > 1, var c = URLComponents(url: file, resolvingAgainstBaseURL: false) else { return file }
                c.fragment = parts[1].removingPercentEncoding ?? parts[1]
                return c.url ?? file
            }
        }
        if a.contains("."), !a.contains(" "), let url = URL(string: "https://" + a) { return url } // "example.com"
        return nil
    }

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

    /// Restyles the lines around `changed` (an edit, the caret moving), or everything when nil. Code fences can
    /// reach across the whole notebook: with any, it's everything.
    static func apply(to view: NSTextView, around changed: NSRange? = nil) {
        guard !view.hasMarkedText(), let storage = view.textStorage else { return }
        let s = storage.string as NSString
        var region: NSRange?
        if let changed, s.range(of: "```").location == NSNotFound {
            // One line more each side: a short line above a list is its title, and that depends on the next line.
            let lines = s.lineRange(for: NSRange(location: min(changed.location, s.length), length: min(changed.length, s.length - min(changed.location, s.length))))
            let before = lines.location > 0 ? s.lineRange(for: NSRange(location: lines.location - 1, length: 0)).location : lines.location
            let after = NSMaxRange(lines) < s.length ? NSMaxRange(s.lineRange(for: NSRange(location: NSMaxRange(lines), length: 0))) : NSMaxRange(lines)
            region = NSRange(location: before, length: after - before)
        }
        // One change for the layout: with the plain styling laid out in between, lines below were redrawn halfway
        // (cut off at the top).
        storage.beginEditing()
        defer { storage.endEditing(); view.needsDisplay = true }
        DraftStyle.apply(to: view, region: region, cap: .max)
        let all = region ?? NSRange(location: 0, length: s.length)
        let scale = ChatTheme.scale
        let caretLine = view.window?.firstResponder === view
            ? s.lineRange(for: NSRange(location: min(view.selectedRange().location, s.length), length: 0))
            : NSRange(location: NSNotFound, length: 0)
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
        var position = all.location
        while position < NSMaxRange(all) {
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
                if i.number == nil, i.box.isEmpty {
                    storage.addAttribute(.listDot, value: true, range: NSRange(location: i.line.location + (i.indent as NSString).length, length: 1))
                    p.headIndent = 6 + (s.substring(with: prefix).replacingOccurrences(of: i.mark, with: "•") as NSString).size(withAttributes: [.font: font]).width
                    storage.addAttribute(.paragraphStyle, value: p, range: line)
                    storage.addAttribute(.foregroundColor, value: NSColor.ink.withAlphaComponent(0.8), range: prefix)
                }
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
        for m in box.matches(in: s as String, range: all) {
            let done = s.substring(with: m.range(at: 1)) != " "
            let mark = NSRange(location: m.range(at: 1).location - 1, length: 3)
            // "- [ ] " shows as a drawn box (NotesTextView.draw): the dash folds away, the brackets keep their
            // room but aren't seen.
            let line = s.lineRange(for: m.range)
            let indent = (s.substring(with: NSRange(location: line.location, length: m.range.location - line.location + m.range.length)) as NSString)
                .range(of: "[^ \t]", options: .regularExpression).location
            let dash = NSRange(location: m.range.location + indent, length: mark.location - m.range.location - indent)
            storage.addAttributes([.foregroundColor: NSColor.clear, .font: NSFont.systemFont(ofSize: 1)], range: dash)
            storage.addAttribute(.foregroundColor, value: NSColor.clear, range: NSRange(location: mark.location, length: NSMaxRange(m.range) - mark.location))
            let lead = (s.substring(with: NSRange(location: line.location, length: m.range.location + indent - line.location)) as NSString).size(withAttributes: [.font: font]).width
            let p = NSMutableParagraphStyle()
            p.lineSpacing = 3 * scale
            p.paragraphSpacing = 5 * scale
            // Room between the box and the text: the "]" carries it.
            let gap: CGFloat = 7
            storage.addAttribute(.kern, value: gap, range: NSRange(location: NSMaxRange(mark) - 1, length: 1))
            p.firstLineHeadIndent = 0
            p.headIndent = lead + ("[ ] " as NSString).size(withAttributes: [.font: font]).width + gap
            storage.addAttribute(.paragraphStyle, value: p, range: line)
            if done {
                // Faded; the line through is drawn by the text view.
                let rest = NSRange(location: NSMaxRange(m.range), length: max(0, NSMaxRange(line) - NSMaxRange(m.range)))
                storage.addAttribute(.foregroundColor, value: NSColor.ink.withAlphaComponent(0.4), range: rest)
            }
        }
        // `code`, **bold**, *italic*: their marks too show only on the cursor's line.
        let fences = DraftStyle.fence.matches(in: s as String, range: all).map(\.range)
        for m in DraftStyle.inline.matches(in: s as String, range: all) where !fences.contains(where: { NSIntersectionRange($0, m.range).length > 0 }) {
            guard !NSLocationInRange(m.range.location, caretLine), let group = [1, 3, 5].first(where: { m.range(at: $0).location != NSNotFound }) else { continue }
            let mark = m.range(at: group).length
            for at in [m.range.location, NSMaxRange(m.range) - mark] {
                storage.addAttribute(.hiddenMark, value: true, range: NSRange(location: at, length: mark))
                storage.removeAttribute(.backgroundColor, range: NSRange(location: at, length: mark)) // it reached over the space before
            }
        }
        // ~~Done~~: faded and struck through. The marks hide unless the cursor is on that line.
        for m in struck.matches(in: s as String, range: all) {
            storage.addAttributes([.foregroundColor: NSColor.ink.withAlphaComponent(0.35), .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                                   .strikethroughColor: NSColor.ink.withAlphaComponent(0.3)], range: m.range(at: 2))
            let editing = NSIntersectionRange(caretLine, m.range).length > 0 || NSLocationInRange(m.range.location, caretLine)
            for i in [1, 3] {
                if editing { storage.addAttribute(.foregroundColor, value: NSColor.ink.withAlphaComponent(0.25), range: m.range(at: i)) }
                else { storage.addAttribute(.hiddenMark, value: true, range: m.range(at: i)) }
            }
            // A struck-through item: its number fades too.
            if let item = ListEditing.item(s, at: m.range.location), item.contentStart == m.range.location {
                storage.addAttribute(.foregroundColor, value: NSColor.ink.withAlphaComponent(0.22),
                                     range: NSRange(location: item.line.location, length: item.contentStart - item.line.location))
            }
        }
        // Links: [text](address), bare web addresses, paths to files and folders that exist.
        let folder = (view as? NotesTextView)?.store.folder
        var linked: [NSRange] = []
        for m in mdLink.matches(in: s as String, range: all) {
            guard let url = url(forAddress: s.substring(with: m.range(at: 4)), folder: folder) else { continue }
            linked.append(m.range)
            storage.addAttribute(.link, value: url, range: m.range(at: 2))
            let editing = NSIntersectionRange(caretLine, m.range).length > 0 || NSLocationInRange(m.range.location, caretLine)
            for i in [1, 3] {
                if editing { storage.addAttribute(.foregroundColor, value: NSColor.ink.withAlphaComponent(0.3), range: m.range(at: i)) }
                else { storage.addAttribute(.hiddenMark, value: true, range: m.range(at: i)) }
            }
        }
        func free(_ r: NSRange) -> Bool { !linked.contains { NSIntersectionRange($0, r).length > 0 } }
        for m in bareURL.matches(in: s as String, range: all) where free(m.range) {
            if let url = URL(string: s.substring(with: m.range)) { storage.addAttribute(.link, value: url, range: m.range); linked.append(m.range) }
        }
        for m in barePath.matches(in: s as String, range: all) where free(m.range) {
            let path = (s.substring(with: m.range) as NSString).expandingTildeInPath
            if path.count > 1, FileManager.default.fileExists(atPath: path) {
                storage.addAttribute(.link, value: URL(fileURLWithPath: path), range: m.range)
            }
        }
        for m in heading.matches(in: s as String, range: all) {
            let level = m.range(at: 1).length
            storage.addAttribute(.font, value: NSFont.systemFont(ofSize: ChatTheme.s(level == 1 ? 18 : level == 2 ? 16 : 14.5), weight: .semibold), range: m.range)
            storage.addAttribute(.foregroundColor, value: NSColor.ink.withAlphaComponent(0.35), range: m.range(at: 1))
            // The #s and the space after them show only while that line is edited.
            if !NSLocationInRange(m.range.location, caretLine) {
                var marks = m.range(at: 1)
                while NSMaxRange(marks) < NSMaxRange(m.range), s.character(at: NSMaxRange(marks)) == 32 { marks.length += 1 }
                if NSMaxRange(marks) < NSMaxRange(m.range) { storage.addAttribute(.hiddenMark, value: true, range: marks) }
            }
        }
        view.typingAttributes = typing
    }

    /// The [words](address) around a character, if any.
    static func markdownLink(in text: String, at index: Int) -> (whole: NSRange, words: NSRange, address: NSRange)? {
        let s = text as NSString
        let line = s.lineRange(for: NSRange(location: min(index, s.length), length: 0))
        return mdLink.matches(in: text, range: line).first { index >= $0.range.location && index <= NSMaxRange($0.range) }
            .map { ($0.range, $0.range(at: 2), $0.range(at: 4)) }
    }

    /// Every checkbox's "[ ]" (or "[x]") and whether it's ticked.
    static func boxes(in text: String, range: NSRange) -> [(mark: NSRange, done: Bool)] {
        let s = text as NSString
        return box.matches(in: text, range: range).map { m in
            (NSRange(location: m.range(at: 1).location - 1, length: 3), s.substring(with: m.range(at: 1)) != " ")
        }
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

    var store: NotesStore { coordinator?.store ?? .shared }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // The cursor is the Pointer's call (ComposerScrollView asks `cursor(atScreen:)`); a move the text view
    // handles may have put its I-beam back.
    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        Pointer.shared.refresh()
    }

    // The hint covers more than the typed text redraws: repaint it all when it appears or goes.
    var wasEmpty = true
    override func didChangeText() {
        super.didChangeText()
        if string.isEmpty != wasEmpty { wasEmpty = string.isEmpty; needsDisplay = true }
    }

    /// The boxes of "- [ ] " lines: a rounded outline, or filled with a check when ticked; ticked items get a
    /// line through (drawn here, so it can be drawn in when the box is clicked).
    private func drawCheckboxes(in dirty: NSRect) {
        guard let lm = layoutManager, let tc = textContainer, !string.isEmpty else { return }
        let origin = textContainerOrigin
        let visible = lm.glyphRange(forBoundingRect: dirty.offsetBy(dx: -origin.x, dy: -origin.y), in: tc)
        let chars = lm.characterRange(forGlyphRange: visible, actualGlyphRange: nil)
        let s = string as NSString
        let lines = s.lineRange(for: chars)
        let now = Date()
        for (mark, done) in NotesStyle.boxes(in: string, range: lines) {
            guard let rect = boxRect(for: mark) else { continue }
            let t = ticking[mark.location].map { min(1, now.timeIntervalSince($0) / Self.tickDuration) } ?? 1
            let side = rect.width
            if done {
                // The fill pops in (a little overshoot), the check draws itself, then the line runs through the text.
                let pop = t < 0.35 ? Self.ease(t / 0.35) * 1.12 : 1.12 - 0.12 * Self.ease(min(1, (t - 0.35) / 0.25))
                let filled = rect.insetBy(dx: side * (1 - pop) / 2, dy: side * (1 - pop) / 2)
                NSColor.ink.withAlphaComponent(0.38).setStroke()
                if t < 1 { let o = NSBezierPath(roundedRect: rect.insetBy(dx: 0.6, dy: 0.6), xRadius: 3.6, yRadius: 3.6); o.lineWidth = 1.2; o.stroke() }
                ChatTheme.accentNS.withAlphaComponent(0.9).setFill()
                NSBezierPath(roundedRect: filled, xRadius: 4 * pop, yRadius: 4 * pop).fill()
                let checkT = Self.ease(max(0, min(1, (t - 0.15) / 0.35)))
                if checkT > 0 { Self.check(in: rect, progress: checkT).stroke() }
                strike(after: mark, progress: Self.ease(max(0, min(1, (t - 0.3) / 0.7))))
            } else {
                let inner = NSBezierPath(roundedRect: rect.insetBy(dx: 0.6, dy: 0.6), xRadius: 3.6, yRadius: 3.6)
                inner.lineWidth = 1.2
                NSColor.ink.withAlphaComponent(hoveredBox == mark.location ? 0.6 : 0.38).setStroke()
                inner.stroke()
            }
        }
    }

    private static let tickDuration: TimeInterval = 0.55
    private static func ease(_ x: Double) -> CGFloat { CGFloat(1 - pow(1 - x, 3)) }

    /// The check mark, drawn up to `progress` of its length.
    private static func check(in rect: NSRect, progress: CGFloat) -> NSBezierPath {
        let side = rect.width
        let a = NSPoint(x: rect.minX + side * 0.26, y: rect.minY + side * 0.53)
        let b = NSPoint(x: rect.minX + side * 0.43, y: rect.minY + side * 0.70)
        let c = NSPoint(x: rect.minX + side * 0.75, y: rect.minY + side * 0.32)
        let first = hypot(b.x - a.x, b.y - a.y), second = hypot(c.x - b.x, c.y - b.y)
        var left = progress * (first + second)
        let path = NSBezierPath()
        path.move(to: a)
        let f = min(1, left / first)
        path.line(to: NSPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f))
        left -= first
        if left > 0 { let g = min(1, left / second); path.line(to: NSPoint(x: b.x + (c.x - b.x) * g, y: b.y + (c.y - b.y) * g)) }
        path.lineWidth = 1.7
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        NSColor.white.setStroke()
        return path
    }

    /// A line through a ticked item's text, line by line, drawn up to `progress` of its whole length.
    private func strike(after mark: NSRange, progress: CGFloat) {
        guard progress > 0, let lm = layoutManager, let tc = textContainer else { return }
        let s = string as NSString
        let line = s.lineRange(for: mark)
        var end = NSMaxRange(line)
        while end > NSMaxRange(mark) + 1, let c = UnicodeScalar(s.character(at: end - 1)), CharacterSet.whitespacesAndNewlines.contains(c) { end -= 1 }
        let text = NSRange(location: NSMaxRange(mark) + 1, length: max(0, end - NSMaxRange(mark) - 1))
        guard text.length > 0 else { return }
        let glyphs = lm.glyphRange(forCharacterRange: text, actualCharacterRange: nil)
        var segments: [(x0: CGFloat, x1: CGFloat, y: CGFloat)] = []
        let font = NotesStyle.font
        lm.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, range, _ in
            let part = NSIntersectionRange(range, glyphs)
            guard part.length > 0 else { return }
            let x0 = lm.location(forGlyphAt: part.location).x + rect.minX
            let x1 = lm.boundingRect(forGlyphRange: part, in: tc).maxX
            let y = rect.minY + lm.location(forGlyphAt: part.location).y - font.xHeight / 2
            segments.append((x0, x1, y))
        }
        let total = segments.reduce(0) { $0 + max(0, $1.x1 - $1.x0) }
        var left = total * progress
        let path = NSBezierPath()
        let o = textContainerOrigin
        for seg in segments where left > 0 {
            let len = min(left, seg.x1 - seg.x0)
            path.move(to: NSPoint(x: o.x + seg.x0, y: o.y + seg.y))
            path.line(to: NSPoint(x: o.x + seg.x0 + len, y: o.y + seg.y))
            left -= len
        }
        path.lineWidth = 1.3
        path.lineCapStyle = .round
        NSColor.ink.withAlphaComponent(0.5).setStroke()
        path.stroke()
    }

    /// Where a checkbox's box is drawn (view coordinates): on its first line, centred on the capitals.
    func boxRect(for mark: NSRange) -> NSRect? {
        guard let lm = layoutManager else { return nil }
        let glyphs = lm.glyphRange(forCharacterRange: mark, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        let font = NotesStyle.font
        let side = (font.capHeight + 5).rounded()
        let fragment = lm.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        let location = lm.location(forGlyphAt: glyphs.location)
        let o = textContainerOrigin
        return NSRect(x: o.x + fragment.minX + location.x, y: o.y + fragment.minY + location.y - font.capHeight / 2 - side / 2, width: side, height: side)
    }

    /// The checkbox under a point (view coordinates), with a little slack around the box.
    func box(at point: NSPoint) -> NSRange? {
        guard let lm = layoutManager, let tc = textContainer, !string.isEmpty else { return nil }
        let o = textContainerOrigin
        let near = NSRect(x: point.x - o.x - 20, y: point.y - o.y - 2, width: 40, height: 4)
        let chars = lm.characterRange(forGlyphRange: lm.glyphRange(forBoundingRect: near, in: tc), actualGlyphRange: nil)
        let lines = (string as NSString).lineRange(for: chars)
        return NotesStyle.boxes(in: string, range: lines).first { boxRect(for: $0.mark)?.insetBy(dx: -3, dy: -3).contains(point) == true }?.mark
    }

    // Ticking animation: started boxes and when, redrawn until done.
    private var ticking: [Int: Date] = [:]
    private var tickTimer: Timer?
    private var hoveredBox: Int?

    private func animateTick(at location: Int) {
        ticking[location] = Date()
        needsDisplay = true
        guard tickTimer == nil else { return }
        tickTimer = Timer.scheduledTimer(withTimeInterval: 1 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.needsDisplay = true
                self.ticking = self.ticking.filter { Date().timeIntervalSince($0.value) < Self.tickDuration + 0.05 }
                if self.ticking.isEmpty { self.tickTimer?.invalidate(); self.tickTimer = nil }
            }
        }
    }

    /// The hand over a picture (it opens on click), the text cursor elsewhere.
    func cursor(atScreen point: NSPoint) -> NSCursor {
        let local = window.map { convert($0.convertPoint(fromScreen: point), from: nil) }
        // Over a picture: its copy button shows.
        let over = local.flatMap { p in pictureIndex(at: p) }
        let onButton = over.flatMap { i in local.flatMap { p in copyButtonRect(i)?.contains(p) } } ?? false
        if over != hoveredPicture || onButton != overCopyButton { hoveredPicture = over; overCopyButton = onButton; needsDisplay = true }
        if over != nil { return .pointingHand }
        let hovered = local.flatMap { box(at: $0) }?.location
        if hovered != hoveredBox { hoveredBox = hovered; needsDisplay = true }
        if hovered != nil { return .pointingHand }
        return local.flatMap { link(at: $0) } != nil ? .pointingHand : .iBeam
    }

    // MARK: Copy button on pictures

    /// The picture the pointer is over (its character), and one just copied (the button shows a check).
    private var hoveredPicture: Int?
    private var copiedPicture: Int?
    private var overCopyButton = false

    /// Forget the hover (the pointer left the notes).
    func pointerLeft() { if hoveredPicture != nil { hoveredPicture = nil; needsDisplay = true } }

    private func pictureIndex(at point: NSPoint) -> Int? {
        guard let storage = textStorage, storage.length > 0 else { return nil }
        var found: Int?
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            guard value is NoteImage, let rect = pictureRect(range.location), rect.contains(point) else { return }
            found = range.location; stop.pointee = true
        }
        return found
    }

    /// Where a picture is drawn (view coordinates, without the room above and below).
    private func pictureRect(_ index: Int) -> NSRect? {
        guard let lm = layoutManager, let tc = textContainer else { return nil }
        let glyphs = lm.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        let r = lm.boundingRect(forGlyphRange: glyphs, in: tc).offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
        let gap = NoteImageCell.gap
        return NSRect(x: r.minX, y: r.minY + gap, width: r.width, height: max(0, r.height - gap * 2))
    }

    private func copyButtonRect(_ index: Int) -> NSRect? {
        guard let rect = pictureRect(index), rect.width > 60, rect.height > 40 else { return nil }
        let side: CGFloat = 26
        return NSRect(x: rect.maxX - side - 8, y: rect.maxY - side - 8, width: side, height: side)
    }

    private func drawCopyButton() {
        guard let index = hoveredPicture ?? copiedPicture, let rect = copyButtonRect(index) else { return }
        let lit = overCopyButton
        let shape = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
        NSColor.black.withAlphaComponent(lit ? 0.72 : 0.55).setFill()
        shape.fill()
        NSColor.white.withAlphaComponent(0.18).setStroke()
        shape.lineWidth = 0.5
        shape.stroke()
        let name = copiedPicture == index ? "checkmark" : "doc.on.doc"
        let config = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .medium).applying(.init(paletteColors: [.white]))
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: "Copy")?.withSymbolConfiguration(config) else { return }
        let size = symbol.size
        symbol.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height),
                    from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// A click on a picture's copy button: copies the picture.
    private func copyButtonHit(_ point: NSPoint) -> Bool {
        guard let index = hoveredPicture ?? pictureIndex(at: point), let rect = copyButtonRect(index), rect.insetBy(dx: -3, dy: -3).contains(point),
              let image = textStorage?.attribute(.attachment, at: index, effectiveRange: nil) as? NoteImage,
              let url = store.url(for: image.path) else { return false }
        PictureMenu.copyImage(url)
        copiedPicture = index
        needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.copiedPicture == index else { return }
            self.copiedPicture = nil
            self.needsDisplay = true
        }
        return true
    }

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
        drawCheckboxes(in: dirtyRect)
        drawCopyButton()
        guard string.isEmpty else { return }
        ("Tasks, ideas, screenshots…\n- [ ] starts a checkbox · paste or drop a picture" as NSString)
            .draw(at: NSPoint(x: textContainerInset.width, y: textContainerInset.height),
                  withAttributes: [.font: DraftStyle.font, .foregroundColor: NSColor.tertiaryLabelColor])
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        if event.clickCount == 1, copyButtonHit(convert(event.locationInWindow, from: nil)) { return }
        // A picture or link: drag it out (into a chat…), or click it to open. A picture isn't selected like a
        // letter (that painted the selection to the edge).
        let picture = event.clickCount == 1 ? picture(atScreen: NSEvent.mouseLocation) : nil
        let pictureURL = picture.flatMap { store.url(for: $0.path) }
        let link = pictureURL == nil && event.clickCount == 1 && !event.modifierFlags.contains(.command)
            ? link(at: convert(event.locationInWindow, from: nil)) : nil
        if let item = pictureURL ?? link {
            window?.makeFirstResponder(self)
            if dragOut(event, item: item, picture: picture) { return }
            if let pictureURL { coordinator?.model.viewedGallery = pictures; coordinator?.model.viewedImage = pictureURL }
            else { coordinator?.open(item) }
            return
        }
        // Clicking a checkbox ticks it (with the line drawn through), or unticks it.
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount == 1, let mark = box(at: point) {
            let done = (string as NSString).substring(with: mark) != "[ ]"
            if perform(ListEditing.Edit(range: mark, text: done ? "[ ]" : "[x]", selection: selectedRange())) {
                if done { ticking[mark.location] = nil } else { animateTick(at: mark.location) }
                return
            }
        }
        mouseIsDown = true
        super.mouseDown(with: event) // returns when the button is up
        mouseIsDown = false
        coordinator?.mouseReleased(in: self)
    }

    /// A click or a selection is being made.
    private(set) var mouseIsDown = false

    /// Right-click: a link's own actions (on a link), formatting (NotesFormatting.swift), then the
    /// usual text menu.
    override func menu(for event: NSEvent) -> NSMenu? {
        // Looked up first: the system selects the word under the pointer, which can show its line's marks and shift the text.
        let point = convert(event.locationInWindow, from: nil)
        let hit = link(at: point), index = hit == nil ? nil : characterIndexForInsertion(at: point)
        let menu = super.menu(for: event) ?? NSMenu()
        // The system's Font menu styles rich text; notes are Markdown.
        if let i = menu.items.firstIndex(where: { $0.submenu?.items.contains { $0.action == #selector(NSFontManager.orderFrontFontPanel(_:)) } == true }) { menu.removeItem(at: i) }
        var at = 0
        func add(_ item: NSMenuItem) { menu.insertItem(item, at: at); at += 1 }
        if let link = hit {
            // The system's own link items would treat a file as a web address: ours instead.
            for title in ["Open Link", "Copy Link"] { if let i = menu.items.firstIndex(where: { $0.title == title }) { menu.removeItem(at: i) } }
            if link.isFileURL {
                add(GroupMenuAction.item("Open") { [weak self] in self?.coordinator?.open(link) })
                add(GroupMenuAction.item("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([link]) })
                add(GroupMenuAction.item("Copy Path") { Self.copy((link.path as NSString).abbreviatingWithTildeInPath) })
            } else {
                add(GroupMenuAction.item("Open Link") { LinkOpener.leave(for: link) })
                add(GroupMenuAction.item("Copy Link") { Self.copy(link.absoluteString) })
            }
            add(.separator())
        }
        formattingItems(at: index).forEach(add)
        // What the notes header used to hold.
        menu.addItem(.separator())
        let size = NSMenuItem(title: coordinator?.expanded == true ? "Back Beside the Chat" : "Use the Whole Island",
                              action: #selector(toggleNotesSize(_:)), keyEquivalent: "")
        size.target = self
        menu.addItem(size)
        if let start = coordinator?.startProject { menu.addItem(GroupMenuAction.item("Start Notes for This Project") { start() }) }
        let reveal = NSMenuItem(title: "Show Notes File in Finder", action: #selector(revealNotesFile(_:)), keyEquivalent: "")
        reveal.target = self
        menu.addItem(reveal)
        return menu
    }

    @objc private func toggleNotesSize(_ sender: Any?) { coordinator?.toggleExpanded() }

    /// The selected lines (or the cursor's) as checkboxes: a plain line or a bullet gets "- [ ] ", a checkbox is
    /// ticked or unticked (all ticked if any wasn't).
    @objc func toggleCheckmark(_ sender: Any?) {
        let s = string as NSString
        let sel = selectedRange()
        let lines = s.lineRange(for: sel)
        let text = s.substring(with: lines)
        var parts = text.components(separatedBy: "\n")
        let trailing = parts.last == "" && parts.count > 1
        if trailing { parts.removeLast() }
        let box = try! NSRegularExpression(pattern: #"^([ \t]*)[-*+] +\[([ xX])\] "#)
        let bullet = try! NSRegularExpression(pattern: #"^([ \t]*)(?:[-*+]|\d+[.)]|#{1,3}) +"#)
        func r(_ x: String) -> NSRange { NSRange(location: 0, length: (x as NSString).length) }
        let boxes = parts.map { box.firstMatch(in: $0, range: r($0)) }
        let allBoxes = !parts.isEmpty && boxes.allSatisfy { $0 != nil } && !parts.allSatisfy { $0.isEmpty }
        // Any unticked: tick them all; all ticked: untick.
        let tick = allBoxes && zip(parts, boxes).contains { p, m in (p as NSString).substring(with: m!.range(at: 2)) == " " }
        let out = zip(parts, boxes).map { line, m -> String in
            let ns = line as NSString
            if allBoxes, let m {
                return ns.replacingCharacters(in: m.range(at: 2), with: tick ? "x" : " ")
            }
            if m != nil || line.trimmingCharacters(in: .whitespaces).isEmpty && parts.count > 1 { return line }
            if let b = bullet.firstMatch(in: line, range: r(line)) {
                return ns.substring(with: b.range(at: 1)) + "- [ ] " + ns.substring(from: NSMaxRange(b.range))
            }
            return "- [ ] " + line
        }.joined(separator: "\n") + (trailing ? "\n" : "")
        let delta = (out as NSString).length - lines.length
        let caret = sel.length == 0 ? NSRange(location: max(lines.location, sel.location + delta), length: 0)
            : NSRange(location: lines.location, length: (out as NSString).length - (trailing ? 1 : 0))
        _ = perform(ListEditing.Edit(range: lines, text: out, selection: caret))
    }

    /// The notebook's pictures, top to bottom.
    var pictures: [URL] {
        guard let storage = textStorage else { return [] }
        var out: [URL] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let image = value as? NoteImage, let url = store.url(for: image.path) { out.append(url) }
        }
        return out
    }

    /// The link under a point, if any.
    private func link(at point: NSPoint) -> URL? {
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let p = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        var fraction: CGFloat = 0
        let index = lm.characterIndex(for: p, in: tc, fractionOfDistanceBetweenInsertionPoints: &fraction)
        guard index < storage.length, let url = storage.attribute(.link, at: index, effectiveRange: nil) as? URL else { return nil }
        // On the letters themselves, not past the end of the line.
        let glyphs = lm.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
        return lm.boundingRect(forGlyphRange: glyphs, in: tc).insetBy(dx: -2, dy: -2).contains(p) ? url : nil
    }

    // MARK: Dragging a picture, link or file out (into a chat, Finder, another app)

    private var draggingOut = false

    /// After a press on a picture or link: true if it became a drag (and was started), false if it was a click.
    private func dragOut(_ down: NSEvent, item: URL, picture: NoteImage?) -> Bool {
        let start = down.locationInWindow
        while let e = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if e.type == .leftMouseUp { return false }
            guard hypot(e.locationInWindow.x - start.x, e.locationInWindow.y - start.y) > 4 else { continue }
            let pb = NSPasteboardItem()
            if item.isFileURL {
                pb.setString(item.absoluteString, forType: .fileURL)
                pb.setString(item.path, forType: .string)
            } else {
                pb.setString(item.absoluteString, forType: .URL)
                pb.setString(item.absoluteString, forType: .string)
            }
            let drag = NSDraggingItem(pasteboardWriter: pb)
            let image: NSImage = (picture?.attachmentCell as? NSCell)?.image
                ?? (item.isFileURL ? NSWorkspace.shared.icon(forFile: item.path) : NSImage(systemSymbolName: "link", accessibilityDescription: nil) ?? NSImage())
            let side: CGFloat = picture != nil ? 90 : 36
            let ratio = image.size.width > 0 ? image.size.height / image.size.width : 1
            let size = NSSize(width: side, height: max(16, side * ratio))
            let at = convert(start, from: nil)
            drag.setDraggingFrame(NSRect(x: at.x - size.width / 2, y: at.y - size.height / 2, width: size.width, height: size.height), contents: image)
            draggingOut = true
            beginDraggingSession(with: [drag], event: down, source: self)
            return true
        }
        return false
    }

    override func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        draggingOut ? .copy : super.draggingSession(session, sourceOperationMaskFor: context)
    }

    override func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if draggingOut { draggingOut = false; return }
        super.draggingSession(session, endedAt: screenPoint, operation: operation)
    }

    private static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    @objc private func revealNotesFile(_ sender: Any?) { NSWorkspace.shared.activateFileViewerSelecting([store.file]) }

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
            insertImages(images.compactMap { store.addImage($0) })
            return
        }
        // A web address pasted over selected words: those words become a link to it.
        let sel = selectedRange()
        if sel.length > 0, let text = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.contains(" "), !text.contains("\n"), let url = NotesStyle.url(forAddress: text), url.scheme != nil,
           text.contains("://") || text.hasPrefix("/") || text.hasPrefix("~") {
            let words = (string as NSString).substring(with: sel)
            if !words.contains("\n"), !words.contains("]") {
                let address = text.contains(" ") || text.contains(")") ? "<\(text)>" : text
                let link = "[\(words)](\(address))"
                _ = perform(ListEditing.Edit(range: sel, text: link, selection: NSRange(location: sel.location + (link as NSString).length, length: 0)))
                return
            }
        }
        pasteAsPlainText(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let images = urls.filter(NotesStore.isImage)
        if !images.isEmpty {
            insertImages(images.compactMap { store.addImage(file: $0) })
            return true
        }
        if !urls.isEmpty {
            // Files and folders: a link by name to each, where they were dropped.
            let at = characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
            let links = urls.map { url -> String in
                let path = (url.path as NSString).abbreviatingWithTildeInPath
                let name = url.lastPathComponent.replacingOccurrences(of: "]", with: ")")
                return "[\(name)](\(path.contains(" ") || path.contains(")") ? "<\(path)>" : path))"
            }.joined(separator: " ")
            window?.makeFirstResponder(self)
            return perform(ListEditing.Edit(range: NSRange(location: at, length: 0), text: links,
                                            selection: NSRange(location: at + (links as NSString).length, length: 0)))
        }
        return super.performDragOperation(sender)
    }

    /// Each picture on its own line, where the cursor is.
    func insertImages(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        let out = NSMutableAttributedString()
        let s = string as NSString
        let at = selectedRange()
        if at.location > 0, s.character(at: at.location - 1) != 10 { out.append(NSAttributedString(string: "\n", attributes: DraftStyle.base)) }
        for path in paths {
            guard let url = store.url(for: path), let image = NSImage(contentsOf: url) else { continue }
            out.append(NotesFormat.preview(image, path: path, width: imageWidth))
            out.append(NSAttributedString(string: "\n", attributes: DraftStyle.base))
        }
        guard shouldChangeText(in: at, replacementString: out.string) else { return }
        textStorage?.replaceCharacters(in: at, with: out)
        didChangeText()
        setSelectedRange(NSRange(location: at.location + out.length, length: 0))
    }
}
