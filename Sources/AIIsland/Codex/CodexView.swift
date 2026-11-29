import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The native Codex tab: chats in local project folders, run by Codex on this Mac.
struct CodexView: View {
    @Bindable var store: CodexStore
    let model: IslandViewModel

    var body: some View {
        HStack(spacing: 0) {
            CodexSidebar(store: store, model: model)
                .frame(width: 220)
            Divider().overlay(Color.white.opacity(0.06))
            CodexConversation(store: store, model: model)
        }
        .background(Color(white: 0.07)) // opaque, like a web page — nothing behind shows through
        .task { await store.connect() }
    }
}

// MARK: - Sidebar

private struct CodexSidebar: View {
    @Bindable var store: CodexStore
    let model: IslandViewModel
    @State private var query = ""

    private var filtered: [CodexThread] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return store.threads }
        return store.threads.filter {
            $0.title.localizedCaseInsensitiveContains(q) || ($0.cwd as NSString).lastPathComponent.localizedCaseInsensitiveContains(q)
        }
    }

    private var recentFolders: [URL] {
        var seen = Set<String>()
        return store.threads.compactMap { t -> URL? in
            guard !t.cwd.isEmpty, !seen.contains(t.cwd), FileManager.default.fileExists(atPath: t.cwd) else { return nil }
            seen.insert(t.cwd)
            return URL(fileURLWithPath: t.cwd)
        }.prefix(6).map { $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Menu {
                ForEach(recentFolders, id: \.self) { folder in
                    Button(folder.lastPathComponent) { Task { await store.newChat(in: folder) } }
                }
                if !recentFolders.isEmpty { Divider() }
                Button("Choose project folder…", action: chooseFolder)
            } label: {
                Label("New chat", systemImage: "square.and.pencil").font(.system(size: 12, weight: .medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.07)))
            .padding(.horizontal, 8)
            .help("New chat (⌘N)")

            if store.threads.count > 4 {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundStyle(.tertiary)
                    TextField("Search chats", text: $query).textFieldStyle(.plain).font(.system(size: 11.5))
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 10)) }
                            .buttonStyle(.plain).foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.05)))
                .padding(.horizontal, 8)
                .simultaneousGesture(TapGesture().onEnded { model.makeKey() })
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(CodexProject.group(filtered)) { project in
                        ProjectSection(project: project, store: store, forceExpanded: !query.isEmpty, model: model)
                    }
                    if !query.isEmpty, filtered.isEmpty {
                        Text("No chats match “\(query)”").font(.system(size: 11)).foregroundStyle(.tertiary).padding(10)
                    }
                }
                .padding(.horizontal, 6)
            }
            .scrollIndicators(.never)
            if let error = store.lastError, !store.isConnected {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Codex didn't start", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.orange)
                    Text(error).font(.system(size: 10.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Retry") { Task { await store.connect() } }.controlSize(.small)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.08)))
                .padding(.horizontal, 8)
            } else if let error = store.lastError, store.threads.isEmpty {
                Text(error).font(.caption).foregroundStyle(.orange).padding(10)
            }
            AccountFooter(store: store)
        }
        .padding(.top, 8)
        .onReceive(NotificationCenter.default.publisher(for: .aiislandNewChat)) { _ in
            if let folder = store.newChatFolder { Task { await store.newChat(in: folder) } } else { chooseFolder() }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Start Codex here"
        panel.message = "Choose the project folder Codex should work in"
        // The island never activates the app, so a plain open panel would appear behind other windows.
        // Bring the app forward for this explicit choice and keep the panel above the island.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        model.isDialogOpen = true
        NSApp.activate()
        panel.begin { response in
            MainActor.assumeIsolated {
                model.isDialogOpen = false
                model.makeKey()
                if response == .OK, let url = panel.url { Task { await store.newChat(in: url) } }
            }
        }
        panel.makeKeyAndOrderFront(nil)
    }
}

