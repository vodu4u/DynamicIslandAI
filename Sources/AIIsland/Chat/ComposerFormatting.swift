import AppKit

/// Markdown editing for the message box: lists that continue and renumber themselves, bold/italic/code.
/// Pure text → edit functions; the text view applies them (so undo works).
enum ListEditing {
    struct Edit: Equatable {
        var range: NSRange
        var text: String
        /// Selection afterwards.
        var selection: NSRange
    }

    struct Item {
        var line: NSRange      // without the line break
        var indent: String
        var number: Int?       // nil = bullet
        var mark: String       // ".", ")" or the bullet
        var box: String        // "[ ] " or ""
        var contentStart: Int

        func prefix(number n: Int?) -> String { indent + (n.map(String.init) ?? "") + mark + " " + (box.isEmpty ? "" : "[ ] ") }
    }

    private static let pattern = try! NSRegularExpression(pattern: #"^([ \t]*)(?:(\d{1,3})([.)])|([-*+•])) +(\[[ xX]\] +)?"#)

    private static func lineRange(_ s: NSString, at location: Int) -> NSRange {
        var r = s.lineRange(for: NSRange(location: min(location, s.length), length: 0))
        while r.length > 0, s.character(at: NSMaxRange(r) - 1) == 10 || s.character(at: NSMaxRange(r) - 1) == 13 { r.length -= 1 }
        return r
    }

    static func item(_ s: NSString, at location: Int) -> Item? {
        let line = lineRange(s, at: location)
        let text = s.substring(with: line) as NSString
        guard let m = pattern.firstMatch(in: text as String, range: NSRange(location: 0, length: text.length)) else { return nil }
        func group(_ i: Int) -> String { m.range(at: i).location == NSNotFound ? "" : text.substring(with: m.range(at: i)) }
        return Item(line: line, indent: group(1), number: Int(group(2)), mark: group(2).isEmpty ? group(4) : group(3),
                    box: group(5), contentStart: line.location + m.range.length)
    }

    /// Where the list block goes on from `start` (a line start), with its numbers continuing from `number`.
    private static func renumbered(_ s: NSString, from start: Int, indent: String, number: Int) -> (range: NSRange, text: String) {
        var n = number, position = start, out = ""
        while position < s.length {
            let line = lineRange(s, at: position)
            let whole = s.lineRange(for: line)
            let text = s.substring(with: whole)
            if let i = item(s, at: position), i.indent == indent {
                guard i.number != nil else { break }
                out += indent + String(n) + s.substring(with: NSRange(location: line.location + (indent as NSString).length + String(i.number!).count,
                                                                      length: NSMaxRange(whole) - line.location - (indent as NSString).length - String(i.number!).count))
                n += 1
            } else if line.length > 0, text.hasPrefix(indent + " ") || text.hasPrefix(indent + "\t") {
                out += text // nested
            } else { break }
            position = NSMaxRange(whole)
        }
        return (NSRange(location: start, length: position - start), out)
    }

    /// New line inside a list: next item; on an empty item the list ends.
    static func newline(_ text: String, _ selection: NSRange) -> Edit? {
        let s = text as NSString
        guard let i = item(s, at: selection.location), selection.location >= i.contentStart, NSMaxRange(selection) <= NSMaxRange(i.line) else { return nil }
        let content = s.substring(with: NSRange(location: i.contentStart, length: NSMaxRange(i.line) - i.contentStart))
        if content.trimmingCharacters(in: .whitespaces).isEmpty {
            if !i.indent.isEmpty, let out = indent(text, selection, out: true) { return out }
            return Edit(range: i.line, text: "", selection: NSRange(location: i.line.location, length: 0))
        }
        let insert = "\n" + i.prefix(number: i.number.map { $0 + 1 })
        let caret = selection.location + (insert as NSString).length
        guard let n = i.number else { return Edit(range: selection, text: insert, selection: NSRange(location: caret, length: 0)) }
        let next = NSMaxRange(s.lineRange(for: i.line))
        let rest = renumbered(s, from: next, indent: i.indent, number: n + 2)
        let tail = s.substring(with: NSRange(location: NSMaxRange(selection), length: next - NSMaxRange(selection)))
        return Edit(range: NSRange(location: selection.location, length: NSMaxRange(rest.range) - selection.location),
                    text: insert + tail + rest.text, selection: NSRange(location: caret, length: 0))
    }

    /// Tab / ⇧Tab on a list item.
    static func indent(_ text: String, _ selection: NSRange, out: Bool) -> Edit? {
        let s = text as NSString
        guard var i = item(s, at: selection.location) else { return nil }
        if out, i.indent.isEmpty { return nil }
        let oldPrefix = i.contentStart - i.line.location
        i.indent = out ? String(i.indent.dropLast(min(2, i.indent.count))) : i.indent + "  "
        if i.number != nil { i.number = previousNumber(s, before: i.line.location, indent: i.indent) + 1 }
        let box = i.box
        let prefix = i.indent + (i.number.map(String.init) ?? "") + i.mark + " " + box
        let rest = s.substring(with: NSRange(location: i.contentStart, length: NSMaxRange(i.line) - i.contentStart))
        let shift = (prefix as NSString).length - oldPrefix
        return Edit(range: i.line, text: prefix + rest,
                    selection: NSRange(location: max(i.line.location, selection.location + shift), length: 0))
    }

    private static func previousNumber(_ s: NSString, before location: Int, indent: String) -> Int {
        var position = location
        while position > 0 {
            let line = lineRange(s, at: position - 1)
            guard let i = item(s, at: line.location), i.indent.count >= indent.count else { return 0 }
            if i.indent == indent { return i.number ?? 0 }
            position = line.location
        }
        return 0
    }

    /// Backspace right after a marker removes the marker.
    static func backspace(_ text: String, _ selection: NSRange) -> Edit? {
        let s = text as NSString
        guard selection.length == 0, let i = item(s, at: selection.location), selection.location == i.contentStart else { return nil }
        return Edit(range: NSRange(location: i.line.location, length: i.contentStart - i.line.location), text: "",
                    selection: NSRange(location: i.line.location, length: 0))
    }

    /// Turns the selected lines into a list, or back into plain lines if they already are one.
    static func toggleList(_ text: String, _ selection: NSRange, numbered: Bool, headings: Bool = false) -> Edit {
        let s = text as NSString
        let end = selection.length > 0 ? NSMaxRange(selection) - 1 : selection.location
        let start = lineRange(s, at: selection.location).location
        let range = NSRange(location: start, length: NSMaxRange(lineRange(s, at: end)) - start)
        let lines = s.substring(with: range).components(separatedBy: "\n")
        let items = lines.map { item($0 as NSString, at: 0) }
        let isList = zip(lines, items).allSatisfy { line, i in i.map { ($0.number != nil) == numbered && $0.box.isEmpty } ?? line.isEmpty } && items.contains { $0 != nil }
        var n = 0
        let out = zip(lines, items).map { line, i -> String in
            var content = i.map { (line as NSString).substring(from: $0.contentStart) } ?? line
            // In the notebook a heading loses its #s: they'd show inside a list.
            if headings, i == nil, let marks = line.range(of: "^#{1,3} +", options: .regularExpression) { content = String(line[marks.upperBound...]) }
            if isList { return content }
            if line.isEmpty, lines.count > 1 { return line }
            n += 1
            return (numbered ? "\(n). " : "- ") + content
        }.joined(separator: "\n")
        return Edit(range: range, text: out, selection: NSRange(location: start + (out as NSString).length, length: 0))
    }

    /// Wraps the selection in ** / * / ` (or unwraps it).
    static func wrap(_ text: String, _ selection: NSRange, with mark: String) -> Edit {
        let s = text as NSString, n = (mark as NSString).length
        let before = NSRange(location: selection.location - n, length: n), after = NSRange(location: NSMaxRange(selection), length: n)
        if before.location >= 0, NSMaxRange(after) <= s.length, s.substring(with: before) == mark, s.substring(with: after) == mark,
           mark != "*" || before.location == 0 || s.substring(with: NSRange(location: before.location - 1, length: 1)) != "*" {
            return Edit(range: NSRange(location: before.location, length: selection.length + 2 * n), text: s.substring(with: selection),
                        selection: NSRange(location: before.location, length: selection.length))
        }
        return Edit(range: selection, text: mark + s.substring(with: selection) + mark,
                    selection: NSRange(location: selection.location + n, length: selection.length))
    }

    /// ~~Strikethrough~~ on or off. A selection inside one line is struck as it is; with nothing selected
    /// (or across lines) each line's text is, after its bullet or checkbox — handy for marking tasks done.
    static func strike(_ text: String, _ selection: NSRange, with mark: String = "~~") -> Edit {
        let s = text as NSString, n = (mark as NSString).length
        func marked(_ t: String) -> Bool { t.utf16.count >= 2 * n && t.hasPrefix(mark) && t.hasSuffix(mark) && !t.dropFirst(n).dropLast(n).contains(mark) }
        let first = lineRange(s, at: selection.location), last = lineRange(s, at: max(selection.location, NSMaxRange(selection) - 1))
        if selection.length > 0, first == last {
            let picked = s.substring(with: selection)
            if marked(picked) { // the marks were selected too
                let inner = String(picked.dropFirst(n).dropLast(n))
                return Edit(range: selection, text: inner, selection: NSRange(location: selection.location, length: (inner as NSString).length))
            }
            return wrap(text, selection, with: mark)
        }
        // Whole lines: the text after any indent, bullet or checkbox.
        var pieces: [NSRange] = []
        var position = first.location
        while position <= last.location {
            let line = lineRange(s, at: position)
            var start = item(s, at: line.location)?.contentStart ?? line.location
            while start < NSMaxRange(line), s.character(at: start) == 32 || s.character(at: start) == 9 { start += 1 }
            if start < NSMaxRange(line), s.character(at: start) != 0xFFFC { pieces.append(NSRange(location: start, length: NSMaxRange(line) - start)) }
            let next = s.lineRange(for: NSRange(location: line.location, length: 0))
            guard NSMaxRange(next) > position else { break }
            position = NSMaxRange(next)
        }
        guard !pieces.isEmpty else { return Edit(range: selection, text: s.substring(with: selection), selection: selection) }
        func struck(_ r: NSRange) -> Bool { marked(s.substring(with: r)) }
        let unstrike = pieces.allSatisfy(struck)
        let block = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
        let out = NSMutableString(string: s.substring(with: block))
        for r in pieces.reversed() {
            let local = NSRange(location: r.location - block.location, length: r.length)
            if unstrike {
                out.replaceCharacters(in: NSRange(location: local.location + local.length - n, length: n), with: "")
                out.replaceCharacters(in: NSRange(location: local.location, length: n), with: "")
            } else if !struck(r) {
                out.insert(mark, at: local.location + local.length)
                out.insert(mark, at: local.location)
            }
        }
        let caret = block.location + out.length
        return Edit(range: block, text: out as String,
                    selection: selection.length == 0 ? NSRange(location: caret, length: 0) : NSRange(location: block.location, length: out.length))
    }
}

/// How the draft looks while typing: bold is bold, code is code, list items hang under their text.
enum DraftStyle {
    static var font: NSFont { NSFont.systemFont(ofSize: ChatTheme.s(14), weight: .light) }
    static var base: [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 2 * ChatTheme.scale
        return [.font: font, .foregroundColor: NSColor.ink, .paragraphStyle: p, .kern: ChatTheme.tracking]
    }
    static let fence = try! NSRegularExpression(pattern: #"```[\s\S]*?(?:```|\z)"#)
    static let inline = try! NSRegularExpression(pattern: #"(`)([^`\n]+)`|(\*\*)(?=\S)([^\n]+?)(?<=\S)\*\*|(?<![\*\w])(\*)(?=[^\s*])([^*\n]+?)(?<=\S)\*(?![\*\w])"#)

    /// `region` (whole lines): restyle only those; nil: all of it (up to `cap` characters).
    static func apply(to view: NSTextView, region: NSRange? = nil, cap: Int = 20_000) {
        guard !view.hasMarkedText(), let storage = view.textStorage, region != nil || storage.length < cap else { return }
        let s = storage.string as NSString, all = region ?? NSRange(location: 0, length: s.length)
        let dim = NSColor.ink.withAlphaComponent(0.35), code = NSFont.monospacedSystemFont(ofSize: ChatTheme.s(12.5), weight: .regular)
        // Pictures (in the notebook) keep their attachment through restyling.
        var attachments: [(NSRange, Any)] = []
        storage.enumerateAttribute(.attachment, in: all) { value, range, _ in if let value { attachments.append((range, value)) } }
        storage.beginEditing()
        storage.setAttributes(base, range: all)
        for (range, value) in attachments { storage.addAttribute(.attachment, value: value, range: range) }
        let fences = fence.matches(in: s as String, range: all).map(\.range)
        for r in fences { storage.addAttributes([.font: code, .foregroundColor: NSColor.ink.withAlphaComponent(0.85)], range: r) }
        func fenced(_ r: NSRange) -> Bool { fences.contains { NSIntersectionRange($0, r).length > 0 } }
        for m in inline.matches(in: s as String, range: all) where !fenced(m.range) {
            let group = [1, 3, 5].first { m.range(at: $0).location != NSNotFound } ?? 1
            let mark = m.range(at: group).length, inner = m.range(at: group + 1)
            switch group {
            case 1: storage.addAttributes([.font: code, .backgroundColor: NSColor.ink.withAlphaComponent(0.1)], range: m.range)
            case 3: storage.addAttribute(.font, value: NSFont.systemFont(ofSize: ChatTheme.s(14), weight: .semibold), range: inner)
            default: storage.addAttribute(.font, value: NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask), range: inner)
            }
            storage.addAttribute(.foregroundColor, value: dim, range: NSRange(location: m.range.location, length: mark))
            storage.addAttribute(.foregroundColor, value: dim, range: NSRange(location: NSMaxRange(m.range) - mark, length: mark))
        }
        var position = all.location
        while position < NSMaxRange(all) {
            let line = s.lineRange(for: NSRange(location: position, length: 0))
            if let i = ListEditing.item(s, at: position), !fenced(line) {
                let prefix = NSRange(location: i.line.location, length: i.contentStart - i.line.location)
                let p = NSMutableParagraphStyle()
                p.lineSpacing = 2
                p.firstLineHeadIndent = 6
                p.headIndent = 6 + (s.substring(with: prefix) as NSString).size(withAttributes: [.font: font]).width
                storage.addAttribute(.paragraphStyle, value: p, range: line)
                storage.addAttribute(.foregroundColor, value: NSColor.ink.withAlphaComponent(0.6), range: prefix)
            }
            position = NSMaxRange(line)
        }
        storage.endEditing()
        view.typingAttributes = base
    }
}

extension ComposerTextView {
    /// The message box on screen (for menu and keyboard formatting).
    static weak var current: ComposerTextView?
}

/// Formatting edits, for the message box and the notebook alike.
extension NSTextView {
    func perform(_ edit: ListEditing.Edit?) -> Bool {
        guard let edit, shouldChangeText(in: edit.range, replacementString: edit.text) else { return false }
        replace(edit.range, with: edit.text)
        didChangeText()
        setSelectedRange(edit.selection)
        scrollRangeToVisible(edit.selection)
        return true
    }

