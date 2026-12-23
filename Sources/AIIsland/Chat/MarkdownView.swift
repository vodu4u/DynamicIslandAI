import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Markdown as Codex writes it: headings, lists, quotes, tables, rules and fenced code, with inline
/// bold/italic/code/links. Links to files on this Mac open in their default app.
struct MiniMarkdown: View {
    let text: String
    /// false: only as wide as the text (message bubbles).
    var fill = true
    /// A serif face instead of the system one (off everywhere for now; Claude's app sets chat in a sans).
    var serif = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Runs of text (headings, paragraphs, lists, quotes) are one selectable text each, so a selection
            // can go across paragraphs; code, tables and pictures stand on their own between them.
            ForEach(Array(MarkdownPiece.group(MarkdownBlock.parse(text)).enumerated()), id: \.offset) { _, piece in
                switch piece {
                case .text(let blocks): SelectableMarkdown(blocks: blocks, fill: fill).equatable()
                case .block(let block): MarkdownBlockView(block: block, serif: serif).equatable()
                }
            }
        }
        .frame(maxWidth: fill ? .infinity : nil, alignment: .leading)
        .environment(\.openURL, OpenURLAction { LinkOpener.open($0, folder: folder) })
    }

    @Environment(\.chatFolder) private var folder

    private static let cache: NSCache<NSString, Parsed> = {
        let c = NSCache<NSString, Parsed>()
        c.countLimit = 2000
        return c
    }()

    final class Parsed {
        let value: AttributedString
        let hasLinks: Bool
        init(_ value: AttributedString, hasLinks: Bool) { self.value = value; self.hasLinks = hasLinks }
    }

    static func parsed(_ text: String) -> Parsed {
        let key = "\(ChatTheme.scale)|" + text as NSString // sizes are baked in
        if let hit = cache.object(forKey: key) { return hit }
        var out = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        var links = false
        // Inline code: a little room inside its shading (thin spaces that share the background).
        for run in out.runs.reversed() where run.inlinePresentationIntent?.contains(.code) == true {
            var pad = AttributedString("\u{2009}")
            pad.inlinePresentationIntent = .code
            out.insert(pad, at: run.range.upperBound)
            out.insert(pad, at: run.range.lowerBound)
        }
        for run in out.runs {
            if run.inlinePresentationIntent?.contains(.code) == true {
                out[run.range].backgroundColor = Color.ink.opacity(0.11)
                out[run.range].font = .system(size: ChatTheme.s(12.5), design: .monospaced)
            }
            if run.link != nil {
                links = true
                out[run.range].underlineStyle = .single
                out[run.range].foregroundColor = Color(red: 0.45, green: 0.67, blue: 1)
            }
        }
        let parsed = Parsed(out, hasLinks: links)
        cache.setObject(parsed, forKey: key)
        return parsed
    }
}

extension EnvironmentValues {
    /// The open chat's project folder: links to files may be relative to it.
    var chatFolder: String {
        get { self[ChatFolderKey.self] }
        set { self[ChatFolderKey.self] = newValue }
    }
}

private nonisolated struct ChatFolderKey: EnvironmentKey {
    static let defaultValue = ""
}

extension EnvironmentValues {
    /// The latest messages of an open chat: text written into them fades in word by word.
    var chatLive: Bool {
        get { self[ChatLiveKey.self] }
        set { self[ChatLiveKey.self] = newValue }
    }
}

private nonisolated struct ChatLiveKey: EnvironmentKey {
    static let defaultValue = false
}

/// What ⌘F looks for in a chat; `current`: this message has the match being shown.
nonisolated struct ChatSearch: Equatable {
    var query: String
    var current: Bool
}

extension EnvironmentValues {
    var chatSearch: ChatSearch? {
        get { self[ChatSearchKey.self] }
        set { self[ChatSearchKey.self] = newValue }
    }
}

private nonisolated struct ChatSearchKey: EnvironmentKey {
    static let defaultValue: ChatSearch? = nil
}

