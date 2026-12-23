import AppKit
import SwiftUI

/// What the transcript shows: messages as they are, runs of commands/tools folded into one line.
enum ChatRow: Identifiable, Hashable {
    case entry(ChatEntry)
    case steps([ChatEntry])

    var id: String {
        switch self {
        case .entry(let e): e.id
        case .steps(let list): "steps-" + (list.first?.id ?? "")
        }
    }

    var isStep: Bool {
        switch self {
        case .steps: true
        case .entry(let e): e.kind == .fileChange || e.kind == .stopped
        }
    }

    var isUser: Bool {
        if case .entry(let e) = self { return e.kind == .user }
        return false
    }

    var isNextStep: Bool {
        if case .entry(let e) = self { return e.kind == .nextStep }
        return false
    }

    /// Room above a row: steps sit close together, each question starts a new section.
    func spacing(after previous: ChatRow?) -> CGFloat {
        guard let previous else { return 0 }
        if isUser { return 24 }
        if previous.isUser { return 18 }
        return isStep && previous.isStep ? 7 : 14
    }

    static func rows(from entries: [ChatEntry]) -> [ChatRow] {
        var out: [ChatRow] = []
        var steps: [ChatEntry] = []
        func flush() {
            if !steps.isEmpty { out.append(.steps(steps)); steps = [] }
        }
        // A next-step box answers nothing once you've written after it: its buttons go.
        let lastUser = entries.lastIndex { $0.kind == .user }
        // Claude writes its closing message after the box, but the box belongs under it: hold it until the turn ends.
        var held: [ChatEntry] = []
        func release() {
            flush(); for e in held { out.append(.entry(e)) }; held = []
        }
        for (i, var e) in entries.enumerated() {
            if e.kind == .nextStep {
                e.finished = lastUser.map { $0 < i } ?? true
                held.append(e); continue
            }
            if e.kind == .user { release() }
            switch e.kind {
            case .command, .tool: steps.append(e)
            case .fileChange where e.files.isEmpty: steps.append(e)
            case .agent where e.text.isEmpty: continue
            default: flush(); out.append(.entry(e))
            }
        }
        release()
        return out
    }
}

/// The messages of one chat. Sticks to the bottom while new text arrives, unless you scroll up.
struct ChatTranscript: View {
    let store: ChatStore
    /// The chat shown (recent chats stay built behind the open one, so going back is instant).
    let chatID: String
    /// Bumped when a message is sent: always jump to the end.
    let sendToken: Int
    /// Whether anyone can see this chat (nil: always).
    var pace: ChatPace?

    @ViewState private var held = HeldEntries()
    @ViewState private var catchUp = 0
    @ViewState private var position = ScrollPosition(edge: .bottom)
    @ViewState private var following = true
    @ViewState private var hovering = false
    @ViewState private var scrollable = false
    @ViewState private var showCount = 40
    @ViewState private var rebuilds = 0
    /// The history is in place: rows and text that come after it animate in.
    @ViewState private var settled = false
    /// ⌘F: what's searched for in this chat, and which match is shown.
    @ViewState private var searching = false
    @ViewState private var query = ""
    @ViewState private var match = 0
    @FocusState private var searchFocused: Bool
    private let page = 60

    private var key: String { chatID }
    private var thread: ChatThread? { chatID.isEmpty ? nil : store.threads.first { $0.id == chatID } }

    private struct Metrics: Equatable {
        var offset: CGFloat, content: CGFloat, container: CGFloat
        var atEnd: Bool { content - offset - container < 1.5 }
        var atBottom: Bool { content - offset - container < 30 }
    }

    /// The messages; behind another tab the ones last shown, without following each new word.
    private var entries: [ChatEntry] {
        if pace?.behind == true, !held.entries.isEmpty { _ = catchUp; return held.entries }
        let now = store.entries[key] ?? []
        held.entries = now
        return now
    }

