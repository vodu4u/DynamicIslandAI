import AppKit
import WebKit
import SwiftUI

/// Owns the panel and all open/close behaviour. Desktop chat state reaches it only as `IslandIndicator`.
final class IslandController {
    let model = IslandViewModel()
    private let activity: DesktopActivity
    private let web: WebActivity
    private let codex: ChatStore
    private let claude: ChatStore
    private let settings: AppSettings
    let panel = IslandPanel()
    private let container = IslandContainerView()
    private var hotKey: HotKey?
    private var pinHotKey: HotKey?
    /// Tab keys taken from the system only while the pointer is over the open island, so they work there
    /// even when another app is focused (and keystrokes sent by mouse tools reach the island).
    private var nextTabHotKey: HotKey?
    private var previousTabHotKey: HotKey?
    private var hoverKeysOn = false
    private var openTask: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?
    private var closeFallback: Task<Void, Never>?
    private var webHideTask: Task<Void, Never>?
    private var outsideClickMonitor: Any?
    private var sideButtonMonitor: Any?
    private var clickMonitor: Any?
    private var swipeMonitor: Any?
    /// Force Click on the island's top strip pins it (trackpads have no wheel button).
    private var pressureMonitor: Any?
    private var pressureStage = 0
    /// A file dragged from another app over the closed notch opens the island. The island's own SwiftUI
    /// view takes the drag events over the notch, so this watches the mouse instead (needs no Accessibility).
    private var dragWatch: Any?
    /// A two-finger click (right click) that opens no menu pins the island: on its empty parts and
    /// the top bar. Where there's a menu (tabs, chats, pictures, pages) the menu wins.
    private var rightClickWatch: Any?
    private var menuOpened = false
    private var menuObserver: Any?
    private var dragBase = NSPasteboard(name: .drag).changeCount
    /// The trackpad gesture in progress: where it started, how far the fingers went, whether it acted.
    private var swipe: Swipe?
    private var swallowMomentum = false
    /// A mouse-button swipe in progress: where the pointer was at the last tab switch, and whether it moved.
    private var mouseSwipe: (start: NSPoint, moved: Bool)?
    private var observers: [NSObjectProtocol] = []
    private var hostingView: NSView?
    /// Where the island is in its open/close cycle. The window frame depends only on this, so nothing
    /// that happens mid-animation (a setting, a status change, a screen event) can resize it early.
    private enum Phase { case collapsed, opening, expanded, closing }
    private var phase = Phase.collapsed { didSet { if phase != oldValue { updateHoverKeys(); announceZone() } } }
    /// While open, the island asks a gesture app (MacSwiper) for three-finger swipes over it (see `SwipeZones`).
    private lazy var swipeZone = SwipeZones(zoneID: "island") { [weak self] direction in
        self?.swipeFromGestureApp(direction == .next ? 1 : -1)
    }
    /// Bumped on every open/close; delayed steps of an older transition see a stale value and stop.
    private var generation = 0
    /// The request the island already opened on (don't jump to it every time).
    private var lastRequestShown: String?
    private let resizeHandles: [ResizeHandleView] = [.left, .right, .bottom, .bottomLeft, .bottomRight].map { ResizeHandleView(edge: $0) }
    var onOpenSettings: (() -> Void)?

    init(activity: DesktopActivity, web: WebActivity, codex: ChatStore, claude: ChatStore, settings: AppSettings) {
        self.activity = activity
        self.web = web
        self.codex = codex
        self.claude = claude
        self.settings = settings
    }