/// Opens a link from a reply: web pages in the browser, files on this Mac in their app.
enum LinkOpener {
    static func open(_ url: URL, folder: String) -> OpenURLAction.Result {
        if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") { leave(for: url); return .handled }
        guard let file = file(for: url, folder: folder) else { NSSound.beep(); return .handled }
        if file == ProjectNotes.file(in: folder) {
            NotificationCenter.default.post(name: .aiislandOpenProjectNotes, object: url.fragment(percentEncoded: false) ?? "")
            return .handled
        }
        // A link only shows files; it never launches a program or script.
        let type = (try? file.resourceValues(forKeys: [.contentTypeKey]))?.contentType
        let runs = type.map { $0.conforms(to: .application) || $0.conforms(to: .executable) || $0.conforms(to: .shellScript) || $0.conforms(to: .script) } ?? false
            || ["command", "tool", "terminal", "workflow", "scpt", "pkg", "dmg"].contains(file.pathExtension.lowercased())
            || (!file.hasDirectoryPath && FileManager.default.isExecutableFile(atPath: file.path))
        if runs { NSWorkspace.shared.activateFileViewerSelecting([file]); hideIsland() } else { leave(for: file) }
        return .handled
    }

    /// Opens something in another app, and the island gets out of its way (pinned or not).
    static func leave(for url: URL) {
        NSWorkspace.shared.open(url)
        hideIsland()
    }

    private static func hideIsland() { NotificationCenter.default.post(name: .aiislandOpenedInApp, object: nil) }

    /// "/a/b.lua", "file:///a/b.lua", "docs/x.md#part", "b.lua:12" → the existing file.
    static func file(for url: URL, folder: String) -> URL? {
        guard url.isFileURL || url.scheme == nil || !url.absoluteString.contains("://") else { return nil }
        let path = url.isFileURL ? url.path : url.absoluteString.removingPercentEncoding ?? url.absoluteString
        return file(path: path, folder: folder)
    }

    /// A path as written ("src/a.lua", "~/x", "/a/b.lua:12", "docs/x.md#part") → the existing file.
    static func file(path: String, folder: String) -> URL? {
        let path = path.components(separatedBy: "#").first ?? path
        let plain = path.replacingOccurrences(of: #":\d+(:\d+)?(-\d+)?$"#, with: "", options: .regularExpression)
        for p in [path, plain] where !p.isEmpty {
            let full = p.hasPrefix("/") ? p : p.hasPrefix("~") ? (p as NSString).expandingTildeInPath
                : folder.isEmpty ? "" : (folder as NSString).appendingPathComponent(p)
            if !full.isEmpty, FileManager.default.fileExists(atPath: full) { return URL(fileURLWithPath: full).standardizedFileURL }
        }
        return nil
    }
}

/// Marks the parts of a Text that are links, so their place on screen can be found.
private struct LinkAttribute: TextAttribute {}

/// Where a text's links are on screen (written while laying out, read on hover).
private final class LinkSpots {
    var rects: [CGRect] = []
    var hand = false
}

/// One run of inline Markdown. Links are underlined and get the pointing hand.
/// The hand comes from hover over the text itself: where the links are is kept in a plain object, not in
/// view state or in views placed over them — those changed the layout while an answer streamed, the layout
/// moved them again, and the app hung redrawing (seen with Codex, Dec 2026).
struct InlineText: View {
    let text: String
    init(_ text: String) { self.text = text }
    @ViewState private var links = LinkSpots()

    var body: some View {
        let parsed = MiniMarkdown.parsed(text)
        if parsed.hasLinks {
            parsed.value.runs.reduce(Text(verbatim: "")) { out, run in
                let part = Text(AttributedString(parsed.value[run.range]))
                return Text("\(out)\(run.link == nil ? part : part.customAttribute(LinkAttribute()))")
            }
            .backgroundPreferenceValue(Text.LayoutKey.self) { layouts in
                GeometryReader { geo in
                    let _ = links.rects = Self.linkRects(layouts, geo) // no redraw: only the hover reads it
                    Color.clear
                }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    let over = links.rects.contains { $0.insetBy(dx: -1, dy: -2).contains(point) }
                    if over != links.hand { links.hand = over; Pointer.shared.claimHand(over, by: links) }
                case .ended:
                    if links.hand { links.hand = false; Pointer.shared.claimHand(false, by: links) }
                }
            }
        } else {
            Text(parsed.value)
        }
    }

    private static func linkRects(_ layouts: Text.LayoutKey.Value, _ geo: GeometryProxy) -> [CGRect] {
        layouts.flatMap { item -> [CGRect] in
            let origin = geo[item.origin]
            return item.layout.flatMap { line in
                line.compactMap { run in
                    run[LinkAttribute.self] == nil ? nil : run.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y)
                }
            }
        }
    }
}

private struct MarkdownBlockView: View, Equatable {
    let block: MarkdownBlock
    let serif: Bool

    nonisolated static func == (a: Self, b: Self) -> Bool { a.block == b.block && a.serif == b.serif }

