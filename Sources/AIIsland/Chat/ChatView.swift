import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The native Codex tab: chats in local project folders, run by Codex on this Mac.
struct ChatView: View {
    @Bindable var store: ChatStore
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
                ChatSidebar(store: store, model: model, hide: toggleSidebar)
                    .frame(width: 230)
                    .background(Color.surface(0.122))
                    .overlay(alignment: .trailing) { Color.ink.opacity(0.08).frame(width: 1) }
                    .transition(.move(edge: .leading))
            }
            VStack(spacing: 0) {
                header
                ChatConversation(store: store, model: model, active: active)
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
                LimitsSheet(store: store).transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: store.showingLimits)
        .onChange(of: store.selectedID) { if peeking { withAnimation(.easeOut(duration: 0.15)) { peeking = false } } } // picked a chat
        .clipped()
        .background(ChatTheme.background) // opaque, like a web page — nothing behind shows through
        .onReceive(NotificationCenter.default.publisher(for: .aiislandNewChat)) { _ in
            if active { store.startNewChat(model: model) }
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
            ChatTabs(store: store)
            if sidebarHidden {
                Button { store.startNewChat(model: model) } label: {
                    Image(systemName: "square.and.pencil").font(.system(size: ChatTheme.s(13))).frame(width: 18, height: 18)
                }
                .buttonStyle(SoftButtonStyle(horizontal: 5, vertical: 4)).help("New chat (⌘N)")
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
    @State private var query = ""
    @State private var searching = false
    @FocusState private var searchFocused: Bool

    private var filtered: [ChatThread] {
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
                    ForEach(ChatProject.group(filtered)) { project in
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

    static func group(_ threads: [ChatThread]) -> [ChatProject] {
        var byPath: [String: [ChatThread]] = [:]
        for t in threads { byPath[isScratchPath(t.cwd) ? scratchKey : t.cwd, default: []].append(t) }
        var projects = byPath.map { ChatProject(path: $0.key, threads: $0.value.sorted { $0.updatedAt > $1.updatedAt }) }
        projects.sort { ($0.threads.first?.updatedAt ?? .distantPast) > ($1.threads.first?.updatedAt ?? .distantPast) }
        let counts = Dictionary(grouping: projects, by: \.baseLabel).mapValues(\.count)
        for i in projects.indices where counts[projects[i].baseLabel, default: 0] > 1 { projects[i].disambiguate = true }
        return projects
    }
}

private struct ProjectSection: View {
    let project: ChatProject
    @Bindable var store: ChatStore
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
                        ThreadRow(thread: thread, selected: thread.id == store.selectedID, running: store.isWorking(thread.id),
                                  unseen: store.doneChats.contains(thread.id),
                                  waiting: store.approvals.contains { $0.threadID == thread.id })
                            .onTapGesture { Task { await store.open(thread.id) } }
                            .onDrag { store.startDragging(thread.id) } // onto the tabs above the chat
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
        newName = thread.title
        renaming = thread.id
        model.makeKey()
    }

    private func commitRename(_ thread: ChatThread) {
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
    @Environment(\.chatAccent) private var accent
    let thread: ChatThread
    let selected: Bool
    let running: Bool
    let unseen: Bool
    let waiting: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            // Long names fade out at the edge instead of ending in "…".
            Text(thread.title).font(.system(size: ChatTheme.s(13))).lineLimit(1).fixedSize()
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                                     startPoint: .leading, endPoint: .trailing))
            if waiting { Image(systemName: "hand.raised.fill").font(.system(size: ChatTheme.s(10))).foregroundStyle(.orange) }
            else if running { ProgressView().controlSize(.mini) }
            else if unseen { DoneMark() }
            else if hovering { Text(Self.ago(thread.updatedAt)).font(.system(size: ChatTheme.s(10.5))).foregroundStyle(.tertiary).monospacedDigit() }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.ink.opacity(selected ? 0.09 : (hovering ? 0.045 : 0))))
        .modifier(DoneGlow(on: unseen && !selected, key: "row-" + thread.id, radius: 8))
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

// MARK: - Pinned chats

/// Tabs above the conversation: the open chat, and the pinned ones. Dragging a chat from the list shows an
/// empty slot to drop it in; tabs reorder by dragging; × unpins.
private struct ChatTabs: View {
    @Bindable var store: ChatStore
    @State private var slotTargeted = false
    /// The open tab's highlight glides from tab to tab.
    @Namespace private var highlight

    private struct Tab: Identifiable {
        let id: String
        let title: String
        let pinned: Bool
    }

