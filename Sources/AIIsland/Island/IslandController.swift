import AppKit
import ApplicationServices
import SwiftUI

/// Owns the panel and all open/close behaviour, and shows app windows (tabs) inside the island.
/// Desktop chat state reaches it only as `IslandIndicator`.
final class IslandController {
    let model = IslandViewModel()
    let shelf = WindowShelf()
    private let catcher = WindowCatcher()
    private let backdrop = WindowBackdrop()
    private let edgeResizer = EdgeResizer()
    private let mirror = WindowMirror()
    private lazy var mirrorView = MirrorView(displayLayer: mirror.displayLayer)
    private var liveMouseMonitor: Any?
    /// The app that was frontmost before a tab's app was activated; gets focus back on close.
    private var previousApp: NSRunningApplication?
    private let activity: DesktopActivity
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

    init(activity: DesktopActivity, settings: AppSettings) {
        self.activity = activity
        self.settings = settings
    }

    func start() {
        let root = IslandRootView(model: model, activity: activity, shelf: shelf, settings: settings)
        let hosting = NSHostingView(rootView: root)
        hostingView = hosting
        hosting.sizingOptions = [] // the controller, not SwiftUI, decides the window size
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        for handle in resizeHandles + edgeResizer.handles {
            handle.currentSize = { [weak self] in self?.model.expandedSize ?? .zero }
            handle.onResize = { [weak self] w, h in self?.resize(width: w, height: h) }
            handle.onResizeStateChanged = { [weak self] active in
                guard let self else { return }
                self.model.isResizing = active
                if !active, !self.model.isHovering { self.scheduleAutoCollapse() }
            }
            if !edgeResizer.handles.contains(where: { $0 === handle }) {
                container.addSubview(handle) // above the SwiftUI content
            }
        }
        hosting.frame = container.bounds
        panel.contentView = container

        container.onHoverChanged = { [weak self] inside in self?.hoverChanged(inside) }
        container.onDragStateChanged = { [weak self] dragging in self?.dragChanged(dragging) }
        panel.onEscape = { [weak self] in self?.collapse() }

        model.collapse = { [weak self] in self?.collapse() }
        model.openSettings = { [weak self] in self?.collapse(); self?.onOpenSettings?() }
        model.makeKey = { [weak self] in self?.panel.makeKey() }
        model.mirrorView = mirrorView
        mirrorView.onEscape = { [weak self] in self?.collapse() }
        mirrorView.onKeystroke = { [weak self] in self?.model.lastKeystroke = Date() }
        model.selectTab = { [weak self] tab in self?.select(tab) }
        model.releaseTab = { [weak self] tab in self?.release(tab) }

        catcher.dropZone = { [weak self] in self?.dropZone ?? .zero }
        catcher.onTargetChanged = { [weak self] inside in self?.setDropTargeted(inside) }
        catcher.onDrop = { [weak self] window, frame in self?.adopt(window, originalFrame: frame) }
        catcher.start()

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
        Permissions.shared.refresh()
        updateTitleBarExtra()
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
            self.scheduleGoLive()
        }
        if let tab = shelf.selected {
            model.snapshot = tab.snapshot
        }
        model.isHovering = isMouseOverPanel
        if focusComposer { focus() }
        activity.markSeen()
        installOutsideClickMonitor()
    }

    func collapse() {
        openTask?.cancel()
        closeTask?.cancel()
        goLiveTask?.cancel()
        if model.isLive {
            leaveLive { [weak self] in self?.performCollapse() }
            return
        }
        if model.isMirroring {
            leaveMirror { [weak self] in self?.performCollapse() }
            return
        }
        performCollapse()
    }

    private func performCollapse() {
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
        if p.x >= f.minX - 1 && p.x <= f.maxX + 1 && p.y >= f.minY - 1 && p.y <= f.maxY + slack { return true }
        // Live: the app window (on the backdrop) counts as part of the island.
        // Generous margin: it includes the resize zones around the window's edges.
        if model.isLive, let b = backdrop.frame, b.insetBy(dx: -14, dy: -14).contains(p) { return true }
        return false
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
        if model.isMirroring, Date().timeIntervalSince(model.lastKeystroke) < 2 {
            scheduleAutoCollapse(after: 700) // don't close mid-sentence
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
                if self.isMouseOverPanel { return } // a click in the live app window is "inside"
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
        if model.isLive, let tab = shelf.selected {
            tab.window.activateApp()
            tab.window.raise()
        } else {
            panel.makeKey()
        }
    }

    /// Gives focus back to where the user was (e.g. Roblox Studio) after a tab's app was in front.
    private func returnFocus() {
        if let app = previousApp, !app.isTerminated {
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(app.processIdentifier),
                                         kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
        previousApp = nil
        let settingsOpen = NSApp.windows.contains { $0 !== panel && $0.isVisible && $0.styleMask.contains(.titled) }
        if NSApp.isActive, !settingsOpen { NSApp.deactivate() }
        guard panel.isKeyWindow else { return }
        panel.orderOut(nil)
        panel.orderFrontRegardless()
    }

    // MARK: - Window tabs

    private var goLiveTask: Task<Void, Never>?

    /// Island body geometry (AppKit coordinates).
    private var islandBody: CGRect {
        let g = model.geometry
        let w = model.expandedSize.width, h = model.expandedSize.height
        return CGRect(x: g.centerX - w / 2, y: g.top - h, width: w, height: h)
    }

    /// Where the app window goes: its top is placed so its own title bar (traffic lights) lies exactly in
    /// the header row, under the tabs; its content starts right below the header. (macOS lets windows sit
    /// under the menu bar when placed programmatically.)
    private var contentRect: CGRect {
        let b = islandBody, border = IslandLayout.border
        return CGRect(x: b.minX + border, y: b.minY + border,
                      width: b.width - 2 * border,
                      height: b.height - (model.headerHeight - model.windowTitleBar) - border)
    }

    private func updateTitleBarExtra() {
        let extra = Permissions.shared.accessibility ? (shelf.selected?.titleBarHeight ?? 0) : 0
        if model.windowTitleBar != extra { withoutAnimation { model.windowTitleBar = extra } }
    }

    private var backdropRect: CGRect {
        let b = islandBody
        return CGRect(x: b.minX, y: b.minY, width: b.width, height: b.height - model.headerHeight)
    }

    /// Panel frame while live: just the header strip (the window below belongs to its app).
    private func liveFrame() -> CGRect {
        let g = model.geometry, m = IslandViewModel.shadowMargin, w = model.expandedSize.width
        return CGRect(x: g.centerX - w / 2 - m, y: g.top - model.headerHeight, width: w + 2 * m, height: model.headerHeight)
    }

    /// Notch area that accepts dragged windows (AppKit coordinates).
    private var dropZone: CGRect {
        let g = model.geometry
        let w = g.notchWidth + 280
        return CGRect(x: g.centerX - w / 2, y: g.top - 70, width: w, height: 72)
    }

    private func scheduleGoLive() {
        goLiveTask?.cancel()
        let delay = settings.openAnimation == .instant ? 0 : 0.36 * speedFactor
        goLiveTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard let self, !Task.isCancelled else { return }
            self.goLive()
        }
    }

    /// Moves the selected window into the island and hands it the front — or, over a full-screen app
    /// (where macOS won't show another app's window), mirrors it inside the island instead.
    private func goLive() {
        guard model.isExpanded, !model.isLive, !model.isMirroring, Permissions.shared.accessibility else { return }
        shelf.cleanUpDeadTabs()
        guard let tab = shelf.selected else { return }
        // The real window can only be shown on the Space where it lives. Over a full-screen app (or on
        // another desktop) it isn't on screen at all — mirror it instead, and don't activate its app
        // (that would pull the user out of the full-screen Space).
        if settings.windowModeRaw == "always" || !isOnCurrentSpace(tab) || isFrontmostAppFullScreen() {
            goMirror(tab)
            return
        }
        if previousApp == nil, let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != tab.window.pid, front != NSRunningApplication.current {
            previousApp = front
        }
        showWindow(tab)
        backdrop.show(frame: backdropRect, cornerRadius: settings.cornerRadius, glass: settings.liquidGlass, below: tab.windowID)
        edgeResizer.show(around: backdropRect, cornerRadius: settings.cornerRadius)
        tab.window.activateApp()
        tab.window.raise()
        // Swap the still image for the real window once it has been drawn in place.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self, self.model.isExpanded, self.shelf.selected?.id == tab.id else { return }
            self.withoutAnimation { self.model.isLive = true }
            self.setFrame(self.liveFrame())
            self.model.snapshot = nil
            self.installLiveMouseMonitor()
        }
    }

    /// Takes a fresh still image, puts the island's full body back over the window, parks the window.
    private func leaveLive(then completion: @escaping () -> Void) {
        guard model.isLive, let tab = shelf.selected else { return completion() }
        removeLiveMouseMonitor()
        Task { [weak self] in
            guard let self else { return }
            await self.shelf.updateSnapshot(tab)
            self.model.snapshot = tab.snapshot
            self.withoutAnimation { self.model.isLive = false }
            self.setFrame(self.expandedFrame())
            self.hostingView?.layoutSubtreeIfNeeded()
            self.hostingView?.displayIfNeeded()
            self.backdrop.hide()
            self.edgeResizer.hide()
            self.shelf.park(tab)
            self.returnFocus()
            completion()
        }
    }

    private func select(_ tab: WindowTab) {
        let current = shelf.selected
        guard current?.id != tab.id || !(model.isLive || model.isMirroring) else { return }
        if model.isMirroring {
            leaveMirror(keepExpanded: true) { [weak self] in
                guard let self else { return }
                self.shelf.selectedID = tab.id
                self.updateTitleBarExtra()
                self.goLive()
            }
            return
        }
        if model.isLive, let current {
            // Swap windows in place.
            Task { await shelf.updateSnapshot(current) }
            shelf.park(current)
            shelf.selectedID = tab.id
            updateTitleBarExtra()
            setFrame(liveFrame())
            showWindow(tab)
            backdrop.show(frame: backdropRect, cornerRadius: settings.cornerRadius, glass: settings.liquidGlass, below: tab.windowID)
            tab.window.activateApp()
            tab.window.raise()
        } else {
            shelf.selectedID = tab.id
            updateTitleBarExtra()
            model.snapshot = tab.snapshot
            if model.isExpanded { goLive() } else { expand(focusComposer: true) }
        }
    }

    private func release(_ tab: WindowTab) {
        let wasLiveTab = model.isLive && shelf.selected?.id == tab.id
        if wasLiveTab {
            removeLiveMouseMonitor()
            backdrop.hide()
            edgeResizer.hide()
            withoutAnimation { model.isLive = false }
            setFrame(expandedFrame())
        }
        shelf.release(tab)
        updateTitleBarExtra()
        model.snapshot = shelf.selected?.snapshot
        if wasLiveTab, shelf.selected != nil { goLive() }
    }

    /// A window was dropped on the notch: it becomes a tab and the island opens on it.
    private func adopt(_ window: AXWindow, originalFrame: CGRect) {
        guard let tab = shelf.adopt(window, originalFrame: originalFrame) else { return }
        Task { await shelf.updateSnapshot(tab) }
        if model.isLive { leaveLive { [weak self] in self?.select(tab) } } else { select(tab) }
    }

    private func setDropTargeted(_ on: Bool) {
        guard model.dropTargeted != on else { return }
        withAnimation(.smooth(duration: 0.25)) { model.dropTargeted = on }
        animateWings()
    }

    // MARK: - Mirror (over full-screen apps)

    /// Whether the (parked) window is on the Space the user is looking at. A parked window still has a
    /// pixel on screen, so it is listed as on-screen only when its Space is the current one.
    private func isOnCurrentSpace(_ tab: WindowTab) -> Bool {
        guard let id = tab.windowID else { return true }
        let onScreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return onScreen.contains { ($0[kCGWindowNumber as String] as? CGWindowID) == id }
    }

    private func isFrontmostAppFullScreen() -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication, app != NSRunningApplication.current else { return false }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { return false }
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(window as! AXUIElement, "AXFullScreen" as CFString, &value)
        return (value as? Bool) == true
    }

    private func goMirror(_ tab: WindowTab) {
        // The real window stays parked but takes the island's content size, so the mirror is 1:1.
        let size = ScreenCoordinates.toTopLeft(contentRect).size
        tab.window.setSize(size)
        shelf.park(tab)
        mirrorView.target = MirrorView.Target(pid: tab.window.pid, windowID: tab.windowID,
                                              windowFrame: { tab.window.frame }, titleBarHeight: tab.titleBarHeight)
        Task { [weak self] in
            guard let self, let id = tab.windowID else { return }
            let ok = await self.mirror.start(windowID: id)
            guard self.model.isExpanded, self.shelf.selected?.id == tab.id else { return }
            guard ok else {
                // No Screen Recording or capture failed: at least show the last still image.
                self.model.snapshot = tab.snapshot
                return
            }
            self.model.isMirroring = true
            self.model.snapshot = nil
            self.panel.makeKey()
            self.panel.makeFirstResponder(self.mirrorView)
        }
    }

    private func leaveMirror(keepExpanded: Bool = false, then completion: @escaping () -> Void) {
        guard model.isMirroring, let tab = shelf.selected else { return completion() }
        Task { [weak self] in
            guard let self else { return }
            await self.shelf.updateSnapshot(tab)
            self.model.snapshot = tab.snapshot
            self.model.isMirroring = false
            await self.mirror.stop()
            self.mirrorView.target = nil
            completion()
        }
    }

    /// While live, the cursor is over another app's window, so our own tracking areas don't see it.
    private func installLiveMouseMonitor() {
        removeLiveMouseMonitor()
        liveMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.model.isLive else { return }
                let over = self.isMouseOverPanel
                if over != self.model.isHovering { self.hoverChanged(over) }
            }
        }
    }

    private func removeLiveMouseMonitor() {
        if let m = liveMouseMonitor { NSEvent.removeMonitor(m) }
        liveMouseMonitor = nil
    }

    /// Puts every window back where it was (on quit).
    func releaseAllWindows() {
        removeLiveMouseMonitor()
        backdrop.hide()
        edgeResizer.hide()
        shelf.releaseAll()
    }

    // MARK: - Layout

    private func updateExpandedSize() {
        let g = model.geometry
        var w = min(max(settings.panelWidth, 520), g.screenFrame.width - 40)
        var h = min(max(settings.panelHeight, 360), g.screenFrame.height - 40)
        // A window whose app limits its size: the island hugs it instead of leaving empty space.
        if let fitted = shelf.selected?.fittedBodySize {
            w = min(w, fitted.width)
            h = min(h, fitted.height)
        }
        model.expandedSize = CGSize(width: w, height: h)
    }

    /// Puts the window into the island; if its app refuses the size (max/min limits), the island
    /// adapts to the size the window actually took.
    private func showWindow(_ tab: WindowTab) {
        let requested = ScreenCoordinates.toTopLeft(contentRect)
        shelf.show(tab, in: requested)
        guard let actual = tab.window.frame else { return }
        let dw = actual.width - requested.width, dh = actual.height - requested.height
        guard abs(dw) > 2 || abs(dh) > 2 else { return }
        let border = IslandLayout.border
        let body = CGSize(width: actual.width + 2 * border,
                          height: actual.height + (model.headerHeight - model.windowTitleBar) + border)
        tab.fittedBodySize = body
        withoutAnimation { model.expandedSize = body }
        shelf.show(tab, in: ScreenCoordinates.toTopLeft(contentRect)) // re-centre at the fitted size
        if model.isLive { setFrame(liveFrame()) }
    }

    private func targetCollapsedWidth() -> CGFloat {
        if model.dropTargeted { return model.geometry.notchWidth + 2 * 44 }
        let wing: CGFloat = settings.compactIndicator ? 24 : 36
        let hasIndicator = activity.indicator.kind != .none
        return model.geometry.notchWidth + (hasIndicator ? wing * 2 : 0)
    }

    private func updateCollapsedWidth() {
        model.collapsedWidth = targetCollapsedWidth()
        let indicator = activity.indicator
        if indicator.kind != .none { model.shownIndicator = indicator }
        model.wingContentVisible = indicator.kind != .none
    }

    private var wingTask: Task<Void, Never>?

    /// Wings (provider icon + status) grow out of the notch and shrink back smoothly. Like opening:
    /// widen the window first with the shape unchanged, then animate the shape on the next frame.
    private func animateWings() {
        let indicator = activity.indicator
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
        setFrame(!model.isExpanded ? collapsedFrame() : (model.isLive ? liveFrame() : expandedFrame()))
        if model.isLive, let tab = shelf.selected { // settings changed while live: refit the window
            showWindow(tab)
            backdrop.show(frame: backdropRect, cornerRadius: settings.cornerRadius, glass: settings.liquidGlass, below: tab.windowID)
            edgeResizer.show(around: backdropRect, cornerRadius: settings.cornerRadius)
        }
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
        shelf.selected?.fittedBodySize = nil // the user chose a size; the app may limit it again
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
            _ = activity.indicator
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
