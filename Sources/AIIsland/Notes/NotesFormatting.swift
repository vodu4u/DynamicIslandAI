import AppKit

/// What the notebook can show, offered on right-click: headings, bold, lists, links, pictures.
extension NotesTextView {
    /// The formatting part of the right-click menu. `at`: the character clicked on.
    func formattingItems(at index: Int?) -> [NSMenuItem] {
        let s = string as NSString, sel = selectedRange()
        let line = s.lineRange(for: NSRange(location: min(sel.location, s.length), length: 0))
        let item = ListEditing.item(s, at: line.location)
        let level = Self.headingLevel(s.substring(with: line))
        func entry(_ title: String, _ symbol: String, _ key: String = "", shift: Bool = false, on: Bool = false, _ run: @escaping (NotesTextView) -> Void) -> NSMenuItem {
            let i = GroupMenuAction.item(title) { [weak self] in
                guard let self else { return }
                window?.makeFirstResponder(self)
                run(self)
            }
            i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            i.keyEquivalent = key
            i.keyEquivalentModifierMask = shift ? [.command, .shift] : .command
            i.state = on ? .on : .off
            return i
        }

        let heading = NSMenuItem(title: "Heading", action: nil, keyEquivalent: "")
        heading.image = NSImage(systemSymbolName: "textformat.size", accessibilityDescription: nil)
        let sizes = NSMenu()
        for (n, title) in [(1, "Large"), (2, "Medium"), (3, "Small")] {
            sizes.addItem(entry(title, "\(n).square", on: level == n) { $0.setHeading(n) })
        }
        sizes.addItem(.separator())
        sizes.addItem(entry("Plain Text", "text.alignleft", on: level == 0 && item == nil) { $0.setHeading(0) })
        heading.submenu = sizes

        var items = [
            entry("Checkmark", "checkmark.square", "l", shift: true, on: item?.box.isEmpty == false) { $0.toggleCheckmark(nil) },
            entry("Strikethrough", "strikethrough", "x", shift: true) { $0.toggleStrikethroughMarkdown(nil) },
            .separator(),
            heading,
            entry("Bold", "bold", "b") { $0.wrap("**") },
            entry("Italic", "italic", "i") { $0.wrap("*") },
            entry("Code", "chevron.left.forwardslash.chevron.right", "e") { $0.wrap("`") },
            .separator(),
            entry("Bulleted List", "list.bullet", "8", shift: true, on: item.map { $0.number == nil && $0.box.isEmpty } ?? false) { $0.toggleList(numbered: false) },
            entry("Numbered List", "list.number", "7", shift: true, on: item?.number != nil) { $0.toggleList(numbered: true) },
            .separator(),
        ]
        if let link = NotesStyle.markdownLink(in: string, at: index ?? sel.location) {
            items.append(entry("Edit Link Address", "link") { $0.select(link.address) })
            items.append(entry("Remove Link", "link.badge.minus") { tv in
                let words = (tv.string as NSString).substring(with: link.words)
                _ = tv.perform(ListEditing.Edit(range: link.whole, text: words, selection: NSRange(location: link.whole.location, length: link.words.length)))
            })
        } else {
            items.append(entry("Add Link", "link", "k") { $0.addLink() })
        }
        items.append(entry("Insert Picture…", "photo") { $0.choosePicture() })
        items.append(.separator())
        return items
    }

    static func headingLevel(_ line: String) -> Int {
        let marks = line.prefix { $0 == "#" }.count
        return (1...3).contains(marks) && line.dropFirst(marks).first == " " ? marks : 0
    }

    private func select(_ range: NSRange) {
        setSelectedRange(range)
        scrollRangeToVisible(range)
    }

    /// The selected lines as headings (0: plain text); the same size again takes it off.
    func setHeading(_ level: Int) {
        let s = string as NSString, sel = selectedRange()
        var block = s.lineRange(for: sel)
        if block.length > 0, s.character(at: NSMaxRange(block) - 1) == 10 { block.length -= 1 }
        let lines = s.substring(with: block).components(separatedBy: "\n")
        let texts = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.contains("\u{FFFC}") }
        let off = level == 0 || !texts.isEmpty && texts.allSatisfy { Self.headingLevel($0) == level }
        let out = lines.map { line -> String in
            if line.contains("\u{FFFC}") || lines.count > 1 && line.trimmingCharacters(in: .whitespaces).isEmpty { return line }
            var text = line
            let old = Self.headingLevel(text)
            if old > 0 { text = String(text.dropFirst(old).drop { $0 == " " }) }
            else if let item = ListEditing.item(text as NSString, at: 0) { text = (text as NSString).substring(from: item.contentStart) }
            return off ? text : String(repeating: "#", count: level) + " " + text
        }.joined(separator: "\n")
        let length = (out as NSString).length
        _ = perform(ListEditing.Edit(range: block, text: out, selection: lines.count > 1 ? NSRange(location: block.location, length: length)
            : NSRange(location: block.location + length, length: 0)))
    }

    /// The selected words become a link, with the cursor where its address goes (paste or type it).
    func addLink() {
        let s = string as NSString
        var sel = selectedRange()
        var words = s.substring(with: sel)
        if words.contains(where: { "\n[]\u{FFFC}".contains($0) }) { sel = NSRange(location: NSMaxRange(sel), length: 0); words = "" }
        let trimmed = words.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { sel = s.range(of: trimmed, range: sel) }
        let text = "[\(trimmed.isEmpty ? "link" : trimmed)]()"
        _ = perform(ListEditing.Edit(range: sel, text: text, selection: NSRange(location: sel.location + (text as NSString).length - 1, length: 0)))
    }

    func choosePicture() {
        guard let model = coordinator?.model else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.prompt = "Insert"
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        model.isDialogOpen = true
        NSApp.activate()
        panel.begin { [weak self] response in
            MainActor.assumeIsolated {
                model.isDialogOpen = false
                model.makeKey()
                guard response == .OK, let self else { return }
                self.window?.makeFirstResponder(self)
                // Right-click selected the word under the pointer: the picture goes after its line, not over it.
                let s = self.string as NSString
                var line = s.lineRange(for: NSRange(location: min(NSMaxRange(self.selectedRange()), s.length), length: 0))
                if line.length > 0, s.character(at: NSMaxRange(line) - 1) == 10 { line.length -= 1 }
                self.setSelectedRange(NSRange(location: NSMaxRange(line), length: 0))
                self.insertImages(panel.urls.compactMap { self.store.addImage(file: $0) })
            }
        }
        panel.makeKeyAndOrderFront(nil)
    }
}
