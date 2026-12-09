import AppKit
import SwiftUI
import WebKit

/// A Claude Desktop chat with Remote Control on, shown through its official claude.ai page.
/// Whatever is typed here goes into the live Desktop session and shows up there immediately.
/// The page is Anthropic's own UI; AI Island only hosts it (sign-in happens on claude.ai itself).
struct RemoteChatView: NSViewRepresentable {
    let tab: WebTab
    let model: IslandViewModel
    /// The tab on screen.
    let active: Bool
    /// false while the island is collapsed: WebKit then treats the page like a background tab
    /// (throttled timers, no painting). Network — and so Remote Control updates — keeps flowing.
    var visible = true

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(RemoteWebViewPool.shared.webView(for: tab, model: model), to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        let web = RemoteWebViewPool.shared.webView(for: tab, model: model)
        if web.superview !== container { attach(web, to: container) }
        if web.isHidden == visible { web.isHidden = !visible }
        guard active else { return }
        RemoteWebViewPool.shared.markUsed(tab)
        // Typing must not go on into the tab that was just left.
        if let window = web.window, let typing = window.firstResponder as? NSView, typing !== web, !typing.isDescendant(of: web),
           typing is ComposerTextView || Self.enclosingPage(of: typing) != nil {
            window.makeFirstResponder(web)
        }
    }

    private static func enclosingPage(of view: NSView) -> RemoteWebView? {
        sequence(first: view, next: \.superview).lazy.compactMap { $0 as? RemoteWebView }.first
    }

    private func attach(_ web: NSView, to container: NSView) {
        container.subviews.forEach { $0.removeFromSuperview() }
        web.removeFromSuperview()
        web.frame = container.bounds
        web.autoresizingMask = [.width, .height]
        container.addSubview(web)
    }
}

/// Keeps one web view per Desktop chat alive, so switching chats or collapsing the island keeps
/// the page, its scroll position and anything typed into it.
final class RemoteWebViewPool: NSObject, WKNavigationDelegate, WKUIDelegate {
    static let shared = RemoteWebViewPool()

    /// The services themselves (built-in and the user's own tabs) and their sign-in providers stay
    /// inside the island; other links open in the user's browser.
    static var inAppHosts: [String] {
        ["claude.ai", "anthropic.com", "claude.com", "chatgpt.com", "openai.com",
         "oaistatic.com", "oaiusercontent.com", "accounts.google.com", "google.com", "gstatic.com",
         "appleid.apple.com", "apple.com", "login.live.com", "login.microsoftonline.com"]
            + AppSettings.shared.customTabs.filter { !$0.isAgent }.map { $0.host.replacingOccurrences(of: "www.", with: "") }
    }
    private var views: [URL: RemoteWebView] = [:]
    private var addressWatches: [URL: NSKeyValueObservation] = [:]
    private var tabsByURL: [URL: WebTab] = [:]
    /// Receives busy/idle reports from the pages (set by the app at launch).
    var activity: WebActivity?

    func webView(for tab: WebTab, model: IslandViewModel) -> RemoteWebView {
        let url = tab.url
        if let existing = views[url] { return existing }
        tabsByURL[url] = tab
        let config = WKWebViewConfiguration()
        // Watches the page's own "Stop" button to show working/done in the notch.
        config.userContentController.addUserScript(WebActivity.script)
        if let activity {
            config.userContentController.add(WebStatusHandler(tabID: tab.id, activity: activity), name: "aiislandStatus")
        }
        config.websiteDataStore = .default() // persistent: sign in to claude.ai once
        // An element going full screen inside an accessory app can leave the Dock hidden
        // (WebKit issue on macOS 27, FB24577577); the island never needs it.
        config.preferences.isElementFullscreenEnabled = false
        config.preferences.inactiveSchedulingPolicy = .throttle // never freeze a page that's off screen
        let web = RemoteWebView(frame: .zero, configuration: config)
        web.model = model
        web.navigationDelegate = self
        web.uiDelegate = self
        // Public-API only: keep the page invisible until its first frame is committed, so there's
        // no white flash while it loads (instead of the private `drawsBackground` key).
        web.alphaValue = 0
        web.underPageBackgroundColor = NSColor(name: nil) { $0.isDark ? .black : .white }
        web.allowsBackForwardNavigationGestures = false
        web.load(URLRequest(url: LastChat.page(for: tab) ?? url))
        if tab.id == WebTab.claude.id { web.rememberLastChat() }
        // On a sign-in page the island offers to carry the sign-in over from the user's browser.
        if SessionImport.Service.of(tab) != nil {
            let id = tab.id
            addressWatches[url] = web.observe(\.url, options: [.initial, .new]) { [weak self] web, _ in
                MainActor.assumeIsolated { self?.activity?.setSignIn(tab: id, SessionImport.isSignInPage(web.url)) }
            }
        }
        views[url] = web
        return web
    }

