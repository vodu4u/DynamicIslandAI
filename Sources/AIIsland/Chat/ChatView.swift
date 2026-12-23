import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The native Codex tab: chats in local project folders, run by Codex on this Mac.
struct ChatView: View {
    @Bindable var store: ChatStore
    let model: IslandViewModel
    /// The tab on screen (it stays alive in the background).
    var active = true
    /// What the notes beside the chat take on the right.
    var notesRoom: CGFloat = 0

    @AppStorage("codexSidebarHidden") private var sidebarHidden = false
    /// Sidebar shown over the chat while the pointer is on its button or on it (sidebar hidden).
    @ViewState private var peeking = false
    @ViewState private var overButton = false
    @ViewState private var overPeek = false
    @ViewState private var peekTask: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 0) {
            if !sidebarHidden {
                ChatSidebar(store: store, model: model, hide: toggleSidebar)
                    .frame(width: 230)
                    .background(Color.surface(0.122))
                    .overlay(alignment: .trailing) { Color.ink.opacity(0.08).frame(width: 1) }
                    .transition(.move(edge: .leading))
            }
            VStack(spacing: 0) {
                header.padding(.trailing, notesRoom).animation(nil, value: notesRoom)
                // The conversation takes its new width once and glides to its new middle.
                GlideHost(place: -notesRoom / 2) { ChatConversation(store: store, model: model, active: active) }
                    .padding(.trailing, notesRoom)
                    .animation(nil, value: notesRoom)
            }
        }
        .overlay(alignment: .topLeading) {
            if sidebarHidden, peeking {
                ChatSidebar(store: store, model: model, hide: { withAnimation(.easeOut(duration: 0.15)) { peeking = false } })
                    .frame(width: 230)
                    .frame(maxHeight: .infinity)
                    .background(Color.surface(0.122))
                    .overlay(alignment: .trailing) { Color.ink.opacity(0.1).frame(width: 1) }
                    .shadow(color: .black.opacity(0.45), radius: 16, x: 4)
                    .onPointerHover { overPeek = $0; updatePeek() }
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .overlay {
            if store.showingLimits {
                LimitsSheet(store: store).padding(.trailing, notesRoom).transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: store.showingLimits)
        .onChange(of: store.selectedID) { if peeking { withAnimation(.easeOut(duration: 0.15)) { peeking = false } } } // picked a chat
        .clipped()
        .background(ChatTheme.background) // opaque, like a web page — nothing behind shows through
        .onReceive(NotificationCenter.default.publisher(for: .aiislandNewChat)) { _ in
            if active { store.startNewChat(model: model) }
        }
        .background {
            // ⌘F: find in the open chat.
            if active {
                Button("") { if let id = store.selectedID { NotificationCenter.default.post(name: .aiislandFindInChat, object: id) } }
                    .keyboardShortcut("f", modifiers: .command).opacity(0).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .task { await store.connect() }
        // Opening the island re-reads the limits (the engine keeps it to once a minute).
        .onChange(of: model.isExpanded) { _, open in if open, active { Task { await store.refreshAccount() } } }
        .environment(\.chatAccent, store.info.accent)
    }

    /// The chat's name as a tab, the pinned chats beside it; with the sidebar hidden, its button and a new chat too.
    private var header: some View {
        HStack(spacing: 6) {
            if sidebarHidden {
                SidebarToggle(hidden: true, action: toggleSidebar)
                    .onPointerHover { overButton = $0; updatePeek() }
            }
            ChatTabs(store: store, model: model)
            if sidebarHidden {
                GlideHost(place: -notesRoom) { // at the right edge: goes along with the notes
                    Button { store.startNewChat(model: model) } label: {
                        Image(systemName: "square.and.pencil").font(.system(size: ChatTheme.s(13))).frame(width: 18, height: 18)
                    }
                    .buttonStyle(SoftButtonStyle(horizontal: 5, vertical: 4)).help("New chat (⌘N)")
                }
                .frame(width: 28, height: 26)
            }
        }
        .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 4)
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
            Image(systemName: "sidebar.left").font(.system(size: ChatTheme.s(14))).frame(width: 18, height: 18)
        }
        .buttonStyle(SoftButtonStyle(horizontal: 5, vertical: 4))
        .help(hidden ? "Show sidebar" : "Hide sidebar")
    }
}

extension ChatStore {
    /// New chat in the last used folder; asks for one the first time.
    func startNewChat(model: IslandViewModel) {
        if let folder = newChatFolder { Task { await newChat(in: folder) } } else { chooseChatFolder(model: model) }
    }

    func chooseChatFolder(model: IslandViewModel) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Start \(info.name) here"
        panel.message = "Choose the project folder \(info.name) should work in"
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

    /// Moves a chat to a folder you choose; a problem shows in the chat.
    func chooseFolder(for id: String, model: IslandViewModel) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Move Chat Here"
        panel.message = "Choose the folder \(info.name) should work in from now on"
        if let cwd = threads.first(where: { $0.id == id })?.cwd, !cwd.isEmpty { panel.directoryURL = URL(fileURLWithPath: cwd) }
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        model.isDialogOpen = true
        NSApp.activate()
        panel.begin { response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url else {
                    model.isDialogOpen = false
                    model.makeKey()
                    return
                }
                Task {
                    let error = await self.moveFolder(id, to: url) // may ask about trusting the folder first
                    model.isDialogOpen = false
                    model.makeKey()
                    if let error { self.appendError(id, error) }
                }
            }
        }
        panel.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Sidebar

struct ChatSidebar: View {
    @Bindable var store: ChatStore
    let model: IslandViewModel
    let hide: () -> Void
    @ViewState private var query = ""
    @ViewState private var searching = false
    @FocusState private var searchFocused: Bool

    private var filtered: [ChatThread] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return store.threads }
        return store.threads.filter {
            $0.title.localizedCaseInsensitiveContains(q) || store.name(of: $0).localizedCaseInsensitiveContains(q) || ($0.cwd as NSString).lastPathComponent.localizedCaseInsensitiveContains(q)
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
                Text(store.info.name).font(.system(size: ChatTheme.s(16), weight: .semibold)).tracking(-0.2)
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
            .buttonStyle(SoftButtonStyle(radius: 8, horizontal: 10, vertical: 6))
            .menuIndicator(.hidden)
            .padding(.horizontal, 6)
            .help("New chat (⌘N)")

            if searching {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.system(size: ChatTheme.s(13))).frame(width: 16).foregroundStyle(.secondary)
                    TextField("Search chats", text: $query).textFieldStyle(.plain).font(.system(size: ChatTheme.s(13)))
                        .focused($searchFocused)
                        .onExitCommand { stopSearching() }
                    Button(action: stopSearching) { Image(systemName: "xmark").font(.system(size: ChatTheme.s(9), weight: .bold)).frame(width: 14, height: 14) }
                        .buttonStyle(SoftButtonStyle(radius: 5, horizontal: 2, vertical: 2)).help("Close search")
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.ink.opacity(0.06)))
                .padding(.horizontal, 6)
                .simultaneousGesture(TapGesture().onEnded { model.makeKey() })
            } else {
                Button {
                    searching = true
                    model.makeKey()
                    DispatchQueue.main.async { searchFocused = true }
                } label: { SidebarLabel(title: "Search", symbol: "magnifyingglass") }
                .buttonStyle(SoftButtonStyle(radius: 8, horizontal: 10, vertical: 6))
                .padding(.horizontal, 6)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(ChatProject.group(filtered, forks: store.forks)) { project in
                        ProjectSection(project: project, store: store, forceExpanded: !query.isEmpty, model: model)
                    }
                    if !query.isEmpty, filtered.isEmpty {
                        Text("No chats match “\(query)”").font(.system(size: ChatTheme.s(11))).foregroundStyle(.tertiary).padding(10)
                    }
                }
                .padding(.horizontal, 6).padding(.vertical, 10)
            }
            .scrollIndicators(.never)
            if let error = store.lastError, !store.isConnected {
                VStack(alignment: .leading, spacing: 6) {
                    Label("\(store.info.name) didn't start", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: ChatTheme.s(11.5), weight: .semibold)).foregroundStyle(.orange)
                    Text(error).font(.system(size: ChatTheme.s(10.5))).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
            Image(systemName: symbol).font(.system(size: ChatTheme.s(12), weight: .medium)).frame(width: 16).foregroundStyle(.secondary)
            Text(title).font(.system(size: ChatTheme.s(13)))
            Spacer(minLength: 0)
        }
        .foregroundStyle(.primary)
    }
}

/// Chats grouped by their project folder, most recently active project first.
struct ChatProject: Identifiable {
    let path: String
    var threads: [ChatThread]
    /// How deep each fork sits under the chat it came from.
    var depth: [String: Int] = [:]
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