    /// Pictures among the changed lines stay pictures (as plain text they were lost, and the text next to one with them).
    private func replace(_ range: NSRange, with text: String) {
        guard let storage = textStorage else { return }
        var pictures: [Any] = []
        storage.enumerateAttribute(.attachment, in: range) { value, r, _ in if let value { pictures += Array(repeating: value, count: r.length) } }
        guard !pictures.isEmpty else { return storage.replaceCharacters(in: range, with: text) }
        let new = NSMutableAttributedString(string: text, attributes: DraftStyle.base), s = text as NSString
        for i in 0..<s.length where s.character(at: i) == 0xFFFC && !pictures.isEmpty {
            new.addAttribute(.attachment, value: pictures.removeFirst(), range: NSRange(location: i, length: 1))
        }
        storage.replaceCharacters(in: range, with: new)
    }

    func toggleList(numbered: Bool) { _ = perform(ListEditing.toggleList(string, selectedRange(), numbered: numbered, headings: self is NotesTextView)) }
    func wrap(_ mark: String) {
        let s = string as NSString, sel = selectedRange()
        guard self is NotesTextView, sel.length > 0 else { _ = perform(ListEditing.wrap(string, sel, with: mark)); return }
        // The notebook shows marks within a line: several lines get their own, code becomes a block.
        if mark == "`", s.substring(with: sel).trimmingCharacters(in: .newlines).contains("\n") {
            var lines = s.lineRange(for: sel)
            if s.character(at: NSMaxRange(lines) - 1) == 10 { lines.length -= 1 }
            let text = "```\n" + s.substring(with: lines) + "\n```"
            _ = perform(ListEditing.Edit(range: lines, text: text, selection: NSRange(location: lines.location + (text as NSString).length, length: 0)))
        } else { _ = perform(ListEditing.strike(string, sel, with: mark)) }
    }
    @objc func toggleStrikethroughMarkdown(_ sender: Any?) { _ = perform(ListEditing.strike(string, selectedRange())) }
}