/// Chats grouped by their project folder, most recently active project first.
struct CodexProject: Identifiable {
    let path: String
    var threads: [CodexThread]
    var disambiguate = false
    var id: String { path }

    static let scratchKey = "scratch"
    var isScratch: Bool { path == Self.scratchKey }

    var baseLabel: String {
        if isScratch { return "Scratch & temporary" }
        if path.isEmpty { return "No folder" }
        if path == NSHomeDirectory() { return "Home" }
        return (path as NSString).lastPathComponent
    }

    var label: String {
        guard disambiguate, !isScratch else { return baseLabel }
        let place = path.contains("Mobile Documents") ? "iCloud"
            : ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        return "\(baseLabel) · \(place)"
    }

    static func isScratchPath(_ p: String) -> Bool {
        p.hasPrefix("/private/tmp/") || p.hasPrefix("/tmp/") || p.hasPrefix("/private/var/folders/") || p.hasPrefix("/var/folders/")
    }

    static func group(_ threads: [CodexThread]) -> [CodexProject] {
        var byPath: [String: [CodexThread]] = [:]
        for t in threads { byPath[isScratchPath(t.cwd) ? scratchKey : t.cwd, default: []].append(t) }
        var projects = byPath.map { CodexProject(path: $0.key, threads: $0.value.sorted { $0.updatedAt > $1.updatedAt }) }
        projects.sort { ($0.threads.first?.updatedAt ?? .distantPast) > ($1.threads.first?.updatedAt ?? .distantPast) }
        let counts = Dictionary(grouping: projects, by: \.baseLabel).mapValues(\.count)
        for i in projects.indices where counts[projects[i].baseLabel, default: 0] > 1 { projects[i].disambiguate = true }
        return projects
    }
}

private struct ProjectSection: View {
    let project: CodexProject
    @Bindable var store: CodexStore
    var forceExpanded = false
    let model: IslandViewModel
    @State private var renaming: String?
    @State private var newName = ""
    @State private var hovering = false
    @State private var showAll = false
    @AppStorage("codexCollapsedProjects") private var collapsedRaw = ""
    private let pageSize = 6

    private var collapsed: Bool { !forceExpanded && collapsedRaw.split(separator: "\n").contains(Substring(project.path)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(collapsed ? 0 : 90)).frame(width: 10)
                Image(systemName: project.isScratch ? "tray" : "folder").font(.system(size: 10)).foregroundStyle(.secondary)
                Text(project.label).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                Text("\(project.threads.count)").font(.system(size: 10)).foregroundStyle(.tertiary)
                Spacer(minLength: 0)
                if hovering, !project.isScratch, !project.path.isEmpty {
                    Button { Task { await store.newChat(in: URL(fileURLWithPath: project.path)) } } label: {
                        Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                            .frame(width: 18, height: 18).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("New chat in \(project.baseLabel)")
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 5)
            .contentShape(Rectangle())
            .onTapGesture { toggle() }
            .onHover { hovering = $0 }
            .help(project.isScratch ? "Temporary folders" : project.path)

            if !collapsed {
                let visible = showAll ? project.threads : Array(project.threads.prefix(pageSize))
                ForEach(forceExpanded ? project.threads : visible) { thread in
                    if renaming == thread.id {
                        TextField("Chat name", text: $newName)
                            .textFieldStyle(.plain).font(.system(size: 12))
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 7).stroke(Color.white.opacity(0.3)))
                            .padding(.leading, 14)
                            .onSubmit { commitRename(thread) }
                            .onExitCommand { renaming = nil }
                    } else {
                        ThreadRow(thread: thread, selected: thread.id == store.selectedID, running: store.isRunning(thread.id))
                            .padding(.leading, 14)
                            .onTapGesture { Task { await store.open(thread.id) } }
                            .contextMenu {
                                Button("Rename…") { startRename(thread) }
                                Button("Reveal folder in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: thread.cwd)])
                                }
                                .disabled(thread.cwd.isEmpty)
                                Divider()
                                Button("Delete chat", role: .destructive) { Task { await store.delete(thread) } }
                            }
                    }
                }
                if project.threads.count > pageSize, !forceExpanded {
                    Button(showAll ? "Show less" : "Show \(project.threads.count - pageSize) more") { showAll.toggle() }
                        .buttonStyle(.plain).font(.system(size: 10.5)).foregroundStyle(.secondary)
                        .padding(.leading, 30).padding(.vertical, 3)
                }
            }
        }
    }

    private func startRename(_ thread: CodexThread) {
        newName = thread.title
        renaming = thread.id
        model.makeKey()
    }

    private func commitRename(_ thread: CodexThread) {
        let name = newName
        renaming = nil
        Task { await store.rename(thread, to: name) }
    }

    private func toggle() {
        var set = Set(collapsedRaw.split(separator: "\n").map(String.init))
        if set.contains(project.path) { set.remove(project.path) } else { set.insert(project.path) }
        collapsedRaw = set.sorted().joined(separator: "\n")
    }
}