    var body: some View {
        var rows = ChatRow.rows(from: entries)
        let running = store.isRunning(key)
        let working = running || store.isWorkingElsewhere(key) // here or in the Claude app
        // While a turn runs, its latest steps sit inside the "working" line, as in Claude's app.
        let live: [ChatEntry] = {
            guard working, case .steps(let list)? = rows.last else { return [] }
            return list
        }()
        let _ = live.isEmpty ? () : { rows.removeLast() }()
        let turnFiles = Self.turnChanges(rows, working: working)
        let marks = forkMarks(rows)
        ScrollView {
            // Not lazy: a lazy stack pinned to the bottom kept re-placing its rows and re-anchoring the scroll
            // forever (100% CPU, no clicks; Dec 2026). Only the last `showCount` rows are built, which keeps
            // the window server's surfaces in check (all rows at once froze tab switches).
            VStack(alignment: .leading, spacing: 0) {
                if rows.count > showCount {
                    Button("Show earlier messages") { following = false; showCount += page }
                        .buttonStyle(SoftButtonStyle()).font(.system(size: ChatTheme.s(12))).frame(maxWidth: .infinity).padding(.bottom, 14)
                }
                ForEach(Array(rows.enumerated()).suffix(showCount), id: \.element.id) { i, row in
                    VStack(alignment: .leading, spacing: 0) {
                    Group {
                        switch row {
                        case .entry(let entry) where entry.kind == .stopped:
                            StoppedRow(canContinue: !working && entry.id == rows.last?.id) { Task { await store.continueTurn() } }
                        case .entry(let entry):
                            // The end of an answer (not the remarks between steps) gets the copy and fork buttons;
                            // the Claude app's "next step" box may still follow it.
                            let next = rows[(i + 1)...].first { !$0.isNextStep }
                            EntryView(entry: entry, closesAnswer: next?.isUser ?? !working,
                                      fork: store.canFork ? { [store, key] in Task { await store.fork(key, through: entry.id) } } : nil).equatable()
                        case .steps(let list): StepsView(steps: list).equatable()
                        }
                    }
                    // The end of a turn that changed files: all of them, as in the Claude app.
                    if let files = turnFiles[row.id] { TurnChangesCard(files: files).padding(.top, 14) }
                    if let made = marks.branches[row.id] { BranchesChip(branches: made, store: store).padding(.top, 8) }
                    if marks.start == row.id, let fork = store.forks[key] { ForkedFrom(fork: fork, store: store).padding(.top, 20) }
                    }
                    .environment(\.chatLive, settled && i >= rows.count - 2)
                    .environment(\.chatSearch, searching ? ChatSearch(query: query, current: currentMatch(rows) == row.id) : nil)
                    .id(row.id)
                    .modifier(RiseIn(id: row.id, animate: settled && i >= rows.count - 2, user: row.isUser))
                    .padding(.top, row.spacing(after: i > 0 ? rows[i - 1] : nil))
                }
                // The turn's task list, then what's happening now.
                if let plan = store.plans[key], !plan.isEmpty { PlanList(steps: plan, working: working).padding(.top, rows.isEmpty ? 0 : 18) }
                if working {
                    let current = live.last { !$0.finished }?.stepTitle
                    let activity = store.elsewhere[key]?.status == "waiting" && !running ? "Waiting for you in the Claude app"
                        : store.thinking[key] ?? current ?? (running ? "Working…" : "Working in the Claude app")
                    WorkingRow(since: running ? store.turnStarted[key] : store.elsewhereSince[key], activity: activity, steps: live)
                        .padding(.top, rows.isEmpty ? 0 : 16)
                }
            }
            .frame(maxWidth: ChatTheme.column, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24).padding(.top, 14).padding(.bottom, 20)
            .background(OverlayScrollers())
            .textSelection(.enabled)
            .environment(\.chatFolder, thread?.cwd ?? "")
        }
        .id(rebuilds) // a fresh list when the old one kept the app busy (SpinWatch)
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.top, for: .alignment)
        .onScrollGeometryChange(for: Metrics.self) { g in
            Metrics(offset: g.contentOffset.y, content: g.contentSize.height, container: g.containerSize.height)
        } action: { old, new in
            scrollable = new.content > new.container + 1
            if following {
                // Only the user's hand stops following (see also the wheel below); row heights being
                // corrected as they're laid out must not.
                if new.offset < old.offset - 0.5, !new.atBottom, NSEvent.pressedMouseButtons & 1 != 0 { setFollowing(false) }
                else if !new.atEnd { pin() }
            } else if new.atBottom, new.content == old.content, new.container == old.container {
                setFollowing(true) // back at the end
            }
        }
        .task(id: pace?.behind == true) {
            // Behind another tab: caught up every few seconds, so coming back has little to add.
            while pace?.behind == true, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, pace?.behind == true, let now = store.entries[key], now != held.entries else { continue }
                held.entries = now
                catchUp += 1
            }
        }
        .task(id: rows.isEmpty) { // also when the history arrives
            // Rows settle over the first frames.
            for delay in [0.05, 0.15, 0.4] {
                try? await Task.sleep(for: .seconds(delay))
                if following { pin() }
            }
            if !(store.entries[key] ?? []).isEmpty { settled = true }
        }
        .overlay {
            if thread == nil || rows.isEmpty {
                if store.loading.contains(key) { ProgressView().controlSize(.small) }
                else { EmptyCodexHint(name: store.info.name, folder: folderName, connected: store.isConnected) }
            }
        }
        .task(id: JumpKey(jump: store.jump, ready: !rows.isEmpty)) {
            // From a fork back to its chat: the answer both share, in the middle.
            guard let jump = store.jump, jump.chat == key, !rows.isEmpty else { return }
            let fresh = !settled
            setFollowing(false)
            store.jump = nil
            guard let index = Self.point(jump.fork, in: rows) else { return }
            if rows.count - index > showCount { showCount = rows.count - index + 5 }
            let id = rows[index].id
            Task {
                try? await Task.sleep(for: .milliseconds(fresh ? 450 : 60)) // rows just loaded settle first
                withAnimation(.easeOut(duration: 0.25)) { position.scrollTo(id: id, anchor: .center) }
            }
        }
        .overlay(alignment: .top) { EdgeFade(edge: .top) }
        .overlay(alignment: .bottom) { EdgeFade(edge: .bottom) }
        .onPointerHover { hovering = $0 }
        .onReceive(NotificationCenter.default.publisher(for: .aiislandSpinning)) { _ in
            rebuilds += 1
            SpinWatch.note("chat list rebuilt: \(rows.count) rows, working \(working), following \(following)")
        }
        .onReceive(NotificationCenter.default.publisher(for: .aiislandScrolledUp)) { note in
            if hovering || note.object != nil, scrollable { setFollowing(false) }
        }
        .overlay(alignment: .bottom) {
            if !following {
                Button { setFollowing(true); withAnimation(.easeOut(duration: 0.25)) { position.scrollTo(edge: .bottom) } } label: {
                    Image(systemName: "arrow.down").font(.system(size: ChatTheme.s(12), weight: .semibold)).frame(width: 18, height: 20)
                }
                .buttonStyle(SoftButtonStyle(radius: 15, horizontal: 6, vertical: 5))
                .background(Circle().fill(Color.surface(0.17)))
                .overlay(Circle().stroke(Color.ink.opacity(0.14)))
                .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                .padding(.bottom, 8)
                .help("Jump to the latest message")
                .transition(.opacity.combined(with: .scale(scale: 0.85)))
            }
        }
        .animation(.easeOut(duration: 0.15), value: following)
        .onChange(of: sendToken) { setFollowing(true); position.scrollTo(edge: .bottom) }
        .overlay(alignment: .top) {
            if searching {
                let found = matches(rows)
                SearchBar(query: $query, focused: $searchFocused, index: found.isEmpty ? 0 : min(match, found.count - 1) + 1, count: found.count,
                          step: { step($0, rows) }, close: closeSearch)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: searching)
        .onChange(of: query) { match = max(0, matches(rows).count - 1); show(rows) } // the latest match first
        .onReceive(NotificationCenter.default.publisher(for: .aiislandFindInChat)) { note in
            guard note.object as? String == chatID else { return }
            searching = true
            DispatchQueue.main.async { searchFocused = true }
        }
    }

    private struct JumpKey: Equatable { var jump: ChatStore.ChatJump?; var ready: Bool }

    /// The row of the answer a fork starts from.
    private static func point(_ fork: ChatFork, in rows: [ChatRow]) -> Int? {
        func last(_ test: (ChatEntry) -> Bool) -> Int? {
            rows.lastIndex { if case .entry(let e) = $0 { test(e) } else { false } }
        }
        return last(fork.isPoint) ?? last(fork.looksLikePoint)
    }

    /// Where forks left this chat, and where this one left its own, keyed by the last row of that turn.
    private func forkMarks(_ rows: [ChatRow]) -> (branches: [String: [ChatThread]], start: String?) {
        guard !store.forks.isEmpty else { return ([:], nil) }
        func end(_ fork: ChatFork) -> String? {
            guard let i = Self.point(fork, in: rows) else { return nil }
            let next = rows[(i + 1)...].firstIndex { $0.isUser } ?? rows.count
            return rows[next - 1].id
        }
        var out: [String: [ChatThread]] = [:]
        for t in store.branches(of: key) { if let fork = store.forks[t.id], let row = end(fork) { out[row, default: []].append(t) } }
        return (out, store.forks[key].flatMap(end))
    }

    /// Files each finished turn changed, keyed by the turn's last row.
    private static func turnChanges(_ rows: [ChatRow], working: Bool) -> [String: [ChatFileChange]] {
        var out: [String: [ChatFileChange]] = [:]
        var changes: [ChatFileChange] = []
        for (i, row) in rows.enumerated() {
            switch row {
            case .entry(let e) where e.kind == .user: changes = []
            case .entry(let e) where e.kind == .fileChange && !e.failed: changes += e.files
            case .steps(let list): changes += list.filter { $0.kind == .fileChange && !$0.failed }.flatMap(\.files)
            default: break
            }
            let ends = i == rows.count - 1 ? !working : rows[i + 1].isUser
            if ends, !changes.isEmpty { out[row.id] = TurnChangesCard.merge(changes) }
        }
        return out
    }

    // MARK: Search

    /// Rows whose text has the query, oldest first.
    private func matches(_ rows: [ChatRow]) -> [String] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else { return [] }
        return rows.compactMap { row in
            guard case .entry(let e) = row, [.user, .agent, .plan, .error, .nextStep].contains(e.kind) else { return nil }
            return e.text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil ? row.id : nil
        }
    }

    private func currentMatch(_ rows: [ChatRow]) -> String? {
        let found = matches(rows)
        return found.isEmpty ? nil : found[min(match, found.count - 1)]
    }

    private func step(_ by: Int, _ rows: [ChatRow]) {
        let count = matches(rows).count
        guard count > 0 else { return }
        match = (min(match, count - 1) + by + count) % count
        show(rows)
    }

    /// Scrolls the current match to the middle (building older rows if it's among them).
    private func show(_ rows: [ChatRow]) {
        guard let id = currentMatch(rows), let index = rows.firstIndex(where: { $0.id == id }) else { return }
        setFollowing(false)
        if rows.count - index > showCount { showCount = rows.count - index + 5 }
        DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.25)) { position.scrollTo(id: id, anchor: .center) } }
    }

    private func closeSearch() {
        searching = false
        query = ""
        match = 0
    }

    private func pin() {
        position.scrollTo(edge: .bottom)
    }

    private var folderName: String? {
        if let thread { return thread.cwd.isEmpty ? nil : (thread.cwd as NSString).lastPathComponent }
        return store.newChatFolder?.lastPathComponent
    }

    private func setFollowing(_ value: Bool) {
        if following != value { following = value }
    }
}

