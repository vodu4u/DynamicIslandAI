import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The native Codex tab: chats in local project folders, run by Codex on this Mac.
struct CodexView: View {
    @Bindable var store: CodexStore
    let model: IslandViewModel
    /// The tab on screen (it stays alive in the background).
    var active = true

    @AppStorage("codexSidebarHidden") private var sidebarHidden = false
    /// Sidebar shown over the chat while the pointer is on its button or on it (sidebar hidden).
    @State private var peeking = false
    @State private var overButton = false
    @State private var overPeek = false
    @State private var peekTask: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 0) {
            if !sidebarHidden {
                CodexSidebar(store: store, model: model, hide: toggleSidebar)
                    .frame(width: 230)
                    .background(Color(white: 0.122))
                    .overlay(alignment: .trailing) { Color.white.opacity(0.08).frame(width: 1) }
                    .transition(.move(edge: .leading))
            }
            VStack(spacing: 0) {
                if sidebarHidden { compactHeader }
                CodexConversation(store: store, model: model, active: active)
            }
        }
        .overlay(alignment: .topLeading) {
            if sidebarHidden, peeking {
                CodexSidebar(store: store, model: model, hide: { withAnimation(.easeOut(duration: 0.15)) { peeking = false } })
                    .frame(width: 230)
                    .frame(maxHeight: .infinity)
                    .background(Color(white: 0.122))
                    .overlay(alignment: .trailing) { Color.white.opacity(0.1).frame(width: 1) }
                    .shadow(color: .black.opacity(0.45), radius: 16, x: 4)
                    .onPointerHover { overPeek = $0; updatePeek() }
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .onChange(of: store.selectedID) { if peeking { withAnimation(.easeOut(duration: 0.15)) { peeking = false } } } // picked a chat
        .clipped()
        .background(CodexTheme.background) // opaque, like a web page — nothing behind shows through
        .onReceive(NotificationCenter.default.publisher(for: .aiislandNewChat)) { _ in
            if active { store.startNewChat(model: model) }
        }
        .task { await store.connect() }
    }

    /// With the sidebar hidden: bring it back, the chat's name, a new chat.
    private var compactHeader: some View {
        HStack(spacing: 6) {
            SidebarToggle(hidden: true, action: toggleSidebar)
                .onPointerHover { overButton = $0; updatePeek() }
            Text(store.selected?.title ?? "Codex").font(.system(size: 13, weight: .medium)).lineLimit(1)
            Spacer(minLength: 8)
            Button { store.startNewChat(model: model) } label: {
                Image(systemName: "square.and.pencil").font(.system(size: 13)).frame(width: 18, height: 18)
            }
            .buttonStyle(SoftButtonStyle(horizontal: 5, vertical: 4)).help("New chat (⌘N)")
        }
        .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 2)
    }

    private func toggleSidebar() {
        peeking = false
        withAnimation(.easeOut(duration: 0.2)) { sidebarHidden.toggle() }
    }

    /// Opens at once on the button; closes a moment after the pointer leaves both (so it can travel
    /// from the button onto the list).
    private func updatePeek() {
        peekTask?.cancel()
        if overButton || overPeek {
            if !peeking { withAnimation(.easeOut(duration: 0.16)) { peeking = true } }
            return
        }
        peekTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, !overButton, !overPeek, !model.isMenuOpen else { return }
            withAnimation(.easeOut(duration: 0.16)) { peeking = false }
        }
    }
}

private struct SidebarToggle: View {
    let hidden: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "sidebar.left").font(.system(size: 14)).frame(width: 18, height: 18)
        }
        .buttonStyle(SoftButtonStyle(horizontal: 5, vertical: 4))
        .help(hidden ? "Show sidebar" : "Hide sidebar")
    }
}

extension CodexStore {
    /// New chat in the last used folder; asks for one the first time.
    func startNewChat(model: IslandViewModel) {
        if let folder = newChatFolder { Task { await newChat(in: folder) } } else { chooseChatFolder(model: model) }
    }

    func chooseChatFolder(model: IslandViewModel) {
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
                if response == .OK, let url = panel.url { Task { await self.newChat(in: url) } }
            }
        }
        panel.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Sidebar

