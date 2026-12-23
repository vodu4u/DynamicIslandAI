import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum ChatTheme {
    static var background: Color { Color.surface(0.1) }
    static var field: Color { Color.surface(0.19) }
    static var fieldBorder: Color { Color.line(0.27) }
    /// Settings → Theme → Black: the dark theme on pure black (every grey a step darker)
    /// (read inside a view's body, so views redraw when it changes).
    static var black: Bool { AppSettings.shared.theme == "black" }
    /// A grey designed for the dark theme, on the chosen dark theme.
    static func darkGrey(_ w: CGFloat, black: Bool) -> CGFloat { black ? max(0, w - 0.1) : w }
    /// Widest comfortable line of text; wider islands centre the conversation (grows with the text).
    static var column: CGFloat { 760 * scale }
    static let text = Color(nsColor: NSColor(name: nil) { $0.isDark ? NSColor(white: 0.875, alpha: 1) : NSColor(white: 0.1, alpha: 1) }) // #dfdfdf, as Codex
    static let accentNS = NSColor(red: 0.36, green: 0.55, blue: 0.94, alpha: 1)
    static let accent = Color(red: 0.36, green: 0.55, blue: 0.94)

    /// Settings → Appearance → Text size (read inside a view's body, so views redraw when it changes).
    static var scale: CGFloat { CGFloat(AppSettings.shared.textScale) }
    /// A designed size, at the chosen text size.
    static func s(_ size: CGFloat) -> CGFloat { (size * scale * 2).rounded() / 2 }

    /// Reading text: the system font a little lighter and wider than usual, with airy lines.
    static var textSize: CGFloat { s(14.5) }
    static var lineSpacing: CGFloat { 5 * scale }
    /// Letters slightly apart (pt).
    static var tracking: CGFloat { 0.2 * scale }
    /// "Ran 3 commands ›", "Edited a file ›": about the text's size, quieter.
    static var stepSize: CGFloat { s(13.5) }
    /// How full a limit or the context is, as the AI apps colour it: blue, then yellow, then red.
    static func usageColor(_ used: Double) -> Color {
        used >= 0.9 ? Color(red: 0.94, green: 0.3, blue: 0.27) : used >= 0.7 ? Color(red: 0.96, green: 0.76, blue: 0.2) : Color(red: 0.25, green: 0.52, blue: 0.96)
    }
    static func prose(serif: Bool, size: CGFloat = textSize, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight == .regular ? .light : weight, design: serif ? .serif : .default)
    }
}

extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
}

extension NSColor {
    /// White on the dark theme, black on the light one: for text, hover shading, lines.
    static let ink = NSColor(name: "ink") { $0.isDark ? .white : .black }
}

extension Color {
    static let ink = Color(nsColor: .ink)
    /// The opposite of `ink`: text on an ink-filled button.
    static let inkInverse = Color(nsColor: NSColor(name: nil) { $0.isDark ? .black : .white })
    /// A surface designed as grey `w` on the dark theme (0.1 = the chat's background, higher = raised);
    /// on the light theme the same step away from a near-white background.
    static func surface(_ w: CGFloat) -> Color {
        let black = ChatTheme.black
        return Color(nsColor: NSColor(name: nil) {
            $0.isDark ? NSColor(white: ChatTheme.darkGrey(w, black: black), alpha: 1) : NSColor(white: 0.985 - abs(w - 0.1) * 0.45, alpha: 1)
        })
    }
    /// A border designed as grey `w` on the dark theme.
    static func line(_ w: CGFloat) -> Color {
        let black = ChatTheme.black
        return Color(nsColor: NSColor(name: nil) {
            $0.isDark ? NSColor(white: ChatTheme.darkGrey(w, black: black), alpha: 1) : NSColor(white: 1.1 - w, alpha: 1)
        })
    }
    static func adaptive(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.isDark ? dark : light })
    }
}

/// The message box's top edge once it's full: drag it to choose how tall the box may grow, double-click for the
/// standard height. The edge is lit, with a dash near each corner, to show it can be pulled.
struct ComposerGrip: View {
    nonisolated static let standard: CGFloat = 160
    static let smallest: CGFloat = 66

    let height: CGFloat
    let limits: ClosedRange<CGFloat>
    @Binding var live: CGFloat?
    let save: (CGFloat) -> Void
    @ViewState private var start: CGFloat?
    @ViewState private var hovering = false