private struct EmptyCodexHint: View {
    let name: String
    let folder: String?
    let connected: Bool

    var body: some View {
        VStack(spacing: 8) {
            Text(folder.map { "What should we build in \($0)?" } ?? "What should we build?")
                .font(.system(size: ChatTheme.s(21), weight: .medium, design: .serif)).multilineTextAlignment(.center)
            Text(!connected ? "Starting \(name)…" : folder == nil ? "Pick a project folder with New." : "\(name) works right in this folder.")
                .font(.system(size: ChatTheme.s(12.5))).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 30)
    }
}

/// Text dissolves at the edges of the conversation instead of being cut.
private struct EdgeFade: View {
    let edge: VerticalEdge

    var body: some View {
        LinearGradient(colors: [ChatTheme.background, ChatTheme.background.opacity(0)],
                       startPoint: edge == .top ? .top : .bottom, endPoint: edge == .top ? .bottom : .top)
            .frame(height: edge == .top ? 10 : 18)
            .padding(.trailing, 12) // not over the scroller
            .allowsHitTesting(false)
    }
}

/// Thin overlay scroller, even where macOS is set to always show the wide one.
private struct OverlayScrollers: NSViewRepresentable {
    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ view: Finder, context: Context) { view.apply() }

    final class Finder: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        func apply() {
            guard let scroll = enclosingScrollView, scroll.scrollerStyle != .overlay else { return }
            scroll.scrollerStyle = .overlay
            scroll.scrollerKnobStyle = .light
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// "Running a command 44s ⌄": what the turn is doing now; open it for the turn's latest steps.
private struct WorkingRow: View {
    @Environment(\.chatAccent) private var accent
    let since: Date?
    let activity: String
    var steps: [ChatEntry] = []
    @ViewState private var open = false
    @ViewState private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } label: {
                HStack(spacing: 10) {
                    Spinner(size: ChatTheme.s(14), color: NSColor(accent))
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let s = since.map { Int(context.date.timeIntervalSince($0)) } ?? 0
                        HStack(spacing: 7) {
                            Text(activity.replacingOccurrences(of: "\n", with: " ")).lineLimit(1).truncationMode(.middle)
                                .foregroundStyle(hovering && !steps.isEmpty ? .primary : .secondary)
                            if s >= 2 { Text(s < 60 ? "\(s)s" : "\(s / 60)m \(s % 60)s").monospacedDigit().foregroundStyle(.tertiary) }
                            if !steps.isEmpty {
                                Image(systemName: "chevron.down").font(.system(size: ChatTheme.s(9), weight: .semibold))
                                    .foregroundStyle(.tertiary).rotationEffect(.degrees(open ? 0 : -90))
                            }
                        }
                    }
                }
                .font(ChatTheme.prose(serif: false, size: ChatTheme.stepSize))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .allowsHitTesting(!steps.isEmpty)
            .onPointerHover(clickable: !steps.isEmpty) { hovering = $0 }
            if open, !steps.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(steps.enumerated()), id: \.element.id) { i, step in
                        if i > 0 { Color.ink.opacity(0.07).frame(height: 1) }
                        StepRow(entry: step).padding(.horizontal, 14).padding(.vertical, 9)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.ink.opacity(0.02)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.ink.opacity(0.09)))
                .padding(.leading, ChatTheme.s(24))
            }
        }
    }
}