    /// Keep claude.ai (and its sign-in providers) inside the island; open other links in the user's browser.
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if webView.alphaValue < 1 { webView.animator().alphaValue = 1 }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let url = views.first(where: { $0.value === webView })?.key, let tab = tabsByURL[url] {
            TabIcons.fetchIfNeeded(for: tab, from: webView)
        }
    }

    // Show the page (and WebKit's error) even if loading fails, e.g. while offline.
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        webView.alphaValue = 1
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        webView.alphaValue = 1
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        if let url = action.request.url, Self.handOff(url, from: webView) { return decisionHandler(.cancel) }
        guard let url = action.request.url, let host = url.host?.lowercased() else { return decisionHandler(.allow) }
        let inApp = Self.inAppHosts.contains { host == $0 || host.hasSuffix("." + $0) }
        if action.navigationType == .linkActivated, !inApp {
            NSWorkspace.shared.open(url)
            return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }

    /// claude.ai's "Local" hands the chat to the Claude desktop app with a claude:// link, which a web view
    /// can't open by itself. Only that one scheme, only from claude.ai itself: no other page can launch apps.
    static func handOff(_ url: URL, from webView: WKWebView) -> Bool {
        guard url.scheme?.lowercased() == "claude", webView.url?.host?.lowercased() == "claude.ai",
              NSWorkspace.shared.urlForApplication(toOpen: url) != nil else { return false }
        NSLog("AI Island: handing off to Claude desktop: %@%@", url.host ?? "", url.path)
        NSWorkspace.shared.open(url)
        return true
    }

    /// target=_blank: sign-in popups stay in the same view; other links go to the default browser.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url, Self.handOff(url, from: webView) { return nil }
        if let url = action.request.url {
            let host = url.host?.lowercased() ?? ""
            if Self.inAppHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
                webView.load(action.request)
            } else {
                NSWorkspace.shared.open(url)
            }
        }
        return nil
    }

    /// Reloads the page a tab shows now (or its start page if it has none yet).
    func reload(_ url: URL) {
        guard let web = views[url] else { return }
        if web.url != nil { web.reload() } else { web.load(URLRequest(url: url)) }
    }

    /// Shows a specific page (e.g. one chat) in a tab's web view: nothing to do if it's already there,
    /// otherwise the page's own link to it (no reload); a full load only if `mayReload`.
    func show(_ page: URL, in tab: WebTab, mayReload: Bool) {
        guard let web = views[tab.url], web.url?.path != page.path else { return }
        let js = """
        const link = [...document.querySelectorAll('a[href]')].find(a => new URL(a.href, location.href).pathname === path);
        if (!link) return false;
        link.click();
        return true;
        """
        web.callAsyncJavaScript(js, arguments: ["path": page.path], in: nil, in: .page) { [weak web] result in
            let clicked = (try? result.get()) as? Bool ?? false
            if !clicked, mayReload { web?.load(URLRequest(url: page)) }
        }
    }

    /// macOS ended the page's process (usually low memory). Bring the page back right away, in the
    /// background, rather than in front of the user on the next opening.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if let url = views.first(where: { $0.value === webView })?.key, let tab = tabsByURL[url] {
            NSLog("AI Island: page process ended, reloading %@", tab.id)
            activity?.update(tab: tab.id, busy: false)
        }
        webView.reload()
    }

    /// Reloads every open page of a service (after its session was imported).
    func reloadAll(host: String) {
        for (url, web) in views where url.host?.hasSuffix(host) == true { web.load(URLRequest(url: url)) }
    }

    private var lastUsed: [URL: Date] = [:]
    private var purgeTask: Task<Void, Never>?
    private let idleLimit: TimeInterval = 30 * 60

    /// Called whenever a page is shown; pages of other services left unused for 30 minutes are
    /// released (they reload on the next click). The page on screen is never released.
    func markUsed(_ tab: WebTab) {
        let url = tab.url
        lastUsed[url] = Date()
        purgeTask?.cancel()
        purgeTask = Task { [weak self, idleLimit] in
            try? await Task.sleep(for: .seconds(idleLimit + 5))
            guard !Task.isCancelled else { return }
            self?.purge(keeping: url)
        }
    }

    private func purge(keeping current: URL) {
        let now = Date()
        // Claude, the main tab, always stays loaded.
        for (url, web) in views where url != current && url != WebTab.claude.url && now.timeIntervalSince(lastUsed[url] ?? .distantPast) > idleLimit {
            if let tab = tabsByURL[url] {
                web.model?.liveTabs.remove(tab.id) // unmounts it
                activity?.update(tab: tab.id, busy: false)
            }
            web.removeFromSuperview()
            views[url] = nil
            lastUsed[url] = nil
        }
    }

    func clearAll() {
        views.values.forEach { $0.removeFromSuperview() }
        views.removeAll()
    }
}

