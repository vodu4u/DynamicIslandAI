import AppKit
import SwiftUI

/// Owns the panel and all open/close behaviour. Desktop chat state reaches it only as `IslandIndicator`.
final class IslandController {
    let model = IslandViewModel()
    private let activity: DesktopActivity
    private let web: WebActivity
    private let codex: CodexStore
    private let settings: AppSettings
    private let panel = IslandPanel()
    private let container = IslandContainerView()
    private var hotKey: HotKey?
    private var openTask: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?
    private var closeFallback: Task<Void, Never>?
    private var webHideTask: Task<Void, Never>?
    private var outsideClickMonitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var hostingView: NSView?
    /// Where the island is in its open/close cycle. The window frame depends only on this, so nothing
    /// that happens mid-animation (a setting, a status change, a screen event) can resize it early.
    private enum Phase { case collapsed, opening, expanded, closing }
    private var phase = Phase.collapsed
    /// Bumped on every open/close; delayed steps of an older transition see a stale value and stop.
    private var generation = 0
    /// The request the island already opened on (don't jump to it every time).
    private var lastRequestShown: String?
    private let resizeHandles: [ResizeHandleView] = [.left, .right, .bottom, .bottomLeft, .bottomRight].map { ResizeHandleView(edge: $0) }
    var onOpenSettings: (() -> Void)?

    init(activity: DesktopActivity, web: WebActivity, codex: CodexStore, settings: AppSettings) {
        self.activity = activity
        self.web = web
        self.codex = codex
        self.settings = settings
    }

    func start() {
        let root = IslandRootView(model: model, web: web, codex: codex, settings: settings)
        let hosting = NSHostingView(rootView: root)
        hostingView = hosting
        hosting.sizingOptions = [] // the controller, not SwiftUI, decides the window size
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        for handle in resizeHandles {
            handle.currentSize = { [weak self] in self?.model.expandedSize ?? .zero }
            handle.onResize = { [weak self] w, h in self?.resize(width: w, height: h) }
            handle.onResizeStateChanged = { [weak self] active in
                guard let self else { return }
                self.model.isResizing = active
                if !active, !self.model.isHovering { self.scheduleAutoCollapse() }
            }
            container.addSubview(handle) // above the SwiftUI content
        }
        hosting.frame = container.bounds
        panel.contentView = container
        Pointer.shared.panel = panel

        container.onHoverChanged = { [weak self] inside in self?.hoverChanged(inside) }
        container.onDragStateChanged = { [weak self] dragging in self?.dragChanged(dragging) }
        panel.onEscape = { [weak self] in self?.collapse() }

        model.collapse = { [weak self] in self?.collapse() }
        model.openSettings = { [weak self] in self?.collapse(); self?.onOpenSettings?() }
        model.makeKey = { [weak self] in self?.panel.makeKey() }

        hotKey = HotKey { [weak self] in self?.toggle() }
        applySettings()
        settings.addListener { [weak self] in self?.applySettings() }
        trackIndicator()
        observeSystem()

        layoutPanel()
        panel.orderFrontRegardless()
    }

    // MARK: - Public actions

    func toggle() {
        phase == .opening || phase == .expanded ? collapse() : expand(focusComposer: true)
    }

    func togglePin() { model.isPinned.toggle() }

