import AppKit
import SwiftUI

/// Markdown as Codex writes it: headings, lists, quotes, tables, rules and fenced code, with inline
/// bold/italic/code/links. Links to files on this Mac open in their default app.
struct MiniMarkdown: View {
    let text: String
    /// false: only as wide as the text (message bubbles).
    var fill = true

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(MarkdownBlock.parse(text).enumerated()), id: \.offset) { _, block in
                MarkdownBlockView(block: block).equatable() // while streaming, only the last block changes
            }
        }
        .frame(maxWidth: fill ? .infinity : nil, alignment: .leading)
        .environment(\.openURL, OpenURLAction { url in
            if url.isFileURL || url.scheme == nil {
                let path = url.isFileURL ? url.path : url.absoluteString.removingPercentEncoding ?? url.absoluteString
                let clean = path.components(separatedBy: "#").first ?? path // "file.lua#L12"
                if FileManager.default.fileExists(atPath: clean) {
                    NSWorkspace.shared.open(URL(fileURLWithPath: clean))
                    return .handled
                }
            }
            return .systemAction
        })
    }

    private static let cache: NSCache<NSString, Parsed> = {
        let c = NSCache<NSString, Parsed>()
        c.countLimit = 2000
        return c
    }()

    private final class Parsed {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }

    static func inline(_ text: String) -> Text {
        if let hit = cache.object(forKey: text as NSString) { return Text(hit.value) }
        var parsed = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        for run in parsed.runs where run.inlinePresentationIntent?.contains(.code) == true {
            parsed[run.range].backgroundColor = Color.white.opacity(0.09)
        }
        cache.setObject(Parsed(parsed), forKey: text as NSString)
        return Text(parsed)
    }
}

private struct MarkdownBlockView: View, Equatable {
    let block: MarkdownBlock

    nonisolated static func == (a: Self, b: Self) -> Bool { a.block == b.block }

    var body: some View {
        switch block {
        case .heading(let level, let text):
            MiniMarkdown.inline(text)
                .font(.system(size: level == 1 ? 17 : level == 2 ? 15 : 13.5, weight: .semibold))
                .padding(.top, level <= 2 ? 6 : 3)
        case .paragraph(let text):
            MiniMarkdown.inline(text).font(.system(size: 13.5)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        case .list(let items):
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(item.marker).foregroundStyle(.secondary).monospacedDigit()
                            .frame(minWidth: 12, alignment: .trailing)
                        MiniMarkdown.inline(item.text).font(.system(size: 13.5)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(item.indent) * 14)
                }
            }
        case .quote(let text):
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 1).fill(Color.white.opacity(0.25)).frame(width: 3)
                MiniMarkdown.inline(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        case .rule:
            Divider().overlay(Color.white.opacity(0.12)).padding(.vertical, 2)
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
                            MiniMarkdown.inline(c < row.count ? row[c] : "")
                                .font(.system(size: 12, weight: r == 0 ? .semibold : .regular))
                                .padding(.horizontal, 10).padding(.vertical, 5)
                        }
                    }
                    .background(r == 0 ? Color.white.opacity(0.07) : (r % 2 == 0 ? Color.white.opacity(0.025) : .clear))
                }
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.1)))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}