    var body: some View {
        HStack {
            dash
            Spacer()
            dash
        }
        .padding(.horizontal, 20)
        .frame(height: 10)
        .background(alignment: .top) {
            TopEdge(radius: 14).stroke(Color.line(lit ? 0.8 : 0.5), lineWidth: lit ? 2 : 1.5)
                .frame(height: 14)
                .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).padding(.top, -2))
                .offset(y: 5) // the strip's middle is the border
                .allowsHitTesting(false)
        }
        .animation(.easeOut(duration: 0.12), value: lit)
        .contentShape(Rectangle())
        .onPointerHover(cursor: .resizeUpDown) { hovering = $0 }
        .onTapGesture(count: 2) { save(Self.standard) }
        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { value in
                guard NSEvent.pressedMouseButtons & 1 != 0 else { return }
                if start == nil { start = height }
                live = min(max((start ?? height) - value.translation.height, limits.lowerBound), limits.upperBound).rounded()
                NSCursor.resizeUpDown.set()
            }
            .onEnded { _ in
                if let live { save(live) }
                start = nil
                live = nil
            })
        .offset(y: -5) // on the border
        .onDisappear { start = nil; live = nil }
        .help("Drag to change the height of the message box · double-click: standard height")
    }

    private var dash: some View {
        Capsule().fill(Color.line(lit ? 0.9 : 0.55)).frame(width: 22, height: 3)
    }

    private var lit: Bool { hovering || start != nil }

    /// The box's top line with its two rounded corners.
    private nonisolated struct TopEdge: Shape {
        let radius: CGFloat
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: r.minX, y: r.minY + radius))
            p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.minX + radius, y: r.minY), radius: radius)
            p.addLine(to: CGPoint(x: r.maxX - radius, y: r.minY))
            p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY + radius), radius: radius)
            return p
        }
    }
}

/// The message box and, under it, model / permissions / usage — laid out like Claude's.
/// Its own view: typing redraws only this, not the conversation above.
struct ChatComposer: View {
    @Environment(\.chatAccent) private var accent
    @Bindable var store: ChatStore
    let model: IslandViewModel
    var active = true
    /// The tallest the text may get in this island (the conversation keeps the rest).
    var room: CGFloat = .infinity
    let onSent: () -> Void

    /// This chat's pictures in the box (kept by the store, so switching chats doesn't lose them).
    private var images: [URL] {
        get { store.attachments[key] ?? [] }
        nonmutating set { store.attachments[key] = newValue.isEmpty ? nil : newValue }
    }
    @ViewState private var textHeight: CGFloat = 22
    /// How tall the box may grow: dragged by its top edge, one size for every chat.
    @AppStorage("composerMaxHeight") private var savedLimit = Double(ComposerGrip.standard)
    @ViewState private var draggedLimit: CGFloat?
    /// The text's own height, up to the standard limit.
    @ViewState private var measured: CGFloat = 0
    private var limit: CGFloat { min(max(draggedLimit ?? CGFloat(savedLimit), ComposerGrip.smallest), max(room, ComposerGrip.standard)) }
    /// Once the text fills the box (and still after it's been dragged taller than the text, to bring it back).
    private var resizable: Bool { draggedLimit != nil || measured >= min(limit, ComposerGrip.standard) - 0.5 }
    @ViewState private var focused = false
    @ViewState private var hovering = false
    @ViewState private var focusToken = 0
    @ViewState private var matches: [ChatFileMatch] = []
    @ViewState private var matchIndex = 0
    @ViewState private var dropTargeted = false
    /// Going through earlier messages with ↑ ↓: where we are, and the draft to come back to.
    @ViewState private var historyIndex: Int?
    @ViewState private var savedDraft = ""
    /// The longest the draft got since the box was last empty: kept in the history if it gets erased.
    @ViewState private var peakDraft = ""
    @ViewState private var settings = AppSettings.shared