    /// Forks go right under the chat they came from; a chat is as recent as the latest of its forks.
    private mutating func nest(_ forks: [String: ChatFork]) {
        let ids = Set(threads.map(\.id))
        func parent(_ t: ChatThread) -> String? { forks[t.id].flatMap { ids.contains($0.parent) && $0.parent != t.id ? $0.parent : nil } }
        let children = Dictionary(grouping: threads.filter { parent($0) != nil }) { parent($0)! }
        guard !children.isEmpty else { return }
        var out: [ChatThread] = []
        func family(_ t: ChatThread, _ level: Int) -> [(ChatThread, Int)] {
            [(t, level)] + (level < 20 ? (children[t.id] ?? []).flatMap { family($0, level + 1) } : [])
        }
        let families = threads.filter { parent($0) == nil }.map { family($0, 0) }
            .sorted { $0.map(\.0.updatedAt).max()! > $1.map(\.0.updatedAt).max()! }
        for (t, level) in families.joined() { out.append(t); if level > 0 { depth[t.id] = level } }
        threads = out
    }

    static func group(_ threads: [ChatThread], forks: [String: ChatFork] = [:]) -> [ChatProject] {
        var byPath: [String: [ChatThread]] = [:]
        for t in threads { byPath[isScratchPath(t.cwd) ? scratchKey : t.cwd, default: []].append(t) }
        var projects = byPath.map { ChatProject(path: $0.key, threads: $0.value.sorted { $0.updatedAt > $1.updatedAt }) }
        projects.sort { ($0.threads.first?.updatedAt ?? .distantPast) > ($1.threads.first?.updatedAt ?? .distantPast) }
        let counts = Dictionary(grouping: projects, by: \.baseLabel).mapValues(\.count)
        for i in projects.indices where counts[projects[i].baseLabel, default: 0] > 1 { projects[i].disambiguate = true }
        if !forks.isEmpty { for i in projects.indices { projects[i].nest(forks) } }
        return projects
    }
}

private struct ProjectSection: View {
    let project: ChatProject
    @Bindable var store: ChatStore
    var forceExpanded = false
    let model: IslandViewModel
    @ViewState private var renaming: String?
    @ViewState private var newName = ""
    @ViewState private var hovering = false
    @ViewState private var showAll = false
    @AppStorage("codexCollapsedProjects") private var collapsedRaw = ""
    private let pageSize = 6

    private var collapsed: Bool { !forceExpanded && collapsedRaw.split(separator: "\n").contains(Substring(project.path)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                // Just the project's name, small and quiet; the arrow shows on hover (or when folded).
                Text(project.label).font(.system(size: ChatTheme.s(11.5), weight: .medium)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: ChatTheme.s(7.5), weight: .bold))
                    .rotationEffect(.degrees(collapsed ? -90 : 0))
                    .opacity(hovering || collapsed ? 1 : 0)
                Spacer(minLength: 0)
                if !project.isScratch, !project.path.isEmpty {
                    Button { Task { await store.newChat(in: URL(fileURLWithPath: project.path)) } } label: {
                        Image(systemName: "plus").font(.system(size: ChatTheme.s(10), weight: .semibold)).frame(width: 18, height: 16)
                    }
                    .buttonStyle(SoftButtonStyle(radius: 5, horizontal: 0, vertical: 0))
                    .opacity(hovering ? 1 : 0)
                    .help("New chat in \(project.baseLabel)")
                }
            }
            .foregroundStyle(hovering ? .secondary : .tertiary)
            .padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 3)
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { toggle() } }
            .onPointerHover(clickable: true) { hovering = $0 }
            .help(project.isScratch ? "Temporary folders" : project.path)

            if !collapsed {
                VStack(alignment: .leading, spacing: 1) {
                let visible = showAll ? project.threads : Array(project.threads.prefix(pageSize))
                ForEach(forceExpanded ? project.threads : visible) { thread in
                    if renaming == thread.id {
                        TextField("Chat name", text: $newName)
                            .textFieldStyle(.plain).font(.system(size: ChatTheme.s(12)))
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8).stroke(Color.ink.opacity(0.3)))
                            .onSubmit { commitRename(thread) }
                            .onExitCommand { renaming = nil }
                    } else {
                        ThreadRow(thread: thread, name: store.name(of: thread), fork: store.forks[thread.id], depth: project.depth[thread.id] ?? 0, selected: thread.id == store.selectedID, running: store.isWorking(thread.id),
                                  unseen: store.doneChats.contains(thread.id),
                                  waiting: store.isWaiting(thread.id))
                            .onTapGesture { Task { await store.open(thread.id) } }
                            .overlay(ClickOrDrag(click: { Task { await store.open(thread.id) } }, drag: { store.startDragging(thread.id) })) // onto the tabs above the chat
                            .onDrop(of: [.fileURL, .image], delegate: SpringLoaded(open: { Task { await store.open(thread.id) } },
                                                                                   drop: { p in ChatConversation.dropFiles(p, on: thread.id, store: store) }))
                            .contextMenu {
                                if store.isPinned(thread.id) {
                                    Button("Unpin") { store.unpin(thread.id) }
                                } else {
                                    Button("Pin to top") { store.pin(thread.id) }
                                }
                                Button("Rename…") { startRename(thread) }
                                Button("Reveal folder in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: thread.cwd)])
                                }
                                .disabled(thread.cwd.isEmpty)
                                if store.canMoveFolder {
                                    Button("Change folder…") { store.chooseFolder(for: thread.id, model: model) }
                                }
                                Divider()
                                if store.canFork { Button("Fork chat") { Task { await store.fork(thread.id) } } }
                                Button("Delete chat", role: .destructive) { Task { await store.delete(thread) } }
                            }
                    }
                }
                if project.threads.count > pageSize, !forceExpanded {
                    Button(showAll ? "Show less" : "Show \(project.threads.count - pageSize) more") { showAll.toggle() }
                        .buttonStyle(SoftButtonStyle(radius: 6, vertical: 3)).font(.system(size: ChatTheme.s(11)))
                        .padding(.leading, 3)
                }
                }
                // Straight under the project's name: no indent or tree line.
            }
        }
        .padding(.bottom, 14) // space between projects
    }

    private func startRename(_ thread: ChatThread) {
        newName = store.name(of: thread)
        renaming = thread.id
        model.makeKey()
    }

    private func commitRename(_ thread: ChatThread) {
        let name = newName
        renaming = nil
        guard name != store.name(of: thread) else { return }
        Task { await store.rename(thread, to: name) }
    }

    private func toggle() {
        var set = Set(collapsedRaw.split(separator: "\n").map(String.init))
        if set.contains(project.path) { set.remove(project.path) } else { set.insert(project.path) }
        collapsedRaw = set.sorted().joined(separator: "\n")
    }
}

private struct ThreadRow: View {
    @Environment(\.chatAccent) private var accent
    let thread: ChatThread
    let name: String
    let fork: ChatFork?
    /// Under the chat it was forked from: set in.
    let depth: Int
    let selected: Bool
    let running: Bool
    let unseen: Bool
    let waiting: Bool
    @ViewState private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            // Long names fade out at the edge instead of ending in "…".
            if fork != nil {
                Image(systemName: "arrow.triangle.branch").font(.system(size: ChatTheme.s(9.5))).rotationEffect(.degrees(90))
                    .foregroundStyle(.tertiary)
            }
            Text(name).font(.system(size: ChatTheme.s(13))).lineLimit(1).fixedSize()
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                                     startPoint: .leading, endPoint: .trailing))
            if waiting { Image(systemName: "hand.raised.fill").font(.system(size: ChatTheme.s(10))).foregroundStyle(.orange) }
            else if running { ProgressView().controlSize(.mini) }
            else if unseen { DoneMark() }
            else if hovering { Text(Self.ago(thread.updatedAt)).font(.system(size: ChatTheme.s(10.5))).foregroundStyle(.tertiary).monospacedDigit() }
        }
        .padding(.horizontal, 10).padding(.leading, CGFloat(min(depth, 3)) * 12)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.ink.opacity(selected ? 0.09 : (hovering ? 0.045 : 0))))
        .modifier(DoneGlow(on: unseen && !selected, key: "row-" + thread.id, radius: 8))
        .contentShape(Rectangle())
        .onPointerHover(clickable: true) { hovering = $0 }
        .help(fork.map { "\(name)\nForked from “\($0.parentTitle)”" } ?? thread.title)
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

// MARK: - Pinned chats

/// Tabs above the conversation: the open chat, and the pinned ones. Dragging a chat from the list shows an
/// empty slot to drop it in; tabs reorder by dragging; × unpins.
private struct ChatTabs: View {
    @Bindable var store: ChatStore
    let model: IslandViewModel
    @ViewState private var slotTargeted = false
    /// A tab being renamed, in place.
    @ViewState private var renamingTab: String?
    @ViewState private var tabName = ""
    @FocusState private var nameFocused: Bool
    /// A group being named, in place of the group button.
    @ViewState private var namingGroup: String?
    /// The open tab's highlight glides from tab to tab.
    @Namespace private var highlight