private struct ThreadRow: View {
    let thread: CodexThread
    let selected: Bool
    let running: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Text(thread.title).font(.system(size: 12)).lineLimit(1)
            Spacer(minLength: 0)
            if running { ProgressView().controlSize(.mini) }
            else { Text(Self.ago(thread.updatedAt)).font(.system(size: 10)).foregroundStyle(.tertiary).monospacedDigit() }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(selected ? 0.12 : (hovering ? 0.05 : 0))))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(thread.title)
    }

    /// Compact "now / 5m / 3h / 2d / 4w".
    static func ago(_ date: Date) -> String {
        let s = max(0, Int(Date().timeIntervalSince(date)))
        switch s {
        case ..<60: return "now"
        case ..<3600: return "\(s / 60)m"
        case ..<86400: return "\(s / 3600)h"
        case ..<(86400 * 7): return "\(s / 86400)d"
        case ..<(86400 * 60): return "\(s / 604800)w"
        default: return date.formatted(.dateTime.month(.abbreviated).day())
        }
    }
}

// MARK: - Conversation

private struct CodexConversation: View {
    @Bindable var store: CodexStore
    let model: IslandViewModel
    @State private var images: [URL] = []
    @State private var textHeight: CGFloat = 22
    @State private var focused = false
    @State private var focusToken = 0

    private var draftKey: String { store.selectedID ?? "" }