    private var key: String { store.selectedID ?? "" }
    private var running: Bool { store.isRunning(key) }
    private var canSend: Bool {
        !(store.drafts[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty
    }

    enum SendMode { case send, queue, fork }

    var body: some View {
        VStack(spacing: 5) {
            if let lost = store.lostFolders[key] {
                LostFolderBar(lost: lost,
                              use: { path in Task { if let e = await store.moveFolder(key, to: URL(fileURLWithPath: path)) { store.appendError(key, e) } } },
                              choose: { store.chooseFolder(for: key, model: model) })
            }
            if let waiting = store.queued[key], !waiting.isEmpty {
                QueuedList(items: waiting, running: running,
                           sendNow: { store.sendNow($0, in: key) }, remove: { store.unqueue($0, in: key) })
            }
            field
                .overlay(alignment: .top) {
                    if resizable {
                        ComposerGrip(height: textHeight, limits: ComposerGrip.smallest...max(room, ComposerGrip.standard),
                                     live: $draggedLimit, save: { savedLimit = Double($0) })
                    }
                }
                .overlay(alignment: .topLeading) {
                    if !matches.isEmpty {
                        MentionList(files: matches, selection: matchIndex, pick: insertMention)
                            .frame(maxWidth: 440).fixedSize(horizontal: false, vertical: true)
                            .alignmentGuide(.top) { $0[.bottom] + 6 } // above the box
                    }
                }
            ComposerOptions(store: store, threadID: key, model: model)
        }
        .frame(maxWidth: ChatTheme.column + 20)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 14).padding(.bottom, 7).padding(.top, 2)
        .onChange(of: store.selectedID, initial: true) { if active { focusToken += 1 }; matches = []; historyIndex = nil; peakDraft = "" }
        .onChange(of: active) { if active { focusToken += 1 } }
        .task(id: mention) { await findFiles() }
        .onReceive(NotificationCenter.default.publisher(for: .aiislandSendReply)) { note in
            // A button of the Claude app's next-step box: sent as your answer, like the Claude app does.
            guard active, let reply = note.object as? String, !reply.isEmpty, store.selected != nil else { return }
            let chat = key
            Task { _ = await store.send(reply, images: [], to: chat) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .aiislandAttachPicture)) { note in
            guard active else { return }
            if let url = note.object as? URL { attach([url]) } else if let urls = note.object as? [URL] { attach(urls) }
        }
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
                        if store.canFork {
                            Button("Fork this chat", systemImage: "arrow.triangle.branch") { Task { await store.fork(thread.id) } }
                        }
                        Button("New chat in \((thread.cwd as NSString).lastPathComponent)", systemImage: "square.and.pencil") {
                            Task { await store.newChat(in: URL(fileURLWithPath: thread.cwd)) }
                        }
                        Button("Reveal folder in Finder", systemImage: "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: thread.cwd)])
                        }
                    }
                } label: {
                    Image(systemName: "plus").font(.system(size: ChatTheme.s(15), weight: .regular)).frame(width: 26, height: 26)
                }
                .softMenu(SoftButtonStyle(radius: 8, horizontal: 0, vertical: 0))
                .help("Add files and more")

                ComposerField(text: Binding(get: { store.drafts[key] ?? "" }, set: { draftChanged($0) }),
                              height: $textHeight,
                              isFocused: $focused,
                              placeholder: placeholder,
                              maxHeight: limit,
                              onMeasure: { if abs(measured - $0) > 0.5 { measured = $0 } },
                              focusToken: focusToken,
                              onSubmit: { send(queueMode ? .queue : .send) },
                              onQueue: { send(queueMode ? .send : .queue) },
                              onAttachImages: attach,
                              onType: { model.lastKeystroke = Date(); model.composerFocused = true; historyIndex = nil },
                              onHistory: history,
                              onEscape: {
                                  guard running else { return false }
                                  Task { await store.stop() }
                                  return true
                              },
                              onCommand: { mentionKey($0) || takeSuggestion($0) })
                    .frame(height: textHeight)
                    .padding(.bottom, 2)