    private struct Tab: Identifiable {
        let id: String
        let title: String
        let pinned: Bool
    }

    /// How far the turn's task list is (a step being done counts half); nil without one.
    static func progress(_ plan: [ChatPlanStep]?) -> Double? {
        guard let plan, !plan.isEmpty else { return nil }
        let done = plan.reduce(0.0) { $0 + ($1.status == .completed ? 1 : $1.status == .inProgress ? 0.5 : 0) }
        return done / Double(plan.count)
    }

    private var tabs: [Tab] {
        func title(_ id: String) -> String { store.threads.first { $0.id == id }.map(store.name(of:)) ?? store.pins.first { $0.id == id }?.title ?? "Chat" }
        var list = store.visiblePins.map { Tab(id: $0.id, title: title($0.id), pinned: true) }
        if let id = store.selectedID, !list.contains(where: { $0.id == id }) { list.insert(Tab(id: id, title: title(id), pinned: false), at: 0) }
        return list
    }

    var body: some View {
        HStack(spacing: 8) {
            row
            if !store.groups.isEmpty || namingGroup != nil {
                ChatGroupButton(store: store, naming: $namingGroup)
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .trailing)))
            }
        }
        .animation(.easeOut(duration: 0.15), value: store.groups.isEmpty)
    }

    private func commitTabRename(_ id: String) {
        guard renamingTab == id else { return }
        renamingTab = nil
        let name = tabName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let thread = store.threads.first(where: { $0.id == id }), name != store.name(of: thread) else { return }
        Task { await store.rename(thread, to: name) }
    }

    private var row: some View {
        let dragging = store.draggingChat.map { !store.isPinned($0) } ?? false
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if tabs.isEmpty { Text(store.info.name).font(.system(size: ChatTheme.s(13), weight: .medium)).padding(.leading, 4) }
                ForEach(tabs) { tab in
                    if renamingTab == tab.id {
                        TextField("Chat name", text: $tabName)
                            .textFieldStyle(.plain).font(.system(size: ChatTheme.s(13)))
                            .frame(width: ChatTheme.s(150))
                            .padding(.horizontal, 10).frame(height: ChatTheme.s(28))
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.ink.opacity(0.3)))
                            .focused($nameFocused)
                            .onAppear { DispatchQueue.main.async { nameFocused = true } }
                            .onSubmit { commitTabRename(tab.id) }
                            .onExitCommand { renamingTab = nil }
                            .onChange(of: nameFocused) { _, now in if !now { commitTabRename(tab.id) } }
                    } else {
                    PinnedTab(chatID: tab.id, title: tab.title, selected: tab.id == store.selectedID, pinned: tab.pinned, tint: store.tabColor(tab.id),
                              highlight: highlight,
                              running: store.isWorking(tab.id), progress: Self.progress(store.plans[tab.id]),
                              unseen: store.doneChats.contains(tab.id),
                              waiting: store.isWaiting(tab.id),
                              unpin: { withAnimation(.easeOut(duration: 0.15)) { store.unpin(tab.id) } })
                        .onTapGesture { Task { await store.open(tab.id) } }
                        .overlay(ClickOrDrag(click: { Task { await store.open(tab.id) } }, drag: { store.startDragging(tab.id) }))
                        // Dropped on a pinned tab: goes in its place.
                        // A chat dropped here goes in its place; a file held here opens this chat.
                        .onDrop(of: [.utf8PlainText, .plainText, .fileURL, .image], delegate: ChatTabDrop(
                            files: SpringLoaded(open: { Task { await store.open(tab.id) } },
                                                drop: { p in ChatConversation.dropFiles(p, on: tab.id, store: store) }),
                            chats: { ids in
                                guard let id = ids.first else { return }
                                withAnimation(.easeOut(duration: 0.15)) { store.pin(id, before: tab.id) }
                                store.draggingChat = nil
                            }))
                        .contextMenu {
                            let thread = store.threads.first { $0.id == tab.id }
                            if tab.pinned { Button("Unpin") { store.unpin(tab.id) } } else { Button("Pin") { store.pin(tab.id) } }
                            Button("Rename…") {
                                tabName = tab.title
                                renamingTab = tab.id
                                model.makeKey()
                            }
                            .disabled(thread == nil)
                            Button("Reveal folder in Finder") {
                                if let thread { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: thread.cwd)]) }
                            }
                            .disabled(thread?.cwd.isEmpty ?? true)
                            if store.canMoveFolder {
                                Button("Change folder…") { store.chooseFolder(for: tab.id, model: model) }
                            }
                            if store.canFork { Button("Fork chat") { Task { await store.fork(tab.id) } } }
                            Divider()
                            Menu("Move to Group") {
                                if !store.groups.isEmpty {
                                    Picker("Group", selection: Binding(get: { store.currentGroup },
                                                                       set: { g in withAnimation(.easeOut(duration: 0.15)) { store.move(tab.id, to: g) } })) {
                                        ForEach(store.groups) { g in groupLabel(g).tag(Optional(g.id)) }
                                        Text("No Group").tag(String?.none)
                                    }
                                    .pickerStyle(.inline).labelsHidden()
                                    Divider()
                                }
                                Button("New Group…") {
                                    let g = store.addGroup()
                                    store.move(tab.id, to: g)
                                    store.currentGroup = g
                                    namingGroup = g
                                }
                            }
                            Picker("Color", selection: Binding(get: { store.tabColor(tab.id) }, set: { store.setColor($0, for: tab.id) })) {
                                Text("None").tag(TabColor?.none)
                                Divider()
                                ForEach(TabColor.allCases) { c in
                                    Label { Text(c.title) } icon: { Image(nsImage: c.swatch) }.tag(Optional(c))
                                }
                            }
                            if let thread {
                                Divider()
                                Button("Delete chat", role: .destructive) { Task { await store.delete(thread) } }
                            }
                        }
                    }
                }
                if dragging {
                    // Where the dragged chat lands as a new tab.
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.ink.opacity(slotTargeted ? 0.55 : 0.25), style: StrokeStyle(lineWidth: 1.2, dash: [5, 3]))
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.ink.opacity(slotTargeted ? 0.08 : 0.03)))
                        .overlay(Image(systemName: "plus").font(.system(size: ChatTheme.s(11), weight: .medium)).foregroundStyle(.secondary))
                        .frame(width: ChatTheme.s(150), height: ChatTheme.s(28))
                        .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .leading)))
                }
            }
            .padding(.vertical, 2)
            .animation(.easeOut(duration: 0.15), value: dragging)
            .animation(.spring(response: 0.32, dampingFraction: 0.86), value: store.selectedID)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        // Anywhere on the row: a new tab at the end.
        .dropDestination(for: String.self) { ids, _ in
            withAnimation(.easeOut(duration: 0.15)) { for id in ids { store.pin(id) } }
            store.draggingChat = nil
            return !ids.isEmpty
        } isTargeted: { slotTargeted = $0 }
    }
}

/// A group in a menu: its name, with its colour's swatch.
@ViewBuilder
private func groupLabel(_ g: ChatGroup) -> some View {
    if let c = g.color.flatMap(TabColor.init(rawValue:)) {
        Label { Text(g.name) } icon: { Image(nsImage: c.swatch) }
    } else {
        Text(g.name)
    }
}