    var body: some View {
        VStack(spacing: 0) {
            if let thread = store.selected {
                HStack(spacing: 6) {
                    Image(systemName: "folder").font(.system(size: 10)).foregroundStyle(.secondary)
                    Text(thread.cwd.isEmpty ? "No folder" : (thread.cwd as NSString).abbreviatingWithTildeInPath)
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if let usage = store.tokenUsage[thread.id] { TokenBadge(usage: usage) }
                }
                .padding(.horizontal, 16).padding(.vertical, 6)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if store.selected == nil {
                            EmptyCodexHint(folder: store.newChatFolder, connected: store.isConnected)
                        }
                        ForEach(store.entries[draftKey] ?? []) { entry in
                            EntryView(entry: entry).id(entry.id)
                        }
                        ForEach(store.approvals.filter { $0.threadID == draftKey }) { approval in
                            ApprovalCard(approval: approval) { decision in store.answer(approval, decision: decision) }
                        }
                        if store.isRunning(draftKey) {
                            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Working…").foregroundStyle(.secondary) }
                                .font(.system(size: 12))
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .textSelection(.enabled)
                }
                .onChange(of: store.entries[draftKey]?.last) { proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: store.selectedID) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            composer
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !images.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(images, id: \.self) { url in
                            ZStack(alignment: .topTrailing) {
                                Image(nsImage: NSImage(contentsOf: url) ?? NSImage()).resizable().scaledToFill()
                                    .frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 7))
                                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.white.opacity(0.12)))
                                Button { images.removeAll { $0 == url } } label: {
                                    Image(systemName: "xmark.circle.fill").font(.system(size: 13))
                                        .symbolRenderingMode(.palette).foregroundStyle(.white, Color.black.opacity(0.7))
                                }
                                .buttonStyle(.plain).offset(x: 5, y: -5).help("Remove")
                            }
                            .help(url.lastPathComponent)
                        }
                    }
                    .padding(.top, 5).padding(.trailing, 5)
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                Button(action: chooseImages) {
                    Image(systemName: "paperclip").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Attach images (or paste / drop them)")
                ComposerField(text: Binding(get: { store.drafts[draftKey] ?? "" }, set: { store.drafts[draftKey] = $0 }),
                              height: $textHeight,
                              isFocused: $focused,
                              placeholder: store.isRunning(draftKey) ? "Add to the running task…" : "Ask Codex…  (⇧↩ new line)",
                              focusToken: focusToken,
                              onSubmit: send,
                              onAttachImages: { images.append(contentsOf: $0) },
                              onType: { model.lastKeystroke = Date(); model.composerFocused = true },
                              onArrowUpWhenEmpty: recallLast,
                              onEscape: {
                                  guard store.isRunning(draftKey) else { return false }
                                  Task { await store.stop() }
                                  return true
                              })
                    .frame(height: textHeight)
                    .padding(.bottom, 1)
                if store.isRunning(draftKey) {
                    Button { Task { await store.stop() } } label: {
                        Image(systemName: "stop.fill").font(.system(size: 10, weight: .bold)).frame(width: 26, height: 26)
                            .background(Circle().fill(Color.white.opacity(0.85))).foregroundStyle(.black)
                    }
                    .buttonStyle(.plain).help("Stop (Esc)")
                }
                Button(action: send) {
                    Image(systemName: "arrow.up").font(.system(size: 12, weight: .bold)).frame(width: 26, height: 26)
                        .background(Circle().fill(Color.white.opacity(canSend ? 1 : 0.25))).foregroundStyle(.black)
                }
                .buttonStyle(.plain).disabled(!canSend).help("Send (↩)")
            }
            ComposerOptions(store: store)
        }
        .padding(.horizontal, 8).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(focused ? 0.09 : 0.065)))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(focused ? 0.22 : 0.06), lineWidth: 1))
        .animation(.easeOut(duration: 0.12), value: focused)
        .animation(.easeOut(duration: 0.1), value: textHeight)
        .contentShape(Rectangle())
        .onTapGesture { focusToken += 1 } // clicking the padding also puts the cursor in the field
        .padding(.horizontal, 14).padding(.bottom, 12).padding(.top, 4)
        .onChange(of: store.selectedID, initial: true) { focusToken += 1; images = [] }
    }

    private var canSend: Bool {
        (!(store.drafts[draftKey] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty)
    }

    private func send() {
        let text = store.drafts[draftKey] ?? ""
        let attached = images
        guard canSend else { return }
        store.drafts[draftKey] = ""
        images = []
        Task { await store.send(text, images: attached) }
    }

    /// ↑ in the empty field brings back the last message (to fix a typo and resend).
    private func recallLast() {
        guard let last = store.entries[draftKey]?.last(where: { $0.kind == .user && !$0.text.isEmpty }) else { return }
        store.drafts[draftKey] = last.text
    }

    private func chooseImages() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        panel.prompt = "Attach"
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        model.isDialogOpen = true
        NSApp.activate()
        panel.begin { response in
            MainActor.assumeIsolated {
                model.isDialogOpen = false
                model.makeKey()
                if response == .OK { images.append(contentsOf: panel.urls) }
                focusToken += 1
            }
        }
        panel.makeKeyAndOrderFront(nil)
    }
}