    var body: some View {
        switch block {
        case .image(let path):
            AnswerPicture(path: path)
        case .heading(let level, let text):
            InlineText(text)
                .font(ChatTheme.prose(serif: serif, size: ChatTheme.s(level == 1 ? 19 : level == 2 ? 16.5 : 14.5), weight: .semibold))
                .foregroundStyle(Color.ink)
                .padding(.top, level <= 2 ? 8 : 5).padding(.bottom, -2)
        case .paragraph(let text):
            InlineText(text).font(ChatTheme.prose(serif: serif)).lineSpacing(ChatTheme.lineSpacing).tracking(ChatTheme.tracking).foregroundStyle(ChatTheme.text).fixedSize(horizontal: false, vertical: true)
        case .list(let items):
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(item.marker).font(ChatTheme.prose(serif: serif, size: item.marker == "•" ? ChatTheme.s(16) : ChatTheme.textSize))
                            .foregroundStyle(item.marker == "•" ? AnyShapeStyle(ChatTheme.text) : AnyShapeStyle(.secondary)).monospacedDigit()
                            .frame(minWidth: 18, alignment: .trailing)
                        InlineText(item.text).font(ChatTheme.prose(serif: serif)).lineSpacing(ChatTheme.lineSpacing).tracking(ChatTheme.tracking).foregroundStyle(ChatTheme.text).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(item.indent) * 20)
                }
            }
        case .quote(let text):
            InlineText(text).font(ChatTheme.prose(serif: serif)).lineSpacing(ChatTheme.lineSpacing).tracking(ChatTheme.tracking).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 13).padding(.vertical, 2)
                .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 1.5).fill(Color.ink.opacity(0.22)).frame(width: 3) }
        case .rule:
            Color.ink.opacity(0.1).frame(height: 1).padding(.vertical, 6)
        case .code(let text, let language):
            CodeBlock(text: text, language: language)
        case .table(let rows):
            MarkdownTable(rows: rows)
        }
    }
}

nonisolated enum MarkdownBlock: Equatable {
    struct Item: Equatable { var marker: String; var text: String; var indent: Int }
    case heading(Int, String), paragraph(String), list([Item]), quote(String), rule, code(String, String), table([[String]])
    /// `![alt](path or URL)` on a line of its own.
    case image(String)

    static func parse(_ text: String) -> [MarkdownBlock] {
        var out: [MarkdownBlock] = []
        var paragraph: [String] = []
        var items: [Item] = []
        var quote: [String] = []
        var table: [[String]] = []
        var code: [String]?
        var language = ""

        func flush() {
            if !paragraph.isEmpty { out.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] }
            if !items.isEmpty { out.append(.list(items)); items = [] }
            if !quote.isEmpty { out.append(.quote(quote.joined(separator: "\n"))); quote = [] }
            if !table.isEmpty { out.append(.table(table)); table = [] }
        }

        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if let c = code { out.append(.code(c.joined(separator: "\n"), language)); code = nil }
                else {
                    flush()
                    code = []
                    language = String(line.drop { $0 == "`" }.prefix { !$0.isWhitespace && $0 != "{" })
                }
                continue
            }
            if code != nil { code!.append(raw); continue }
            if line.isEmpty { flush(); continue }

            if let h = line.firstIndex(where: { $0 != "#" }), line.hasPrefix("#"), line[h] == " ",
               case let level = line.distance(from: line.startIndex, to: h), level <= 6 {
                flush(); out.append(.heading(level, String(line[h...]).trimmingCharacters(in: .whitespaces))); continue
            }
            if line.hasPrefix("!["), line.hasSuffix(")"), let open = line.range(of: "]("), line.firstIndex(of: "]") == open.lowerBound {
                let target = String(line[open.upperBound..<line.index(before: line.endIndex)])
                let path = target.split(separator: " ").first.map(String.init) ?? target // drop a "title"
                if !path.isEmpty { flush(); out.append(.image(path.trimmingCharacters(in: CharacterSet(charactersIn: "<>")))); continue }
            }
            if line.count >= 3, Set(line.replacingOccurrences(of: " ", with: "")).count == 1, "-*_".contains(line.first!) {
                flush(); out.append(.rule); continue
            }
            if line.hasPrefix("|") {
                if table.isEmpty { flush() }
                let cells = line.trimmingCharacters(in: CharacterSet(charactersIn: "|")).components(separatedBy: "|")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                if cells.allSatisfy({ !$0.isEmpty && $0.allSatisfy { "-:".contains($0) } }) { continue } // |---|---|
                table.append(cells); continue
            }
            if line.hasPrefix(">") {
                if quote.isEmpty { flush() }
                quote.append(String(line.dropFirst()).trimmingCharacters(in: .whitespaces)); continue
            }
            let indent = (raw.prefix { $0 == " " }.count) / 2
            if let item = listItem(line, indent: indent) {
                if items.isEmpty { flush() }
                items.append(item); continue
            }
            if !items.isEmpty, raw.hasPrefix("  ") { items[items.count - 1].text += " " + line; continue }
            if !quote.isEmpty || !table.isEmpty || !items.isEmpty { flush() }
            paragraph.append(raw)
        }
        if let c = code { out.append(.code(c.joined(separator: "\n"), language)) }
        flush()
        return out
    }

    private static func listItem(_ line: String, indent: Int) -> Item? {
        for bullet in ["- ", "* ", "+ "] where line.hasPrefix(bullet) {
            var rest = String(line.dropFirst(2))
            var marker = "•"
            if rest.hasPrefix("[ ] ") { marker = "☐"; rest.removeFirst(4) }
            else if rest.lowercased().hasPrefix("[x] ") { marker = "☑"; rest.removeFirst(4) }
            return Item(marker: marker, text: rest, indent: indent)
        }
        let digits = line.prefix { $0.isNumber }
        if !digits.isEmpty, digits.count <= 3 {
            let after = line.dropFirst(digits.count)
            if after.hasPrefix(". ") || after.hasPrefix(") ") {
                return Item(marker: digits + ".", text: String(after.dropFirst(2)), indent: indent)
            }
        }
        return nil
    }
}