/// Right of the tabs: the open group's name in bold (in its colour) and a chevron; the menu switches
/// groups, makes one, renames, recolours or removes it. Naming happens right here, in place.
private struct ChatGroupButton: View {
    @Bindable var store: ChatStore
    @Binding var naming: String?
    @ViewState private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        let current = store.groups.first { $0.id == store.currentGroup }
        let tint = store.groupColor(store.currentGroup)?.color
        Group {
            if let naming {
                TextField("Group name", text: $name)
                    .textFieldStyle(.plain)
                    .font(.system(size: ChatTheme.s(13)))
                    .frame(width: ChatTheme.s(130))
                    .padding(.horizontal, 6).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.ink.opacity(0.08)))
                    .focused($focused)
                    .onAppear {
                        name = store.groups.first { $0.id == naming }?.name ?? ""
                        DispatchQueue.main.async { focused = true }
                    }
                    .onSubmit { commit(naming) }
                    .onExitCommand { self.naming = nil }
                    .onChange(of: focused) { _, now in if !now { commit(naming) } }
            } else {
                label(current?.name ?? "No Group", tint: tint ?? (current == nil ? Color.secondary : Color.primary))
                    .background(GroupButtonAnchor(holder: anchor, scroll: step))
                    .onTapGesture { showGroups() }
                    .onPointerHover(clickable: true) { _ in }
                    .contextMenu { settings(current) }
                    .help("Click: groups · Scroll: switch · Right-click: settings")
            }
        }
    }

    /// Which way the last switch went: 1 = to the next group (the name rises), -1 = back.
    @ViewState private var direction: CGFloat = 1
    @ViewState private var anchor = GroupAnchorHolder()

    private func label(_ text: String, tint: Color) -> some View {
        let h = ChatTheme.s(18)
        return HStack(spacing: 4) {
            ZStack(alignment: .trailing) {
                Text(text)
                    .font(.system(size: ChatTheme.s(13)))
                    .lineLimit(1).fixedSize()
                    .id(store.currentGroup ?? "-")
                    .transition(.asymmetric(insertion: .offset(y: direction * h).combined(with: .opacity),
                                            removal: .offset(y: -direction * h).combined(with: .opacity)))
            }
            .frame(height: h).clipped()
            Image(systemName: "chevron.down").font(.system(size: ChatTheme.s(9), weight: .medium))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 6).padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    /// A scroll over the name: the next group (down) or the one before (up), round and round.
    private func step(_ by: Int) {
        let ids = store.groups.map(\.id)
        guard ids.count > 1 || (ids.count == 1 && store.currentGroup == nil) else { return }
        let i = store.currentGroup.flatMap { ids.firstIndex(of: $0) }
        let next = i.map { ($0 + by + ids.count) % ids.count } ?? (by > 0 ? 0 : ids.count - 1)
        direction = by > 0 ? 1 : -1
        withAnimation(.spring(response: 0.34, dampingFraction: 0.85)) { store.currentGroup = ids[next] }
    }

    /// The groups alone, under the name.
    private func showGroups() {
        guard let view = anchor.view else { return }
        let menu = NSMenu()
        for g in store.groups {
            let item = GroupMenuAction.item(g.name) { [store] in
                withAnimation(.spring(response: 0.34, dampingFraction: 0.85)) { store.currentGroup = g.id }
            }
            item.state = g.id == store.currentGroup ? .on : .off
            if let c = g.color.flatMap(TabColor.init(rawValue:)) { item.image = c.swatch }
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY + 4 : -4), in: view)
    }

    @ViewBuilder
    private func settings(_ current: ChatGroup?) -> some View {
        Button("New Group…") {
            let g = store.addGroup()
            store.currentGroup = g
            naming = g
        }
        if let current {
            Button("Rename “\(current.name)”…") { naming = current.id }
            Picker("Color", selection: Binding(get: { store.groupColor(current.id) },
                                               set: { store.setGroupColor($0, for: current.id) })) {
                Text("None").tag(TabColor?.none)
                Divider()
                ForEach(TabColor.allCases) { c in
                    Label { Text(c.title) } icon: { Image(nsImage: c.swatch) }.tag(Optional(c))
                }
            }
            Divider()
            Button("Remove Group") { withAnimation(.easeOut(duration: 0.15)) { store.deleteGroup(current.id) } }
        }
        if store.currentGroup != nil, store.pins.contains(where: { $0.group == nil }) {
            Divider()
            Button("Chats Without a Group") { store.currentGroup = nil }
        }
    }

    private func commit(_ id: String) {
        guard naming == id else { return }
        store.renameGroup(id, to: name)
        naming = nil
    }
}

private struct PinnedTab: View {
    @Environment(\.chatAccent) private var accent
    var chatID = ""
    let title: String
    let selected: Bool
    /// Pinned (a faint fill); the open chat that isn't has none.
    let pinned: Bool
    /// The colour the user gave this tab.
    var tint: TabColor? = nil
    var highlight: Namespace.ID? = nil
    let running: Bool
    /// The answer's progress (its task list) while it runs; nil: no list, a strip goes back and forth.
    var progress: Double? = nil
    let unseen: Bool
    let waiting: Bool
    let unpin: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        HStack(spacing: 5) {
            if waiting { Image(systemName: "hand.raised.fill").font(.system(size: ChatTheme.s(9))).foregroundStyle(.orange) }
            else if running { ProgressView().controlSize(.mini).scaleEffect(0.8).frame(width: 12, height: 12) }
            else if unseen { DoneMark() }
            // One weight open or not: the open tab shows by its colour and fill, and keeps its width.
            Text(title).font(.system(size: ChatTheme.s(13))).lineLimit(1)
                .frame(maxWidth: ChatTheme.s(200), alignment: .leading)
                .foregroundStyle(selected || hovering ? .primary : .secondary)
        }
        .padding(.horizontal, 11) // no ×: right-click → Unpin
        .frame(height: ChatTheme.s(28))
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.ink.opacity(hovering && !selected ? 0.05 : 0)))
        .background {
            // The open tab's fill (its colour, if it has one), one shape that glides to whichever tab opens.
            if selected {
                let fill = RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint.map { $0.color.opacity(0.34) } ?? Color.ink.opacity(0.1))
                if let highlight { fill.matchedGeometryEffect(id: "open", in: highlight) } else { fill }
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(
            tint.map { $0.color.opacity(selected ? 0.9 : 0.28) } ?? Color.ink.opacity(pinned ? 0.14 : 0)))
        .overlay {
            // Clipped on its own: clipping the tab would cut the open tab's highlight as it glides in.
            if running {
                TabProgress(value: progress, tint: tint?.color ?? accent)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.25), value: running)
        .modifier(DoneGlow(on: unseen && !selected, key: "tab-" + chatID, radius: 8))
        .contentShape(Rectangle())
        .onPointerHover(clickable: true) { hovering = $0 }
        .help(title)
    }
}

/// A thin strip along the bottom of a working chat's tab: filled as far as its task list is, or a short piece
/// gliding across while there's no list.
private struct TabProgress: View {
    let value: Double?
    let tint: Color

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Rectangle().fill(tint.opacity(0.15))
                if let value {
                    Rectangle().fill(tint.opacity(0.9)).frame(width: max(4, w * value))
                        .animation(.spring(response: 0.5, dampingFraction: 0.9), value: value)
                } else {
                    // Core Animation glides it (a SwiftUI repeating animation re-laid out the island every frame).
                    SweepStrip(color: NSColor(tint)).frame(width: w)
                }
            }
        }
        .frame(height: 2)
        .allowsHitTesting(false)
    }
}

// MARK: - Conversation

/// One chat's messages in a hosting view of their own. Kept chats sit hidden behind the open one: in one
/// SwiftUI tree, switching laid them all out again (most of what a switch cost).
private struct HostedTranscript: NSViewRepresentable {
    let store: ChatStore
    let chatID: String
    let sendToken: Int
    let shown: Bool
    /// Its tab is the one on screen.
    let active: Bool
    /// Where the chat comes from when it's opened: -1 from the left, 1 from the right, 0 just fades.
    var from: CGFloat = 0
    let openPicture: @MainActor (URL) -> Void
    @Environment(\.chatAccent) private var accent
    @Environment(\.colorScheme) private var scheme

    final class Coordinator {
        var openPicture: @MainActor (URL) -> Void = { _ in }
        var token: Int?
        var accent: Color?
        var scheme: ColorScheme?
        var shown: Bool?
        var hides = 0
        let pace = ChatPace()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSHostingView<AnyView> {
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        host.sizingOptions = []
        update(host, context.coordinator)
        return host
    }

    func updateNSView(_ host: NSHostingView<AnyView>, context: Context) {
        update(host, context.coordinator)
    }

    private func update(_ host: NSHostingView<AnyView>, _ c: Coordinator) {
        c.openPicture = openPicture
        if c.pace.behind == (shown && active) { c.pace.behind = !(shown && active) }
        // A new root only when what it shows changes; the rest it reads from the store itself.
        // A hidden chat keeps its own token: showing it again mustn't count as a send (that scrolls to the end).
        let token = shown || c.token == nil ? sendToken : c.token!
        if c.token != token || c.accent != accent || c.scheme != scheme {
            c.token = token; c.accent = accent; c.scheme = scheme
            host.rootView = AnyView(ChatTranscript(store: store, chatID: chatID, sendToken: token, pace: c.pace)
                .environment(\.chatAccent, accent)
                .environment(\.colorScheme, scheme)
                .environment(\.chatOpenPicture) { [weak c] url in c?.openPicture(url) })
        }
        let was = c.shown
        c.shown = shown
        guard was != shown else { return }
        host.wantsLayer = true
        let k = 1 / max(AppSettings.shared.animationSpeed, 0.1)
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        c.hides += 1
        if shown {
            host.isHidden = false
            guard was != nil, let layer = host.layer else { return }
            // Opened: fades in, sliding the short way from the side of its tab.
            layer.removeAnimation(forKey: "hide")
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0; fade.toValue = 1
            fade.duration = 0.2 * k
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(fade, forKey: "show")
            if from != 0, !still {
                let slide = CASpringAnimation(perceptualDuration: 0.34 * k, bounce: 0.08)
                slide.keyPath = "transform.translation.x"
                slide.fromValue = from * 18; slide.toValue = 0
                slide.duration = slide.settlingDuration
                layer.add(slide, forKey: "slide")
            }
        } else if was == nil {
            host.isHidden = true
        } else if let layer = host.layer {
            // Closed: fades out under the one opening, then hides.
            let generation = c.hides
            layer.removeAnimation(forKey: "show"); layer.removeAnimation(forKey: "slide")
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak host, weak c] in
                guard let host, let c, c.hides == generation, c.shown == false else { return }
                host.isHidden = true
                host.layer?.removeAnimation(forKey: "hide")
            }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1; fade.toValue = 0
            fade.duration = 0.14 * k
            fade.fillMode = .forwards; fade.isRemovedOnCompletion = false
            layer.add(fade, forKey: "hide")
            CATransaction.commit()
        } else {
            host.isHidden = true
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSHostingView<AnyView>, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 600, height: 400))
    }
}

