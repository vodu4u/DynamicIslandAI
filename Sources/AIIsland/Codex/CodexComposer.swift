import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum CodexTheme {
    static let background = Color(white: 0.1)
    static let field = Color(white: 0.19)
    static let fieldBorder = Color(white: 0.27)
    /// Widest comfortable line of text; wider islands centre the conversation.
    static let column: CGFloat = 760
    static let text = Color(white: 0.93)
    static let accentNS = NSColor(red: 0.36, green: 0.55, blue: 0.94, alpha: 1)
    static let accent = Color(red: 0.36, green: 0.55, blue: 0.94)
}

/// The message box and, under it, model / permissions / usage — laid out like Claude's.
/// Its own view: typing redraws only this, not the conversation above.
struct CodexComposer: View {
    @Bindable var store: CodexStore
    let model: IslandViewModel
    var active = true
    let onSent: () -> Void

    @State private var images: [URL] = []
    @State private var textHeight: CGFloat = 22
    @State private var focused = false
    @State private var hovering = false
    @State private var focusToken = 0
    @State private var matches: [CodexFileMatch] = []
    @State private var matchIndex = 0
    @State private var dropTargeted = false

    private var key: String { store.selectedID ?? "" }
    private var running: Bool { store.isRunning(key) }
    private var canSend: Bool {
        !(store.drafts[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty
    }

    var body: some View {
        VStack(spacing: 5) {
            field
                .overlay(alignment: .topLeading) {
                    if !matches.isEmpty {
                        MentionList(files: matches, selection: matchIndex, pick: insertMention)
                            .frame(maxWidth: 440).fixedSize(horizontal: false, vertical: true)
                            .alignmentGuide(.top) { $0[.bottom] + 6 } // above the box
                    }
                }
            ComposerOptions(store: store, threadID: key)
        }
        .frame(maxWidth: CodexTheme.column + 20)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 14).padding(.bottom, 7).padding(.top, 2)
        .onChange(of: store.selectedID, initial: true) { if active { focusToken += 1 }; images = []; matches = [] }
        .onChange(of: active) { if active { focusToken += 1 } }
        .task(id: mention) { await findFiles() }
        .dropDestination(for: URL.self) { urls, _ in
            attach(urls.filter(\.isFileURL))
            return true
        } isTargeted: { dropTargeted = $0 }
    }

    private var field: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !images.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(images, id: \.self) { url in
                            Thumbnail(url: url) { images.removeAll { $0 == url } }
                        }
                    }
                    .padding(.top, 5).padding(.horizontal, 4)
                }
            }
            HStack(alignment: .bottom, spacing: 5) {
                Menu {
                    Button("Attach files…", systemImage: "paperclip", action: chooseFiles)
                    Button("Paste image", systemImage: "doc.on.clipboard", action: pasteImage)
                        .disabled(!NSPasteboard.general.canReadObject(forClasses: [NSImage.self], options: nil))
                    Divider()
                    Menu("Format", systemImage: "textformat") {
                        Button("Numbered list   ⇧⌘7", systemImage: "list.number") { format { $0.toggleList(numbered: true) } }
                        Button("Bulleted list   ⇧⌘8", systemImage: "list.bullet") { format { $0.toggleList(numbered: false) } }
                        Button("Bold   ⌘B", systemImage: "bold") { format { $0.wrap("**") } }
                        Button("Italic   ⌘I", systemImage: "italic") { format { $0.wrap("*") } }
                        Button("Code   ⌘E", systemImage: "chevron.left.forwardslash.chevron.right") { format { $0.wrap("`") } }
                    }
                    if let thread = store.selected, !thread.cwd.isEmpty {
                        Divider()
                        Button("New chat in \((thread.cwd as NSString).lastPathComponent)", systemImage: "square.and.pencil") {
                            Task { await store.newChat(in: URL(fileURLWithPath: thread.cwd)) }
                        }
                        Button("Reveal folder in Finder", systemImage: "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: thread.cwd)])
                        }
                    }
                } label: {
                    Image(systemName: "plus").font(.system(size: 15, weight: .regular)).frame(width: 26, height: 26)
                }
                .softMenu(SoftButtonStyle(radius: 8, horizontal: 0, vertical: 0))
                .help("Add files and more")

                ComposerField(text: Binding(get: { store.drafts[key] ?? "" }, set: { store.drafts[key] = $0 }),
                              height: $textHeight,
                              isFocused: $focused,
                              placeholder: running ? "↩ to add to the running task" : "Ask Codex…  @ for files",
                              focusToken: focusToken,
                              onSubmit: send,
                              onAttachImages: attach,
                              onType: { model.lastKeystroke = Date(); model.composerFocused = true },
                              onArrowUpWhenEmpty: recallLast,
                              onEscape: {
                                  guard running else { return false }
                                  Task { await store.stop() }
                                  return true
                              },
                              onCommand: mentionKey)
                    .frame(height: textHeight)
                    .padding(.bottom, 2)

                if running {
                    Button { Task { await store.stop() } } label: {
                        RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color.white.opacity(0.95))
                            .frame(width: 12, height: 12).frame(width: 26, height: 26)
                    }
                    .buttonStyle(SoftButtonStyle(radius: 8, horizontal: 0, vertical: 0)).help("Stop (Esc)")
                }
                if !running || canSend {
                    Button(action: send) {
                        Image(systemName: "return").font(.system(size: 13, weight: .medium)).frame(width: 26, height: 26)
                    }
                    .buttonStyle(SoftButtonStyle(radius: 8, horizontal: 0, vertical: 0, selected: canSend))
                    .disabled(!canSend).help("Send (↩) · new line ⇧↩")
                }
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(CodexTheme.field))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(dropTargeted ? CodexTheme.accent : focused ? Color(white: 0.4) : hovering ? Color(white: 0.34) : CodexTheme.fieldBorder, lineWidth: 1))
        .animation(.easeOut(duration: 0.12), value: focused)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .contentShape(Rectangle())
        .onTapGesture { focusToken += 1 } // clicking the padding also puts the cursor in the field
        .onPointerHover { hovering = $0 }
    }

    private func send() {
        guard canSend else { return }
        let text = store.drafts[key] ?? "", attached = images
        store.drafts[key] = ""
        images = []
        onSent()
        let chat = key
        Task {
            guard await !store.send(text, images: attached) else { return }
            // Give the message back instead of losing it.
            if (store.drafts[chat] ?? "").isEmpty { store.drafts[chat] = text }
            if key == chat, images.isEmpty { images = attached }
        }
    }

    /// Images are attached; other files are mentioned by path.
    private func attach(_ urls: [URL]) {
        for url in urls {
            if UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
                if !images.contains(url) { images.append(url) }
            } else {
                let draft = store.drafts[key] ?? ""
                store.drafts[key] = draft + (draft.isEmpty || draft.last?.isWhitespace == true ? "" : " ") + "`\(relative(url.path))` "
            }
        }
        focusToken += 1
    }

    private func relative(_ path: String) -> String {
        guard let cwd = store.selected?.cwd, !cwd.isEmpty, path.hasPrefix(cwd + "/") else { return path }
        return String(path.dropFirst(cwd.count + 1))
    }

    // MARK: "@" file mentions

    /// What's being typed after "@" at the end of the draft (nil = not mentioning).
    private var mention: String? {
        let draft = store.drafts[key] ?? ""
        guard let at = draft.lastIndex(of: "@") else { return nil }
        if at > draft.startIndex, !draft[draft.index(before: at)].isWhitespace { return nil } // an e-mail address
        let query = draft[draft.index(after: at)...]
        return query.contains(where: \.isWhitespace) ? nil : String(query)
    }

    private func findFiles() async {
        guard let query = mention, !query.isEmpty, let cwd = store.selected?.cwd else { matches = []; return }
        try? await Task.sleep(for: .milliseconds(80))
        guard !Task.isCancelled else { return }
        let found = await store.findFiles(query, in: cwd)
        guard !Task.isCancelled, mention == query else { return }
        matches = found
        matchIndex = 0
    }

    private func insertMention(_ file: CodexFileMatch) {
        guard let query = mention else { return }
        store.drafts[key] = String((store.drafts[key] ?? "").dropLast(query.count + 1)) + "`\(file.path)` "
        matches = []
        focusToken += 1
    }

    private func mentionKey(_ selector: Selector) -> Bool {
        guard !matches.isEmpty else { return false }
        switch selector {
        case #selector(NSResponder.moveUp(_:)): matchIndex = (matchIndex + matches.count - 1) % matches.count
        case #selector(NSResponder.moveDown(_:)): matchIndex = (matchIndex + 1) % matches.count
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
            insertMention(matches[min(matchIndex, matches.count - 1)])
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSTextView.complete(_:)): matches = []
        default: return false
        }
        return true
    }

    /// ↑ in the empty field brings back the last message (to fix a typo and resend).
    private func recallLast() {
        guard let last = store.entries[key]?.last(where: { $0.kind == .user && !$0.text.isEmpty }) else { return }
        store.drafts[key] = last.text
    }

    private func format(_ change: (ComposerTextView) -> Void) {
        guard let field = ComposerTextView.current else { return }
        field.focus()
        change(field)
    }

    private func pasteImage() {
        let found = NSPasteboard.general.readObjects(forClasses: [NSImage.self]) as? [NSImage] ?? []
        images.append(contentsOf: found.compactMap(ComposerTextView.saveTemporary))
        focusToken += 1
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        if let cwd = store.selected?.cwd, !cwd.isEmpty { panel.directoryURL = URL(fileURLWithPath: cwd) }
        panel.prompt = "Attach"
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        model.isDialogOpen = true
        NSApp.activate()
        panel.begin { response in
            MainActor.assumeIsolated {
                model.isDialogOpen = false
                model.makeKey()
                if response == .OK { attach(panel.urls) }
            }
        }
        panel.makeKeyAndOrderFront(nil)
    }
}