private struct MarkdownTable: View {
    let rows: [[String]]

    var body: some View {
        let columns = rows.map(\.count).max() ?? 0
        SideScroll {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                    GridRow {
                        ForEach(0..<columns, id: \.self) { c in
                            InlineText(c < row.count ? row[c] : "")
                                .font(ChatTheme.prose(serif: false, size: ChatTheme.s(14), weight: r == 0 ? .semibold : .regular))
                                .foregroundStyle(r == 0 ? Color.white : ChatTheme.text)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.leading, 12).padding(.trailing, 20).padding(.vertical, 7)
                                .background(Color.ink.opacity(r == 0 ? 0.06 : 0))
                                .overlay(alignment: .top) { if r > 0 { Color.ink.opacity(0.08).frame(height: 1) } }
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.ink.opacity(0.11)))
        }
    }
}

/// A picture in an answer: a file (absolute, ~ or relative to the chat's folder) or a web address.
private struct AnswerPicture: View {
    let path: String
    @Environment(\.chatFolder) private var folder
    @ViewState private var image: NSImage?
    @ViewState private var failed = false

    private var url: URL? {
        if let web = URL(string: path), let scheme = web.scheme, ["http", "https"].contains(scheme) { return web }
        if path.hasPrefix("file://") { return URL(string: path) }
        let expanded = (path as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") { return URL(fileURLWithPath: expanded) }
        return folder.isEmpty ? nil : URL(fileURLWithPath: folder).appendingPathComponent(expanded)
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(maxWidth: min(ChatTheme.s(420), image.size.width), maxHeight: ChatTheme.s(320), alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .pictureActions(url ?? URL(fileURLWithPath: path))
            } else if failed {
                Label((path as NSString).lastPathComponent, systemImage: "photo").font(.system(size: ChatTheme.s(12))).foregroundStyle(.secondary)
            } else {
                RoundedRectangle(cornerRadius: 10).fill(Color.ink.opacity(0.06)).frame(width: ChatTheme.s(160), height: ChatTheme.s(100))
            }
        }
        .task(id: path) {
            guard let url else { failed = true; return }
            let loaded: NSImage? = await Task.detached(priority: .utility) {
                guard let data = try? Data(contentsOf: url), data.count < 30_000_000 else { return nil }
                return NSImage(data: data)
            }.value
            if let loaded { image = loaded } else { failed = true }
        }
    }
}


// MARK: - Selectable text across paragraphs

/// A message cut into runs of text and the blocks that stand alone (code, tables, pictures, rules).
nonisolated enum MarkdownPiece: Equatable {
    case text([MarkdownBlock]), block(MarkdownBlock)

    static func group(_ blocks: [MarkdownBlock]) -> [MarkdownPiece] {
        var out: [MarkdownPiece] = []
        for block in blocks {
            switch block {
            case .heading, .paragraph, .list, .quote:
                if case .text(let run)? = out.last { out[out.count - 1] = .text(run + [block]) } else { out.append(.text([block])) }
            default:
                out.append(.block(block))
            }
        }
        return out
    }
}