private struct EmptyCodexHint: View {
    let folder: URL?
    let connected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Codex on this Mac").font(.system(size: 14, weight: .semibold))
            Text(folder.map { "New chats start in \($0.lastPathComponent). Pick another folder with New chat." }
                 ?? "Choose a project folder with New chat — Codex works directly in it (Rojo picks up the changes).")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            if !connected { Text("Starting Codex…").font(.caption).foregroundStyle(.tertiary) }
        }
        .padding(.top, 20)
    }
}

private struct EntryView: View {
    let entry: CodexEntry
    @State private var expanded = false

    var body: some View {
        switch entry.kind {
        case .user:
            HStack {
                Spacer(minLength: 60)
                VStack(alignment: .trailing, spacing: 4) {
                    if entry.imageCount > 0 {
                        Label("\(entry.imageCount) image\(entry.imageCount == 1 ? "" : "s")", systemImage: "photo")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !entry.text.isEmpty {
                        Text(entry.text).padding(.horizontal, 12).padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.1)))
                    }
                }
            }
        case .agent, .plan:
            MiniMarkdown(text: entry.text)
        case .error:
            Label(entry.text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red.opacity(0.9)).font(.system(size: 12))
        case .fileChange where !entry.files.isEmpty:
            FileChangeCard(entry: entry)
        case .command, .fileChange, .tool:
            VStack(alignment: .leading, spacing: 0) {
                Button { withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: icon).font(.system(size: 10)).frame(width: 14)
                        Text(entry.title).font(.system(size: 12, design: entry.kind == .command ? .monospaced : .default))
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if !entry.finished { ProgressView().controlSize(.mini) }
                        else if entry.failed { Image(systemName: "xmark.circle.fill").foregroundStyle(.red) }
                        else { Image(systemName: "checkmark").font(.system(size: 10)).foregroundStyle(.green.opacity(0.8)) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10).padding(.vertical, 7)
                if expanded, !entry.detail.isEmpty {
                    ScrollView(.horizontal) {
                        Text(entry.detail.count > 8000 ? String(entry.detail.prefix(8000)) + "\n…" : entry.detail)
                            .font(.system(size: 11, design: .monospaced))
                            .padding(10)
                    }
                    .frame(maxHeight: 260)
                }
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.05)))
        }
    }

    private var icon: String {
        switch entry.kind {
        case .command: "terminal"
        case .fileChange: "doc.text"
        default: "wrench.and.screwdriver"
        }
    }
}

/// "Edited 2 files" with per-file +/- counts; click a file to see its diff, double-click to open it.
private struct FileChangeCard: View {
    let entry: CodexEntry
    @State private var expanded: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "doc.text").font(.system(size: 10)).frame(width: 14)
                Text(entry.files.count == 1 ? "Edited 1 file" : "Edited \(entry.files.count) files").font(.system(size: 12))
                Spacer()
                let total = entry.files.reduce((0, 0)) { ($0.0 + $1.counts.added, $0.1 + $1.counts.removed) }
                DiffCounts(added: total.0, removed: total.1)
                if !entry.finished { ProgressView().controlSize(.mini) }
                else if entry.failed { Image(systemName: "xmark.circle.fill").foregroundStyle(.red) }
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.vertical, 7)
            ForEach(entry.files) { file in
                Divider().overlay(Color.white.opacity(0.05))
                Button {
                    withAnimation(.easeOut(duration: 0.15)) {
                        if expanded.contains(file.id) { expanded.remove(file.id) } else { expanded.insert(file.id) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(expanded.contains(file.id) ? 90 : 0)).frame(width: 14)
                        Text(file.name).font(.system(size: 12, weight: .medium))
                        if file.kind != .update {
                            Text(file.kind == .add ? "new" : "deleted").font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(file.kind == .add ? .green : .red)
                        }
                        Text(Self.folder(of: file.path)).font(.system(size: 10.5)).foregroundStyle(.tertiary)
                            .lineLimit(1).truncationMode(.head)
                        Spacer()
                        DiffCounts(added: file.counts.added, removed: file.counts.removed)
                        if file.kind != .delete {
                            Button { NSWorkspace.shared.open(URL(fileURLWithPath: file.path)) } label: {
                                Image(systemName: "arrow.up.forward.square").font(.system(size: 11))
                            }
                            .buttonStyle(.plain).foregroundStyle(.secondary).help("Open \(file.name)")
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 10).padding(.vertical, 6)
                if expanded.contains(file.id) { DiffView(diff: file.diff, kind: file.kind) }
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.05)))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    static func folder(of path: String) -> String {
        ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
    }
}

