import AppKit
import SwiftUI
import WebKit

/// A Claude Desktop chat with Remote Control on, shown through its official claude.ai page.
/// Whatever is typed here goes into the live Desktop session and shows up there immediately.
/// The page is Anthropic's own UI; AI Island only hosts it (sign-in happens on claude.ai itself).
struct RemoteChatView: NSViewRepresentable {
    let url: URL
    let model: IslandViewModel
    /// false while the island is collapsed: WebKit then treats the page like a background tab
    /// (throttled timers, no painting). Network — and so Remote Control updates — keeps flowing.
    var visible = true

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(RemoteWebViewPool.shared.webView(for: url, model: model), to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        let web = RemoteWebViewPool.shared.webView(for: url, model: model)
        if web.superview !== container { attach(web, to: container) }
        if web.isHidden == visible { web.isHidden = !visible }
        RemoteWebViewPool.shared.markUsed(url)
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

    /// The AI services themselves and their sign-in providers stay inside the island.
    static let inAppHosts = ["claude.ai", "anthropic.com", "claude.com", "chatgpt.com", "openai.com",
                             "oaistatic.com", "oaiusercontent.com", "accounts.google.com", "google.com", "gstatic.com",
                             "appleid.apple.com", "apple.com", "login.live.com", "login.microsoftonline.com"]
    private var views: [URL: RemoteWebView] = [:]

    func webView(for url: URL, model: IslandViewModel) -> RemoteWebView {
        if let existing = views[url] { return existing }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default() // persistent: sign in to claude.ai once
        // An element going full screen inside an accessory app can leave the Dock hidden
        // (WebKit issue on macOS 27, FB24577577); the island never needs it.
        config.preferences.isElementFullscreenEnabled = false
        let web = RemoteWebView(frame: .zero, configuration: config)
        web.model = model
        web.navigationDelegate = self
        web.uiDelegate = self
        // Public-API only: keep the page invisible until its first frame is committed, so there's
        // no white flash while it loads (instead of the private `drawsBackground` key).
        web.alphaValue = 0
        web.underPageBackgroundColor = .black
        web.allowsBackForwardNavigationGestures = false
        web.load(URLRequest(url: url))
        views[url] = web
        return web
    }

    /// Keep claude.ai (and its sign-in providers) inside the island; open other links in the user's browser.
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if webView.alphaValue < 1 { webView.animator().alphaValue = 1 }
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
        guard let url = action.request.url, let host = url.host?.lowercased() else { return decisionHandler(.allow) }
        let inApp = Self.inAppHosts.contains { host == $0 || host.hasSuffix("." + $0) }
        if action.navigationType == .linkActivated, !inApp {
            NSWorkspace.shared.open(url)
            return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }

    /// target=_blank: sign-in popups stay in the same view; other links go to the default browser.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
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

    func reload(_ url: URL) { views[url]?.load(URLRequest(url: url)) }

    /// Reloads every open page of a service (after its session was imported).
    func reloadAll(host: String) {
        for (url, web) in views where url.host?.hasSuffix(host) == true { web.load(URLRequest(url: url)) }
    }

    private var lastUsed: [URL: Date] = [:]
    private var purgeTask: Task<Void, Never>?
    private let idleLimit: TimeInterval = 10 * 60

    /// Called whenever a page is shown; pages of other services left unused for 10 minutes are
    /// released (they reload on the next click). The page on screen is never released.
    func markUsed(_ url: URL) {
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
        for (url, web) in views where url != current && now.timeIntervalSince(lastUsed[url] ?? .distantPast) > idleLimit {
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

/// Reports typing/focus to the island so it doesn't auto-close while you're writing in the page.
final class RemoteWebView: WKWebView {
    weak var model: IslandViewModel?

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