/// The turn's task list, as Claude's app draws it: done ✓, the current step turning, the rest dashed.
private struct PlanList: View {
    let steps: [ChatPlanStep]
    /// The turn is still going: the current step turns. Once it's over (finished, stopped, out of limits) nothing spins.
    var working = true

    var body: some View {
        let drop = ChatTheme.s(4.5)
        VStack(alignment: .leading, spacing: ChatTheme.s(11)) {
            ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                HStack(alignment: .firstTextBaseline, spacing: 11) {
                    PlanMark(status: step.status, working: working).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + drop }
                    Text(step.text).font(ChatTheme.prose(serif: false))
                        .foregroundStyle(step.status == .inProgress && working ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.ink.opacity(0.02)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.ink.opacity(0.09)))
    }
}

private struct PlanMark: View {
    @Environment(\.chatAccent) private var accent
    let status: ChatPlanStep.Status
    var working = true

    var body: some View {
        let size = ChatTheme.s(17)
        Group {
            switch status {
            case .completed:
                Image(systemName: "checkmark.circle.fill").resizable().foregroundStyle(accent.opacity(0.9))
            case .inProgress where !working: // left unfinished when the turn ended
                Circle().trim(from: 0, to: 0.5).stroke(Color.ink.opacity(0.45), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .background(Circle().stroke(Color.ink.opacity(0.2), lineWidth: 1.4))
                    .padding(1.5)
            case .inProgress:
                // Turned by Core Animation: a SwiftUI forever-animation redrew the whole chat every frame
                // (a quarter of a core in a long chat, Dec 2026).
                RingSpinner(size: size - 3, color: NSColor(accent)).padding(1.5)
            case .pending:
                Circle().stroke(Color.ink.opacity(0.4), style: StrokeStyle(lineWidth: 1.4, dash: [2.6, 2.4])).padding(1.5)
            }
        }
        .frame(width: size, height: size)
    }
}

private struct StoppedRow: View {
    let canContinue: Bool
    let resume: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("Stopped").font(ChatTheme.prose(serif: false, size: ChatTheme.stepSize)).foregroundStyle(.tertiary)
            if canContinue { Button("Continue", action: resume).buttonStyle(PillButtonStyle()) }
        }
    }
}