                if running {
                    // Queue mode: ↩ waits for the answer to finish and then sends (⌘↩ sends right away).
                    Button { settings.queueByDefault.toggle() } label: {
                        Image(systemName: "text.line.last.and.arrowtriangle.forward")
                            .font(.system(size: ChatTheme.s(12), weight: .medium)).frame(width: 26, height: 26)
                    }
                    .buttonStyle(SoftButtonStyle(radius: 8, horizontal: 0, vertical: 0, selected: settings.queueByDefault))
                    .help(settings.queueByDefault ? "Queue mode on: ↩ sends when the answer is done · ⌘↩ sends now"
                          : "Queue mode: ↩ waits for the answer, then sends")
                    Button { Task { await store.stop() } } label: {
                        RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color.ink.opacity(0.95))
                            .frame(width: 12, height: 12).frame(width: 26, height: 26)
                    }
                    .buttonStyle(SoftButtonStyle(radius: 8, horizontal: 0, vertical: 0)).help("Stop (Esc)")
                }
                if canSend, store.selected != nil {
                    Menu {
                        Button(running ? (queueMode ? "Send now   ⌘↩" : "Send now   ↩") : "Send   ↩", systemImage: "return") { send() }
                        if running {
                            Button(queueMode ? "Queue   ↩" : "Queue   ⌘↩", systemImage: "text.line.last.and.arrowtriangle.forward") { send(.queue) }
                        }
                        if store.canFork { Button("Fork with this prompt", systemImage: "arrow.triangle.branch") { send(.fork) } }
                    } label: {
                        Image(systemName: "chevron.down").font(.system(size: ChatTheme.s(9), weight: .semibold)).frame(width: 14, height: 26)
                    }
                    .softMenu(SoftButtonStyle(radius: 8, horizontal: 0, vertical: 0))
                    .help(running ? "Send now, queue, or fork into a new chat" : "Send, or fork into a new chat")
                }
                if !running || canSend {
                    Button { send(queueMode ? .queue : .send) } label: {
                        Image(systemName: queueMode ? "text.line.last.and.arrowtriangle.forward" : "return").font(.system(size: ChatTheme.s(13), weight: .medium)).frame(width: 26, height: 26)
                    }
                    .buttonStyle(SoftButtonStyle(radius: 8, horizontal: 0, vertical: 0, selected: canSend))
                    .disabled(!canSend).help(running ? "Add to the running task (↩) · queue ⌘↩" : "Send (↩) · new line ⇧↩")
                }
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(ChatTheme.field))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(dropTargeted ? accent : focused ? Color.line(0.4) : hovering ? Color.line(0.34) : ChatTheme.fieldBorder, lineWidth: 1))
        .animation(.easeOut(duration: 0.12), value: focused)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .contentShape(Rectangle())
        .onTapGesture { focusToken += 1 } // clicking the padding also puts the cursor in the field
        .onPointerHover { hovering = $0 }
    }

    private func send(_ mode: SendMode = .send) {
        guard canSend else { return }
        let text = store.drafts[key] ?? "", attached = images
        store.remember(text, in: key)
        historyIndex = nil
        peakDraft = ""
        store.drafts[key] = ""
        images = []
        onSent()
        let chat = key
        Task {
            let sent = switch mode {
            case .send: await store.send(text, images: attached)
            case .queue: await store.queue(text, images: attached)
            case .fork: await store.fork(with: text, images: attached)
            }
            guard !sent else { return }
            // Give the message back instead of losing it.
            if (store.drafts[chat] ?? "").isEmpty { store.drafts[chat] = text }
            if (store.attachments[chat] ?? []).isEmpty { store.attachments[chat] = attached.isEmpty ? nil : attached }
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

    private func insertMention(_ file: ChatFileMatch) {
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

    /// While an answer is coming and queue mode is on, ↩ queues.
    private var queueMode: Bool { running && settings.queueByDefault }

    private var placeholder: String {
        if queueMode { return "↩ sends it when the answer is done · ⌘↩ sends now" }
        if running { return store.info.runningHint }
        if let next = store.suggestions[key] { return next + "    ⇥ Tab" }
        return "Ask \(store.info.name)…  @ for files"
    }

    /// The draft changed as you typed: a draft you erase is kept in the history (↑ brings it back).
    private func draftChanged(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            if historyIndex == nil, peakDraft.count >= 2 { store.remember(peakDraft, in: key) }
            peakDraft = ""
        } else if text.count >= peakDraft.count || !text.hasPrefix(String(peakDraft.prefix(1))) {
            peakDraft = text
        }
        store.drafts[key] = text
    }

    /// ↑ ↓ in the empty box: earlier messages (sent or erased), then back to empty.
    private func history(_ up: Bool) -> Bool {
        // Only from an empty box (or while already going through it): with your own text the arrows move the cursor.
        guard historyIndex != nil || (store.drafts[key] ?? "").isEmpty else { return false }
        let list = store.composerHistory(key)
        if up {
            let next = (historyIndex ?? list.count) - 1
            guard next >= 0 else { return historyIndex != nil } // at the oldest: stay
            if historyIndex == nil { savedDraft = store.drafts[key] ?? "" }
            historyIndex = next
            store.drafts[key] = list[next]
        } else {
            guard let i = historyIndex else { return false }
            if i + 1 < list.count {
                historyIndex = i + 1
                store.drafts[key] = list[i + 1]
            } else {
                historyIndex = nil
                store.drafts[key] = savedDraft
            }
        }
        return true
    }

    /// Tab in the empty box takes the suggested next message.
    private func takeSuggestion(_ selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertTab(_:)), (store.drafts[key] ?? "").isEmpty, !running,
              let next = store.suggestions[key] else { return false }
        store.drafts[key] = next
        store.suggestions[key] = nil
        return true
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
    @ViewState private var hovering = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            FileThumbnail(url: url, size: 48)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.ink.opacity(hovering ? 0.35 : 0.12)))
                .pictureActions(url, attached: true) // click to view, drag out, right-click to copy or save
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill").font(.system(size: ChatTheme.s(14)))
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
    @Bindable var store: ChatStore
    let threadID: String
    let model: IslandViewModel

    var body: some View {
        HStack(spacing: 2) {
            if let thread = store.selected, let app = store.desktopApp {
                // The same chat in Claude / ChatGPT: just the app's icon, in grey.
                Button { store.openInDesktopApp(thread.id) } label: {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                        .resizable().frame(width: ChatTheme.s(15), height: ChatTheme.s(15))
                        .saturation(0).opacity(0.75)
                }
                .buttonStyle(SoftButtonStyle(horizontal: 4, vertical: 3))
                .help("Open this chat in \(app.name)")
            }
            if let thread = store.selected, !thread.cwd.isEmpty {
                // The chat's folder: change it, or show it in Finder.
                Menu {
                    if store.canMoveFolder {
                        Button("Change folder…", systemImage: "folder.badge.gearshape") { store.chooseFolder(for: thread.id, model: model) }
                            .disabled(store.isRunning(thread.id))
                    }
                    Button("Reveal in Finder", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: thread.cwd)])
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "folder").font(.system(size: ChatTheme.s(10.5)))
                        Text((thread.cwd as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                    }
                }
                .softMenu(SoftButtonStyle()).help((thread.cwd as NSString).abbreviatingWithTildeInPath)
            }
            Spacer(minLength: 8)
            if let current = store.currentModel {
                Menu {
                    // As in the Claude app: the latest models, effort, and the earlier models under "More models".
                    let older = store.models.filter(\.older)
                    ForEach(store.models.filter { !$0.older }) { modelItem($0, current) }
                    if !current.efforts.isEmpty {
                        Divider()
                        Menu {
                            ForEach(current.efforts, id: \.self) { e in
                                Toggle(e.capitalized, isOn: Binding(get: { e == effort }, set: { _ in store.effort = e }))
                            }
                        } label: { Text(effort.map { "Effort: \($0.capitalized)" } ?? "Effort") }
                    }
                    if !older.isEmpty {
                        Divider()
                        Menu("More models") { ForEach(older) { modelItem($0, current) } }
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
                ForEach(store.info.permissions) { p in
                    Toggle(isOn: Binding(get: { p.id == store.permissionID }, set: { _ in store.permissionID = p.id })) {
                        Label(p.label, systemImage: p.symbol)
                        Text(p.detail)
                    }
                }
            } label: {
                Text(store.permission.label)
                    .foregroundStyle(store.permission.risky ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
            }
            .softMenu().help(store.permission.detail)
            if let url = store.remoteURLs[threadID] {
                Button { LinkOpener.leave(for: url) } label: {
                    Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: ChatTheme.s(11), weight: .semibold))
                }
                .buttonStyle(SoftButtonStyle(radius: 6, horizontal: 5, vertical: 3))
                .help("Remote Control is on: continue this chat on claude.ai or in the Claude app on your phone. Click to open it on claude.ai")
            }
            UsageRing(usage: store.tokenUsage[threadID], limits: store.limits) { store.showingLimits = true }
        }
        .font(.system(size: ChatTheme.s(12.5)))
    }

    private func modelItem(_ m: ChatModel, _ current: ChatModel) -> some View {
        Toggle(m.name, isOn: Binding(get: { m.id == current.id }, set: { _ in store.pickModel(m) }))
    }

    private var effort: String? {
        guard let m = store.currentModel, !m.efforts.isEmpty else { return nil }
        return store.effort.flatMap { m.efforts.contains($0) ? $0 : nil } ?? m.defaultEffort
    }
}