struct ChatConversation: View {
    @Bindable var store: ChatStore
    let model: IslandViewModel
    var active = true
    @ViewState private var sendToken = 0
    @ViewState private var dropTargeted = false
    /// The message box may take up to 60% of the chat's height.
    @ViewState private var composerRoom: CGFloat = .infinity
    /// Chats opened lately, newest first: they stay built (hidden), so switching back is instant.
    @ViewState private var recent: [String] = []
    /// The same chats in a fixed order: reordering them on every switch made SwiftUI lay them all out again.
    @ViewState private var kept: [String] = []
    /// The side the open chat came in from.
    @ViewState private var from: CGFloat = 0
    private static let keptChats = ProcessInfo.processInfo.environment["AIISLAND_KEEP_CHATS"].flatMap { Int($0) } ?? 4

    var body: some View {
        VStack(spacing: 0) {
            let id = store.selectedID ?? ""
            ZStack {
                ForEach(kept.contains(id) ? kept : kept + [id], id: \.self) { chat in
                    let shown = chat == id
                    // Each in its own host: switching only shows one and hides another, nothing is laid out again.
                    HostedTranscript(store: store, chatID: chat, sendToken: sendToken, shown: shown, active: active, from: from,
                                     openPicture: { url in
                                         model.viewedGallery = store.pictures(in: chat)
                                         withAnimation(.easeOut(duration: 0.15)) { model.viewedImage = url }
                                     })
                        .zIndex(shown ? 1 : 0)
                }
            }
            .onChange(of: id, initial: true) { old, id in
                // The way the tabs go: a chat to the right of the last one comes in from the right.
                let order = store.visiblePins.map(\.id)
                if let a = order.firstIndex(of: old), let b = order.firstIndex(of: id), a != b { from = b > a ? 1 : -1 }
                else { from = old.isEmpty || old == id ? 0 : (order.contains(id) ? 1 : -1) }
                recent = Array(([id] + recent.filter { old in old != id && store.threads.contains { $0.id == old } }).prefix(Self.keptChats))
                kept = kept.filter(recent.contains) + recent.filter { !kept.contains($0) }
            }
            ContextWarning(store: store, chatID: id)
            let waiting = store.approvals.filter { $0.threadID == id }
            if let first = waiting.first {
                ApprovalCard(approval: first, more: waiting.count - 1, model: model) { store.answer(first, $0, values: $1) }
                    .id(first.id)
            }
            if store.isLockedElsewhere(id) {
                LockedElsewhereBar { store.openInClaudeApp(id) }
            } else {
                ChatComposer(store: store, model: model, active: active, room: composerRoom) { sendToken += 1 }
            }
        }
        .onGeometryChange(for: CGFloat.self) { max(ComposerGrip.standard, ($0.size.height * 0.6 / 20).rounded(.down) * 20) } action: { composerRoom = $0 }
        // Files and pictures dropped anywhere on the chat go into the message.
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted) { providers in
            guard !store.isLockedElsewhere(store.selectedID ?? "") else { return false }
            Self.receive(providers)
            return true
        }
        .overlay {
            if dropTargeted, !store.isLockedElsewhere(store.selectedID ?? "") {
                DropHint().transition(.opacity).allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.12), value: dropTargeted)
    }

    /// Files dropped on a chat in the list or its tab: open it, then they go into its message box.
    static func dropFiles(_ providers: [NSItemProvider], on chat: String, store: ChatStore) {
        Task {
            if store.selectedID != chat { await store.open(chat) }
            try? await Task.sleep(for: .milliseconds(150)) // its message box takes over first
            receive(providers)
        }
    }

    /// File URLs as they are; pictures without a file (from a browser, a screenshot) are saved first.
    static func receive(_ providers: [NSItemProvider]) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, url.isFileURL else { return }
                    Task { @MainActor in NotificationCenter.default.post(name: .aiislandAttachPicture, object: url) }
                }
            } else if provider.canLoadObject(ofClass: NSImage.self) {
                _ = provider.loadObject(ofClass: NSImage.self) { image, _ in
                    guard let image = image as? NSImage else { return }
                    let box = UncheckedImage(image: image)
                    Task { @MainActor in
                        if let url = ComposerTextView.saveTemporary(box.image) {
                            NotificationCenter.default.post(name: .aiislandAttachPicture, object: url)
                        }
                    }
                }
            }
        }
    }
}

private struct UncheckedImage: @unchecked Sendable { let image: NSImage }

/// Over the chat while files are dragged onto it.
private struct DropHint: View {
    @Environment(\.chatAccent) private var accent

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(ChatTheme.background.opacity(0.82))
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(accent, style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
            VStack(spacing: 8) {
                Image(systemName: "paperclip").font(.system(size: ChatTheme.s(22), weight: .light)).foregroundStyle(accent)
                Text("Drop to attach").font(.system(size: ChatTheme.s(14), weight: .medium))
                Text("Pictures are attached, other files are added by path").font(.system(size: ChatTheme.s(12))).foregroundStyle(.secondary)
            }
        }
        .padding(10)
    }
}

/// In place of the composer for a chat that's open in the Claude app without Remote Control.
private struct LockedElsewhereBar: View {
    let open: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "antenna.radiowaves.left.and.right.slash").font(.system(size: ChatTheme.s(14))).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("This chat is open in the Claude app").font(.system(size: ChatTheme.s(12.5), weight: .medium))
                Text("Turn on Remote Control for it there to write from here.")
                    .font(.system(size: ChatTheme.s(11.5))).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Open in Claude app", action: open).buttonStyle(SoftButtonStyle()).font(.system(size: ChatTheme.s(12)))
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.ink.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.ink.opacity(0.08)))
        .padding(.horizontal, 20).padding(.bottom, 14).padding(.top, 6)
    }
}

/// "Edited 2 files +10 −3 ›": click for the files, click a file for its diff.
struct FileChangeCard: View {
    let entry: ChatEntry
    @ViewState private var open = false
    @ViewState private var hovering = false
    @ViewState private var expanded: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Text(title).lineLimit(1).truncationMode(.middle)
                    let total = entry.files.reduce((0, 0)) { ($0.0 + $1.added, $0.1 + $1.removed) }
                    DiffCounts(added: total.0, removed: total.1)
                    Image(systemName: "chevron.right").font(.system(size: ChatTheme.s(8), weight: .bold))
                        .rotationEffect(.degrees(open ? 90 : 0)).opacity(hovering || open ? 0.9 : 0.4)
                    if !entry.finished { ProgressView().controlSize(.mini) }
                    else if entry.failed { Image(systemName: "xmark").font(.system(size: ChatTheme.s(9), weight: .bold)).foregroundStyle(.red.opacity(0.85)) }
                }
                .font(ChatTheme.prose(serif: false, size: ChatTheme.stepSize)).foregroundStyle(hovering ? .primary : .secondary)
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
                if file.id != entry.files.first?.id { Divider().overlay(Color.ink.opacity(0.05)) }
                FileRow(file: file, open: expanded.contains(file.id)) {
                    withAnimation(.easeOut(duration: 0.15)) {
                        if expanded.contains(file.id) { expanded.remove(file.id) } else { expanded.insert(file.id) }
                    }
                }
                if expanded.contains(file.id) { DiffView(diff: file.diff, kind: file.kind, path: file.path) }
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.ink.opacity(0.05)))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    /// A file's line: name, folder, + / −, open; a click shows its diff.
    struct FileRow: View {
        let file: ChatFileChange
        let open: Bool
        let toggle: () -> Void

        var body: some View {
                Button(action: toggle) {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right").font(.system(size: ChatTheme.s(8), weight: .bold)).foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 14)
                        Text(file.name).font(.system(size: ChatTheme.s(12), weight: .medium))
                        if file.kind != .update {
                            Text(file.kind == .add ? "new" : "deleted").font(.system(size: ChatTheme.s(9.5), weight: .semibold))
                                .foregroundStyle(file.kind == .add ? .green : .red)
                        }
                        Text(FileChangeCard.folder(of: file.path)).font(.system(size: ChatTheme.s(10.5))).foregroundStyle(.tertiary)
                            .lineLimit(1).truncationMode(.head)
                        Spacer()
                        DiffCounts(added: file.added, removed: file.removed)
                        if file.kind != .delete {
                            Button { LinkOpener.leave(for: URL(fileURLWithPath: file.path)) } label: {
                                Image(systemName: "arrow.up.forward.square").font(.system(size: ChatTheme.s(11)))
                            }
                            .buttonStyle(SoftButtonStyle(radius: 5, horizontal: 4, vertical: 2)).help("Open \(file.name)")
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(FileRowStyle())
        }
    }

    static func folder(of path: String) -> String {
        ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
    }
}

private struct FileRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Row(label: configuration.label) }

    private struct Row: View {
        let label: ButtonStyleConfiguration.Label
        @ViewState private var hovering = false
        var body: some View {
            label.padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color.ink.opacity(hovering ? 0.05 : 0))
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
        .font(.system(size: ChatTheme.s(10.5), weight: .medium, design: .monospaced))
    }
}