/// Text blocks as one native text view: select across paragraphs and lists, ⌘C, Look Up, links that open
/// (files on this Mac in their app). Sized by SwiftUI's proposal; it never scrolls on its own.
private struct SelectableMarkdown: NSViewRepresentable, Equatable {
    let blocks: [MarkdownBlock]
    /// false: only as wide as the text (message bubbles).
    var fill = true
    @Environment(\.chatFolder) private var folder
    @Environment(\.colorScheme) private var scheme
    @Environment(\.chatLive) private var live
    @Environment(\.chatSearch) private var search

    nonisolated static func == (a: Self, b: Self) -> Bool { a.blocks == b.blocks && a.fill == b.fill }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MarkdownTextView {
        let view = MarkdownTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = false
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.delegate = context.coordinator
        view.linkTextAttributes = [.foregroundColor: NSColor(red: 0.45, green: 0.67, blue: 1, alpha: 1),
                                   .underlineStyle: NSUnderlineStyle.single.rawValue, .cursor: NSCursor.pointingHand]
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateNSView(_ view: MarkdownTextView, context: Context) {
        context.coordinator.folder = folder
        view.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let key = MarkdownText.key(blocks) + "|" + folder + "|\(ChatTheme.textSize)"
        if view.source != key {
            view.source = key
            // Switching chats rebuilds every message: built text and measured sizes are kept.
            let built = Self.built.object(forKey: key as NSString) ?? {
                let text = MarkdownText.build(blocks, folder: folder)
                Self.built.setObject(text, forKey: key as NSString)
                return text
            }()
            let old = view.textStorage?.string ?? ""
            view.textStorage?.setAttributedString(built)
            // Written while the chat is open: what's new fades in, as the answer streams.
            if live { view.fadeIn(after: old) }
            view.invalidateIntrinsicContentSize()
            view.search = nil // marks again below
        }
        if view.search != search { view.search = search }
    }

    private static let built: NSCache<NSString, NSAttributedString> = {
        let c = NSCache<NSString, NSAttributedString>()
        c.countLimit = 3000
        return c
    }()

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: MarkdownTextView, context: Context) -> CGSize? {
        let width = max(40, proposal.width ?? 600)
        // Measuring is most of what showing a chat costs. The same text at the same width measures the same.
        let key = view.measureKey(width: width, fill: fill)
        if let key, let known = Self.sizes.object(forKey: key) { return known.sizeValue }
        let used = view.measure(at: width)
        let size = CGSize(width: fill ? width : min(width, ceil(used.width)), height: ceil(used.height))
        if let key { Self.sizes.setObject(NSValue(size: size), forKey: key) }
        return size
    }

    private static let sizes: NSCache<NSString, NSValue> = {
        let c = NSCache<NSString, NSValue>()
        c.countLimit = 6000
        return c
    }()

    final class Coordinator: NSObject, NSTextViewDelegate {
        var folder = ""
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
            guard let url else { return false }
            _ = LinkOpener.open(url, folder: folder)
            return true
        }
    }
}

/// The text view: quotes get their bar on the left.
final class MarkdownTextView: NSTextView {
    var source = "" { didSet { if source != oldValue { sourceID = source.isEmpty ? nil : String(source.hashValue) + "/\(source.utf16.count)" } } }
    /// Short stand-in for `source` in cache keys (the source is the whole text).
    private var sourceID: String?

    func measureKey(width: CGFloat, fill: Bool) -> NSString? {
        guard let id = sourceID, textStorage?.length ?? 0 > 0, ProcessInfo.processInfo.environment["AIISLAND_NO_SIZE_CACHE"] == nil else { return nil }
        return "\(id)|\(width)|\(fill)" as NSString
    }
    override var acceptsFirstResponder: Bool { true }