/// How full the chat's context is; hover for tokens and plan limits.
private struct UsageRing: View {
    @Environment(\.chatAccent) private var accent
    let usage: ChatTokenUsage?
    let limits: [ChatLimit]
    let showAll: () -> Void
    @ViewState private var hovering = false

    private var fraction: Double {
        guard let usage, let window = usage.contextWindow, window > 0 else { return 0 }
        return min(1, Double(usage.lastTokens) / Double(window))
    }

    /// The short window (5 hours) and the week, when the engine reports them.
    private var short: ChatLimit? { limits.filter { $0.windowMinutes < 10080 }.min { $0.windowMinutes < $1.windowMinutes } }
    private var week: ChatLimit? { limits.first { $0.windowMinutes >= 10080 } }

    /// Out of limits (the 5 hours or the week): when they're back. Waits for the last of the spent ones.
    private var backAt: Date? {
        [short, week].compactMap { $0 }.filter { $0.used >= 99.5 }.compactMap(\.resetsAt).filter { $0 > Date() }.max()
    }

    var body: some View {
        HStack(spacing: 7) {
            if let backAt {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let left = backAt.timeIntervalSince(context.date)
                    if left > 0 {
                        HStack(spacing: 3) {
                            Image(systemName: "hourglass").font(.system(size: ChatTheme.s(9.5), weight: .semibold))
                            Text(Self.countdown(left)).monospacedDigit()
                        }
                        .font(.system(size: ChatTheme.s(11), weight: .medium))
                        .foregroundStyle(ChatTheme.usageColor(1))
                        .help("Limits reset at \(backAt.formatted(date: .abbreviated, time: .shortened))")
                    }
                }
                .padding(.trailing, 2)
            }
            if !limits.isEmpty { // engines with plan limits (agents may have none)
                ring("H", short.map { $0.used / 100 }) // H: the hours window (5 hours)
                ring("W", week.map { $0.used / 100 })
            } else {
                ring("C", usage == nil ? nil : fraction) // the context only where there are no limits; else on hover
            }
        }
        .padding(.horizontal, 4).padding(.vertical, 4)
        .contentShape(Rectangle())
        .onPointerHover(clickable: true) { hovering = $0 }
        .onTapGesture(perform: showAll)
        .overlay(alignment: .bottomTrailing) {
            if hovering {
                card.fixedSize().offset(y: -34).allowsHitTesting(false).transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }

    /// One small ring: how much is used, its letter inside. No data: an empty dashed ring.
    private func ring(_ letter: String, _ used: Double?) -> some View {
        let size = ChatTheme.s(17)
        let value = min(1, max(0, used ?? 0))
        let color = ChatTheme.usageColor(value)
        return ZStack {
            Circle().stroke(Color.ink.opacity(used == nil ? 0.12 : 0.18),
                            style: StrokeStyle(lineWidth: 1.8, dash: used == nil ? [2, 2] : []))
            if used != nil {
                Circle().trim(from: 0, to: max(value, 0.02))
                    .stroke(color, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.3), value: value)
            }
            Text(letter).font(.system(size: ChatTheme.s(7.5), weight: .bold, design: .rounded))
                .foregroundStyle(Color.ink.opacity(used == nil ? 0.35 : 0.7))
        }
        .frame(width: size, height: size)
    }