private struct CodexSidebar: View {
    @Bindable var store: CodexStore
    let model: IslandViewModel
    let hide: () -> Void
    @State private var query = ""
    @State private var searching = false
    @FocusState private var searchFocused: Bool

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
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                SidebarToggle(hidden: false, action: hide)
                Text("Codex").font(.system(size: 20, weight: .medium, design: .serif))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.bottom, 8)

            Menu {
                ForEach(recentFolders, id: \.self) { folder in
                    Button(folder.lastPathComponent) { Task { await store.newChat(in: folder) } }
                }
                if !recentFolders.isEmpty { Divider() }
                Button("Choose project folder…") { store.chooseChatFolder(model: model) }
            } label: { SidebarLabel(title: "New", symbol: "plus") }
            .menuStyle(.button)
            .buttonStyle(SoftButtonStyle(radius: 8, horizontal: 10, vertical: 7, selected: true))
            .menuIndicator(.hidden)
            .padding(.horizontal, 6)
            .help("New chat (⌘N)")

            if searching {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.system(size: 13)).frame(width: 16).foregroundStyle(.secondary)
                    TextField("Search chats", text: $query).textFieldStyle(.plain).font(.system(size: 13))
                        .focused($searchFocused)
                        .onExitCommand { stopSearching() }
                    Button(action: stopSearching) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 14, height: 14) }
                        .buttonStyle(SoftButtonStyle(radius: 5, horizontal: 2, vertical: 2)).help("Close search")
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.06)))
                .padding(.horizontal, 6)
                .simultaneousGesture(TapGesture().onEnded { model.makeKey() })
            } else {
                Button {
                    searching = true
                    model.makeKey()
                    DispatchQueue.main.async { searchFocused = true }
                } label: { SidebarLabel(title: "Search", symbol: "magnifyingglass") }
                .buttonStyle(SoftButtonStyle(radius: 8, horizontal: 10, vertical: 7))
                .padding(.horizontal, 6)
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
                .padding(.horizontal, 6).padding(.vertical, 10)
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
        .padding(.top, 10)
    }

    private func stopSearching() {
        query = ""
        searching = false
    }
}

private struct SidebarLabel: View {
    let title: String
    let symbol: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 13)).frame(width: 16)
            Text(title).font(.system(size: 13.5))
            Spacer(minLength: 0)
        }
        .foregroundStyle(.primary)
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
                Text(project.label).font(.system(size: 11.5)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                    .rotationEffect(.degrees(collapsed ? -90 : 0))
                Spacer(minLength: 0)
                if !project.isScratch, !project.path.isEmpty {
                    Button { Task { await store.newChat(in: URL(fileURLWithPath: project.path)) } } label: {
                        Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).frame(width: 18, height: 16)
                    }
                    .buttonStyle(SoftButtonStyle(radius: 5, horizontal: 0, vertical: 0))
                    .opacity(hovering ? 1 : 0)
                    .help("New chat in \(project.baseLabel)")
                }
            }
            .foregroundStyle(hovering ? .primary : .secondary)
            .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 5)
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { toggle() } }
            .onPointerHover(clickable: true) { hovering = $0 }
            .help(project.isScratch ? "Temporary folders" : project.path)

            if !collapsed {
                let visible = showAll ? project.threads : Array(project.threads.prefix(pageSize))
                ForEach(forceExpanded ? project.threads : visible) { thread in
                    if renaming == thread.id {
                        TextField("Chat name", text: $newName)
                            .textFieldStyle(.plain).font(.system(size: 12))
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.3)))
                            .onSubmit { commitRename(thread) }
                            .onExitCommand { renaming = nil }
                    } else {
                        ThreadRow(thread: thread, selected: thread.id == store.selectedID, running: store.isRunning(thread.id),
                                  unseen: store.unseenFinished?.id == thread.id,
                                  waiting: store.approvals.contains { $0.threadID == thread.id })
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
                        .buttonStyle(SoftButtonStyle(radius: 6, vertical: 3)).font(.system(size: 11))
                        .padding(.leading, 3)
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
    let unseen: Bool
    let waiting: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            // Long names fade out at the edge instead of ending in "…".
            Text(thread.title).font(.system(size: 13)).lineLimit(1).fixedSize()
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                                     startPoint: .leading, endPoint: .trailing))
            if waiting { Image(systemName: "hand.raised.fill").font(.system(size: 10)).foregroundStyle(.orange) }
            else if running { ProgressView().controlSize(.mini) }
            else if unseen { Circle().fill(CodexTheme.accent).frame(width: 6, height: 6) }
            else if hovering { Text(Self.ago(thread.updatedAt)).font(.system(size: 10.5)).foregroundStyle(.tertiary).monospacedDigit() }
        }
        .padding(.horizontal, 10)
        .frame(height: 31)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(selected ? 0.1 : (hovering ? 0.05 : 0))))
        .contentShape(Rectangle())
        .onPointerHover(clickable: true) { hovering = $0 }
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

struct CodexConversation: View {
    @Bindable var store: CodexStore
    let model: IslandViewModel
    var active = true
    @State private var sendToken = 0

    var body: some View {
        VStack(spacing: 0) {
            let id = store.selectedID ?? ""
            CodexTranscript(store: store, sendToken: sendToken)
                .id(id) // a fresh scroll state per chat, starting at the end
            let waiting = store.approvals.filter { $0.threadID == id }
            if let first = waiting.first {
                ApprovalCard(approval: first, more: waiting.count - 1, model: model) { store.answer(first, $0, values: $1) }
                    .id(first.id)
            } else if let plan = store.plans[id], !plan.isEmpty, store.isRunning(id) {
                PlanCard(steps: plan)
            }
            CodexComposer(store: store, model: model, active: active) { sendToken += 1 }
        }
    }
}

