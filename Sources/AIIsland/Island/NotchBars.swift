import SwiftUI

/// One chat in the notch: a thin upright bar that fills from the bottom as its answer gets on.
struct NotchBar: Identifiable, Equatable {
    enum State: Equatable { case running, waiting, done }
    /// The chat's id (or the web tab's, for a web page).
    let id: String
    /// The tab of the AI it belongs to.
    let tab: String
    /// Its AI's colour.
    let color: Color
    /// How far its task list is; nil without one.
    let progress: Double?
    let state: State
    /// The chat to open (nil for a web page).
    let chat: String?
}

@MainActor
enum NotchBars {
    static let shown = 3

    /// Every chat that works, waits for you or finished unseen, in the order of the tabs: the AIs as in
    /// the top bar, each AI's chats as in its chat tabs (then the others).
    static func collect(settings: AppSettings, web: WebActivity, claude: ChatStore, codex: ChatStore, desktopRunning: Bool) -> [NotchBar] {
        var out: [NotchBar] = []
        for tab in settings.visibleTabs {
            let ai = AIColor.of(tab)
            let store: ChatStore? = tab.isAgent ? AgentStores.shared.existing(for: tab)
                : tab.id == WebTab.codex.id ? codex : tab.id == WebTab.claude.id && settings.claudeTabNative ? claude : nil
            guard let store else {
                // A web page: one bar while it writes, kept until you've looked.
                if web.busyTabs.contains(tab.id) || (tab.id == WebTab.claude.id && desktopRunning) {
                    out.append(NotchBar(id: tab.id, tab: tab.id, color: ai, progress: nil, state: .running, chat: nil))
                } else if web.unseenDone.contains(tab.id) {
                    out.append(NotchBar(id: tab.id, tab: tab.id, color: ai, progress: 1, state: .done, chat: nil))
                }
                continue
            }
            var ids = store.visiblePins.map(\.id) // the tabs as the row shows them
            for p in store.pins where !ids.contains(p.id) { ids.append(p.id) }
            if let open = store.selectedID, !ids.contains(open) { ids.insert(open, at: 0) }
            let waiting = Set(store.approvals.map(\.threadID)).union(store.elsewhere.filter { $0.value.status == "waiting" }.keys)
            let active = Set(store.threads.map(\.id).filter { store.isWorking($0) || store.doneChats.contains($0) || waiting.contains($0) })
                .union(waiting)
            ids = ids.filter(active.contains) + store.threads.map(\.id).filter { active.contains($0) && !ids.contains($0) }
            for id in ids {
                let state: NotchBar.State = waiting.contains(id) ? .waiting : store.isWorking(id) ? .running : .done
                let plan = store.plans[id]
                let progress: Double? = state == .done ? 1 : plan.flatMap { p in
                    p.isEmpty ? nil : p.reduce(0.0) { $0 + ($1.status == .completed ? 1 : $1.status == .inProgress ? 0.5 : 0) } / Double(p.count)
                }
                out.append(NotchBar(id: id, tab: tab.id, color: ai,
                                    progress: progress, state: state, chat: id))
            }
        }
        return out
    }

    /// The bars' width in the notch's wing.
    static func width(_ bars: [NotchBar], showBars: Bool = AppSettings.shared.notchProgressBars) -> CGFloat {
        let visible = showBars ? Array(bars.prefix(shown)) : []
        guard !bars.isEmpty else { return 0 }
        return CGFloat(visible.count) * barWidth + CGFloat(max(0, visible.count - 1)) * barGap + (showBars && bars.count > shown ? 18 : 0)
            + (bars.contains { $0.state == .waiting } ? 18 : 0)
            + (bars.contains { $0.state == .running } ? loaderWidth + (visible.isEmpty ? 0 : loaderGap) : 0)
    }

    /// The loader left of the bars: a column of dots, narrow enough that the wing needn't grow.
    static let loaderWidth: CGFloat = 3
    static let loaderGap: CGFloat = 2.5

    static let barWidth: CGFloat = 4
    static let barGap: CGFloat = 3
}

/// The bars, each AI's together in the order of the tabs, and "+N" past three.
struct NotchBarsView: View {
    let bars: [NotchBar]
    let height: CGFloat
    /// Off in settings: just the spinner and the hand.
    var showBars = AppSettings.shared.notchProgressBars