private struct Thumbnail: View {
    let url: URL
    let remove: () -> Void
    @State private var hovering = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            FileThumbnail(url: url, size: 48)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(hovering ? 0.35 : 0.12)))
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill").font(.system(size: 14))
                    .symbolRenderingMode(.palette).foregroundStyle(.white, Color.black.opacity(0.75))
            }
            .buttonStyle(.plain).onPointerHover(clickable: true) { _ in }
            .offset(x: 5, y: -5).opacity(hovering ? 1 : 0.6).help("Remove")
        }
        .help(url.lastPathComponent)
        .onPointerHover { hovering = $0 }
    }
}

/// Under the box, on the right: model + effort, permissions, context ring.
private struct ComposerOptions: View {
    @Bindable var store: CodexStore
    let threadID: String

    var body: some View {
        HStack(spacing: 2) {
            if let thread = store.selected, !thread.cwd.isEmpty {
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: thread.cwd)]) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "folder").font(.system(size: 10.5))
                        Text((thread.cwd as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                    }
                }
                .buttonStyle(SoftButtonStyle()).help((thread.cwd as NSString).abbreviatingWithTildeInPath)
            }
            Spacer(minLength: 8)
            if let current = store.currentModel {
                Menu {
                    Section("Model") {
                        ForEach(store.models) { m in
                            Toggle(m.name, isOn: Binding(get: { m.id == current.id }, set: { _ in
                                store.modelID = m.id
                                if let e = store.effort, !m.efforts.contains(e) { store.effort = nil }
                            }))
                        }
                    }
                    if !current.efforts.isEmpty {
                        Section("Reasoning") {
                            ForEach(current.efforts, id: \.self) { e in
                                Toggle(e.capitalized, isOn: Binding(get: { e == effort }, set: { _ in store.effort = e }))
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(current.name).foregroundStyle(.primary)
                        if let effort { Text(effort.capitalized).foregroundStyle(.secondary) }
                    }
                }
                .softMenu().help("Model and reasoning effort")
            }
            Menu {
                ForEach(CodexPermissions.allCases) { p in
                    Toggle(isOn: Binding(get: { p == store.permissions }, set: { _ in store.permissions = p })) {
                        Label(p.label, systemImage: p.symbol)
                        Text(p.detail)
                    }
                }
            } label: {
                Text(store.permissions.label)
                    .foregroundStyle(store.permissions == .full ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
            }
            .softMenu().help(store.permissions.detail)
            UsageRing(usage: store.tokenUsage[threadID], limits: store.limits)
        }
        .font(.system(size: 12.5))
    }

    private var effort: String? { store.effort ?? store.currentModel?.defaultEffort }
}