/// "Edited 2 files +10 −3 ›": click for the files, click a file for its diff.
struct FileChangeCard: View {
    let entry: CodexEntry
    @State private var open = false
    @State private var hovering = false
    @State private var expanded: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Text(title).lineLimit(1).truncationMode(.middle)
                    let total = entry.files.reduce((0, 0)) { ($0.0 + $1.added, $0.1 + $1.removed) }
                    DiffCounts(added: total.0, removed: total.1)
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold))
                        .rotationEffect(.degrees(open ? 90 : 0)).opacity(hovering || open ? 0.9 : 0.4)
                    if !entry.finished { ProgressView().controlSize(.mini) }
                    else if entry.failed { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.red.opacity(0.85)) }
                }
                .font(.system(size: 12.5)).foregroundStyle(hovering ? .primary : .secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onPointerHover(clickable: true) { hovering = $0 }
            if open { files }
        }
    }

    private var title: String {
        guard let only = entry.files.first, entry.files.count == 1 else { return "Edited \(entry.files.count) files" }
        return (only.kind == .add ? "Created " : only.kind == .delete ? "Deleted " : "Edited ") + only.name
    }

    private var files: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(entry.files) { file in
                if file.id != entry.files.first?.id { Divider().overlay(Color.white.opacity(0.05)) }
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
                        DiffCounts(added: file.added, removed: file.removed)
                        if file.kind != .delete {
                            Button { NSWorkspace.shared.open(URL(fileURLWithPath: file.path)) } label: {
                                Image(systemName: "arrow.up.forward.square").font(.system(size: 11))
                            }
                            .buttonStyle(SoftButtonStyle(radius: 5, horizontal: 4, vertical: 2)).help("Open \(file.name)")
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(FileRowStyle())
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

private struct FileRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Row(label: configuration.label) }

    private struct Row: View {
        let label: ButtonStyleConfiguration.Label
        @State private var hovering = false
        var body: some View {
            label.padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color.white.opacity(hovering ? 0.05 : 0))
                .onPointerHover(clickable: true) { hovering = $0 }
        }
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

struct CodeBlock: View {
    let text: String
    var language = ""
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !language.isEmpty {
                HStack {
                    Text(language).font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    CopyButton(text: text).opacity(hovering ? 1 : 0.5)
                }
                .padding(.leading, 12).padding(.trailing, 5).padding(.vertical, 3)
                .background(Color.white.opacity(0.04))
            }
            ScrollView(.horizontal, showsIndicators: false) {
                Text(CodeHighlighter.highlight(text, language: language))
                    .font(.system(size: 12.5, design: .monospaced)).lineSpacing(3)
                    .padding(.horizontal, 12).padding(.vertical, 10).padding(.trailing, language.isEmpty ? 24 : 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.075))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.1)))
        .overlay(alignment: .topTrailing) {
            if language.isEmpty {
                CopyButton(text: text)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color(white: 0.16)))
                    .padding(5).opacity(hovering ? 1 : 0)
            }
        }
        .onPointerHover { hovering = $0 }
    }
}

// MARK: - Account, limits, tokens

/// Bottom of the sidebar: the ChatGPT account Codex uses; click for limits and sign-out.
private struct AccountFooter: View {
    @Bindable var store: CodexStore

    var body: some View {
        VStack(spacing: 0) {
            Color.white.opacity(0.1).frame(height: 1)
            Group {
                if let account = store.account {
                    Menu {
                        if let email = account.email { Text(email) }
                        ForEach(store.limits) { limit in
                            Text("\(limit.label) limit: \(limit.leftPercent)% left"
                                 + (limit.resetsAt.map { " · resets \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""))
                        }
                        Button("Refresh limits") { Task { await store.refreshAccount() } }
                        Divider()
                        Button("Sign out of Codex", role: .destructive) { Task { await store.signOut() } }
                    } label: {
                        HStack(spacing: 8) {
                            Text(String(name(account).prefix(1)).uppercased()).font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 21, height: 21)
                                .background(Circle().fill(Color(red: 0.27, green: 0.6, blue: 0.5)))
                            Text(name(account)).font(.system(size: 13)).foregroundStyle(.primary).lineLimit(1).truncationMode(.tail)
                            Text("· \(account.plan)").font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize()
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(SoftButtonStyle(radius: 8, horizontal: 8, vertical: 6))
                    .menuIndicator(.hidden)
                } else if store.signingIn {
                    Label("Finish signing in in your browser…", systemImage: "safari").font(.system(size: 11)).foregroundStyle(.secondary)
                        .padding(8)
                } else if store.isConnected {
                    Button { Task { await store.signIn() } } label: {
                        SidebarLabel(title: "Sign in with ChatGPT", symbol: "person.crop.circle.badge.plus")
                    }
                    .buttonStyle(SoftButtonStyle(radius: 8, horizontal: 8, vertical: 7))
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 5)
        }
    }

    private func name(_ account: CodexAccount) -> String {
        account.email?.split(separator: "@").first.map(String.init) ?? "ChatGPT"
    }
}
