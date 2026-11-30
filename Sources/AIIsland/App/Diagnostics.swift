import AppKit

/// Headless self-check, run against the built app:
///   "AI Island.app/Contents/MacOS/AIIsland" --diag-activity
/// Loads a test page whose "Stop" button appears and disappears, like a reply being generated,
/// and prints the busy/idle states the island sees.
enum Diagnostics {
    static func runIfRequested() -> Bool {
        if let i = CommandLine.arguments.firstIndex(of: "--diag-codex"), i + 1 < CommandLine.arguments.count {
            Task { await codex(folder: CommandLine.arguments[i + 1]); exit(0) }
            return true
        }
        if CommandLine.arguments.contains("--diag-island") {
            Task { await island(); exit(0) }
            return true
        }
        guard CommandLine.arguments.contains("--diag-activity") else { return false }
        Task { await activity(); exit(0) }
        return true
    }

    /// Opens and closes the real island many times with bad timing (reopening mid-close, closing
    /// mid-open, settings and status changes in between) and checks it never ends up broken.
    private static func island() async {
        let settings = AppSettings.shared
        let web = WebActivity()
        RemoteWebViewPool.shared.activity = web
        let island = IslandController(activity: DesktopActivity(), web: web, codex: CodexStore(), settings: settings)
        island.start()
        try? await Task.sleep(for: .seconds(2))
        var problems: [String: Int] = [:]
        var worstGap = 0.0, lateFrames = 0
        func watch(_ seconds: Double) async {
            let end = Date().addingTimeInterval(seconds)
            var last = Date()
            while Date() < end {
                try? await Task.sleep(for: .milliseconds(4))
                let gap = Date().timeIntervalSince(last)
                worstGap = max(worstGap, gap)
                if gap > 0.034 { lateFrames += 1 }
                last = Date()
                if let p = island.inconsistency(settled: false) { problems[p, default: 0] += 1 }
            }
        }
        let open = settings.openAnimationRaw, close = settings.closeAnimationRaw
        for style in IslandAnimation.allCases {
            settings.openAnimation = style
            settings.closeAnimation = style
            for round in 0..<24 {
                if round % 3 == 0 { // a chat finished while closed: opening jumps to it
                    web.update(tab: WebTab.claude.id, busy: true)
                    web.update(tab: WebTab.claude.id, busy: false)
                }
                island.expand(focusComposer: false)
                if round % 2 == 0 { settings.selectedTab = settings.selectedTab } // settings listener mid-open
                await watch([0, 0.005, 0.03, 0.12, 0.5][round % 5])
                island.collapse()
                if round % 4 == 0 { settings.selectedTab = settings.selectedTab }
                if round % 3 == 1 { web.update(tab: WebTab.claude.id, busy: true) } // status change mid-close
                await watch([0.01, 0.06, 0.1, 0.2][round % 4])
            }
            island.expand(focusComposer: false)
            await watch(1.2)
            if let p = island.inconsistency(settled: true) { problems["\(style) settled open: " + p, default: 0] += 1 }
            island.collapse()
            web.update(tab: WebTab.claude.id, busy: false)
            web.markAllSeen()
            await watch(2.5)
            if let p = island.inconsistency(settled: true) { problems["\(style) settled closed: " + p, default: 0] += 1 }
        }
        settings.openAnimationRaw = open
        settings.closeAnimationRaw = close
        print("problems:", problems.isEmpty ? "none" : "\(problems)")
        print(String(format: "main thread: worst pause %.0f ms, %d pauses over 34 ms", worstGap * 1000, lateFrames))
    }

    private static func activity() async {
        let html = """
        <html><body><div id=c></div><script>
        setTimeout(() => { document.getElementById('c').innerHTML = '<button data-testid="stop-button">Stop</button>' }, 800);
        setTimeout(() => { document.getElementById('c').innerHTML = '' }, 2200);
        </script></body></html>
        """
        let tab = WebTab(id: "diag", title: "Diag", urlString: "data:text/html;charset=utf-8," +
                         (html.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))
        let activity = WebActivity()
        RemoteWebViewPool.shared.activity = activity
        let web = RemoteWebViewPool.shared.webView(for: tab, model: IslandViewModel())
        let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = web
        window.orderFrontRegardless()
        var last: Bool?
        for _ in 0..<40 {
            let busy = activity.busyTabs.contains("diag")
            if busy != last { print(String(format: "%.1fs", Double(0)), busy ? "busy" : "idle"); last = busy }
            try? await Task.sleep(for: .milliseconds(100))
        }
        print("finished-unseen:", activity.unseenDone.contains("diag"))
    }

    /// End-to-end Codex tab logic: new chat in a folder, one message, the reply; then deletes the chat.
    private static func codex(folder: String) async {
        let store = CodexStore()
        var busyLog: [Bool] = []
        store.onBusyChanged = { busyLog.append($0) }
        await store.connect()
        print("connected:", store.isConnected, store.lastError ?? "")
        guard let id = await store.newChat(in: URL(fileURLWithPath: folder)) else { return print("no chat") }
        await store.send("Reply with exactly: pong", images: [])
        for _ in 0..<600 where store.isRunning(id) || busyLog.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        print("busy transitions:", busyLog)
        print("account:", store.account.map { "\($0.plan), email: \($0.email != nil)" } ?? "none")
        print("limits:", store.limits.map { "\($0.label) \($0.leftPercent)% left" })
        print("tokens:", store.tokenUsage[id].map { "\($0.totalTokens) total, context \($0.contextWindow ?? 0)" } ?? "none")
        for e in store.entries[id] ?? [] { print(" ", e.kind, e.title.isEmpty ? e.text : e.title) }
        if let thread = store.selected { await store.delete(thread) }
        UserDefaults.standard.removeObject(forKey: "codexNewChatFolder") // don't leave the test folder as default
        print("test chat deleted:", !store.threads.contains { $0.id == id })
    }
}
