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
            ForEach(Array(MarkdownBlock.parse(text).enumerated()), id: \.offset) { _, block in
                MarkdownBlockView(block: block, serif: serif).equatable() // while streaming, only the last block changes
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

/// Opens a link from a reply: web pages in the browser, files on this Mac in their app.
enum LinkOpener {
    static func open(_ url: URL, folder: String) -> OpenURLAction.Result {
        if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") { return .systemAction }
        guard let file = file(for: url, folder: folder) else { NSSound.beep(); return .handled }
        // A link only shows files; it never launches a program or script.
        let type = (try? file.resourceValues(forKeys: [.contentTypeKey]))?.contentType
        let runs = type.map { $0.conforms(to: .application) || $0.conforms(to: .executable) || $0.conforms(to: .shellScript) || $0.conforms(to: .script) } ?? false
            || ["command", "tool", "terminal", "workflow", "scpt", "pkg", "dmg"].contains(file.pathExtension.lowercased())
            || (!file.hasDirectoryPath && FileManager.default.isExecutableFile(atPath: file.path))
        if runs { NSWorkspace.shared.activateFileViewerSelecting([file]) } else { NSWorkspace.shared.open(file) }
        return .handled
    }

    /// "/a/b.lua", "file:///a/b.lua", "docs/x.md#part", "b.lua:12" → the existing file.
    static func file(for url: URL, folder: String) -> URL? {
        guard url.isFileURL || url.scheme == nil || !url.absoluteString.contains("://") else { return nil }
        var path = url.isFileURL ? url.path : url.absoluteString.removingPercentEncoding ?? url.absoluteString
        path = path.components(separatedBy: "#").first ?? path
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
    @State private var links = LinkSpots()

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
                    if over { NSCursor.pointingHand.set() } else if links.hand { NSCursor.arrow.set() }
                    links.hand = over
                case .ended:
                    if links.hand { NSCursor.arrow.set() }
                    links.hand = false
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
        ScrollView(.horizontal, showsIndicators: false) {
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
    @State private var image: NSImage?
    @State private var failed = false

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