    /// Lines always wrap at the width the text is shown at.
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        if size.width > 0 { wrap(at: size.width) }
    }

    private func wrap(at width: CGFloat) {
        guard let textContainer, textContainer.containerSize.width != width else { return }
        textContainer.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        needsDisplay = true
    }

    /// The room the text takes at a width. SwiftUI also asks about widths it won't use: those are measured on a copy.
    /// Measured on the text on screen, it stayed wrapped at the width tried (more lines than it had room for, running
    /// into the buttons below), and could give the height of the width before.
    func measure(at width: CGFloat) -> NSSize {
        guard let textContainer, let layoutManager, let textStorage else { return .zero }
        if textContainer.containerSize.width == width {
            layoutManager.ensureLayout(for: textContainer)
            return layoutManager.usedRect(for: textContainer).size
        }
        let copy = NSTextStorage(attributedString: textStorage), layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        copy.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        return layout.usedRect(for: container).size
    }

    // MARK: ⌘F

    /// Matches are marked (the message being shown in a stronger colour); not part of the text, so copying is unchanged.
    var search: ChatSearch? = nil {
        didSet {
            guard let layout = layoutManager, let storage = textStorage else { return }
            let all = NSRange(location: 0, length: storage.length)
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: all)
            guard let search, search.query.trimmingCharacters(in: .whitespaces).count >= 2 else { return }
            let text = storage.string as NSString
            let color = search.current ? NSColor.systemYellow.withAlphaComponent(0.55) : NSColor.systemYellow.withAlphaComponent(0.22)
            var from = 0
            while from < text.length {
                let r = text.range(of: search.query.trimmingCharacters(in: .whitespaces), options: [.caseInsensitive, .diacriticInsensitive],
                                   range: NSRange(location: from, length: text.length - from))
                guard r.location != NSNotFound, r.length > 0 else { break }
                layout.addTemporaryAttribute(.backgroundColor, value: color, forCharacterRange: r)
                from = NSMaxRange(r)
            }
        }
    }

    // MARK: Fading in new text

    private struct Fade { var range: NSRange; let start: CFTimeInterval }
    private var fades: [Fade] = []
    private var fadeTimer: Timer?
    private static let fadeDuration: CFTimeInterval = 0.32

    /// The text after what it has in common with `old` fades in. Called right after the text is set, before
    /// it's drawn, so nothing new shows at full strength first.
    func fadeIn(after old: String) {
        guard let storage = textStorage, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        // Behind another tab or chat nobody sees it. (Not laid out yet: it may be about to show.)
        if window != nil, !bounds.isEmpty, isHiddenOrHasHiddenAncestor || visibleRect.isEmpty { applyFades(); return }
        let new = storage.string as NSString
        let oldNS = old as NSString
        var common = 0
        let limit = min(oldNS.length, new.length)
        while common < limit, oldNS.character(at: common) == new.character(at: common) { common += 1 }
        // Back to the start of the word, so a word that grows fades as one.
        while common > 0, let u = UnicodeScalar(new.character(at: common - 1)), !CharacterSet.whitespacesAndNewlines.contains(u) { common -= 1 }
        let added = new.length - common
        guard added > 0, added < 4000 else { applyFades(); return }
        fades.removeAll { $0.range.location >= common } // rewritten: starts again from here
        fades = fades.map { var f = $0; f.range.length = min(f.range.length, common - f.range.location); return f }.filter { $0.range.length > 0 }
        fades.append(Fade(range: NSRange(location: common, length: added), start: CACurrentMediaTime()))
        applyFades()
        if fadeTimer == nil {
            let timer = Timer(timeInterval: 1 / 120, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.applyFades() } }
            RunLoop.main.add(timer, forMode: .common)
            fadeTimer = timer
        }
    }

    private func applyFades() {
        guard let layout = layoutManager, let storage = textStorage else { return }
        let all = NSRange(location: 0, length: storage.length)
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
        let now = CACurrentMediaTime()
        fades.removeAll { now - $0.start >= Self.fadeDuration || NSMaxRange($0.range) > storage.length }
        for fade in fades {
            let t = (now - fade.start) / Self.fadeDuration
            let alpha = 1 - pow(1 - t, 2) // ease out
            storage.enumerateAttribute(.foregroundColor, in: fade.range) { value, range, _ in
                let base = (value as? NSColor) ?? .labelColor
                layout.addTemporaryAttribute(.foregroundColor, value: base.withAlphaComponent(base.alphaComponent * alpha), forCharacterRange: range)
            }
        }
        if fades.isEmpty { fadeTimer?.invalidate(); fadeTimer = nil }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { fades.removeAll(); fadeTimer?.invalidate(); fadeTimer = nil }
    }


    /// Right-click on a link to a file: what the Claude app offers (attach, copy, open in, show in Finder).
    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        guard let file = fileLink(at: point) else {
            return super.menu(for: event)
        }
        let menu = NSMenu()
        menu.addItem(action("Attach to message") { NotificationCenter.default.post(name: .aiislandAttachPicture, object: [file]) })
        let copy = NSMenuItem(title: "Copy", action: nil, keyEquivalent: "")
        let copies = NSMenu()
        copies.addItem(action("Path") { Self.copy(file.path) })
        copies.addItem(action("Name") { Self.copy(file.lastPathComponent) })
        copy.submenu = copies
        menu.addItem(copy)
        menu.addItem(.separator())
        menu.addItem(action("Open") { _ = LinkOpener.open(file, folder: "") })
        let apps = NSWorkspace.shared.urlsForApplications(toOpen: file).prefix(12)
        if !apps.isEmpty {
            let openIn = NSMenuItem(title: "Open in", action: nil, keyEquivalent: "")
            let list = NSMenu()
            for app in apps {
                let item = action(FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")) {
                    NSWorkspace.shared.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
                }
                item.image = NSWorkspace.shared.icon(forFile: app.path)
                item.image?.size = NSSize(width: 16, height: 16)
                list.addItem(item)
            }
            openIn.submenu = list
            menu.addItem(openIn)
        }
        menu.addItem(action("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) })
        return menu
    }

    private func fileLink(at point: NSPoint) -> URL? {
        guard let layout = layoutManager, let container = textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        var fraction: CGFloat = 0
        let index = layout.characterIndex(for: point, in: container, fractionOfDistanceBetweenInsertionPoints: &fraction)
        guard index < storage.length, let url = storage.attribute(.link, at: index, effectiveRange: nil) as? URL, url.isFileURL else { return nil }
        return url
    }

    private static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func action(_ title: String, _ run: @escaping () -> Void) -> NSMenuItem {
        let target = MenuAction(run)
        let item = NSMenuItem(title: title, action: #selector(MenuAction.fire), keyEquivalent: "")
        item.target = target
        item.representedObject = target // the item keeps it
        return item
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let storage = textStorage, let layout = layoutManager, let container = textContainer else { return }
        storage.enumerateAttribute(MarkdownText.quote, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard value != nil else { return }
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let box = layout.boundingRect(forGlyphRange: glyphs, in: container)
            NSColor.labelColor.withAlphaComponent(0.22).setFill()
            NSBezierPath(roundedRect: NSRect(x: 0, y: box.minY + 1, width: 3, height: box.height - 2), xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}

/// Builds the attributed text the way the SwiftUI blocks looked.
enum MarkdownText {
    static let quote = NSAttributedString.Key("aiislandQuote")

    static func key(_ blocks: [MarkdownBlock]) -> String { "\(ChatTheme.scale)|\(blocks)" }

    /// `folder`: the chat's project folder; file paths written as code that exist there become links.
    static func build(_ blocks: [MarkdownBlock], folder: String = "") -> NSAttributedString {
        let out = NSMutableAttributedString()
        let size = ChatTheme.textSize
        let body = NSFont.systemFont(ofSize: size, weight: .light)
        let text = NSColor(name: nil) { $0.isDark ? NSColor(white: 0.875, alpha: 1) : NSColor(white: 0.1, alpha: 1) }
        let gap: CGFloat = 14
        for (i, block) in blocks.enumerated() {
            let last = i == blocks.count - 1
            func style(_ edit: (NSMutableParagraphStyle) -> Void) -> NSMutableParagraphStyle {
                let p = NSMutableParagraphStyle()
                p.lineSpacing = ChatTheme.lineSpacing
                p.paragraphSpacing = last ? 0 : gap
                edit(p)
                return p
            }
            func add(_ markdown: String, font: NSFont, color: NSColor, paragraph: NSParagraphStyle, extra: [NSAttributedString.Key: Any] = [:]) {
                let piece = inline(markdown, font: font, color: color, folder: folder)
                let range = NSRange(location: 0, length: piece.length)
                piece.addAttribute(.paragraphStyle, value: paragraph, range: range)
                piece.addAttribute(.kern, value: ChatTheme.tracking, range: range)
                for (k, v) in extra { piece.addAttribute(k, value: v, range: range) }
                out.append(piece)
            }
            if out.length > 0 { out.append(NSAttributedString(string: "\n")) }
            switch block {
            case .heading(let level, let t):
                let font = NSFont.systemFont(ofSize: ChatTheme.s(level == 1 ? 19 : level == 2 ? 16.5 : 14.5), weight: .semibold)
                add(t, font: font, color: .labelColor, paragraph: style {
                    $0.paragraphSpacingBefore = i == 0 ? 0 : (level <= 2 ? 8 : 5)
                    $0.paragraphSpacing = last ? 0 : gap - 2
                })
            case .paragraph(let t):
                add(t, font: body, color: text, paragraph: style { _ in })
            case .quote(let t):
                add(t, font: body, color: .secondaryLabelColor, paragraph: style { $0.firstLineHeadIndent = 13; $0.headIndent = 13 },
                    extra: [quote: true])
            case .list(let items):
                for (j, item) in items.enumerated() {
                    if j > 0 { out.append(NSAttributedString(string: "\n")) }
                    let indent = CGFloat(item.indent) * 20
                    let textStart = indent + 26
                    let p = style {
                        $0.firstLineHeadIndent = indent
                        $0.headIndent = textStart
                        $0.tabStops = [NSTextTab(textAlignment: .right, location: indent + 18), NSTextTab(textAlignment: .left, location: textStart)]
                        $0.paragraphSpacing = j == items.count - 1 ? (last ? 0 : gap) : 8
                    }
                    let bullet = item.marker == "•"
                    let marker = NSMutableAttributedString(string: "\t" + item.marker + "\t", attributes: [
                        .font: bullet ? NSFont.systemFont(ofSize: ChatTheme.s(16), weight: .light) : body.withMonospacedDigits,
                        .foregroundColor: bullet ? text : NSColor.secondaryLabelColor, .paragraphStyle: p])
                    out.append(marker)
                    add(item.text, font: body, color: text, paragraph: p)
                }
            default:
                break
            }
        }
        return out
    }

    /// Code that is a path to an existing file or folder ("tools/a.luau", "~/x.md", "/a/b.lua:12").
    static func fileLink(_ code: String, folder: String) -> URL? {
        let t = code.trimmingCharacters(in: .whitespaces)
        guard t.count >= 3, t.count < 400, !t.contains(" ") || t.hasPrefix("/") || t.hasPrefix("~"),
              t.contains("/") || t.range(of: #"\.[A-Za-z0-9]{1,8}(:\d+)?$"#, options: .regularExpression) != nil,
              !t.hasPrefix("-"), !t.contains("://"), !t.contains("\n") else { return nil }
        return LinkOpener.file(path: t, folder: folder)
    }

    /// Inline Markdown (bold, italic, code, links) on top of a base font and colour.
    static func inline(_ markdown: String, font: NSFont, color: NSColor, folder: String = "") -> NSMutableAttributedString {
        let parsed = (try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(markdown)
        let out = NSMutableAttributedString()
        for run in parsed.runs {
            var f = font
            var attrs: [NSAttributedString.Key: Any] = [.foregroundColor: color]
            let intent = run.inlinePresentationIntent ?? []
            var piece = String(parsed[run.range].characters)
            if intent.contains(.stronglyEmphasized) { f = NSFont.systemFont(ofSize: f.pointSize, weight: .semibold) }
            if intent.contains(.emphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
            if intent.contains(.code), run.link == nil, let file = fileLink(piece, folder: folder) {
                // `src/main.lua` naming a file that's there: a link to it, as the Claude app shows it.
                attrs[.link] = file
            } else if intent.contains(.code) {
                f = NSFont.monospacedSystemFont(ofSize: ChatTheme.s(12.5), weight: .regular)
                attrs[.backgroundColor] = NSColor.labelColor.withAlphaComponent(0.11)
                piece = "\u{2009}" + piece + "\u{2009}"
            }
            if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link {
                // A Markdown link to a file in the chat's folder ("[a.blend](models/a.blend)"): the file itself,
                // so it opens and right-clicks like one (Show in Finder, Open in…), not as a web address.
                // The project's notes stay as written, with the heading they name.
                let file = LinkOpener.file(for: link, folder: folder)
                attrs[.link] = file == nil || file == ProjectNotes.file(in: folder) ? link : file
            }
            attrs[.font] = f
            out.append(NSAttributedString(string: piece, attributes: attrs))
        }
        return out
    }
}

private extension NSFont {
    var withMonospacedDigits: NSFont {
        let d = fontDescriptor.addingAttributes([.featureSettings: [[NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                                                                     NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector]]])
        return NSFont(descriptor: d, size: pointSize) ?? self
    }
}

/// What a menu item runs.
private final class MenuAction: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }
}

extension Notification.Name {
    /// A link to the project's notes was clicked; the object is the heading ("" for the top).
    static let aiislandOpenProjectNotes = Notification.Name("aiisland.openProjectNotes")
}
