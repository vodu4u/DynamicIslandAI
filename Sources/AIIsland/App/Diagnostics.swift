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
        guard CommandLine.arguments.contains("--diag-activity") else { return false }
        Task { await activity(); exit(0) }
        return true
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