private struct DiffCounts: View {
    let added: Int
    let removed: Int

    var body: some View {
        HStack(spacing: 4) {
            if added > 0 { Text("+\(added)").foregroundStyle(.green.opacity(0.9)) }
            if removed > 0 { Text("−\(removed)").foregroundStyle(.red.opacity(0.9)) }
        }
        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
    }
}

/// Unified diff with green/red lines (an added or deleted file shows its whole content).
private struct DiffView: View {
    let diff: String
    let kind: CodexFileChange.Kind

    var body: some View {
        let lines = Array(diff.split(separator: "\n", omittingEmptySubsequences: false).prefix(600))
        let unified = diff.contains("@@")
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    let style = style(for: line, unified: unified)
                    Text(line.isEmpty ? " " : String(line))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(style.fg)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .background(style.bg)
                }
            }
            .padding(.vertical, 6)
        }
        .frame(maxHeight: 320)
        .background(Color.black.opacity(0.25))
    }

    private func style(for line: Substring, unified: Bool) -> (fg: Color, bg: Color) {
        if !unified { return kind == .delete ? (.red.opacity(0.9), .red.opacity(0.08)) : (.green.opacity(0.9), .green.opacity(0.06)) }
        if line.hasPrefix("@@") { return (.cyan.opacity(0.8), .clear) }
        if line.hasPrefix("+++") || line.hasPrefix("---") { return (.secondary, .clear) }
        if line.hasPrefix("+") { return (.green.opacity(0.95), .green.opacity(0.1)) }
        if line.hasPrefix("-") { return (.red.opacity(0.95), .red.opacity(0.1)) }
        return (.primary.opacity(0.75), .clear)
    }
}

/// Model, reasoning effort and permissions for the next message — like the Codex app's composer.
private struct ComposerOptions: View {
    @Bindable var store: CodexStore

    var body: some View {
        HStack(spacing: 4) {
            if !store.models.isEmpty {
                Menu {
                    ForEach(store.models) { m in
                        Button { store.modelID = m.id; if let e = store.effort, !m.efforts.contains(e) { store.effort = nil } } label: {
                            if m.id == store.currentModel?.id { Label(m.name, systemImage: "checkmark") } else { Text(m.name) }
                        }
                    }
                } label: { chip(store.currentModel?.name ?? "Model", symbol: "cpu") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Model")

                if let model = store.currentModel, !model.efforts.isEmpty {
                    Menu {
                        ForEach(model.efforts, id: \.self) { e in
                            Button { store.effort = e } label: {
                                if e == currentEffort { Label(e.capitalized, systemImage: "checkmark") } else { Text(e.capitalized) }
                            }
                        }
                    } label: { chip(currentEffort?.capitalized ?? "Reasoning", symbol: "brain") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("Reasoning effort")
                }
            }
            Menu {
                ForEach(CodexPermissions.allCases) { p in
                    Button { store.permissions = p } label: {
                        Label("\(p.label) — \(p.detail)", systemImage: p == store.permissions ? "checkmark" : p.symbol)
                    }
                }
            } label: { chip(store.permissions.label, symbol: store.permissions.symbol, warn: store.permissions == .full) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(store.permissions.detail)
            Spacer()
        }
        .padding(.leading, 28)
    }

    private var currentEffort: String? { store.effort ?? store.currentModel?.defaultEffort }

    private func chip(_ title: String, symbol: String, warn: Bool = false) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 9.5))
            Text(title).font(.system(size: 11))
            Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).opacity(0.6)
        }
        .foregroundStyle(warn ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
        .padding(.horizontal, 7).padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}