/// A file's diff as the Claude app shows it: old and new line numbers, + / − lines on green and red, the code
/// coloured by its language, and "⋯" between the parts that changed. An added or deleted file shows its whole content.
private struct DiffView: View {
    let diff: String
    let kind: ChatFileChange.Kind
    var path = ""
    /// The box's width (lines are coloured edge to edge) and the diff's height (up to 360, then it scrolls).
    @ViewState private var boxWidth: CGFloat = 0
    @ViewState private var contentHeight: CGFloat = 0

    private struct Line: Identifiable {
        enum Kind { case context, added, removed, gap }
        let id: Int
        let kind: Kind
        let old: Int?
        let new: Int?
        let text: String
    }

    var body: some View {
        let lines = Self.parse(diff, kind: kind)
        let digits = max(2, String(lines.compactMap { max($0.old ?? 0, $0.new ?? 0) }.max() ?? 0).count)
        let numberWidth = CGFloat(digits) * ChatTheme.s(6.8) + 8
        let language = (path as NSString).pathExtension
        SideScroll(axes: contentHeight > 360 ? [.horizontal, .vertical] : .horizontal, height: min(max(contentHeight, 1), 360), inset: 8) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(lines) { line in
                    if line.kind == .gap {
                        Text("⋯").font(.system(size: ChatTheme.s(11))).foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, numberWidth * 2 + 14).padding(.vertical, 2)
                            .background(Color.ink.opacity(0.03))
                    } else {
                        HStack(spacing: 0) {
                            number(line.old, numberWidth)
                            number(line.new, numberWidth)
                            Text(line.kind == .added ? "+" : line.kind == .removed ? "−" : " ")
                                .foregroundStyle(line.kind == .added ? Color.green : line.kind == .removed ? Color.red : Color.clear)
                                .frame(width: 14)
                            Text(line.text.isEmpty ? " " : CodeHighlighter.highlight(line.text, language: language))
                                .foregroundStyle(Color.primary.opacity(line.kind == .context ? 0.7 : 0.95))
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.trailing, 12)
                        }
                        .font(.system(size: ChatTheme.s(11), design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(line.kind == .added ? Color.green.opacity(0.11) : line.kind == .removed ? Color.red.opacity(0.11) : .clear)
                    }
                }
            }
            .padding(.vertical, 4)
            .frame(minWidth: boxWidth, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { boxWidth = $0 }
        .background(Color.adaptive(dark: .black.withAlphaComponent(0.25), light: .black.withAlphaComponent(0.035)))
    }

    private func number(_ n: Int?, _ width: CGFloat) -> some View {
        Text(n.map(String.init) ?? "").foregroundStyle(.tertiary).frame(width: width, alignment: .trailing).padding(.trailing, 4)
    }

    private static func parse(_ diff: String, kind: ChatFileChange.Kind) -> [Line] {
        let raw = diff.split(separator: "\n", omittingEmptySubsequences: false).prefix(800)
        var out: [Line] = []
        guard diff.contains("@@") else {
            for (i, l) in raw.enumerated() {
                out.append(Line(id: i, kind: kind == .delete ? .removed : .added, old: kind == .delete ? i + 1 : nil,
                                new: kind == .delete ? nil : i + 1, text: String(l)))
            }
            return out
        }
        var old = 0, new = 0
        for l in raw {
            if l.hasPrefix("@@") {
                // "@@ -12,5 +12,7 @@"
                let nums = l.split(separator: " ").dropFirst().prefix(2)
                    .map { Int($0.dropFirst().split(separator: ",").first ?? "") ?? 1 }
                if nums.count == 2 {
                    if !out.isEmpty { out.append(Line(id: out.count, kind: .gap, old: nil, new: nil, text: "")) }
                    old = nums[0]; new = nums[1]
                }
            } else if l.hasPrefix("+++") || l.hasPrefix("---") || l.hasPrefix("\\") || l.hasPrefix("diff ") || l.hasPrefix("index ") {
                continue
            } else if l.hasPrefix("+") {
                out.append(Line(id: out.count, kind: .added, old: nil, new: new, text: String(l.dropFirst()))); new += 1
            } else if l.hasPrefix("-") {
                out.append(Line(id: out.count, kind: .removed, old: old, new: nil, text: String(l.dropFirst()))); old += 1
            } else {
                out.append(Line(id: out.count, kind: .context, old: old, new: new, text: String(l.dropFirst()))); old += 1; new += 1
            }
        }
        // A trailing empty line from the final newline.
        if let last = out.last, last.kind == .context, last.text.isEmpty { out.removeLast() }
        return out
    }
}

/// Every file a turn changed, at the end of its answer, as in the Claude app: "3 files changed +40 −12",
/// each file with its whole diff for the turn.
struct TurnChangesCard: View {
    let files: [ChatFileChange]
    @ViewState private var expanded: Set<String> = []

    init(files: [ChatFileChange], open: Bool = false) {
        self.files = files
        _expanded = State(initialValue: open ? Set(files.map(\.id)) : [])
    }

    var body: some View {
        let total = files.reduce((0, 0)) { ($0.0 + $1.added, $0.1 + $1.removed) }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "doc.on.doc").font(.system(size: ChatTheme.s(11), weight: .medium)).foregroundStyle(.secondary)
                Text(files.count == 1 ? "1 file changed" : "\(files.count) files changed")
                    .font(.system(size: ChatTheme.s(12.5), weight: .medium))
                DiffCounts(added: total.0, removed: total.1)
                Spacer()
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            ForEach(files) { file in
                Divider().overlay(Color.ink.opacity(0.05))
                FileChangeCard.FileRow(file: file, open: expanded.contains(file.id)) {
                    withAnimation(.easeOut(duration: 0.15)) {
                        if expanded.contains(file.id) { expanded.remove(file.id) } else { expanded.insert(file.id) }
                    }
                }
                if expanded.contains(file.id) { DiffView(diff: file.diff, kind: file.kind, path: file.path) }
            }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.ink.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.ink.opacity(0.09)))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// One entry per file, in the order first changed: its diffs one after another (a new file's content as added lines).
    static func merge(_ changes: [ChatFileChange]) -> [ChatFileChange] {
        var order: [String] = []
        var byPath: [String: [ChatFileChange]] = [:]
        for c in changes {
            if byPath[c.path] == nil { order.append(c.path) }
            byPath[c.path, default: []].append(c)
        }
        return order.map { path in
            let list = byPath[path]!
            if list.count == 1 { return list[0] }
            let diff = list.map { c -> String in
                if c.diff.contains("@@") || c.diff.isEmpty { return c.diff }
                let lines = c.diff.split(separator: "\n", omittingEmptySubsequences: false)
                let sign = c.kind == .delete ? "-" : "+"
                return "@@ -\(c.kind == .delete ? "1,\(lines.count)" : "0,0") +\(c.kind == .delete ? "0,0" : "1,\(lines.count)") @@\n"
                    + lines.map { sign + $0 }.joined(separator: "\n")
            }.joined(separator: "\n")
            let kind: ChatFileChange.Kind = list.first!.kind == .add ? .add : list.last!.kind == .delete ? .delete : .update
            return ChatFileChange(path: path, kind: kind, diff: diff)
        }
    }
}

