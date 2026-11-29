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
    private var shrinkTask: Task<Void, Never>?
    private var outsideClickMonitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var hostingView: NSView?
    private var pendingExpand: UUID?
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
        model.isExpanded ? collapse() : expand(focusComposer: true)
    }

    func togglePin() { model.isPinned.toggle() }

    func expand(focusComposer: Bool) {
        openTask?.cancel()
        closeTask?.cancel()
        shrinkTask?.cancel()
        if model.isExpanded, !model.presented { // reopened while a fade/slide/zoom close was running
            withAnimation(.easeOut(duration: 0.15)) { model.wingsVisible = false }
            withAnimation(settings.openAnimation.openAnimation(speedFactor)) { model.presented = true }
            installOutsideClickMonitor()
            if focusComposer { focus() }
            return
        }
        guard !model.isExpanded else {
            if focusComposer { focus() }
            return
        }
        model.geometry = NotchGeometry.current()
        updateExpandedSize()
        let target = expandedFrame()
        if panel.frame != target {
            // Grow the window first and lay the still-collapsed shape out under the notch with no
            // animation; otherwise SwiftUI animates it from the small window's old origin (the left).
            setFrame(target)
            hostingView?.layoutSubtreeIfNeeded()
            hostingView?.displayIfNeeded()
        }
        let token = UUID()
        pendingExpand = token
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pendingExpand == token else { return }
            self.pendingExpand = nil
            self.runOpenAnimation(self.settings.openAnimation)
            self.setFrame(self.panel.frame) // enable resize zones now that it's expanded
        }
        model.isHovering = isMouseOverPanel
        if focusComposer { focus() }
        let shown = indicator
        if shown.kind == .completed, let target = shown.target { jump(to: target) }
        activity.markSeen()
        web.markAllSeen()
        codex.markFinishedSeen()
        installOutsideClickMonitor()
    }

    /// Opens the island on a specific chat (from the notch or a notification).
    func open(_ target: IslandTarget) {
        jump(to: target)
        expand(focusComposer: true)
    }

    private func jump(to target: IslandTarget) {
        switch target {
        case .codex(let id):
            settings.selectedTab = .codex
            Task { await codex.open(id) }
        case .claude(let bridge):
            settings.selectedTab = .claude
            if let bridge, let url = URL(string: "https://claude.ai/code/\(bridge)") {
                RemoteWebViewPool.shared.show(url, in: .claude)
            }
        case .tab(let id):
            if let tab = settings.visibleTabs.first(where: { $0.id == id }) { settings.selectedTab = tab }
        }
    }

    func collapse() {
        openTask?.cancel()
        closeTask?.cancel()
        if pendingExpand != nil { // opened and closed within the same frame
            pendingExpand = nil
            layoutPanel()
            return
        }
        guard model.isExpanded else { return }
        model.isPinned = false
        removeOutsideClickMonitor()
        let style = settings.closeAnimation
        let duration = style.closeDuration(speedFactor)
        runCloseAnimation(style)
        setFrame(panel.frame) // hide resize zones right away
        shrinkTask = Task { [weak self] in
            if duration > 0 { try? await Task.sleep(for: .seconds(duration + 0.03)) } // after the style's own cleanup
            guard let self, !Task.isCancelled, !self.model.isExpanded else { return }
            self.returnFocus()
            self.layoutPanel()
            self.model.isHovering = self.isMouseOverPanel
        }
    }

    // MARK: - Animation styles

    private var speedFactor: Double { 1 / max(settings.animationSpeed, 0.1) }

    private func withoutAnimation(_ body: () -> Void) {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t, body)
    }

    private func runOpenAnimation(_ style: IslandAnimation) {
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
                guard let self, self.model.isExpanded else { return }
                withAnimation(style.openAnimation(k)) { self.model.presented = true }
            }
        }
    }

    private func runCloseAnimation(_ style: IslandAnimation) {
        let k = speedFactor
        model.transitionStyle = style
        switch style {
        case .island, .elastic:
            withAnimation(.easeIn(duration: 0.09 * k)) { model.contentVisible = false }
            withAnimation(style.closeAnimation(k).delay(0.03 * k)) { model.isExpanded = false }
            // Wings come back once the shape has mostly returned to the notch.
            withAnimation(.easeOut(duration: 0.22 * k).delay(0.16 * k)) { model.wingsVisible = true }
        case .instant:
            withoutAnimation { model.isExpanded = false; model.contentVisible = false; model.wingsVisible = true }
        case .fade, .slide, .zoom:
            withAnimation(style.closeAnimation(k)) { model.presented = false }
            let duration = style.closeDuration(k)
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
                guard let self, !self.model.presented else { return } // reopened meanwhile
                self.withoutAnimation {
                    self.model.isExpanded = false
                    self.model.contentVisible = false
                    self.model.presented = true // the collapsed notch is visible again
                }
                withAnimation(.easeOut(duration: 0.2 * k)) { self.model.wingsVisible = true }
            }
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
        let inside = inside || isMouseOverPanel
        model.isHovering = inside
        if inside {
            closeTask?.cancel()
            guard !model.isExpanded, settings.openOnHover else { return }
            openTask?.cancel()
            let delay = settings.activationDelayMs
            if delay <= 0 {
                expand(focusComposer: false)
            } else {
                openTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(Int(delay)))
                    guard let self, !Task.isCancelled, self.model.isHovering else { return }
                    self.expand(focusComposer: false)
                }
            }
        } else {
            openTask?.cancel()
            if model.isExpanded { scheduleAutoCollapse() }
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
        let over = isMouseOverPanel
        model.isHovering = over // trust the real position over the last tracking event
        if over, model.isExpanded {
            // A stale exit event must not close it. AppKit may not send another exit when the cursor
            // really leaves, so keep re-checking the real position until it does.
            scheduleAutoCollapse(after: 400)
            return
        }
        guard model.isExpanded, !model.isHovering, !model.isPinned, !model.isDragging,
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

    // MARK: - Layout

    private func updateExpandedSize() {
        let g = model.geometry
        let w = min(max(settings.panelWidth, 520), g.screenFrame.width - 40)
        let h = min(max(settings.panelHeight, 360), g.screenFrame.height - 40)
        model.expandedSize = CGSize(width: w, height: h)
    }

    /// Notch status: Claude Desktop chats plus any web tab that is generating a reply.
    private var indicator: IslandIndicator {
        let desktop = activity.indicator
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
        let indicator = self.indicator
        let k = 1 / max(settings.animationSpeed, 0.1)
        // Status change while the wings are out (e.g. working → done): the view cross-fades it.
        if indicator.kind != .none, model.shownIndicator != indicator {
            withAnimation(.spring(response: 0.36 * k, dampingFraction: 0.8)) { model.shownIndicator = indicator }
        }
        let target = targetCollapsedWidth()
        let current = model.collapsedWidth
        guard target != current else { return }
        let windowIsCollapsed = !model.isExpanded && panel.frame.height <= model.geometry.notchHeight + 1
        wingTask?.cancel()
        if model.isExpanded || !windowIsCollapsed {
            // Hidden behind the open panel: no animation needed.
            model.collapsedWidth = target
            model.wingContentVisible = indicator.kind != .none
            return
        }
        if target > current {
            // Appear: widen the window, grow the wings out of the notch, then fade the content in.
            setFrame(collapsedFrame(width: target))
            hostingView?.layoutSubtreeIfNeeded()
            hostingView?.displayIfNeeded()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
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
                guard let self, !Task.isCancelled, !self.model.isExpanded, self.model.collapsedWidth == target else { return }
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
        updateCollapsedWidth()
        updateExpandedSize()
        setFrame(model.isExpanded ? expandedFrame() : collapsedFrame())
    }

    private func setFrame(_ frame: CGRect) {
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        // Resize zones hug the visible shape; only while expanded.
        let m = IslandViewModel.shadowMargin
        let shape = CGRect(x: m, y: m, width: model.expandedSize.width, height: model.expandedSize.height)
        container.layoutResizeHandles(resizeHandles, shape: shape, cornerRadius: settings.cornerRadius,
                                      enabled: model.isExpanded && frame.height > model.geometry.notchHeight + 1)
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