/// How full the chat's context is; hover for tokens and plan limits.
private struct UsageRing: View {
    let usage: CodexTokenUsage?
    let limits: [CodexLimit]
    @State private var hovering = false

    private var fraction: Double {
        guard let usage, let window = usage.contextWindow, window > 0 else { return 0 }
        return min(1, Double(usage.lastTokens) / Double(window))
    }

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(hovering ? 0.32 : 0.2), lineWidth: 2)
            Circle().trim(from: 0, to: max(fraction, usage == nil ? 0 : 0.02))
                .stroke(fraction > 0.85 ? Color.orange : CodexTheme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.3), value: fraction)
        }
        .frame(width: 13, height: 13)
        .padding(6)
        .contentShape(Rectangle())
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(hovering ? 0.08 : 0)))
        .onPointerHover { hovering = $0 }
        .overlay(alignment: .bottomTrailing) {
            if hovering {
                card.fixedSize().offset(y: -32).allowsHitTesting(false).transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let usage {
                line("Context", "\(Int((fraction * 100).rounded()))% used")
                line("Tokens in this chat", Self.short(usage.totalTokens))
            } else {
                line("Context", "Nothing yet")
            }
            ForEach(limits) { limit in line("\(limit.label) limit", "\(limit.leftPercent)% left") }
        }
        .font(.system(size: 11.5)).monospacedDigit()
        .padding(.horizontal, 11).padding(.vertical, 9)
        .frame(width: 210)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(white: 0.17)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.white.opacity(0.12)))
        .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
    }

    private func line(_ name: String, _ value: String) -> some View {
        HStack { Text(name).foregroundStyle(.secondary); Spacer(); Text(value) }
    }

    static func short(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1_000_000)
            : n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n)"
    }
}