extension Notification.Name {
    /// A ready answer to send in the open chat (object: the text).
    static let aiislandSendReply = Notification.Name("aiislandSendReply")
    /// ⌘F in a chat (object: the chat's id).
    static let aiislandFindInChat = Notification.Name("aiislandFindInChat")
}

/// Under an answer forks were made from: opens them.
private struct BranchesChip: View {
    let branches: [ChatThread]
    let store: ChatStore

    var body: some View {
        Group {
            if branches.count == 1, let only = branches.first {
                Button { Task { await store.open(only.id) } } label: { label }
                    .help("Open “\(store.name(of: only))”")
            } else {
                Menu {
                    ForEach(branches) { b in Button(store.name(of: b)) { Task { await store.open(b.id) } } }
                } label: { label }
                .menuStyle(.button).menuIndicator(.hidden).fixedSize()
                .help("Chats forked from here")
            }
        }
        .buttonStyle(SoftButtonStyle(radius: 7, horizontal: 7, vertical: 4, base: 0.06))
    }

    private var label: some View {
        HStack(spacing: 5) {
            Image(systemName: "arrow.triangle.branch").font(.system(size: ChatTheme.s(10))).rotationEffect(.degrees(90))
            Text(branches.count == 1 ? "1 branch" : "\(branches.count) branches").font(.system(size: ChatTheme.s(11.5)))
        }
        .foregroundStyle(.secondary)
    }
}

/// In a fork: everything above this line was copied. Click: the same place in the chat it came from.
private struct ForkedFrom: View {
    let fork: ChatFork
    let store: ChatStore

    var body: some View {
        let source = store.threads.first { $0.id == fork.parent }
        HStack(spacing: 8) {
            line
            Button { Task { await store.openSource(of: fork) } } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.branch").font(.system(size: ChatTheme.s(10))).rotationEffect(.degrees(90))
                    Text("Forked from “\(source.map(store.name(of:)) ?? fork.parentTitle)”").font(.system(size: ChatTheme.s(11.5)))
                        .lineLimit(1).truncationMode(.tail)
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(SoftButtonStyle(radius: 7, horizontal: 7, vertical: 4))
            .disabled(source == nil)
            .help(source == nil ? "That chat isn't in the list any more" : "Go to this place in the original chat")
            .layoutPriority(1)
            line
        }
    }

    private var line: some View { Rectangle().fill(Color.line(0.14)).frame(minWidth: 20).frame(height: 1) }
}