struct CodeBlock: View {
    let text: String
    var language = ""
    @ViewState private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !language.isEmpty {
                HStack {
                    Text(language).font(.system(size: ChatTheme.s(11))).foregroundStyle(.secondary)
                    Spacer()
                    CopyButton(text: text).opacity(hovering ? 1 : 0.5)
                }
                .padding(.leading, 12).padding(.trailing, 5).padding(.vertical, 3)
                .background(Color.ink.opacity(0.04))
            }
            SideScroll(inset: 8) {
                Text(CodeHighlighter.highlight(text, language: language))
                    .font(.system(size: ChatTheme.s(12.5), design: .monospaced)).lineSpacing(3)
                    .padding(.horizontal, 12).padding(.vertical, 10).padding(.trailing, language.isEmpty ? 24 : 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surface(0.075))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.ink.opacity(0.1)))
        .overlay(alignment: .topTrailing) {
            if language.isEmpty {
                CopyButton(text: text)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.surface(0.16)))
                    .padding(5).opacity(hovering ? 1 : 0)
            }
        }
        .onPointerHover { hovering = $0 }
    }
}

// MARK: - Account, limits, tokens

/// Bottom of the sidebar: the ChatGPT account Codex uses; click for limits and sign-out.
private struct AccountFooter: View {
    @Bindable var store: ChatStore

    var body: some View {
        VStack(spacing: 0) {
            Color.ink.opacity(0.1).frame(height: 1)
            Group {
                if let account = store.account {
                    Menu {
                        if let email = account.email { Text(email) }
                        ForEach(store.limits) { limit in
                            Text("\(limit.label) limit: \(limit.leftPercent)% left"
                                 + (limit.resetsAt.map { " · resets \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""))
                        }
                        Button("See all limits…") { store.showingLimits = true }
                        Button("Refresh limits") { Task { await store.refreshAccount() } }
                        if store.info.canSignOut {
                            Divider()
                            Button("Sign out of \(store.info.name)", role: .destructive) { Task { await store.signOut() } }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Text(String(name(account).prefix(1)).uppercased()).font(.system(size: ChatTheme.s(10), weight: .semibold))
                                .foregroundStyle(Color.ink)
                                .frame(width: 21, height: 21)
                                .background(Circle().fill(Color(red: 0.27, green: 0.6, blue: 0.5)))
                            Text(name(account)).font(.system(size: ChatTheme.s(13))).foregroundStyle(.primary).lineLimit(1).truncationMode(.tail)
                            Text("· \(account.plan)").font(.system(size: ChatTheme.s(11.5))).foregroundStyle(.secondary).fixedSize()
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.down").font(.system(size: ChatTheme.s(9), weight: .semibold)).foregroundStyle(.secondary)
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(SoftButtonStyle(radius: 8, horizontal: 8, vertical: 6))
                    .menuIndicator(.hidden)
                } else if store.signingIn {
                    Label("Finish signing in in your browser…", systemImage: "safari").font(.system(size: ChatTheme.s(11))).foregroundStyle(.secondary)
                        .padding(8)
                } else if store.isConnected {
                    Button { Task { await store.signIn() } } label: {
                        SidebarLabel(title: "Sign in with \(store.info.accountName)", symbol: "person.crop.circle.badge.plus")
                    }
                    .buttonStyle(SoftButtonStyle(radius: 8, horizontal: 8, vertical: 7))
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 5)
        }
    }

    private func name(_ account: ChatAccount) -> String {
        account.email?.split(separator: "@").first.map(String.init) ?? store.info.accountName
    }
}

/// "See all limits": every usage window with how much is used and when it resets, paid credits,
/// and the free limit resets the account has (with a way to use one).
private struct LimitsSheet: View {
    @Bindable var store: ChatStore
    @ViewState private var confirming: ChatResetCredit.ID??
    @ViewState private var working = false
    @ViewState private var message: String?

    var body: some View {
        ZStack {
            Color.black.opacity(0.45).contentShape(Rectangle()).onTapGesture(perform: close)
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Usage limits").font(.system(size: ChatTheme.s(15), weight: .semibold))
                    if let plan = store.account?.plan { Text(plan).font(.system(size: ChatTheme.s(12))).foregroundStyle(.secondary) }
                    Spacer()
                    Button { Task { await store.refreshAccount() } } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(SoftButtonStyle()).help("Refresh")
                    Button(action: close) { Image(systemName: "xmark") }.buttonStyle(SoftButtonStyle()).help("Close (Esc)")
                }
                if store.limitGroups.isEmpty {
                    Text("No limits reported yet.").foregroundStyle(.secondary)
                }
                ForEach(store.limitGroups) { group in
                    VStack(alignment: .leading, spacing: 12) {
                        // "Reached" only while a window is still full: one whose reset time passed starts over.
                        let full = group.reached && group.limits.contains { $0.used >= 100 }
                        if store.limitGroups.count > 1 || full {
                            HStack {
                                Text(group.name).font(.system(size: ChatTheme.s(12.5), weight: .medium))
                                if full { Text("Limit reached").font(.system(size: ChatTheme.s(11))).foregroundStyle(.orange) }
                            }
                        }
                        ForEach(group.limits) { LimitBar(limit: $0) }
                    }
                }
                if let balance = store.creditBalance {
                    HStack { Text("Credits").foregroundStyle(.secondary); Spacer(); Text(balance) }.font(.system(size: ChatTheme.s(12.5)))
                }
                resets
                if let updated = store.limitsUpdated {
                    Text("Updated \(updated.formatted(date: .omitted, time: .shortened))")
                        .font(.system(size: ChatTheme.s(10.5))).foregroundStyle(.tertiary)
                }
            }
            .padding(18)
            .frame(width: 380)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.surface(0.15)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.ink.opacity(0.12)))
            .shadow(color: .black.opacity(0.5), radius: 20, y: 8)
        }
        .onExitCommand(perform: close)
        .task { await store.refreshAccount() }
    }

    @ViewBuilder private var resets: some View {
        if store.resetCreditCount > 0 || message != nil {
            VStack(alignment: .leading, spacing: 8) {
                Color.ink.opacity(0.08).frame(height: 1)
                Text(store.resetCreditCount == 1 ? "1 free limit reset" : "\(store.resetCreditCount) free limit resets")
                    .font(.system(size: ChatTheme.s(12.5), weight: .medium))
                let rows: [ChatResetCredit?] = store.resetCredits.isEmpty ? (store.resetCreditCount > 0 ? [nil] : []) : store.resetCredits
                ForEach(Array(rows.enumerated()), id: \.offset) { _, credit in
                    resetRow(credit)
                }
                if let message { Text(message).font(.system(size: ChatTheme.s(11.5))).foregroundStyle(.secondary) }
            }
        }
    }

    private func resetRow(_ credit: ChatResetCredit?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(credit?.title ?? "Limit reset").font(.system(size: ChatTheme.s(12)))
                    if let expires = credit?.expiresAt {
                        Text("Expires \(expires.formatted(date: .abbreviated, time: .omitted))")
                            .font(.system(size: ChatTheme.s(10.5))).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if confirming != credit?.id {
                    Button("Reset now") { confirming = credit?.id; message = nil }
                        .buttonStyle(SoftButtonStyle(base: 0.08)).font(.system(size: ChatTheme.s(12))).disabled(working)
                }
            }
            if confirming == credit?.id {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Use this reset now? Your limits go back to 0% used. It can't be undone.")
                        .font(.system(size: ChatTheme.s(11.5))).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button(working ? "Resetting…" : "Use reset") {
                            working = true
                            Task {
                                message = await store.useResetCredit(credit)
                                working = false
                                confirming = .none
                            }
                        }
                        .buttonStyle(SoftButtonStyle(base: 0.14, selected: true)).disabled(working)
                        Button("Cancel") { confirming = .none }.buttonStyle(SoftButtonStyle()).disabled(working)
                    }
                    .font(.system(size: ChatTheme.s(12)))
                }
            }
        }
    }

    private func close() { store.showingLimits = false }
}

/// One usage window: a bar, % used, and when it resets.
private struct LimitBar: View {
    @Environment(\.chatAccent) private var accent
    let limit: ChatLimit

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(limit.title).font(.system(size: ChatTheme.s(12.5)))
                Spacer()
                Text("\(Int(limit.used.rounded()))% used").font(.system(size: ChatTheme.s(12))).monospacedDigit()
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.ink.opacity(0.1))
                    Capsule().fill(ChatTheme.usageColor(limit.used / 100))
                        .frame(width: max(4, g.size.width * min(1, limit.used / 100)))
                }
            }
            .frame(height: 6)
            if let resets = limit.resetsAt {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text("Resets \(Self.until(resets, now: context.date)) · \(resets.formatted(date: .abbreviated, time: .shortened))")
                        .font(.system(size: ChatTheme.s(10.5))).foregroundStyle(.secondary)
                }
            }
        }
    }

    static func until(_ date: Date, now: Date) -> String {
        let minutes = max(0, Int(date.timeIntervalSince(now) / 60))
        if minutes < 1 { return "now" }
        let d = minutes / 1440, h = minutes % 1440 / 60, m = minutes % 60
        return "in " + (d > 0 ? "\(d) d \(h) h" : h > 0 ? "\(h) h \(m) min" : "\(m) min")
    }
}