/// The Claude chat that was open last, so a restarted app comes back to it.
enum LastChat {
    private static let key = "claudeLastChat"

    /// Only real chats are remembered ("/code/<id>", "/chat/<id>"), never sign-in or start pages.
    static func isChat(_ url: URL) -> Bool {
        let parts = url.path.split(separator: "/")
        return url.scheme == "https" && url.host == "claude.ai" && parts.count == 2 && parts[1].count >= 8
            && ((parts[0] == "code" && parts[1].hasPrefix("session_")) || (parts[0] == "chat" && UUID(uuidString: String(parts[1])) != nil))
    }

    static func save(_ url: URL) {
        guard isChat(url) else { return }
        UserDefaults.standard.set("https://claude.ai" + url.path, forKey: key)
    }

    static func page(for tab: WebTab) -> URL? {
        guard tab.id == WebTab.claude.id, AppSettings.shared.reopenLastChat, let url = UserDefaults.standard.string(forKey: key).flatMap(URL.init(string:)) else { return nil }
        return isChat(url) ? url : nil
    }
}

/// Reports typing/focus to the island so it doesn't auto-close while you're writing in the page.
final class RemoteWebView: WKWebView {
    weak var model: IslandViewModel?
    private var urlObservation: NSKeyValueObservation?

    /// claude.ai switches chats without loading a page, so the address itself is watched.
    func rememberLastChat() {
        urlObservation = observe(\.url) { web, _ in
            MainActor.assumeIsolated { if let url = web.url { LastChat.save(url) } }
        }
    }

    override func keyDown(with event: NSEvent) {
        model?.lastKeystroke = Date()
        super.keyDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { model?.composerFocused = true }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { model?.composerFocused = false }
        return ok
    }

    /// Focuses the page's message box (claude.ai / ChatGPT composers are contenteditable or textarea).
    func focusMessageInput() {
        let js = """
        (() => {
          const visible = el => el && el.offsetParent !== null;
          const candidates = [...document.querySelectorAll('#prompt-textarea, div[contenteditable="true"], textarea')];
          const target = candidates.reverse().find(visible);
          if (!target) return false;
          target.focus();
          const sel = window.getSelection();
          if (sel && target.isContentEditable) { sel.selectAllChildren(target); sel.collapseToEnd(); }
          return true;
        })();
        """
        evaluateJavaScript(js, completionHandler: nil)
    }

    // Keep the island open while a file is dragged over the page.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        model?.isDragging = true
        return super.draggingEntered(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        model?.isDragging = false
        super.draggingExited(sender)
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        model?.isDragging = false
        super.concludeDragOperation(sender)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey() // the island panel is non-activating; take key focus on click like the composer
        super.mouseDown(with: event)
    }
}