/// The Claude app's end-of-turn box: what's now true, and a question with answers to click.
private struct NextStepCard: View {
    let entry: ChatEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !entry.text.isEmpty {
                Text(entry.text).font(.system(size: ChatTheme.s(13))).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if !entry.title.isEmpty {
                Text(entry.title).font(.system(size: ChatTheme.s(13.5))).fixedSize(horizontal: false, vertical: true)
            }
            let replies = entry.detail.split(separator: "\n").map(String.init)
            if entry.finished, !replies.isEmpty {
                HStack(spacing: 8) {
                    ForEach(Array(replies.enumerated()), id: \.offset) { i, reply in
                        Button(reply) { NotificationCenter.default.post(name: .aiislandSendReply, object: reply) }
                            .buttonStyle(PillButtonStyle(prominent: i == 0))
                            .help("Send “\(reply)”")
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.surface(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.line(0.14), lineWidth: 1))
    }
}

/// A long message folds to its beginning.
private struct UserText: View {
    let text: String
    @ViewState private var expanded = false

    private var long: Bool { text.count > 900 || text.utf8.lazy.filter { $0 == 10 }.count > 13 }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            MiniMarkdown(text: text, fill: false)
                .frame(maxHeight: long && !expanded ? 240 : nil, alignment: .top).clipped()
            if long {
                Button(expanded ? "Show less" : "Show more") { expanded.toggle() }
                    .buttonStyle(SoftButtonStyle(radius: 6, horizontal: 5, vertical: 2)).font(.system(size: ChatTheme.s(11.5))).offset(x: -5)
            }
        }
    }
}

/// One message. Equatable, so a streaming reply redraws only itself.
private struct EntryView: View, Equatable {
    let entry: ChatEntry
    let closesAnswer: Bool
    /// Starts a new chat that goes on from this answer (engines that can).
    var fork: (() -> Void)?
    @ViewState private var hovering = false

    nonisolated static func == (a: Self, b: Self) -> Bool { a.entry == b.entry && a.closesAnswer == b.closesAnswer }

    var body: some View {
        switch entry.kind {
        case .user:
            HStack(alignment: .bottom, spacing: 4) {
                Spacer(minLength: 56)
                CopyButton(text: entry.text).opacity(hovering && !entry.text.isEmpty ? 1 : 0)
                VStack(alignment: .trailing, spacing: 4) {
                    if !entry.images.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(entry.images.prefix(5), id: \.self) { url in
                                FileThumbnail(url: url, size: 64).pictureActions(url)
                            }
                        }
                    }
                    let others = entry.otherImages + max(0, entry.images.count - 5)
                    if others > 0 {
                        Label("\(others) image\(others == 1 ? "" : "s")", systemImage: "photo").font(.caption).foregroundStyle(.secondary)
                    }
                    if !entry.text.isEmpty {
                        UserText(text: entry.text)
                            .padding(.horizontal, 16).padding(.vertical, 11)
                            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.surface(0.19)))
                    }
                    if let date = entry.date, !entry.pending {
                        Text(ChatEntry.clock(date)).font(.system(size: ChatTheme.s(11))).monospacedDigit()
                            .foregroundStyle(.tertiary).opacity(hovering ? 1 : 0.7).padding(.trailing, 6)
                            .help(ChatEntry.ago(date))
                    }
                }
            }
            .opacity(entry.pending ? 0.65 : 1)
            .onPointerHover { hovering = $0 }
        case .stopped:
            EmptyView()
        case .nextStep:
            NextStepCard(entry: entry)
        case .agent, .plan:
            VStack(alignment: .leading, spacing: 4) {
                MiniMarkdown(text: entry.text)
                if closesAnswer {
                    // Under an answer, as in Claude's app: copy, and how long ago it was written.
                    HStack(spacing: 6) {
                        CopyButton(text: entry.text)
                        if let fork {
                            Button(action: fork) {
                                Image(systemName: "arrow.triangle.branch").font(.system(size: ChatTheme.s(11.5))).frame(width: 14, height: 14).rotationEffect(.degrees(90))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(SoftButtonStyle(radius: 6, horizontal: 5, vertical: 4))
                            .help("Fork from here: starts a new chat from this point. This one stays as it is.")
                        }
                        if let date = entry.date {
                            // When it was answered (the time), and how long ago on hover.
                            Text(ChatEntry.clock(date)).font(.system(size: ChatTheme.s(11.5))).monospacedDigit()
                                .foregroundStyle(.tertiary).help(ChatEntry.ago(date))
                        }
                    }
                    .opacity(hovering ? 1 : 0.6).offset(x: -5).padding(.top, 2).padding(.bottom, -6)
                }
            }
            .onPointerHover { hovering = $0 }
        case .error:
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: ChatTheme.s(11))).foregroundStyle(.red.opacity(0.9))
                Text(entry.text).font(.system(size: ChatTheme.s(12.5))).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 11).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.red.opacity(0.1)))
        case .fileChange:
            FileChangeCard(entry: entry)
        case .command, .tool:
            StepRow(entry: entry)
        }
    }
}