// MARK: - Finished, not looked at yet

/// The mark on a chat that finished while another was open: a check in the AI's colour.
private struct DoneMark: View {
    @Environment(\.chatAccent) private var accent

    var body: some View {
        Image(systemName: "checkmark").font(.system(size: ChatTheme.s(7.5), weight: .heavy)).foregroundStyle(.white)
            .frame(width: ChatTheme.s(13), height: ChatTheme.s(13))
            .background(Circle().fill(accent))
            .transition(.scale(scale: 0.3).combined(with: .opacity))
    }
}

/// Lights a chat's tab or row when it finishes while you're elsewhere: a band of light sweeps across it
/// twice and it pops a little, then it keeps a soft glow in the AI's colour until the chat is opened.
/// The sweep plays once per finish (not again when the row scrolls back into view).
private struct DoneGlow: ViewModifier {
    @Environment(\.chatAccent) private var accent
    let on: Bool
    let key: String
    let radius: CGFloat
    /// Where the band of light is: -1 past the left edge, 1 past the right.
    @ViewState private var sweep: CGFloat = -1
    @ViewState private var pop = false
    /// Which tabs/rows already showed this finish.
    @MainActor private static var played: Set<String> = []

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            // The fade only on the fill and the outline: on the whole view it would also rush the sweep.
            .background(shape.fill(accent.opacity(on ? 0.12 : 0)).animation(.easeOut(duration: 0.25), value: on))
            .overlay(shape.strokeBorder(accent.opacity(on ? (pop ? 0.95 : 0.5) : 0), lineWidth: 1).animation(.easeOut(duration: 0.25), value: on))
            .overlay {
                // A soft band of light, waiting past the left edge; each sweep runs it across twice.
                // Always there (not inserted when it starts): an inserted band would jump straight to its end.
                // (An offset, not visualEffect: a value captured there isn't animated.)
                GeometryReader { geo in
                    LinearGradient(stops: [.init(color: .clear, location: 0.3), .init(color: accent.opacity(0.5), location: 0.44),
                                           .init(color: .white.opacity(0.45), location: 0.5), .init(color: accent.opacity(0.5), location: 0.56),
                                           .init(color: .clear, location: 0.7)], startPoint: .leading, endPoint: .trailing)
                        .offset(x: sweep * geo.size.width)
                }
                .clipShape(shape)
                .allowsHitTesting(false)
            }
            .scaleEffect(pop ? 1.035 : 1)
            .onAppear { if on { play() } }
            .onChange(of: on) { if on { play() } else { Self.played.remove(key) } }
    }

    /// Runs the band across `left` more times.
    private func pass(_ left: Int) {
        guard left > 0 else { return }
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { sweep = -1 }
        withAnimation(.easeInOut(duration: 0.8)) { sweep = 1 } completion: { pass(left - 1) }
    }

    private func play() {
        guard !Self.played.contains(key) else { return }
        Self.played.insert(key)
        pass(2)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.5)) { pop = true }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(260))
            withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) { pop = false }
        }
    }
}

/// Under a chat whose context is nearly full (Settings → Chats): how full, and Compact.
private struct ContextWarning: View {
    let store: ChatStore
    let chatID: String
    @ViewState private var compacting: String?

    var body: some View {
        let settings = AppSettings.shared
        let fraction: Double = {
            guard let u = store.tokenUsage[chatID], let w = u.contextWindow, w > 0 else { return 0 }
            return min(1, Double(u.lastTokens) / Double(w))
        }()
        let shown = settings.contextWarning && !chatID.isEmpty && fraction * 100 >= settings.contextWarningLevel
        Group {
            if shown {
                let busy = compacting == chatID || store.isRunning(chatID)
                HStack(spacing: 9) {
                    Image(systemName: "exclamationmark.circle").font(.system(size: ChatTheme.s(12), weight: .medium))
                        .foregroundStyle(fraction >= 0.95 ? Color.red : Color.orange)
                    Text("Context \(Int((fraction * 100).rounded()))% full").font(.system(size: ChatTheme.s(12), weight: .medium))
                    ProgressView(value: fraction).progressViewStyle(.linear).tint(fraction >= 0.95 ? .red : .orange)
                        .frame(width: ChatTheme.s(80)).controlSize(.small)
                    Text("Compact to keep going without losing the thread.").font(.system(size: ChatTheme.s(11.5)))
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 6)
                    Button {
                        compacting = chatID
                        Task { await store.compact(chatID); compacting = nil }
                    } label: {
                        if compacting == chatID { ProgressView().controlSize(.mini).frame(width: 52) }
                        else { Text("Compact").font(.system(size: ChatTheme.s(12), weight: .medium)) }
                    }
                    .buttonStyle(PillButtonStyle(prominent: true))
                    .disabled(busy)
                    .help(busy ? "After the answer is done" : "Summarise the chat so far, so it can go on with room to spare")
                }
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.orange.opacity(0.08)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.orange.opacity(0.22)))
                .frame(maxWidth: ChatTheme.column + 40)
                .padding(.horizontal, 20).padding(.bottom, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: shown)
    }
}

/// Where the group menu pops up from; also catches scrolls over the group's name.
final class GroupAnchorHolder { weak var view: NSView? }

private struct GroupButtonAnchor: NSViewRepresentable {
    let holder: GroupAnchorHolder
    let scroll: (Int) -> Void

    func makeNSView(context: Context) -> AnchorView {
        let v = AnchorView()
        holder.view = v
        return v
    }

    func updateNSView(_ v: AnchorView, context: Context) {
        holder.view = v
        v.scroll = scroll
    }

    final class AnchorView: NSView {
        var scroll: (Int) -> Void = { _ in }
        private var monitor: Any?
        private var gathered: CGFloat = 0
        private var lastStep = Date.distantPast

        override func hitTest(_ point: NSPoint) -> NSView? { nil } // clicks go to the SwiftUI label

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                let p = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.insetBy(dx: -4, dy: -4).contains(p) else { return event }
                self.handle(event)
                return nil
            }
        }

        private func handle(_ event: NSEvent) {
            guard event.momentumPhase.isEmpty else { return } // a flick's coast doesn't run through every group
            if event.phase == .began { gathered = 0 }
            let dy = event.scrollingDeltaY
            if !event.hasPreciseScrollingDeltas {
                // A wheel: each notch is a step.
                guard dy != 0, Date().timeIntervalSince(lastStep) > 0.12 else { return }
                lastStep = Date()
                scroll(dy < 0 ? 1 : -1)
                return
            }
            gathered += dy
            if abs(gathered) > 14, Date().timeIntervalSince(lastStep) > 0.28 {
                lastStep = Date()
                scroll(gathered < 0 ? 1 : -1)
                gathered = 0
            }
        }

    }
}

/// A menu item's action as a closure (the item keeps it alive).
final class GroupMenuAction: NSObject {
    private let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }

    static func item(_ title: String, _ run: @escaping () -> Void) -> NSMenuItem {
        let action = GroupMenuAction(run)
        let item = NSMenuItem(title: title, action: #selector(fire), keyEquivalent: "")
        item.target = action
        item.representedObject = action
        return item
    }
}

/// A short bright piece gliding across, over and over, run by Core Animation.
private struct SweepStrip: NSViewRepresentable {
    let color: NSColor
    func makeNSView(context: Context) -> SweepView { SweepView() }
    func updateNSView(_ view: SweepView, context: Context) { view.color = color }
}

private final class SweepView: NSView {
    private let piece = CAGradientLayer()
    var color: NSColor = .white {
        didSet { piece.colors = [color.withAlphaComponent(0).cgColor, color.withAlphaComponent(0.9).cgColor, color.withAlphaComponent(0).cgColor] }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        piece.startPoint = CGPoint(x: 0, y: 0.5)
        piece.endPoint = CGPoint(x: 1, y: 0.5)
        layer?.addSublayer(piece)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        piece.frame = CGRect(x: 0, y: 0, width: bounds.width * 0.4, height: bounds.height)
        CATransaction.commit()
        restart()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        restart()
    }

    private func restart() {
        piece.removeAnimation(forKey: "sweep")
        guard window != nil, bounds.width > 0 else { return }
        let move = CABasicAnimation(keyPath: "position.x")
        move.fromValue = -bounds.width * 0.2
        move.toValue = bounds.width * 1.2
        move.duration = 1.3
        move.repeatCount = .infinity
        move.isRemovedOnCompletion = false
        move.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 60, preferred: 30)
        piece.add(move, forKey: "sweep")
    }
}