    var body: some View {
        let visible = showBars ? Array(bars.prefix(NotchBars.shown)) : []
        // In the order of the tabs (each AI's chats together), each in its AI's colour; evenly spaced.
        HStack(alignment: .center, spacing: NotchBars.barGap) {
            if bars.contains(where: { $0.state == .running }) {
                // Something is answering: dots lighting up from the bottom, like the bars fill.
                DotColumnLoader(height: height)
                    .padding(.trailing, NotchBars.loaderGap - NotchBars.barGap)
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
            }
            ForEach(visible) { bar in NotchBarView(bar: bar, height: height) }
            if bars.contains(where: { $0.state == .waiting }) {
                // Some chat waits for your decision (any of them, also past the three shown).
                PulsingHand(size: 11, color: .orange).padding(.leading, 3).transition(.scale(scale: 0.4).combined(with: .opacity))
            }
            if showBars, bars.count > NotchBars.shown {
                Text("+\(bars.count - NotchBars.shown)").font(.system(size: 9.5, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(.white.opacity(0.75)).fixedSize()
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: bars.map(\.id))
    }
}

/// One bar: a dim track, filled from the bottom as far as the answer's task list is (empty without one);
/// done it's full.
private struct NotchBarView: View {
    let bar: NotchBar
    let height: CGFloat

    var body: some View {
        let color = bar.color
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 2).fill(color.opacity(0.22))
            RoundedRectangle(cornerRadius: 2).fill(color)
                .frame(height: height * fill)
                .animation(.spring(response: 0.5, dampingFraction: 0.9), value: fill)
        }
        .frame(width: NotchBars.barWidth, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .help(bar.state == .done ? "Done" : bar.state == .waiting ? "Waiting for you" : "Working")
    }

    private var fill: Double {
        switch bar.state {
        case .done: 1
        case .running, .waiting: bar.progress.map { max(0.08, $0) } ?? 0 // no task list: just the empty track, nothing moving
        }
    }
}

/// The AIs at work, left of the notch, side by side in the order of the tabs (two at most, "+N" for more).
struct NotchAIStack: View {
    let tabs: [String]
    let size: CGFloat

    static func width(_ count: Int, size: CGFloat) -> CGFloat {
        size * CGFloat(min(count, 2)) + (count > 1 ? gap : 0) + (count > 2 ? 18 : 0)
    }

    /// The icons carry macOS's transparent margin: a slightly negative gap leaves about 2 pt between them.
    static let gap: CGFloat = -0.5

    var body: some View {
        HStack(spacing: 4) {
            HStack(spacing: Self.gap) {
            ForEach(Array(tabs.prefix(2)), id: \.self) { tab in
                SourceMark(source: tab, size: size, even: true)

                    .transition(.scale(scale: 0.5).combined(with: .opacity))
            }
            }
            if tabs.count > 2 {
                Text("+\(tabs.count - 2)").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.white.opacity(0.75))
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: tabs)
    }
}

/// Three small dots one above the other; a soft light runs up through them, again and again.
/// Three points wide, so it fits beside the bars without widening the notch. Core Animation runs it (like
/// `Spinner`): drawn by SwiftUI, it laid out the whole island 30 times a second, also open and out of sight.
struct DotColumnLoader: NSViewRepresentable {
    let height: CGFloat

    func makeNSView(context: Context) -> DotColumnView { DotColumnView() }
    func updateNSView(_ view: DotColumnView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DotColumnView, context: Context) -> CGSize? {
        CGSize(width: NotchBars.loaderWidth, height: height)
    }
}

final class DotColumnView: NSView {
    private let dots = (0..<3).map { _ in CALayer() }
    private static let period = 1.1

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        for dot in dots {
            dot.backgroundColor = .white
            dot.opacity = 0.25
            layer?.addSublayer(dot)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel("Working")
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        let d = NotchBars.loaderWidth, step = d + max(1.5, (bounds.height - d * 3) / 2 - 1)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (i, dot) in dots.enumerated() { // from the bottom up
            dot.bounds = CGRect(x: 0, y: 0, width: d, height: d)
            dot.cornerRadius = d / 2
            dot.position = CGPoint(x: bounds.midX, y: bounds.midY + CGFloat(i - 1) * step)
        }
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        dots.forEach { $0.removeAllAnimations() }
        guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        for (i, dot) in dots.enumerated() {
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0.25, 0.25, 1, 0.25, 0.25]
            let scale = CAKeyframeAnimation(keyPath: "transform.scale")
            scale.values = [0.8, 0.8, 1.1, 0.8, 0.8]
            for a in [fade, scale] { a.keyTimes = [0, 0.19, 0.5, 0.81, 1]; a.duration = Self.period }
            let light = CAAnimationGroup()
            light.animations = [fade, scale]
            light.duration = Self.period
            light.repeatCount = .infinity
            light.isRemovedOnCompletion = false
            // Counted from the same moment everywhere: a copy of the notch (`NotchGhost`) keeps in step with it.
            light.beginTime = (Double(i) * 0.22 - 1) * Self.period
            light.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 30)
            dot.add(light, forKey: "light")
        }
    }
}