struct CopyButton: View {
    let text: String
    @ViewState private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "square.on.square").font(.system(size: ChatTheme.s(11.5))).frame(width: 14, height: 14)
                .foregroundStyle(copied ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
        }
        .buttonStyle(SoftButtonStyle(radius: 6, horizontal: 5, vertical: 4))
        .help("Copy")
    }
}

/// "Ran 3 commands, used 2 tools ›": click to see each one.
private struct StepsView: View, Equatable {
    let steps: [ChatEntry]
    @ViewState private var expanded = false
    @ViewState private var hovering = false

    nonisolated static func == (a: Self, b: Self) -> Bool { a.steps == b.steps }

    var body: some View {
        if steps.count == 1 {
            StepRow(entry: steps[0])
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Button { withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() } } label: {
                    HStack(spacing: 5) {
                        Text(summary).lineLimit(1).truncationMode(.middle)
                        Chevron(open: expanded, lit: hovering)
                        if steps.contains(where: { !$0.finished }) { ProgressView().controlSize(.mini) }
                    }
                    .font(ChatTheme.prose(serif: false, size: ChatTheme.stepSize)).foregroundStyle(hovering ? .primary : .secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onPointerHover(clickable: true) { hovering = $0 }
                // What the steps looked at, as in Claude's app: visible without opening the group.
                if !expanded, case let pictures = steps.flatMap(\.images), !pictures.isEmpty { StepPictures(urls: pictures) }
                if expanded {
                    VStack(alignment: .leading, spacing: 4) { ForEach(steps) { StepRow(entry: $0) } }
                        .padding(.leading, 12)
                        .overlay(alignment: .leading) { Rectangle().fill(Color.ink.opacity(0.1)).frame(width: 1) }
                }
            }
        }
    }

    private var summary: String {
        if let current = steps.last(where: { !$0.finished }) { return current.stepTitle }
        let commands = steps.filter { $0.kind == .command }.count
        // Files read and edited are named when there's one: "read tree.png", "edited ChatView.swift".
        let reads = steps.filter { $0.kind == .tool && $0.title.hasPrefix("Read ") }
        let edits = steps.filter { $0.kind == .fileChange }
        let tools = steps.filter { $0.kind == .tool }.count - reads.count
        func part(_ n: Int, _ verb: String, _ noun: String) -> String? {
            n == 0 ? nil : "\(verb) \(n == 1 ? "a" : "\(n)") \(noun)\(n == 1 ? "" : "s")"
        }
        let editedFiles = Set(edits.flatMap { $0.files.map(\.name) })
        let read = reads.count == 1 ? "read " + reads[0].title.dropFirst(5) : reads.isEmpty ? nil : "read \(reads.count) files"
        let edited = editedFiles.count == 1 ? "edited \(editedFiles.first!)" : editedFiles.isEmpty ? part(edits.count, "made", "edit")
            : "edited \(editedFiles.count) files"
        let text = [part(commands, "ran", "command"), read, edited, part(tools, "used", "tool")]
            .compactMap { $0 }.joined(separator: ", ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

/// Pictures a step looked at or made; a click opens one.
private struct StepPictures: View {
    let urls: [URL]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(urls.prefix(6).enumerated()), id: \.offset) { _, url in
                FileThumbnail(url: url, size: ChatTheme.s(84), shaped: true).pictureActions(url)
            }
            if urls.count > 6 { Text("+\(urls.count - 6)").font(.system(size: ChatTheme.s(11.5))).foregroundStyle(.secondary) }
        }
        .padding(.top, 2)
    }
}

private struct Chevron: View {
    let open: Bool
    let lit: Bool

    var body: some View {
        Image(systemName: "chevron.right").font(.system(size: ChatTheme.s(8), weight: .bold))
            .rotationEffect(.degrees(open ? 90 : 0)).opacity(lit || open ? 0.9 : 0.4)
    }
}