    /// "2:14:05", "3d 4h", "45:10".
    static func countdown(_ seconds: TimeInterval) -> String {
        let t = Int(seconds.rounded(.up))
        let d = t / 86400, h = t % 86400 / 3600, m = t % 3600 / 60, s = t % 60
        if d > 0 { return "\(d)d \(h)h" }
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// "Resets at 5:10 AM" today or within a day, else "Resets Tue 5:00 PM".
    static func resets(_ date: Date?) -> String? {
        guard let date, date > Date() else { return nil }
        let time = date.formatted(date: .omitted, time: .shortened)
        if date.timeIntervalSinceNow < 20 * 3600 { return "Resets at \(time)" }
        return "Resets \(date.formatted(.dateTime.weekday(.abbreviated))) \(time)"
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let short { bar(short.title, short) }
            if let week { bar(week.title, week) }
            if !limits.isEmpty { Divider().opacity(0.5) }
            if let usage {
                line("Context", "\(Int((fraction * 100).rounded()))% used")
                line("Tokens in this chat", Self.short(usage.totalTokens))
            } else {
                line("Context", "Nothing yet")
            }
        }
        .font(.system(size: ChatTheme.s(11.5))).monospacedDigit()
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(width: ChatTheme.s(300))
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.surface(0.17)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.ink.opacity(0.12)))
        .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
    }

    /// "5-hour limit      Resets at 5:10 AM  82%" over a bar filled as much as is used.
    private func bar(_ name: String, _ limit: ChatLimit) -> some View {
        let value = min(1, max(0, limit.used / 100))
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(name).font(.system(size: ChatTheme.s(12.5)))
                Spacer(minLength: 6)
                if let resets = Self.resets(limit.resetsAt) { Text(resets).foregroundStyle(.secondary) }
                Text("\(Int(limit.used.rounded()))%").foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.ink.opacity(0.12))
                    Capsule().fill(ChatTheme.usageColor(value)).frame(width: max(4, geo.size.width * value))
                }
            }
            .frame(height: 4)
        }
    }

    private func line(_ name: String, _ value: String) -> some View {
        HStack { Text(name).foregroundStyle(.secondary); Spacer(); Text(value) }
    }

    static func short(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1_000_000)
            : n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n)"
    }
}