    private var tabs: [Tab] {
        func title(_ id: String) -> String { store.threads.first { $0.id == id }?.title ?? store.pins.first { $0.id == id }?.title ?? "Chat" }
        var list = store.pins.map { Tab(id: $0.id, title: title($0.id), pinned: true) }
        if let id = store.selectedID, !store.isPinned(id) { list.insert(Tab(id: id, title: title(id), pinned: false), at: 0) }
        return list
    }

    var body: some View {
        let dragging = store.draggingChat.map { !store.isPinned($0) } ?? false
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if tabs.isEmpty { Text(store.info.name).font(.system(size: ChatTheme.s(13), weight: .medium)).padding(.leading, 4) }
                ForEach(tabs) { tab in
                    PinnedTab(chatID: tab.id, title: tab.title, selected: tab.id == store.selectedID, pinned: tab.pinned, tint: store.tabColor(tab.id),
                              highlight: highlight,
                              running: store.isWorking(tab.id), unseen: store.doneChats.contains(tab.id),
                              waiting: store.approvals.contains { $0.threadID == tab.id },
                              unpin: { withAnimation(.easeOut(duration: 0.15)) { store.unpin(tab.id) } })
                        .onTapGesture { Task { await store.open(tab.id) } }
                        .onDrag { store.startDragging(tab.id) }
                        // Dropped on a pinned tab: goes in its place.
                        // A chat dropped here goes in its place; a file held here opens this chat.
                        .onDrop(of: [.utf8PlainText, .plainText, .fileURL, .image], delegate: ChatTabDrop(
                            files: SpringLoaded(open: { Task { await store.open(tab.id) } },
                                                drop: { p in ChatConversation.dropFiles(p, on: tab.id, store: store) }),
                            chats: { ids in
                                guard let id = ids.first else { return }
                                let at = store.pins.firstIndex { $0.id == tab.id }
                                withAnimation(.easeOut(duration: 0.15)) { store.pin(id, at: at) }
                                store.draggingChat = nil
                            }))
                        .contextMenu {
                            if tab.pinned { Button("Unpin") { store.unpin(tab.id) } } else { Button("Pin") { store.pin(tab.id) } }
                            Picker("Color", selection: Binding(get: { store.tabColor(tab.id) }, set: { store.setColor($0, for: tab.id) })) {
                                Text("None").tag(TabColor?.none)
                                Divider()
                                ForEach(TabColor.allCases) { c in
                                    Label { Text(c.title) } icon: { Image(nsImage: c.swatch) }.tag(Optional(c))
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

private struct PinnedTab: View {
    @Environment(\.chatAccent) private var accent
    var chatID = ""
    let title: String
    let selected: Bool
    /// The open chat that isn't pinned has no ×.
    let pinned: Bool
    /// The colour the user gave this tab.
    var tint: TabColor? = nil
    var highlight: Namespace.ID? = nil
    let running: Bool
    let unseen: Bool
    let waiting: Bool
    let unpin: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 5) {
            if waiting { Image(systemName: "hand.raised.fill").font(.system(size: ChatTheme.s(9))).foregroundStyle(.orange) }
            else if running { ProgressView().controlSize(.mini).scaleEffect(0.8).frame(width: 12, height: 12) }
            else if unseen { DoneMark() }
            // One weight open or not: the open tab shows by its colour and fill, and keeps its width.
            Text(title).font(.system(size: ChatTheme.s(13))).lineLimit(1)
                .frame(maxWidth: ChatTheme.s(200), alignment: .leading)
                .foregroundStyle(selected || hovering ? .primary : .secondary)
            if pinned {
                Button(action: unpin) {
                    Image(systemName: "xmark").font(.system(size: ChatTheme.s(8.5), weight: .semibold)).frame(width: 14, height: 14)
                }
                .buttonStyle(SoftButtonStyle(radius: 4, horizontal: 1, vertical: 1))
                .opacity(hovering || selected ? 1 : 0.35).help("Unpin")
            }
        }
        .padding(.leading, 11).padding(.trailing, pinned ? 5 : 11)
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
        .modifier(DoneGlow(on: unseen && !selected, key: "tab-" + chatID, radius: 8))
        .contentShape(Rectangle())
        .onPointerHover(clickable: true) { hovering = $0 }
        .help(title)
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
        // A new root only when what it shows changes; the rest it reads from the store itself.
        // A hidden chat keeps its own token: showing it again mustn't count as a send (that scrolls to the end).
        let token = shown || c.token == nil ? sendToken : c.token!
        if c.token != token || c.accent != accent || c.scheme != scheme {
            c.token = token; c.accent = accent; c.scheme = scheme
            host.rootView = AnyView(ChatTranscript(store: store, chatID: chatID, sendToken: token)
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
    @State private var sendToken = 0
    @State private var dropTargeted = false
    /// Chats opened lately, newest first: they stay built (hidden), so switching back is instant.
    @State private var recent: [String] = []
    /// The same chats in a fixed order: reordering them on every switch made SwiftUI lay them all out again.
    @State private var kept: [String] = []
    /// The side the open chat came in from.
    @State private var from: CGFloat = 0
    private static let keptChats = ProcessInfo.processInfo.environment["AIISLAND_KEEP_CHATS"].flatMap { Int($0) } ?? 4

    var body: some View {
        VStack(spacing: 0) {
            let id = store.selectedID ?? ""
            ZStack {
                ForEach(kept.contains(id) ? kept : kept + [id], id: \.self) { chat in
                    let shown = chat == id
                    // Each in its own host: switching only shows one and hides another, nothing is laid out again.
                    HostedTranscript(store: store, chatID: chat, sendToken: sendToken, shown: shown, from: from,
                                     openPicture: { url in withAnimation(.easeOut(duration: 0.15)) { model.viewedImage = url } })
                        .zIndex(shown ? 1 : 0)
                }
            }
            .onChange(of: id, initial: true) { old, id in
                // The way the tabs go: a chat to the right of the last one comes in from the right.
                let order = store.pins.map(\.id)
                if let a = order.firstIndex(of: old), let b = order.firstIndex(of: id), a != b { from = b > a ? 1 : -1 }
                else { from = old.isEmpty || old == id ? 0 : (order.contains(id) ? 1 : -1) }
                recent = Array(([id] + recent.filter { old in old != id && store.threads.contains { $0.id == old } }).prefix(Self.keptChats))
                kept = kept.filter(recent.contains) + recent.filter { !kept.contains($0) }
            }
            let waiting = store.approvals.filter { $0.threadID == id }
            if let first = waiting.first {
                ApprovalCard(approval: first, more: waiting.count - 1, model: model) { store.answer(first, $0, values: $1) }
                    .id(first.id)
            }
            if store.isLockedElsewhere(id) {
                LockedElsewhereBar { store.openInClaudeApp(id) }
            } else {
                ChatComposer(store: store, model: model, active: active) { sendToken += 1 }
            }
        }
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
                Button {
                    withAnimation(.easeOut(duration: 0.15)) {
                        if expanded.contains(file.id) { expanded.remove(file.id) } else { expanded.insert(file.id) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right").font(.system(size: ChatTheme.s(8), weight: .bold)).foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(expanded.contains(file.id) ? 90 : 0)).frame(width: 14)
                        Text(file.name).font(.system(size: ChatTheme.s(12), weight: .medium))
                        if file.kind != .update {
                            Text(file.kind == .add ? "new" : "deleted").font(.system(size: ChatTheme.s(9.5), weight: .semibold))
                                .foregroundStyle(file.kind == .add ? .green : .red)
                        }
                        Text(Self.folder(of: file.path)).font(.system(size: ChatTheme.s(10.5))).foregroundStyle(.tertiary)
                            .lineLimit(1).truncationMode(.head)
                        Spacer()
                        DiffCounts(added: file.added, removed: file.removed)
                        if file.kind != .delete {
                            Button { NSWorkspace.shared.open(URL(fileURLWithPath: file.path)) } label: {
                                Image(systemName: "arrow.up.forward.square").font(.system(size: ChatTheme.s(11)))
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
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.ink.opacity(0.05)))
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

/// Unified diff with green/red lines (an added or deleted file shows its whole content).
private struct DiffView: View {
    let diff: String
    let kind: ChatFileChange.Kind

    var body: some View {
        let lines = Array(diff.split(separator: "\n", omittingEmptySubsequences: false).prefix(600))
        let unified = diff.contains("@@")
        ScrollView(.horizontal, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    let style = style(for: line, unified: unified)
                    Text(line.isEmpty ? " " : String(line))
                        .font(.system(size: ChatTheme.s(11), design: .monospaced))
                        .foregroundStyle(style.fg)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .background(style.bg)
                }
            }
            .padding(.vertical, 6)
        }
        .frame(maxHeight: 320)
        .background(Color.adaptive(dark: .black.withAlphaComponent(0.25), light: .black.withAlphaComponent(0.035)))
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
                    Text(language).font(.system(size: ChatTheme.s(11))).foregroundStyle(.secondary)
                    Spacer()
                    CopyButton(text: text).opacity(hovering ? 1 : 0.5)
                }
                .padding(.leading, 12).padding(.trailing, 5).padding(.vertical, 3)
                .background(Color.ink.opacity(0.04))
            }
            ScrollView(.horizontal, showsIndicators: false) {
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
    @State private var confirming: ChatResetCredit.ID??
    @State private var working = false
    @State private var message: String?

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
    @State private var sweep: CGFloat = -1
    @State private var pop = false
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