    func start() {
        let root = IslandRootView(model: model, web: web, codex: codex, claude: claude, settings: settings)
        let hosting = TimedHostingView(rootView: root)
        hostingView = hosting
        hosting.sizingOptions = [] // the controller, not SwiftUI, decides the window size
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.autoresizingMask = [] // placed by placeHosting()
        container.addSubview(hosting)
        for handle in resizeHandles {
            handle.currentSize = { [weak self] in self?.model.expandedSize ?? .zero }
            handle.onResize = { [weak self] w, h in self?.resize(width: w, height: h) }
            handle.onDoubleClick = { [weak self] in self?.toggleFullSize() }
            handle.onResizeStateChanged = { [weak self] active in
                guard let self else { return }
                self.model.isResizing = active
                if !active, !self.model.isHovering { self.scheduleAutoCollapse() }
            }
            container.addSubview(handle) // above the SwiftUI content
        }
        hosting.frame = container.bounds
        // The island in a plain view, so the notch's ghost can lie over it and move on its own.
        let stage = NSView(frame: container.frame)
        stage.wantsLayer = true
        panel.contentView = stage
        container.frame = stage.bounds
        container.autoresizingMask = [.width, .height]
        stage.addSubview(container)
        placeHosting()
        Pointer.shared.panel = panel
        Pointer.shared.onInsideChanged = { [weak self] _ in self?.updateHoverKeys() }

        container.onHoverChanged = { [weak self] inside in self?.hoverChanged(inside) }
        container.onDragStateChanged = { [weak self] dragging in self?.dragChanged(dragging) }
        panel.onEscape = { [weak self] in
            guard let self else { return }
            if self.model.viewedImage != nil { withAnimation(.easeOut(duration: 0.15)) { self.model.viewedImage = nil } } else { self.collapse() }
        }

        model.collapse = { [weak self] in self?.collapse() }
        model.openSettings = { [weak self] in self?.collapse(); self?.onOpenSettings?() }
        model.makeKey = { [weak self] in self?.panel.makeKey() }

        hotKey = HotKey { [weak self] in self?.toggle() }
        pinHotKey = HotKey(number: 2) { [weak self] in self?.togglePinnedOpen() }
        nextTabHotKey = HotKey(number: 3) { [weak self] in self?.switchTab(by: 1) }
        previousTabHotKey = HotKey(number: 4) { [weak self] in self?.switchTab(by: -1) }
        panel.onShortcut = { [weak self] shortcut in self?.run(shortcut) }
        // Mouse side buttons over the open island: back = previous tab, forward = next tab.
        // Mouse buttons over the island: the wheel button pins it open (and unpins); the side buttons
        // switch to the previous / next tab.
        sideButtonMonitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .otherMouseDragged, .otherMouseUp]) { [weak self] event in
            guard let self else { return event }
            return self.handleMouseButton(event) ? nil : event // nil: not also a page's own action ("back", open link)
        }
        // A click on the closed notch opens the island (the only way when "Open on click" is chosen).
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, event.window === self.panel, self.phase == .collapsed || self.phase == .closing,
                  self.settings.openTrigger != .hotkey,
                  self.notchFrame.insetBy(dx: -2, dy: -4).contains(NSEvent.mouseLocation) else { return event }
            self.openTask?.cancel()
            self.expand(focusComposer: false)
            return nil
        }
        pressureMonitor = NSEvent.addLocalMonitorForEvents(matching: .pressure) { [weak self] event in
            guard let self else { return event }
            let stage = event.stage, was = self.pressureStage
            self.pressureStage = stage
            // Only in the strip with the tabs: elsewhere Force Click stays the page's (Look Up, previews).
            guard stage == 2, was < 2, event.window === self.panel, self.phase == .expanded,
                  NSEvent.mouseLocation.y >= self.panel.frame.maxY - (self.model.geometry.notchHeight + 8) else { return event }
            self.model.isPinned.toggle()
            if !self.model.isPinned, !self.isMouseOverPanel { self.scheduleAutoCollapse() }
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            return nil
        }
        menuObserver = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.menuOpened = true }
        }
        rightClickWatch = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] event in
            guard let self, event.window === self.panel, self.phase == .expanded else { return event }
            self.menuOpened = false
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !self.menuOpened, self.phase == .expanded else { return }
                self.model.isPinned.toggle()
                if !self.model.isPinned, !self.isMouseOverPanel { self.scheduleAutoCollapse() }
                NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            }
            return event // the click still goes on: a view with a menu opens it
        }
        dragWatch = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged]) { [weak self] event in
            MainActor.assumeIsolated { self?.watchDrag(event) }
        }
        swipeMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return self.handleSwipe(event) ? nil : event
        }
        applySettings()
        settings.addListener { [weak self] in self?.applySettings() }
        trackIndicator()
        observeSystem()

        layoutPanel()
        panel.orderFrontRegardless()
    }

    // MARK: - Public actions

    func toggle() {
        if hiddenForSearch { return showAfterSearch() }
        phase == .opening || phase == .expanded ? collapse() : expand(focusComposer: true)
    }

    func togglePin() { model.isPinned.toggle() }

    /// Opens and pins the island, or unpins it (mouse wheel button, shortcut).
    func togglePinnedOpen() {
        if hiddenForSearch { return showAfterSearch() }
        if phase == .expanded, model.isPinned {
            model.isPinned = false
            if !isMouseOverPanel { scheduleAutoCollapse() }
        } else {
            expand(focusComposer: false)
            model.isPinned = true
        }
    }

    private func run(_ shortcut: IslandShortcut) {
        let action: IslandAction = switch shortcut {
        case .pin: .pin
        case .nextTab: .nextTab
        case .previousTab: .previousTab
        case .notes: .notes
        case .newChat: .newChat
        }
        run(action)
    }

    /// Does an action; false if it doesn't apply right now (e.g. switching tabs while closed).
    @discardableResult
    private func run(_ action: IslandAction) -> Bool {
        let open = phase == .expanded
        switch action {
        case .none: return false
        case .openClose: toggle()
        case .pin: togglePinnedOpen()
        case .nextTab, .previousTab:
            guard open else { return false }
            switchTab(by: action == .nextTab ? 1 : -1)
        case .newChat:
            guard open else { return false }
            NotificationCenter.default.post(name: .aiislandNewChat, object: nil)
        case .notes:
            guard open else { return false }
            let d = UserDefaults.standard
            d.set(!d.bool(forKey: "notesOpen"), forKey: "notesOpen")
        }
        return true
    }

    /// Two-finger trackpad swipes, only where they can't get in a page's way: left/right on the top bar
    /// or over island content that doesn't scroll sideways (not inside web pages) switch tabs; down on the
    /// closed notch opens; up on the top bar closes. A gesture is only taken once it's clearly sideways
    /// (or on the bar/notch), so ordinary vertical scrolling is untouched. One action per gesture.
    private func handleSwipe(_ event: NSEvent) -> Bool {
        guard event.window === panel else { return false }
        // "Open on scroll" with a mouse wheel: any turn of the wheel over the closed notch.
        if !event.hasPreciseScrollingDeltas {
            guard settings.openTrigger == .scroll, phase == .collapsed || phase == .closing, event.scrollingDeltaY != 0,
                  notchFrame.insetBy(dx: -2, dy: -4).contains(NSEvent.mouseLocation) else { return false }
            expand(focusComposer: false)
            return true
        }
        // The coasting after a swipe the island took belongs to it too (not to the tab it switched to).
        if event.momentumPhase != [] {
            let ours = swallowMomentum
            if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) { swallowMomentum = false }
            return ours
        }
        if event.phase.contains(.began) {
            let mouse = NSEvent.mouseLocation
            let barHeight = max(model.geometry.notchHeight, 30)
            let onBar = phase == .expanded && mouse.y >= panel.frame.maxY - barHeight
            let under = phase == .expanded && !onBar ? contentKind(at: mouse) : .other
            swipe = Swipe(onBar: onBar, onNotch: phase == .collapsed, inContent: under != .scrollsSideways, inPage: under == .page)
        }
        guard var s = swipe else { return false }
        let ended = event.phase.contains(.ended) || event.phase.contains(.cancelled)
        if ended { swipe = nil }
        guard s.onBar || s.onNotch || s.inContent else { return false }
        // Fingers' own direction, whatever "natural scrolling" is set to.
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        s.dx += event.scrollingDeltaX * sign
        s.dy += event.scrollingDeltaY * sign
        if s.inContent, !s.taken, !s.released {
            // Decide early: sideways → ours; up/down → the content scrolls as usual. In a web page (which may
            // scroll sideways itself, e.g. wide code) only a long sideways swipe is taken.
            if abs(s.dx) > (s.inPage ? 60 : 10), abs(s.dx) > abs(s.dy) * 1.5 { s.taken = true }
            else if abs(s.dy) > 6, abs(s.dy) > abs(s.dx) { s.released = true }
        }
        if s.onBar || s.onNotch { s.taken = true }
        if s.taken, !s.done {
            if (s.onBar || s.inContent), settings.swipeTabs, abs(s.dx) > 50, abs(s.dx) > abs(s.dy) * 1.5 {
                switchTab(by: s.dx < 0 ? 1 : -1) // fingers to the left: the next tab comes in from the right
                s.done = true
            } else if s.onBar, settings.swipeClose, s.dy < -40, abs(s.dy) > abs(s.dx) * 1.5 {
                collapse()
                s.done = true
            } else if s.onNotch, settings.openTrigger == .scroll, abs(s.dy) > 30, abs(s.dy) > abs(s.dx) * 1.5 {
                expand(focusComposer: false)
                s.done = true
            }
        }
        if ended { swallowMomentum = s.taken } else { swipe = s }
        return s.taken
    }

    /// Mouse buttons over the island. The button chosen for swiping: hold it and move sideways to switch
    /// tabs (again every 120 pt); released without moving, it does its click action instead.
    private func handleMouseButton(_ event: NSEvent) -> Bool {
        guard let button = MouseButton.allCases.first(where: { $0.number == event.buttonNumber }) else { return false }
        let swipeButton = settings.mouseSwipeButton == button.rawValue
        switch event.type {
        case .otherMouseDown:
            guard event.window === panel else { return false }
            if swipeButton, phase == .expanded {
                mouseSwipe = (NSEvent.mouseLocation, false)
                return true
            }
            let action = settings.action(for: button)
            return action != .none && run(action)
        case .otherMouseDragged:
            guard swipeButton, var drag = mouseSwipe else { return false }
            let now = NSEvent.mouseLocation
            let dx = now.x - drag.start.x, dy = now.y - drag.start.y
            if abs(dx) > (drag.moved ? 120 : 40), abs(dx) > abs(dy) * 1.5 {
                // Moved left: the next one, as with a trackpad swipe.
                if settings.mouseSwipeSwitches == "chats" { switchChatOrTab(dx < 0 ? 1 : -1) } else { switchTab(by: dx < 0 ? 1 : -1) }
                drag = (now, true)
            }
            mouseSwipe = drag
            return true
        case .otherMouseUp:
            guard swipeButton, let drag = mouseSwipe else { return false }
            mouseSwipe = nil
            if !drag.moved { // a plain click
                let action = settings.action(for: button)
                if action != .none { run(action) }
            }
            return true
        default:
            return false
        }
    }

    private struct Swipe {
        var onBar = false, onNotch = false, inContent = false, inPage = false
        var dx: CGFloat = 0, dy: CGFloat = 0
        var taken = false, released = false, done = false
    }

    private enum ContentKind { case page, scrollsSideways, other }

    /// What's under the pointer: a web page, island content that scrolls sideways (a wide code block or
    /// table in Codex), or anything else.
    private func contentKind(at screenPoint: NSPoint) -> ContentKind {
        guard let root = panel.contentView else { return .other }
        var view = root.hitTest(root.convert(panel.convertPoint(fromScreen: screenPoint), from: nil))
        while let v = view {
            if v is WKWebView { return .page }
            if let scroll = v as? NSScrollView, let doc = scroll.documentView, doc.frame.width > scroll.contentView.bounds.width + 1 {
                return .scrollsSideways
            }
            view = v.superview
        }
        return .other
    }

    func expand(focusComposer: Bool) {
        openTask?.cancel()
        closeTask?.cancel()
        guard phase == .collapsed || phase == .closing else {
            showAfterSearch()
            if focusComposer { focus() }
            return
        }
        generation += 1
        let token = generation
        if finishPlaying { finishTask?.cancel(); finishPlaying = false; withoutAnimation { resetFinish() } }
        finishFlashTask?.cancel(); finishFlash = nil
        closeFallback?.cancel()
        wingTask?.cancel()
        webHideTask?.cancel()
        model.webVisible = true // wake the page before it appears
        if phase == .closing {
            phase = .expanded // the window is still full size: just play the panel back in
            ghost?.vanish(duration: 0.12 * speedFactor)
            ghost = nil
            reopenAnimation(settings.openAnimation)
            setFrame(panel.frame)
        } else {
            phase = .opening
            model.geometry = NotchGeometry.current()
            updateExpandedSize()
            ghost?.removeFromSuperview()
            ghost = settings.openAnimation.presentsWhole ? makeGhost() : nil
            // Grow the window first and lay the still-collapsed shape out under the notch with no
            // animation; otherwise SwiftUI animates it from the small window's old origin (the left).
            setFrame(expandedFrame())
            placeGhost()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                self.phase = .expanded
                self.runOpenAnimation(self.settings.openAnimation, token: token)
                self.setFrame(self.expandedFrame()) // enable resize zones now that it's expanded
            }
        }
        Pointer.shared.start()
        spotlight.start()
        model.isHovering = isMouseOverPanel
        if focusComposer { focus() }
        let shown = indicator
        let request = codex.approvals.first?.id ?? claude.approvals.first?.id ?? (settings.claudeStatus && settings.isEnabled(.claude) ? activity.waiting.first?.id : nil)
        let newRequest = shown.kind == .attention && request != lastRequestShown
        lastRequestShown = request
        if shown.kind == .completed || newRequest, let target = shown.target { jump(to: target, mayReload: false) }
        activity.markSeen()
        web.markAllSeen()
        codex.markFinishedSeen()
        claude.markFinishedSeen()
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
        case .claudeCode(let id):
            select(.claude)
            Task { await claude.open(id) }
        case .claude(let bridge):
            select(.claude)
            if let bridge, let url = URL(string: "https://claude.ai/code/\(bridge)") {
                RemoteWebViewPool.shared.show(url, in: .claude, mayReload: mayReload)
            }
        case .tab(let id):
            if let tab = settings.visibleTabs.first(where: { $0.id == id }) { select(tab) }
        }
    }

    private func announceZone() {
        let m = IslandViewModel.shadowMargin
        swipeZone.update(frame: panel.frame.insetBy(dx: m, dy: 0).divided(atDistance: m, from: .minYEdge).remainder,
                         active: phase == .expanded && settings.gestureAppSwipes)
    }

    /// A three-finger swipe over the open island (from MacSwiper).
    private func swipeFromGestureApp(_ step: Int) {
        guard phase == .expanded else { return }
        // Its own choice (Settings → Trackpad · three fingers): the top tabs or the agent's chat tabs.
        if settings.gestureSwipeSwitches == "chats" { switchChatOrTab(step) } else { switchTab(by: step) }
    }

    /// The chat tabs when a chat is showing (and has more than one), else the top tabs.
    private func switchChatOrTab(_ step: Int) {
        let tab = settings.selectedTab
        if tab.isNative {
            let store = tab.isAgent ? AgentStores.shared.store(for: tab) : tab.id == WebTab.claude.id ? claude : codex
            if store.rowTabs.count > 1 { store.stepTab(step); return }
        }
        switchTab(by: step)
    }

    /// Next / previous tab, wrapping around.
    /// Only among tabs of the same kind: AIs among AIs, web pages among web pages.
    private func switchTab(by step: Int) {
        let kind = settings.selectedTab.isAI
        let tabs = settings.visibleTabs.filter { $0.isAI == kind }
        guard tabs.count > 1, let i = tabs.firstIndex(where: { $0.id == settings.selectedTab.id }) else { return }
        select(tabs[(i + step + tabs.count) % tabs.count])
        if !settings.selectedTab.isNative { focus() }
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
        endZoom()
        ghost?.removeFromSuperview()
        ghost = nil
        model.isPinned = false
        awaitingPointer = false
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
            present(true, style: model.transitionStyle, animation: nil) // the notch shows again
            if ghost != nil { withoutAnimation { model.wingsVisible = true } } // already drawn, by its ghost
            else { withAnimation(.easeOut(duration: 0.2 * speedFactor)) { model.wingsVisible = true } }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == token, self.phase == .closing else { return }
            self.finishClose()
            if let ghost = self.ghost {
                self.ghost = nil
                // A couple of frames later: the real notch is surely drawn under it by then.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { ghost.removeFromSuperview() }
            }
        }
    }

    /// A copy of the closed notch, if it shows anything: an idle one is just the notch, nothing to animate.
    private func makeGhost() -> NotchGhost? {
        guard model.collapsedWidth > model.geometry.notchWidth + 0.5 else { return nil }
        return NotchGhost(model: model, compact: settings.compactIndicator)
    }

    /// Puts it over the island, right where the notch is.
    private func placeGhost() {
        guard let ghost, let stage = panel.contentView else { return }
        ghost.setFrameOrigin(CGPoint(x: (stage.bounds.width - ghost.frame.width) / 2, y: stage.bounds.height - ghost.frame.height))
        stage.addSubview(ghost)
        ghost.layoutSubtreeIfNeeded()
    }

    private func finishClose() {
        phase = .collapsed
        Pointer.shared.stop()
        spotlight.stop()
        showAfterSearch() // closed while out of sight: the notch is back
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
        if let ghost { // its own copy goes up into the notch
            withoutAnimation { model.wingsVisible = false }
            ghost.suckUp(duration: 0.42 * k)
            self.ghost = nil
        } else {
            withAnimation(.easeOut(duration: 0.2 * k)) { model.wingsVisible = false }
        }
        switch style {
        case .island, .elastic:
            withoutAnimation { model.presented = true }
            withAnimation(style.openAnimation(k)) { model.isExpanded = true }
            withAnimation(.easeOut(duration: 0.18 * k).delay(0.05 * k)) { model.contentVisible = true }
        case .instant:
            withoutAnimation { model.presented = true; model.isExpanded = true; model.contentVisible = true }
        case .fade, .slide, .zoom:
            // Full panel appears at once, and the window's layer animates as one picture: SwiftUI does no
            // work per frame. (Scaling it in SwiftUI moved every text field and page in it each frame.)
            withoutAnimation { model.presented = true; model.isExpanded = true; model.contentVisible = true }
            present(false, style: style, animation: nil)
            hostingView?.layoutSubtreeIfNeeded()
            present(true, style: style, animation: style.layerAnimation(opening: true, k))
        }
        if !style.presentsWhole { present(true, style: style, animation: nil) }
    }

    /// Reopened mid-close: continue from whatever is on screen.
    private func reopenAnimation(_ style: IslandAnimation) {
        let k = speedFactor
        withAnimation(.easeOut(duration: 0.15 * k)) { model.wingsVisible = false }
        withAnimation(style == .instant || style.presentsWhole ? nil : style.openAnimation(k)) {
            model.presented = true
            model.isExpanded = true
            model.contentVisible = true
        }
        // From wherever the closing picture is now.
        present(true, style: model.transitionStyle, animation: style == .instant ? nil : style.layerAnimation(opening: true, k))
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
            model.presented = false
            ghost = makeGhost()
            placeGhost()
            if let ghost {
                present(false, style: style, animation: style.layerAnimation(opening: false, k))
                ghost.flowOut(duration: 0.4 * k, completion: ended) // the close ends when the notch is back
            } else {
                present(false, style: style, animation: style.layerAnimation(opening: false, k), completion: ended)
            }
        }
    }

    /// Shows or hides the whole island (fade, slide, zoom) by animating the window's layer: the scale is
    /// around the top middle, under the notch.
    private func present(_ shown: Bool, style: IslandAnimation, animation: CAAnimation?, completion: (() -> Void)? = nil) {
        container.wantsLayer = true
        guard let layer = container.layer else { completion?(); return }
        // SwiftUI's offset goes down; the layer's y goes up.
        let transform = shown ? CATransform3DIdentity
            : layer.scaledFromTop(x: style.hiddenScale, y: style.hiddenScale, up: -style.hiddenOffset)
        let opacity: Float = shown ? 1 : 0
        // Mid-animation: from what's on screen. Otherwise from the layer's own values (a state set just now
        // isn't on screen yet, so the screen's copy would be stale).
        let moving = layer.animation(forKey: "presentOpacity") != nil || layer.animation(forKey: "presentTransform") != nil
        let fromOpacity = moving ? layer.presentation()?.opacity ?? layer.opacity : layer.opacity
        let fromTransform = moving ? layer.presentation()?.transform ?? layer.transform : layer.transform
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let completion { CATransaction.setCompletionBlock { MainActor.assumeIsolated { completion() } } }
        layer.removeAnimation(forKey: "presentOpacity")
        layer.removeAnimation(forKey: "presentTransform")
        layer.opacity = opacity
        layer.transform = transform
        if let animation {
            if let o = animation.copy() as? CABasicAnimation {
                o.keyPath = "opacity"; o.fromValue = fromOpacity; o.toValue = opacity
                layer.add(o, forKey: "presentOpacity")
            }
            if let t = animation.copy() as? CABasicAnimation {
                t.keyPath = "transform"; t.fromValue = NSValue(caTransform3D: fromTransform); t.toValue = NSValue(caTransform3D: transform)
                layer.add(t, forKey: "presentTransform")
            }
        }
        CATransaction.commit()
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

    /// Takes the tab keys while the pointer is over the open island; gives them back when it leaves.
    private func updateHoverKeys() {
        let want = phase == .expanded && Pointer.shared.isInside
        guard want != hoverKeysOn else { return }
        hoverKeysOn = want
        nextTabHotKey?.register(want ? settings.shortcuts[.nextTab] : nil)
        previousTabHotKey?.register(want ? settings.shortcuts[.previousTab] : nil)
    }

    private func hoverChanged(_ inside: Bool) {
        // Ignore an "exit" while the cursor is in fact still over the panel (e.g. at the very top edge).
        var inside = inside || isMouseOverPanel
        // While closing, the window is still full size but mostly empty: only the notch reopens it.
        if phase == .closing { inside = collapsedFrame().insetBy(dx: -4, dy: -4).contains(NSEvent.mouseLocation) }
        // While the "done" light plays the window is wider than the notch: only the notch itself opens it.
        if phase == .collapsed && finishPlaying { inside = notchFrame.insetBy(dx: -1, dy: -4).contains(NSEvent.mouseLocation) }
        model.isHovering = inside
        if isMouseOverPanel { awaitingPointer = false }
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

    /// Shrunk away from under the pointer: no closing by itself until the pointer comes back once.
    private var awaitingPointer = false

    private func autoCollapseIfAllowed() {
        guard phase == .opening || phase == .expanded else { return }
        let over = isMouseOverPanel
        if over { awaitingPointer = false }
        guard !awaitingPointer else { return }
        model.isHovering = over // trust the real position over the last tracking event
        if over {
            // A stale exit event must not close it. AppKit may not send another exit when the cursor
            // really leaves, so keep re-checking the real position until it does.
            scheduleAutoCollapse(after: 400)
            return
        }
        guard !model.isHovering, !model.isPinned, !model.isDragging, !hiddenForSearch,
              !model.isMenuOpen, !model.isDialogOpen, !model.isResizing else { return }
        if model.isTypingRecently {
            scheduleAutoCollapse(after: 700) // re-check once the user pauses typing
            return
        }
        collapse()
    }

    private func watchDrag(_ event: NSEvent) {
        let board = NSPasteboard(name: .drag)
        if event.type == .leftMouseDown { dragBase = board.changeCount; return } // a new drag changes it
        guard phase == .collapsed || phase == .closing, !model.isDragging,
              notchFrame.insetBy(dx: -24, dy: -10).contains(NSEvent.mouseLocation),
              board.changeCount != dragBase,
              let types = board.types, types.contains(.fileURL) || types.contains(.png) || types.contains(.tiff) else { return }
        dragChanged(true)
        // The drop (or giving up) ends it: the button comes up.
        Task { [weak self] in
            while NSEvent.pressedMouseButtons & 1 != 0 { try? await Task.sleep(for: .milliseconds(150)) }
            try? await Task.sleep(for: .milliseconds(200)) // let the drop land first
            if self?.model.isDragging == true { self?.dragChanged(false) }
        }
    }

    private func dragChanged(_ dragging: Bool) {
        model.isDragging = dragging
        if dragging {
            expand(focusComposer: false)
        } else if isMouseOverPanel { // dropped on the island: no hover event came during the drag
            model.isHovering = true
        } else if !model.isHovering, model.isExpanded {
            scheduleAutoCollapse()
        }
    }

    private func installOutsideClickMonitor() {
        removeOutsideClickMonitor()
        // Global monitors only see clicks in *other* apps; mouse monitoring needs no Accessibility.
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.model.isPinned, !self.model.isDialogOpen, !self.hiddenForSearch else { return }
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
        guard !settings.selectedTab.isNative, settings.visibleTabs.contains(settings.selectedTab) else { return } // Codex focuses itself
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

    /// The biggest the island gets. The window reaches `shadowMargin` past it on each side and counts as "over the
    /// island", so this leaves strips of the screen free left, right and below: moving there closes it.
    private var largestSize: CGSize {
        let screen = model.geometry.screenFrame
        return CGSize(width: max(520, screen.width - 160), height: max(360, screen.height - 40))
    }

    private func updateExpandedSize() {
        let full = settings.panelFullSize
        let w = full ? largestSize.width : min(max(settings.panelWidth, 520), largestSize.width)
        let h = full ? largestSize.height : min(max(settings.panelHeight, 360), largestSize.height)
        model.expandedSize = CGSize(width: w, height: h)
    }

    /// Notch status: Claude Desktop chats plus any web tab that is generating a reply.
    private var indicator: IslandIndicator {
        if let waiting = codex.approvals.first {
            return IslandIndicator(kind: .attention, source: WebTab.codex.id, target: .codex(threadID: waiting.threadID))
        }
        if let waiting = claude.approvals.first {
            return IslandIndicator(kind: .attention, source: WebTab.claude.id, target: .claudeCode(threadID: waiting.threadID))
        }
        let claudeOn = settings.claudeStatus && settings.isEnabled(.claude)
        let desktop = claudeOn ? activity.indicator : IslandIndicator()
        if desktop.kind == .attention { return desktop }
        // An AI just finished: it shows with its check mark for a moment, even while another one works.
        if var finishFlash { finishFlash.flash = true; return finishFlash }
        var busy = web.busyTabs
        // The Claude tab shows the same Desktop chats (Remote Control): don't count a running chat twice.
        // (When the tab runs Claude Code itself, its chats are its own and count separately.)
        if desktop.kind == .running, !settings.claudeTabNative { busy.remove(WebTab.claude.id) }
        if desktop.kind == .running || !busy.isEmpty {
            return IslandIndicator(kind: .running, activeCount: desktop.activeCount + busy.count,
                                   source: desktop.kind == .running ? nil : busy.sorted().first)
        }
        if desktop.kind == .completed { return desktop }
        if web.unseenDone.contains(WebTab.codex.id), let thread = codex.unseenFinished {
            return IslandIndicator(kind: .completed, source: WebTab.codex.id, title: thread.title, target: .codex(threadID: thread.id))
        }
        if web.unseenDone.contains(WebTab.claude.id), let thread = claude.unseenFinished {
            return IslandIndicator(kind: .completed, source: WebTab.claude.id, title: thread.title, target: .claudeCode(threadID: thread.id))
        }
        if let done = web.unseenDone.sorted().first {
            return IslandIndicator(kind: .completed, source: done, target: .tab(done))
        }
        return IslandIndicator()
    }

    private func targetCollapsedWidth() -> CGFloat {
        let bars = self.bars
        var wing: CGFloat = settings.compactIndicator ? 24 : 36
        if !bars.isEmpty {
            // Room for the bars on the right and the icons on the left (the wings stay the same width).
            let ais = Set(bars.map(\.tab)).count
            wing = max(wing, NotchBars.width(bars) + 24, NotchAIStack.width(ais, size: settings.compactIndicator ? 13 : 16) + 24)
        }
        let hasIndicator = indicator.kind != .none || !bars.isEmpty
        return model.geometry.notchWidth + (hasIndicator ? wing * 2 : 0)
    }

    /// The chats beside the notch (see `NotchBars`).
    private var bars: [NotchBar] {
        let claudeOn = settings.claudeStatus && settings.isEnabled(.claude)
        _ = settings.notchProgressBars // turning the bars on or off resizes the wing
        return NotchBars.collect(settings: settings, web: web, claude: claude, codex: codex,
                                 desktopRunning: claudeOn && !settings.claudeTabNative && activity.indicator.kind == .running)
    }

    private func updateCollapsedWidth() {
        model.collapsedWidth = targetCollapsedWidth()
        let indicator = self.indicator
        if indicator.kind != .none { model.shownIndicator = indicator }
        model.notchBars = bars
        model.wingContentVisible = indicator.kind != .none || !model.notchBars.isEmpty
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
        let bars = self.bars
        // With bars, the indicator only matters while it flashes ("done"): keep it current so the flash ends.
        if indicator.kind != .none || !bars.isEmpty, model.shownIndicator != indicator {
            withAnimation(.spring(response: 0.36 * k, dampingFraction: 0.8)) { model.shownIndicator = indicator }
        }
        if bars != model.notchBars {
            // Bars that go keep showing while the wings fold away.
            if !bars.isEmpty || indicator.kind != .none { withAnimation(.spring(response: 0.36 * k, dampingFraction: 0.85)) { model.notchBars = bars } }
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
        } else if target > model.geometry.notchWidth {
            // Narrower but still out (the bars went, a check mark stays): just the width, content shown.
            withAnimation(.smooth(duration: 0.4 * k)) { model.collapsedWidth = target }
            model.wingContentVisible = true
            wingTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(0.45 * k))
                guard let self, !Task.isCancelled, self.phase == .collapsed, self.model.collapsedWidth == target else { return }
                self.setFrame(self.collapsedFrame(width: target))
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
        // While the notch plays its "done" feedback it needs room around it for the light, or it would be cut off.
        let side: CGFloat = finishPlaying ? 40 : 0, below: CGFloat = finishPlaying ? 24 : 0
        let w = (width ?? model.collapsedWidth) + side * 2
        return CGRect(x: g.centerX - w / 2, y: g.top - g.notchHeight - below, width: w, height: g.notchHeight + below)
    }

    /// The notch itself, without the room the "done" light borrows around it.
    private var notchFrame: CGRect {
        let g = model.geometry
        return CGRect(x: g.centerX - model.collapsedWidth / 2, y: g.top - g.notchHeight, width: model.collapsedWidth, height: g.notchHeight)
    }

    // MARK: - "Done" feedback

    private var finishPlaying = false
    private var finishTask: Task<Void, Never>?
    /// The AI that just finished, shown in the notch for a moment before it goes back to what's still running.
    private var finishFlash: IslandIndicator?
    private var finishFlashTask: Task<Void, Never>?

    /// A chat finished: show that AI with a check mark for a moment, with the chosen sound and animation
    /// (settings → When a chat finishes); then the notch goes back to whatever is still running.
    func playFinishFeedback(preview: Bool = false, finished: IslandIndicator? = nil) {
        let flash = finished ?? (preview ? IslandIndicator(kind: .completed) : nil)
        if let flash, phase == .collapsed {
            finishFlash = flash
            animateWings()
            finishFlashTask?.cancel()
            finishFlashTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard let self, !Task.isCancelled else { return }
                self.finishFlash = nil
                self.animateWings()
            }
        }
        if settings.finishSound { FinishSound.play(settings.finishSoundName) } // also with the island open: you may be in another tab
        guard settings.finishAnimation, phase == .collapsed else { return }
        finishTask?.cancel()
        finishTask = Task { [weak self] in
            guard let self else { return }
            // Let the wings come out (or switch to the finished AI) first; they also resize the window.
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, self.phase == .collapsed else { return }
            self.finishPlaying = true
            self.setFrame(self.collapsedFrame())
            await self.runFinishMove()
            self.withoutAnimation { self.resetFinish() }
            self.finishPlaying = false
            if self.phase == .collapsed { self.setFrame(self.collapsedFrame()) }
        }
    }

    /// Something needs a look (a message that didn't go out): that chat shows in the notch for a moment, no sound.
    func flashAttention(_ indicator: IslandIndicator) {
        guard phase == .collapsed else { return }
        finishFlash = indicator
        animateWings()
        finishFlashTask?.cancel()
        finishFlashTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, !Task.isCancelled else { return }
            self.finishFlash = nil
            self.animateWings()
        }
    }

    /// A queued message went out by itself as the answer ended: not "done", so no sound, no check mark,
    /// no notification. Just the light breathing once, dimmer and without the notch swelling (settings → When a chat finishes).
    func playQueueFeedback() {
        guard settings.queueAnimation, phase == .collapsed, !finishPlaying else { return }
        finishTask?.cancel()
        finishTask = Task { [weak self] in
            guard let self else { return }
            self.finishPlaying = true
            self.setFrame(self.collapsedFrame())
            withAnimation(.easeInOut(duration: 0.5)) { self.model.finishGlow = 0.5 }
            if await self.hold(0.9) {
                withAnimation(.easeInOut(duration: 0.8)) { self.model.finishGlow = 0 }
                _ = await self.hold(0.85)
            }
            self.withoutAnimation { self.resetFinish() }
            self.finishPlaying = false
            if self.phase == .collapsed { self.setFrame(self.collapsedFrame()) }
        }
    }

    private func resetFinish() {
        model.finishScale = CGSize(width: 1, height: 1)
        model.finishOffset = .zero
        model.finishGlow = 0
        model.finishOrbit = nil
        model.finishGrow = .zero
    }

    /// How much wider and taller the closed island gets while its light plays.
    private static let finishGrowth = CGSize(width: 20, height: 10)

    /// Waits, and says whether the feedback should go on (not cancelled, island still closed).
    private func hold(_ seconds: Double) async -> Bool {
        try? await Task.sleep(for: .seconds(max(seconds, 0)))
        return !Task.isCancelled && phase == .collapsed
    }

    private func runFinishMove() async {
        let total = 1.2, speed = 2.0
        switch settings.finishStyle {
        case .glow:
            // The light comes on while the notch swells like a drop of liquid, then settles with a wobble.
            // The notch grows past the Mac's own notch, so the light isn't hidden behind the camera housing.
            withAnimation(.easeOut(duration: 0.35)) { model.finishGlow = 1 }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.5)) { model.finishGrow = Self.finishGrowth }
            withAnimation(.spring(response: 0.28, dampingFraction: 0.6)) { model.finishScale = CGSize(width: 1, height: 1.08) }
            guard await hold(0.17) else { return }
            withAnimation(.spring(response: 0.55, dampingFraction: 0.42)) { model.finishScale = CGSize(width: 1, height: 1) }
            guard await hold(total) else { return }
            withAnimation(.easeInOut(duration: 0.7)) { model.finishGlow = 0 }
            withAnimation(.smooth(duration: 0.6).delay(0.15)) { model.finishGrow = .zero }
            _ = await hold(0.75)
        case .orbit:
            // A dot of light runs around the notch with a soft glow, then the outline flashes once.
            withoutAnimation { model.finishOrbit = 0 }
            withAnimation(.easeOut(duration: 0.3)) { model.finishGlow = 0.35 }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { model.finishGrow = Self.finishGrowth }
            let lap = total / max(1, (speed / 2).rounded())
            var left = total
            while left > 0.01 {
                withoutAnimation { model.finishOrbit = 0 }
                withAnimation(.easeInOut(duration: lap)) { model.finishOrbit = 1 }
                guard await hold(lap) else { return }
                left -= lap
            }
            withAnimation(.easeOut(duration: 0.18)) { model.finishGlow = 1 }
            withAnimation(.spring(response: 0.25, dampingFraction: 0.55)) { model.finishScale = CGSize(width: 1, height: 1.06) }
            guard await hold(0.15) else { return }
            withAnimation(.spring(response: 0.5, dampingFraction: 0.45)) { model.finishScale = CGSize(width: 1, height: 1) }
            withAnimation(.easeInOut(duration: 0.7)) { model.finishGlow = 0; model.finishOrbit = 1.3 }
            withAnimation(.smooth(duration: 0.6).delay(0.15)) { model.finishGrow = .zero }
            _ = await hold(0.75)
        case .pulse, .shake:
            let beats = max(1, Int((total * speed).rounded()))
            let beat = total / Double(beats)
            for i in 0..<beats {
                let fade = CGFloat(beats - i) / CGFloat(beats) // each beat a little softer
                if settings.finishStyle == .pulse {
                    let s = 1 + 0.16 * fade
                    withAnimation(.easeOut(duration: beat * 0.45)) { model.finishScale = CGSize(width: s, height: s) }
                    guard await hold(beat * 0.45) else { return }
                    withAnimation(.easeIn(duration: beat * 0.55)) { model.finishScale = CGSize(width: 1, height: 1) }
                    guard await hold(beat * 0.55) else { return }
                } else {
                    withAnimation(.easeInOut(duration: beat * 0.25)) { model.finishOffset = CGSize(width: 9 * fade, height: 0) }
                    guard await hold(beat * 0.25) else { return }
                    withAnimation(.easeInOut(duration: beat * 0.5)) { model.finishOffset = CGSize(width: -9 * fade, height: 0) }
                    guard await hold(beat * 0.5) else { return }
                    withAnimation(.easeInOut(duration: beat * 0.25)) { model.finishOffset = .zero }
                    guard await hold(beat * 0.25) else { return }
                }
            }
        }
    }

    private func layoutPanel() {
        updateExpandedSize()
        if phase == .collapsed {
            wingTask?.cancel()
            updateCollapsedWidth()
            setFrame(collapsedFrame())
        } else {
            setFrame(zoomFrame ?? expandedFrame())
        }
    }

    /// The SwiftUI content keeps the open island's size whatever the window's size, pinned to the top middle.
    /// When it followed the window, every open and close resized it, and SwiftUI laid out everything in it
    /// again (every chat, every page): the dropped frames at the start of the animation.
    private func placeHosting() {
        guard let hosting = hostingView else { return }
        let open = expandedFrame().size
        let bounds = container.bounds
        let size = CGSize(width: max(open.width, bounds.width), height: max(open.height, bounds.height))
        let frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: bounds.height - size.height, width: size.width, height: size.height)
        if hosting.frame != frame { hosting.frame = frame }
    }

    private func setFrame(_ frame: CGRect) {
        if panel.frame != frame {
            // Resize and re-lay out in one go, so no frame shows the old layout in the new window.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            panel.setFrame(frame, display: false)
            placeHosting()
            hostingView?.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
            CATransaction.commit()
        }
        announceZone() // moved or resized: the gesture app's copy follows (sent only on a change)
        // Resize zones hug the visible shape; only while expanded.
        let m = IslandViewModel.shadowMargin
        let shape = CGRect(x: m, y: m, width: model.expandedSize.width, height: model.expandedSize.height)
        container.layoutResizeHandles(resizeHandles, shape: shape, cornerRadius: settings.cornerRadius,
                                      enabled: phase == .expanded)
    }

    /// Live resize from the edge/corner zones (limits keep it usable and on screen).
    private func resize(width: CGFloat, height: CGFloat) {
        guard zoomFrame == nil else { return }
        settings.panelWidth = min(max(width, 520), largestSize.width).rounded()
        settings.panelHeight = min(max(height, 360), largestSize.height).rounded()
        if settings.panelFullSize { settings.panelFullSize = false } // pulled out of full size: this is its size now
    }

    /// Double-click on a resize edge: as big as the screen allows. Again: the size before.
    func toggleFullSize() {
        guard phase == .expanded, zoomFrame == nil else { return }
        let full = !settings.panelFullSize
        let before = model.expandedSize, large = panel.frame
        let moves = settings.openAnimation != .instant && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // Laid out once at its new size; then the window's layer grows or shrinks to it as one picture, so
        // nothing inside is laid out per frame. Shrinking, the window keeps its size until the picture is small.
        CATransaction.begin()
        if moves, !full { zoomFrame = large }
        settings.panelFullSize = full // lays out (see `applySettings`)
        hostingView?.layoutSubtreeIfNeeded()
        let after = model.expandedSize
        if moves, before != after, let layer = container.layer {
            if full { zoomFrame = panel.frame }
            // Starts softly (the one layout before it would otherwise swallow a jump) and lands softly.
            let zoom = CABasicAnimation(keyPath: "transform")
            zoom.duration = 0.5 * speedFactor
            zoom.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0, 0.12, 1)
            zoom.fillMode = .both
            zoom.isRemovedOnCompletion = false // `endZoom` takes it off
            zoom.fromValue = NSValue(caTransform3D: layer.scaledFromTop(x: before.width / after.width, y: before.height / after.height))
            zoom.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            layer.add(zoom, forKey: "zoom")
            zoomEnd = Task { [weak self] in
                try? await Task.sleep(for: .seconds(zoom.duration + 0.05))
                guard let self, !Task.isCancelled else { return }
                self.endZoom()
            }
        } else {
            zoomFrame = nil
            setFrame(expandedFrame())
        }
        CATransaction.commit()
        if !full, zoomFrame == nil { awaitingPointer = true }
    }

    /// The window's frame while the island zooms between its sizes (the larger of the two).
    private var zoomFrame: CGRect?
    private var zoomEnd: Task<Void, Never>?
    private var ghost: NotchGhost?

    private func endZoom() {
        guard zoomFrame != nil else { return }
        zoomEnd?.cancel()
        zoomFrame = nil
        container.layer?.removeAnimation(forKey: "zoom")
        setFrame(expandedFrame())
        // Smaller again, its edge is no longer under the pointer: stay open until the pointer has been back on it.
        if !settings.panelFullSize { awaitingPointer = !isMouseOverPanel }
    }

    // MARK: - Settings & system events

    private func applySettings() {
        var behavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        if settings.showInFullscreen { behavior.insert(.fullScreenAuxiliary) }
        panel.collectionBehavior = behavior
        panel.sharingType = settings.showInScreenshots ? .readOnly : .none
        hotKey?.register(settings.hotKey)
        if hoverKeysOn { hoverKeysOn = false; updateHoverKeys() } // pick up changed keys
        pinHotKey?.register(settings.shortcuts[.pin])
        panel.shortcuts = settings.shortcuts.filter { !$0.key.global }
        applyTheme()
        let wasExpanded = model.isExpanded
        layoutPanel()
        if wasExpanded { model.isHovering = isMouseOverPanel || model.isHovering }
    }

    private var systemAppearance: NSKeyValueObservation?

    /// Dark, light or the system's: the window's appearance drives colours, text views and web pages alike.
    private func applyTheme() {
        if settings.theme == "system" {
            if systemAppearance == nil {
                systemAppearance = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
                    Task { @MainActor in self?.applyTheme() }
                }
            }
        } else {
            systemAppearance = nil
        }
        let dark = settings.theme == "light" ? false : settings.theme == "dark" || settings.theme == "black" ? true : NSApp.effectiveAppearance.isDark
        if model.darkTheme != dark { model.darkTheme = dark }
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        if panel.appearance?.name != appearance?.name { panel.appearance = appearance }
    }

    /// Re-layout when the indicator changes (wings appear/disappear) — event-driven, no polling.
    private func trackIndicator() {
        withObservationTracking {
            _ = indicator
            _ = bars
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.animateWings()
                self.trackIndicator()
            }
        }
    }

    // MARK: - Spotlight

    /// The island covers the notch, so it's above the menu bar, and Spotlight is below that. While a search is
    /// open, the open island is out of sight; then it's back as it was (pinned, same size, same chat).
    private let spotlight = SpotlightWatch.shared
    private var hiddenForSearch = false
    private var lostKeyAt = Date.distantPast
    private var typingIn: pid_t?

    private func searchChanged(_ open: Bool) {
        if open { hideForSearch() } else { showAfterSearch() }
    }

    /// For the self-check.
    var lookSummary: String { "\(panel.isVisible && panel.alphaValue > 0.99 ? "shown" : !panel.isVisible ? "hidden" : "fading"), \(phase), pinned \(model.isPinned)" }

    private func hideForSearch() {
        guard phase == .expanded, !model.isDialogOpen, !hiddenForSearch else { return }
        hiddenForSearch = true
        closeTask?.cancel()
        // It had the keyboard until Spotlight took it: gets it back afterwards.
        let typing = panel.isKeyWindow || Date().timeIntervalSince(lostKeyAt) < 0.5
        typingIn = typing ? NSWorkspace.shared.frontmostApplication?.processIdentifier : nil
        Pointer.shared.stop()
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.1
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.hiddenForSearch else { return }
                self.panel.orderOut(nil)
            }
        })
    }

    private func showAfterSearch() {
        guard hiddenForSearch else { return }
        hiddenForSearch = false
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            panel.animator().alphaValue = 1
        }
        guard phase == .expanded else { return }
        Pointer.shared.start()
        if let typingIn, typingIn == NSWorkspace.shared.frontmostApplication?.processIdentifier { panel.makeKey() }
        typingIn = nil
        model.isHovering = isMouseOverPanel
        if !model.isHovering { scheduleAutoCollapse() }
    }

    private func observeSystem() {
        spotlight.onChange = { [weak self] in self?.searchChanged($0) }
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.lostKeyAt = Date() }
        })
        // Another app came to the front: if the search's end went unheard, the island mustn't stay hidden.
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.hiddenForSearch == true { self?.spotlight.look() } }
        })
        observers.append(nc.addObserver(forName: .aiislandOpenedInApp, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.collapse() } // pinned or not
        })
        let relayout: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.model.geometry = NotchGeometry.current()
                self.layoutPanel()
                if !self.hiddenForSearch { self.panel.orderFrontRegardless() }
            }
        }
        observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main, using: relayout))
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: relayout))
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.hiddenForSearch == false { self?.panel.orderFrontRegardless() } }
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

/// The island's SwiftUI host. With AIISLAND_TIME_LAYOUT set it reports layouts that take over 8 ms.
final class TimedHostingView: NSHostingView<IslandRootView> {
    override func layout() {
        guard LayoutTimer.logging else { return super.layout() }
        let t0 = CFAbsoluteTimeGetCurrent()
        super.layout()
        let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        if ms > 8 { print(String(format: "  layout %5.1f ms at +%4.0f ms", ms, (t0 - LayoutTimer.since) * 1000)) }
    }
}

enum LayoutTimer {
    static let logging = ProcessInfo.processInfo.environment["AIISLAND_TIME_LAYOUT"] != nil
    static var since: CFAbsoluteTime = 0
}