    func expand(focusComposer: Bool) {
        openTask?.cancel()
        closeTask?.cancel()
        guard phase == .collapsed || phase == .closing else {
            if focusComposer { focus() }
            return
        }
        generation += 1
        let token = generation
        closeFallback?.cancel()
        wingTask?.cancel()
        webHideTask?.cancel()
        model.webVisible = true // wake the page before it appears
        if phase == .closing {
            phase = .expanded // the window is still full size: just play the panel back in
            reopenAnimation(settings.openAnimation)
            setFrame(panel.frame)
        } else {
            phase = .opening
            model.geometry = NotchGeometry.current()
            updateExpandedSize()
            // Grow the window first and lay the still-collapsed shape out under the notch with no
            // animation; otherwise SwiftUI animates it from the small window's old origin (the left).
            setFrame(expandedFrame())
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                self.phase = .expanded
                self.runOpenAnimation(self.settings.openAnimation, token: token)
                self.setFrame(self.expandedFrame()) // enable resize zones now that it's expanded
            }
        }
        Pointer.shared.start()
        model.isHovering = isMouseOverPanel
        if focusComposer { focus() }
        let shown = indicator
        let request = codex.approvals.first?.id ?? activity.waiting.first?.id
        let newRequest = shown.kind == .attention && request != lastRequestShown
        lastRequestShown = request
        if shown.kind == .completed || newRequest, let target = shown.target { jump(to: target, mayReload: false) }
        activity.markSeen()
        web.markAllSeen()
        codex.markFinishedSeen()
        installOutsideClickMonitor()
    }

    /// Opens the island on a specific chat (from the notch or a notification).
    func open(_ target: IslandTarget) {
        jump(to: target, mayReload: true)
        expand(focusComposer: true)
    }

    /// `mayReload`: an explicit request may load the chat's page; just opening the island must not
    /// reload what's on screen, it only switches chats inside the page when possible.
    private func jump(to target: IslandTarget, mayReload: Bool) {
        switch target {
        case .codex(let id):
            select(.codex)
            Task { await codex.open(id) }
        case .claude(let bridge):
            select(.claude)
            if let bridge, let url = URL(string: "https://claude.ai/code/\(bridge)") {
                RemoteWebViewPool.shared.show(url, in: .claude, mayReload: mayReload)
            }
        case .tab(let id):
            if let tab = settings.visibleTabs.first(where: { $0.id == id }) { select(tab) }
        }
    }

    private func select(_ tab: WebTab) {
        if settings.selectedTab != tab { settings.selectedTab = tab }
    }

    func collapse() {
        openTask?.cancel()
        closeTask?.cancel()
        guard phase == .opening || phase == .expanded else { return }
        generation += 1
        let token = generation
        model.isPinned = false
        removeOutsideClickMonitor()
        updateCollapsedWidth() // hidden behind the panel, so it can snap to the current status
        if phase == .opening { // opened and closed within the same frame
            finishClose()
            return
        }
        phase = .closing
        setFrame(panel.frame) // hide resize zones right away
        runCloseAnimation(settings.closeAnimation, token: token)
        // Normally the animation's own completion ends the close; this only covers a lost one.
        let limit = settings.closeAnimation.closeDuration(speedFactor) + 1.5
        closeFallback = Task { [weak self] in
            try? await Task.sleep(for: .seconds(limit))
            guard let self, !Task.isCancelled else { return }
            self.closeAnimationEnded(token)
        }
    }

    /// The panel has visually gone: show the notch again, then (next frame) shrink the window.
    private func closeAnimationEnded(_ token: Int) {
        guard generation == token, phase == .closing else { return }
        closeFallback?.cancel()
        if model.isExpanded || !model.presented {
            withoutAnimation {
                model.isExpanded = false
                model.contentVisible = false
                model.presented = true
            }
            withAnimation(.easeOut(duration: 0.2 * speedFactor)) { model.wingsVisible = true }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == token, self.phase == .closing else { return }
            self.finishClose()
        }
    }

    private func finishClose() {
        phase = .collapsed
        Pointer.shared.stop()
        setFrame(collapsedFrame())
        returnFocus()
        model.isHovering = isMouseOverPanel
        animateWings() // a status that changed while closing
        // Hiding the page is costly (so is waking it), so do it well after the animation, and not
        // at all if the island is reopened soon.
        webHideTask?.cancel()
        webHideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(300))
            guard let self, !Task.isCancelled, self.phase == .collapsed else { return }
            self.model.webVisible = false
        }
    }

    // MARK: - Animation styles

    private var speedFactor: Double { 1 / max(settings.animationSpeed, 0.1) }

    private func withoutAnimation(_ body: () -> Void) {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t, body)
    }

    private func runOpenAnimation(_ style: IslandAnimation, token: Int) {
        let k = speedFactor
        model.transitionStyle = style
        withAnimation(.easeOut(duration: 0.2 * k)) { model.wingsVisible = false }
        switch style {
        case .island, .elastic:
            withoutAnimation { model.presented = true }
            withAnimation(style.openAnimation(k)) { model.isExpanded = true }
            withAnimation(.easeOut(duration: 0.18 * k).delay(0.05 * k)) { model.contentVisible = true }
        case .instant:
            withoutAnimation { model.presented = true; model.isExpanded = true; model.contentVisible = true }
        case .fade, .slide, .zoom:
            // Full panel appears at once (hidden), then its presentation animates as one piece.
            withoutAnimation { model.presented = false; model.isExpanded = true; model.contentVisible = true }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                withAnimation(style.openAnimation(k)) { self.model.presented = true }
            }
        }
    }

    /// Reopened mid-close: continue from whatever is on screen.
    private func reopenAnimation(_ style: IslandAnimation) {
        let k = speedFactor
        withAnimation(.easeOut(duration: 0.15 * k)) { model.wingsVisible = false }
        withAnimation(style == .instant ? nil : style.openAnimation(k)) {
            model.presented = true
            model.isExpanded = true
            model.contentVisible = true
        }
    }

    private func runCloseAnimation(_ style: IslandAnimation, token: Int) {
        let k = speedFactor
        model.transitionStyle = style
        let ended = { [weak self] in self?.closeAnimationEnded(token) ?? () }
        switch style {
        case .island, .elastic:
            withAnimation(.easeIn(duration: 0.09 * k)) { model.contentVisible = false }
            withAnimation(style.closeAnimation(k).delay(0.03 * k), completionCriteria: .removed) {
                model.isExpanded = false
            } completion: { ended() }
            // Wings come back once the shape has mostly returned to the notch.
            withAnimation(.easeOut(duration: 0.22 * k).delay(0.16 * k)) { model.wingsVisible = true }
        case .instant:
            withoutAnimation { model.isExpanded = false; model.contentVisible = false; model.presented = true; model.wingsVisible = true }
            ended()
        case .fade, .slide, .zoom:
            withAnimation(style.closeAnimation(k), completionCriteria: .removed) {
                model.presented = false
            } completion: { ended() }
        }
    }

    /// Settings → Preview: open, then close, with the chosen styles.
    func previewAnimations() {
        model.isPinned = false
        expand(focusComposer: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.collapse()
        }
    }

    // MARK: - Hover / close guards

    /// Real cursor position, not just the last tracking event. Tracking areas are rebuilt whenever the
    /// panel resizes and can report a spurious "exit"; the top edge is the screen edge, where the cursor
    /// sits exactly on the window's border, so it gets a little slack.
    private var isMouseOverPanel: Bool {
        let p = NSEvent.mouseLocation
        let f = panel.frame
        let slack: CGFloat = 3
        return p.x >= f.minX - 1 && p.x <= f.maxX + 1 && p.y >= f.minY - 1 && p.y <= f.maxY + slack
    }

    private func hoverChanged(_ inside: Bool) {
        // Ignore an "exit" while the cursor is in fact still over the panel (e.g. at the very top edge).
        var inside = inside || isMouseOverPanel
        // While closing, the window is still full size but mostly empty: only the notch reopens it.
        if phase == .closing { inside = collapsedFrame().insetBy(dx: -4, dy: -4).contains(NSEvent.mouseLocation) }
        model.isHovering = inside
        if inside {
            closeTask?.cancel()
            guard phase == .collapsed || phase == .closing, settings.openOnHover else { return }
            openTask?.cancel()
            let delay = settings.activationDelayMs
            if delay <= 0 {
                expand(focusComposer: false)
            } else {
                openTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(Int(delay)))
                    guard let self, !Task.isCancelled, self.model.isHovering, self.isMouseOverPanel else { return }
                    self.expand(focusComposer: false)
                }
            }
        } else {
            openTask?.cancel()
            if phase == .opening || phase == .expanded { scheduleAutoCollapse() }
        }
    }

    private func scheduleAutoCollapse(after ms: Double? = nil) {
        closeTask?.cancel()
        let delay = ms ?? settings.closingDelayMs
        closeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(max(delay, 0))))
            guard let self, !Task.isCancelled else { return }
            self.autoCollapseIfAllowed()
        }
    }

    private func autoCollapseIfAllowed() {
        guard phase == .opening || phase == .expanded else { return }
        let over = isMouseOverPanel
        model.isHovering = over // trust the real position over the last tracking event
        if over {
            // A stale exit event must not close it. AppKit may not send another exit when the cursor
            // really leaves, so keep re-checking the real position until it does.
            scheduleAutoCollapse(after: 400)
            return
        }
        guard !model.isHovering, !model.isPinned, !model.isDragging,
              !model.isMenuOpen, !model.isDialogOpen, !model.isResizing else { return }
        if model.isTypingRecently {
            scheduleAutoCollapse(after: 700) // re-check once the user pauses typing
            return
        }
        collapse()
    }

    private func dragChanged(_ dragging: Bool) {
        model.isDragging = dragging
        if dragging {
            expand(focusComposer: false)
        } else if !model.isHovering, model.isExpanded {
            scheduleAutoCollapse()
        }
    }

    private func installOutsideClickMonitor() {
        removeOutsideClickMonitor()
        // Global monitors only see clicks in *other* apps; mouse monitoring needs no Accessibility.
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.model.isPinned, !self.model.isDialogOpen else { return }
                self.collapse()
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let m = outsideClickMonitor { NSEvent.removeMonitor(m) }
        outsideClickMonitor = nil
    }

    // MARK: - Focus

    private func focus() {
        panel.makeKey()
        // Put the cursor straight into the service's own message box.
        guard !settings.selectedTab.isNative else { return } // Codex: its own field takes focus on click
        let web = RemoteWebViewPool.shared.webView(for: settings.selectedTab, model: model)
        web.isHidden = false // it's hidden while collapsed; a hidden view can't take focus
        panel.makeFirstResponder(web)
        web.focusMessageInput()
    }

    /// Our app never activates, so ordering the key panel out hands key status straight back
    /// to the active app's window (Roblox Studio).
    private func returnFocus() {
        // Safety net: if anything (e.g. a web page) activated AI Island, give activation back to the
        // previous app (Roblox Studio) — unless the user opened our Settings window on purpose.
        let settingsOpen = NSApp.windows.contains { $0 !== panel && $0.isVisible && $0.styleMask.contains(.titled) }
        if NSApp.isActive, !settingsOpen { NSApp.deactivate() }
        guard panel.isKeyWindow else { return }
        panel.orderOut(nil)
        panel.orderFrontRegardless()
    }

    /// For the self-check: what's wrong with the current state, if anything.
    func inconsistency(settled: Bool) -> String? {
        func at(_ f: CGRect) -> Bool { panel.frame.insetBy(dx: -1, dy: -1).contains(f) && f.insetBy(dx: -1, dy: -1).contains(panel.frame) }
        let full = at(expandedFrame()), small = at(collapsedFrame())
        switch phase {
        case .opening where !full: return "opening in a small window"
        case .expanded where !full: return "open in a small window"
        case .expanded where settled && !(model.isExpanded && model.presented && model.contentVisible): return "open but not shown"
        case .closing where !full: return "window shrank during the close animation"
        case .closing where settled: return "close never ended"
        case .collapsed where settled && !small: return "closed but the window is \(panel.frame), not \(collapsedFrame())"
        case .collapsed where model.isExpanded || !model.presented: return "closed but drawn open"
        default: return nil
        }
    }

    // MARK: - Layout

    private func updateExpandedSize() {
        let g = model.geometry
        let w = min(max(settings.panelWidth, 520), g.screenFrame.width - 40)
        let h = min(max(settings.panelHeight, 360), g.screenFrame.height - 40)
        model.expandedSize = CGSize(width: w, height: h)
    }

    /// Notch status: Claude Desktop chats plus any web tab that is generating a reply.
    private var indicator: IslandIndicator {
        if let waiting = codex.approvals.first {
            return IslandIndicator(kind: .attention, source: WebTab.codex.id, target: .codex(threadID: waiting.threadID))
        }
        let desktop = activity.indicator
        if desktop.kind == .attention { return desktop }
        var busy = web.busyTabs
        // The Claude tab shows the same Desktop chats (Remote Control): don't count a running chat twice.
        if desktop.kind == .running { busy.remove(WebTab.claude.id) }
        if desktop.kind == .running || !busy.isEmpty {
            return IslandIndicator(kind: .running, activeCount: desktop.activeCount + busy.count,
                                   source: desktop.kind == .running ? nil : busy.sorted().first)
        }
        if desktop.kind == .completed { return desktop }
        if web.unseenDone.contains(WebTab.codex.id), let thread = codex.unseenFinished {
            return IslandIndicator(kind: .completed, source: WebTab.codex.id, title: thread.title, target: .codex(threadID: thread.id))
        }
        if let done = web.unseenDone.sorted().first {
            return IslandIndicator(kind: .completed, source: done, target: .tab(done))
        }
        return IslandIndicator()
    }

    private func targetCollapsedWidth() -> CGFloat {
        let wing: CGFloat = settings.compactIndicator ? 24 : 36
        let hasIndicator = indicator.kind != .none
        return model.geometry.notchWidth + (hasIndicator ? wing * 2 : 0)
    }

    private func updateCollapsedWidth() {
        model.collapsedWidth = targetCollapsedWidth()
        let indicator = self.indicator
        if indicator.kind != .none { model.shownIndicator = indicator }
        model.wingContentVisible = indicator.kind != .none
    }

    private var wingTask: Task<Void, Never>?

    /// Wings (provider icon + status) grow out of the notch and shrink back smoothly. Like opening:
    /// widen the window first with the shape unchanged, then animate the shape on the next frame.
    private func animateWings() {
        // Mid-open/close a width change would cut the running animation; it's picked up when closing ends.
        guard phase == .collapsed else { return }
        let indicator = self.indicator
        let k = 1 / max(settings.animationSpeed, 0.1)
        // Status change while the wings are out (e.g. working → done): the view cross-fades it.
        if indicator.kind != .none, model.shownIndicator != indicator {
            withAnimation(.spring(response: 0.36 * k, dampingFraction: 0.8)) { model.shownIndicator = indicator }
        }
        let target = targetCollapsedWidth()
        let current = model.collapsedWidth
        guard target != current else { return }
        wingTask?.cancel()
        if target > current {
            // Appear: widen the window, grow the wings out of the notch, then fade the content in.
            setFrame(collapsedFrame(width: target))
            DispatchQueue.main.async { [weak self] in
                guard let self, self.phase == .collapsed else { return }
                // Smooth curve, no overshoot: the black island grows evenly instead of popping.
                withAnimation(.smooth(duration: 0.45 * k)) { self.model.collapsedWidth = target }
                withAnimation(.easeOut(duration: 0.24 * k).delay(0.18 * k)) { self.model.wingContentVisible = true }
            }
        } else {
            // Disappear: fade the content out first (it stays rendered), then retract the wings,
            // then shrink the window once the shape is back inside the notch.
            withAnimation(.easeIn(duration: 0.16 * k)) { model.wingContentVisible = false }
            withAnimation(.smooth(duration: 0.4 * k).delay(0.1 * k)) { model.collapsedWidth = target }
            wingTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(0.55 * k))
                guard let self, !Task.isCancelled, self.phase == .collapsed, self.model.collapsedWidth == target else { return }
                self.setFrame(self.collapsedFrame(width: target))
            }
        }
    }

    private func expandedFrame() -> CGRect {
        let g = model.geometry
        let m = IslandViewModel.shadowMargin
        let w = model.expandedSize.width + m * 2
        let h = model.expandedSize.height + m
        return CGRect(x: g.centerX - w / 2, y: g.top - h, width: w, height: h)
    }

    private func collapsedFrame(width: CGFloat? = nil) -> CGRect {
        let g = model.geometry
        let w = width ?? model.collapsedWidth
        return CGRect(x: g.centerX - w / 2, y: g.top - g.notchHeight, width: w, height: g.notchHeight)
    }

    private func layoutPanel() {
        updateExpandedSize()
        if phase == .collapsed {
            wingTask?.cancel()
            updateCollapsedWidth()
            setFrame(collapsedFrame())
        } else {
            setFrame(expandedFrame())
        }
    }

    private func setFrame(_ frame: CGRect) {
        if panel.frame != frame {
            // Resize and re-lay out in one go, so no frame shows the old layout in the new window.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            panel.setFrame(frame, display: false)
            hostingView?.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
            CATransaction.commit()
        }
        // Resize zones hug the visible shape; only while expanded.
        let m = IslandViewModel.shadowMargin
        let shape = CGRect(x: m, y: m, width: model.expandedSize.width, height: model.expandedSize.height)
        container.layoutResizeHandles(resizeHandles, shape: shape, cornerRadius: settings.cornerRadius,
                                      enabled: phase == .expanded)
    }

    /// Live resize from the edge/corner zones (limits keep it usable and on screen).
    private func resize(width: CGFloat, height: CGFloat) {
        let g = model.geometry
        settings.panelWidth = min(max(width, 520), g.screenFrame.width - 40).rounded()
        settings.panelHeight = min(max(height, 360), g.screenFrame.height - 40).rounded()
    }

    // MARK: - Settings & system events

    private func applySettings() {
        var behavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        if settings.showInFullscreen { behavior.insert(.fullScreenAuxiliary) }
        panel.collectionBehavior = behavior
        panel.sharingType = settings.showInScreenshots ? .readOnly : .none
        hotKey?.register(settings.hotKey)
        let wasExpanded = model.isExpanded
        layoutPanel()
        if wasExpanded { model.isHovering = isMouseOverPanel || model.isHovering }
    }

    /// Re-layout when the indicator changes (wings appear/disappear) — event-driven, no polling.
    private func trackIndicator() {
        withObservationTracking {
            _ = indicator
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.animateWings()
                self.trackIndicator()
            }
        }
    }

    private func observeSystem() {
        let nc = NotificationCenter.default
        let relayout: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.model.geometry = NotchGeometry.current()
                self.layoutPanel()
                self.panel.orderFrontRegardless()
            }
        }
        observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main, using: relayout))
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: relayout))
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.panel.orderFrontRegardless() }
        })
        observers.append(nc.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.isMenuOpen = true }
        })
        observers.append(nc.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.model.isMenuOpen = false
                if self.model.isExpanded, !self.model.isHovering { self.scheduleAutoCollapse() }
            }
        })
    }
}