extension ChatEntry {
    /// "just now", "2 minutes ago", "3 hours ago", "yesterday".
    /// "14:32" today, "Dec 10, 14:32" before.
    static func clock(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    static func ago(_ date: Date) -> String {
        if Date().timeIntervalSince(date) < 45 { return "just now" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        f.locale = Locale(identifier: "en_US")
        return f.localizedString(for: date, relativeTo: Date())
    }

    /// "Ran git status" — without the shell Codex wraps commands in.
    var stepTitle: String {
        guard kind == .command else { return title }
        if !text.isEmpty { return text } // what the command is for, when the engine says ("Read the composer")
        return (finished ? "Ran " : "Running ") + Self.unwrapped(String(title.prefix(400))) // one line on screen
    }

    static func unwrapped(_ command: String) -> String {
        guard let range = command.range(of: #"^(/bin/|/usr/bin/)?(zsh|bash|sh) -l?c "#, options: .regularExpression) else { return command }
        var rest = String(command[range.upperBound...])
        if let q = rest.first, q == "'" || q == "\"", rest.count > 1, rest.last == q { rest = String(rest.dropFirst().dropLast()) }
        return rest
    }
}

private struct StepRow: View {
    let entry: ChatEntry
    @ViewState private var expanded = false
    @ViewState private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button { withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() } } label: {
                HStack(spacing: 5) {
                    Text(entry.stepTitle.replacingOccurrences(of: "\n", with: " ")).lineLimit(1).truncationMode(.middle)
                    if hasDetail { Chevron(open: expanded, lit: hovering) }
                    if !entry.finished { ProgressView().controlSize(.mini) }
                    else if entry.failed { Image(systemName: "xmark").font(.system(size: ChatTheme.s(9), weight: .bold)).foregroundStyle(.red.opacity(0.85)) }
                }
                .font(.system(size: ChatTheme.s(12.5))).foregroundStyle(hovering && hasDetail ? .primary : .secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .allowsHitTesting(hasDetail) // not .disabled, which would dim it
            .onPointerHover(clickable: hasDetail) { hovering = $0 }
            if expanded, hasDetail { CodeBlock(text: detail, language: entry.kind == .command ? "" : "json").frame(maxHeight: 260) }
            if !entry.images.isEmpty { StepPictures(urls: entry.images) }
        }
    }

    private var hasDetail: Bool { entry.kind == .command || !entry.detail.isEmpty }

    private var detail: String {
        let output = entry.detail.count > 8000 ? String(entry.detail.prefix(8000)) + "\n…" : entry.detail
        guard entry.kind == .command else { return output }
        return "$ " + ChatEntry.unwrapped(String(entry.title.prefix(8000))) + (output.isEmpty ? "" : "\n" + output)
    }
}

/// A message that arrives while the chat is open rises into place (yours from the message box, a bit further).
/// Only once per message, and never for the history shown when a chat opens.
private struct RiseIn: ViewModifier {
    @ViewState private var shown: Bool
    private let id: String
    private let user: Bool
    @MainActor private static var seen = Set<String>()

    init(id: String, animate: Bool, user: Bool) {
        self.id = id
        self.user = user
        _shown = State(initialValue: !animate || Self.seen.contains(id) || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : (user ? 22 : 10))
            .scaleEffect(shown ? 1 : (user ? 0.97 : 1), anchor: .bottomTrailing)
            .onAppear {
                Self.seen.insert(id)
                guard !shown else { return }
                let k = 1 / max(AppSettings.shared.animationSpeed, 0.1)
                withAnimation(.spring(response: (user ? 0.36 : 0.3) * k, dampingFraction: 0.86)) { shown = true }
            }
    }
}

/// ⌘F's bar over the chat: the query, "3 of 12", previous / next, close.
private struct SearchBar: View {
    @Binding var query: String
    var focused: FocusState<Bool>.Binding
    let index: Int
    let count: Int
    let step: (Int) -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: ChatTheme.s(12), weight: .medium)).foregroundStyle(.secondary)
            TextField("Find in chat", text: $query)
                .textFieldStyle(.plain).font(.system(size: ChatTheme.s(13)))
                .focused(focused)
                .frame(width: ChatTheme.s(190))
                .onSubmit { step(NSEvent.modifierFlags.contains(.shift) ? -1 : 1) }
                .onExitCommand(perform: close)
            if query.trimmingCharacters(in: .whitespaces).count >= 2 {
                Text(count == 0 ? "No matches" : "\(index) of \(count)")
                    .font(.system(size: ChatTheme.s(11.5))).monospacedDigit().foregroundStyle(.secondary)
                    .fixedSize()
            }
            HStack(spacing: 0) {
                Button { step(-1) } label: { Image(systemName: "chevron.up").frame(width: 20, height: 18) }
                    .help("Previous (⇧↩)")
                Button { step(1) } label: { Image(systemName: "chevron.down").frame(width: 20, height: 18) }
                    .help("Next (↩)")
            }
            .buttonStyle(SoftButtonStyle(radius: 5, horizontal: 1, vertical: 1))
            .font(.system(size: ChatTheme.s(10), weight: .semibold))
            .disabled(count == 0)
            Button(action: close) { Image(systemName: "xmark").font(.system(size: ChatTheme.s(9), weight: .bold)).frame(width: 16, height: 16) }
                .buttonStyle(SoftButtonStyle(radius: 5, horizontal: 1, vertical: 1)).help("Close (esc)")
        }
        .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 6)
        .background(Capsule().fill(Color.surface(0.17)))
        .overlay(Capsule().strokeBorder(Color.ink.opacity(0.12)))
        .shadow(color: .black.opacity(0.3), radius: 10, y: 3)
    }
}

/// Tells a chat it's behind another tab or chat, where nobody sees it.
@Observable
final class ChatPace { var behind = false }

/// What a chat showed last (changing it draws nothing by itself).
final class HeldEntries { var entries: [ChatEntry] = [] }
