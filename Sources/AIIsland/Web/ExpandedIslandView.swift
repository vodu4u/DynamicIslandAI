import SwiftUI

/// The open island: a minimal top bar (service icons, reload, pin, settings) and the service's
/// own web app. Claude Desktop chats with Remote Control on are live here.
struct ExpandedIslandView: View {
    @Bindable var model: IslandViewModel
    let web: WebActivity
    let codex: ChatStore
    let claude: ChatStore
    @Bindable var settings: AppSettings
    @State private var addingTab = false
    @AppStorage("notesOpen") private var notesOpen = false
    /// Shown width; the saved one only changes when a resize drag ends.
    @State private var notesWidth = UserDefaults.standard.object(forKey: "notesWidthSaved") as? Double ?? 360
    @State private var notesExpanded = false
    // Switching tabs: the tab being left stays on screen while the new one comes in.
    @State private var leavingTab: String?
    @State private var progress: CGFloat = 1
    @State private var direction: CGFloat = 1

    var body: some View {
        VStack(spacing: 0) {
            header
            GeometryReader { geo in
                let total = geo.size.width
                let limits = 240.0...max(240, Double(total) - 420)
                let width = min(max(notesWidth, limits.lowerBound), limits.upperBound)
                // Side by side when both fit; otherwise the notes lie over the chat.
                let beside = notesOpen && !notesExpanded && total - width >= 420
                ZStack(alignment: .trailing) {
                ZStack {
                    if settings.visibleTabs.isEmpty { NewTabPage(settings: settings, model: model) }
                    let selected = settings.selectedTab
                    ForEach(settings.visibleTabs.filter { $0 == selected || model.liveTabs.contains($0.id) }) { tab in
                        let active = tab == selected
                        let leaving = tab.id == leavingTab && !active
                        Group {
                            if tab.isNative {
                                ChatView(store: chatStore(tab), model: model, active: active)
                            } else {
                                RemoteChatView(tab: tab, model: model, active: active, visible: model.webVisible)
                                    .overlay(alignment: .top) {
                                        if web.signInTabs.contains(tab.id), let service = SessionImport.Service.of(tab) {
                                            BrowserSignInBanner(service: service).padding(.top, 10)
                                                .transition(.move(edge: .top).combined(with: .opacity))
                                        }
                                    }
                                    .animation(.easeOut(duration: 0.2), value: web.signInTabs.contains(tab.id))
                            }
                        }
                        // Inactive tabs wait off to the side rather than hidden: a page that's told it was hidden
                        // and shown again refetches and redraws itself.
                        .modifier(TabSwitchEffect(style: settings.tabAnimation, role: active ? .entering : leaving ? .leaving : .hidden,
                                                  progress: progress, direction: direction, width: total - (beside ? width : 0)))
                        .allowsHitTesting(active)
                        .accessibilityHidden(!active)
                    }
                }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay {
                        // "+": the new-tab page over the open tab (which keeps running behind it).
                        if addingTab, !settings.visibleTabs.isEmpty {
                            NewTabPage(settings: settings, model: model) { withAnimation(.easeOut(duration: 0.15)) { addingTab = false } }
                                .transition(.opacity)
                        }
                    }
                    .clipped()
                    .padding(.trailing, beside ? width : 0)
                    if notesOpen {
                        HStack(spacing: 0) {
                            if !notesExpanded { NotesDivider(width: $notesWidth, limits: limits) }
                            NotesPanel(model: model, expanded: notesExpanded,
                                       toggleExpanded: { withAnimation(.notesSlide) { notesExpanded.toggle() } },
                                       close: { withAnimation(.notesSlide) { notesOpen = false; notesExpanded = false } })
                        }
                        .frame(width: notesExpanded ? total : width + 7)
                        .shadow(color: .black.opacity(beside || notesExpanded ? 0 : 0.4), radius: 12)
                        .transition(.move(edge: .trailing))
                    }
                }
                // Also when the shortcut flips the setting from outside this view.
                .animation(.notesSlide, value: notesOpen)
            }
                .clipShape(RoundedRectangle(cornerRadius: settings.liquidGlass ? max(settings.cornerRadius - 8, 8) : 0))
                .padding(.horizontal, settings.liquidGlass ? 6 : 0)
                .padding(.bottom, settings.liquidGlass ? 8 : 0)
        }
        .onChange(of: settings.selectedTab.id, initial: true) { _, id in model.liveTabs.insert(id) }
        .onChange(of: settings.selectedTab.id) { old, new in animateSwitch(from: old, to: new) }
        // The open tab's checkmark goes a moment after you've seen it.
        .task(id: "\(settings.selectedTab.id)|\(web.checkedTabs.contains(settings.selectedTab.id))|\(model.isExpanded)|\(addingTab)") {
            let tab = settings.selectedTab.id
            guard model.isExpanded, !addingTab, web.checkedTabs.contains(tab) else { return }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { web.clearCheck(tab) }
        }
        .onAppear {
            // The main page is ready before it's first opened.
            if settings.visibleTabs.contains(where: { $0.id == WebTab.claude.id }) { model.liveTabs.insert(WebTab.claude.id) }
        }
        .onChange(of: addingTab) { _, open in
            model.isDialogOpen = open || SignInPrompt.shared.card != nil // don't auto-close (cursor leaving, outside click) while adding a tab
        }
        .onChange(of: model.isExpanded) { _, expanded in
            if !expanded { addingTab = false } // closing the island (e.g. Esc) also closes the form
        }
        .overlay {
            if let url = model.viewedImage {
                ImageViewer(url: url) { withAnimation(.easeOut(duration: 0.15)) { model.viewedImage = nil } }
            }
        }
        .overlay {
            // Browser sign-in questions: here, not as a system alert that may open behind the island.
            if let card = SignInPrompt.shared.card {
                SignInPromptView(card: card).id(card.id)
            }
        }
        .onChange(of: SignInPrompt.shared.card?.id) { _, id in
            model.isDialogOpen = id != nil || addingTab // stays open while it asks
            if id != nil { model.makeKey() } // typing into the cookie field
        }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { model.makeKey() })
    }

    /// The chats behind a native tab: Claude, Codex, or an added agent.
    private func chatStore(_ tab: WebTab) -> ChatStore {
        tab.isAgent ? AgentStores.shared.store(for: tab) : tab.id == WebTab.claude.id ? claude : codex
    }

    private func animateSwitch(from old: String, to new: String) {
        let tabs = settings.visibleTabs.map(\.id)
        guard settings.tabAnimation != .none, model.isExpanded, model.liveTabs.contains(old), tabs.contains(old) else {
            leavingTab = nil
            progress = 1
            return
        }
        direction = (tabs.firstIndex(of: new) ?? 0) >= (tabs.firstIndex(of: old) ?? 0) ? 1 : -1
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { leavingTab = old; progress = 0 }
        let duration = 0.28 / max(settings.animationSpeed, 0.1)
        withAnimation(.easeInOut(duration: duration)) { progress = 1 } completion: {
            if leavingTab == old, progress == 1 { leavingTab = nil }
        }
    }

    /// The strip next to the camera housing: controls sit left/right of the physical notch.
    private var header: some View {
        HStack(spacing: 10) {
            WebAppSwitcher(settings: settings, web: web, adding: addingTab) {
                model.makeKey() // the page's text fields need keyboard focus
                withAnimation(.easeOut(duration: 0.15)) { addingTab = true }
            } onReload: { tab in
                if tab.isNative { Task { await chatStore(tab).refreshThreads() } } else { RemoteWebViewPool.shared.reload(tab.url) }
            } onPick: {
                if addingTab { withAnimation(.easeOut(duration: 0.15)) { addingTab = false } }
            }
            Spacer(minLength: model.geometry.notchWidth + 16)
            // Built into the island | found on this Mac (engines, MCP).
            HStack(spacing: 6) {
                // Always here (trackpads have no wheel button): filled while pinned open.
                IconButton(symbol: model.isPinned ? "pin.fill" : "pin",
                           help: model.isPinned ? "Pinned open. Click, Force Click the top bar or press the wheel to unpin"
                                                : "Keep open. Or Force Click the top bar, or press the mouse wheel") { model.isPinned.toggle() }
                    .opacity(model.isPinned ? 1 : 0.55)
                    .contentTransition(.symbolEffect(.replace))
                IconButton(symbol: notesOpen ? "note.text.badge.plus" : "note.text", help: notesOpen ? "Hide notes" : "Notes") {
                    withAnimation(.notesSlide) { notesOpen.toggle(); if !notesOpen { notesExpanded = false } }
                }
                IconButton(symbol: "gearshape", help: Updater.shared.available.map { "Settings · AI Island \($0) is available" } ?? "Settings") {
                    model.openSettings()
                }
                .overlay(alignment: .topTrailing) {
                    if Updater.shared.available != nil { Circle().fill(Color.blue).frame(width: 6, height: 6).offset(x: -2, y: 2) }
                }
                EngineBadges(visible: model.isExpanded, leadingDivider: true) // only shows while an engine is open
            }
            .animation(.easeOut(duration: 0.15), value: model.isPinned)
        }
        .padding(.horizontal, 14)
        .frame(height: max(model.geometry.notchHeight, 30))
        .zIndex(1) // hover cards drop over the content below
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.ink.opacity(hovering ? 0.1 : 0)))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .onPointerHover(clickable: true) { hovering = $0 }
        .help(help)
    }
}

/// How a tab looks while the island switches to or from it. Hidden tabs wait off to the side rather
/// than being hidden: a page that's told it was hidden and shown again refetches and redraws itself.
private struct TabSwitchEffect: ViewModifier {
    enum Role { case entering, leaving, hidden }
    let style: TabAnimation
    let role: Role
    let progress: CGFloat
    let direction: CGFloat
    let width: CGFloat

    func body(content: Content) -> some View {
        let p = role == .entering ? progress : role == .leaving ? 1 - progress : 0 // how present it is
        content
            .opacity(role == .hidden ? 1 : (style == .fade || style == .zoom ? p : 1))
            .scaleEffect(style == .zoom && role != .hidden ? (role == .entering ? 0.97 + 0.03 * p : 1 + 0.02 * (1 - p)) : 1)
            .offset(x: role == .hidden ? 20_000 : style == .slide ? (role == .entering ? direction * (1 - p) * width : -direction * (1 - p) * width) : 0)
            .zIndex(role == .entering ? 1 : 0)
    }
}

extension Animation {
    /// Notes slide in and out fast and settle slowly (ease-out expo).
    static let notesSlide = Animation.timingCurve(0.16, 1, 0.3, 1, duration: 0.45)
}