/// Messages waiting for the running task to finish, above the message box.
/// The chat's folder is gone: where it was, where it likely is now, and a way to pick it. The chat itself is safe.
private struct LostFolderBar: View {
    let lost: LostFolder
    let use: (String) -> Void
    let choose: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "folder.badge.questionmark").font(.system(size: ChatTheme.s(13))).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Folder “\((lost.old as NSString).lastPathComponent)” is gone")
                    .font(.system(size: ChatTheme.s(12.5), weight: .medium))
                Text(lost.likely.map { "It looks like it's now “\(($0 as NSString).lastPathComponent)”." }
                     ?? "Renamed or moved? Show the chat where it is now.")
                    .font(.system(size: ChatTheme.s(11.5))).foregroundStyle(.secondary)
            }
            .help((lost.old as NSString).abbreviatingWithTildeInPath)
            Spacer(minLength: 6)
            if let likely = lost.likely {
                Button("Use “\((likely as NSString).lastPathComponent)”") { use(likely) }
                    .buttonStyle(SoftButtonStyle(radius: 7, horizontal: 8, vertical: 4, selected: true))
                    .help((likely as NSString).abbreviatingWithTildeInPath)
            }
            Button("Choose…", action: choose)
                .buttonStyle(SoftButtonStyle(radius: 7, horizontal: 8, vertical: 4))
        }
        .padding(.horizontal, 11).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.orange.opacity(0.1)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.orange.opacity(0.25), lineWidth: 1))
    }
}

private struct QueuedList: View {
    let items: [ChatQueued]
    let running: Bool
    let sendNow: (ChatQueued) -> Void
    let remove: (ChatQueued) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(items) { item in
                HStack(spacing: 6) {
                    Image(systemName: "text.line.last.and.arrowtriangle.forward").font(.system(size: ChatTheme.s(10))).foregroundStyle(.secondary)
                    Text(item.text.isEmpty ? "\(item.images.count) image(s)" : item.text.replacingOccurrences(of: "\n", with: " "))
                        .lineLimit(1).truncationMode(.tail).foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Button { sendNow(item) } label: { Image(systemName: "arrow.up") }
                        .buttonStyle(SoftButtonStyle(radius: 6, horizontal: 5, vertical: 3))
                        .help(running ? "Send now, into the running task" : "Send now")
                    Button { remove(item) } label: { Image(systemName: "xmark") }
                        .buttonStyle(SoftButtonStyle(radius: 6, horizontal: 5, vertical: 3)).help("Remove from the queue")
                }
                .font(.system(size: ChatTheme.s(11.5)))
            }
            Text(running ? "Sent when the current task finishes" : "Stopped — send them when you're ready")
                .font(.system(size: ChatTheme.s(10.5))).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.ink.opacity(0.05)))
    }
}