private struct ApprovalCard: View {
    let approval: CodexApproval
    let decide: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(approval.title, systemImage: "hand.raised.fill").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.orange)
            Text(approval.detail).font(.system(size: 11.5, design: .monospaced)).padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.35)))
            HStack {
                Spacer()
                Button("Decline") { decide("decline") }
                Button("Allow for this chat") { decide("acceptForSession") }
                Button("Allow") { decide("accept") }.buttonStyle(.borderedProminent).tint(.orange)
            }
            .controlSize(.small)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.orange.opacity(0.35)))
    }
}

struct CodeBlock: View {
    let text: String
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(text).font(.system(size: 12, design: .monospaced)).padding(10).padding(.trailing, 24)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.11)))
        .overlay(alignment: .topTrailing) {
            if hovering || copied {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 10.5))
                        .foregroundStyle(copied ? .green : .secondary)
                        .frame(width: 22, height: 22)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color(white: 0.18)))
                }
                .buttonStyle(.plain).padding(5).help("Copy")
            }
        }
        .onHover { hovering = $0 }
    }
}

// MARK: - Account, limits, tokens

/// Bottom of the sidebar: which ChatGPT account Codex uses, and how much of the plan's limits is left.
private struct AccountFooter: View {
    @Bindable var store: CodexStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider().overlay(Color.white.opacity(0.06))
            if let account = store.account {
                Menu {
                    if let email = account.email { Text(email) }
                    Button("Refresh limits") { Task { await store.refreshAccount() } }
                    Divider()
                    Button("Sign out of Codex", role: .destructive) { Task { await store.signOut() } }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "person.crop.circle.fill").font(.system(size: 18)).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(account.email ?? "ChatGPT account").font(.system(size: 11.5)).lineLimit(1).truncationMode(.middle)
                            Text("ChatGPT \(account.plan)").font(.system(size: 10)).foregroundStyle(.tertiary)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                ForEach(store.limits) { LimitBar(limit: $0) }
            } else if store.signingIn {
                Label("Finish signing in in your browser…", systemImage: "safari").font(.system(size: 11)).foregroundStyle(.secondary)
            } else if store.isConnected {
                Button { Task { await store.signIn() } } label: {
                    Label("Sign in with ChatGPT", systemImage: "person.crop.circle.badge.plus")
                        .font(.system(size: 12, weight: .medium)).frame(maxWidth: .infinity)
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 10).padding(.bottom, 10)
    }
}

private struct LimitBar: View {
    let limit: CodexLimit

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(limit.label).font(.system(size: 10.5, weight: .medium))
                Spacer()
                Text("\(limit.leftPercent)% left").font(.system(size: 10.5)).foregroundStyle(.secondary).monospacedDigit()
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.08))
                    Capsule().fill(color).frame(width: geo.size.width * CGFloat(min(limit.usedPercent, 100) / 100))
                }
            }
            .frame(height: 4)
        }
        .help(limit.resetsAt.map { "Resets \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "")
    }

    private var color: Color {
        switch limit.usedPercent {
        case ..<70: .green.opacity(0.8)
        case ..<90: .orange
        default: .red
        }
    }
}

/// "12.3k tokens · 18% context" for the open chat.
private struct TokenBadge: View {
    let usage: CodexTokenUsage

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "number").font(.system(size: 9))
            Text(Self.short(usage.totalTokens) + " tokens")
            if let window = usage.contextWindow, window > 0 {
                Text("· \(min(100, usage.lastTokens * 100 / window))% context")
            }
        }
        .font(.system(size: 10.5)).foregroundStyle(.secondary).monospacedDigit()
        .help("Tokens used by this chat so far; context = how full the model's working memory is after the last reply.")
    }

    static func short(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1_000_000)
            : n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n)"
    }
}
