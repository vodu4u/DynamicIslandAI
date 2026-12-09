import AppKit
import WebKit

/// Writes into a Claude Desktop chat through its official Remote Control page (claude.ai/code/<session>),
/// the way the user would: the text goes into the page's own prompt box and is sent from there.
/// The page lives in a hidden web view that shares the Claude tab's sign-in; nothing else on it is touched.
@MainActor
final class RemoteControlSender: NSObject, WKNavigationDelegate {
    static let shared = RemoteControlSender()

    enum Failure: LocalizedError {
        case signedOut, noPromptBox, notSent
        var errorDescription: String? {
            switch self {
            case .signedOut: "sign in to claude.ai first (Settings → Tabs & AI → Claude tab shows: claude.ai page)."
            case .noPromptBox: "the Remote Control page didn't open. Is Remote Control still on for this chat?"
            case .notSent: "the Remote Control page didn't take the message."
            }
        }
    }

    private var web: WKWebView?
    private var window: NSWindow?
    private var idle: Task<Void, Never>?

    /// Sends `text` into the chat with Remote Control session `bridge`. `dryRun`: type it, then clear it again.
    func send(_ text: String, bridge: String, dryRun: Bool = false) async throws -> String {
        idle?.cancel()
        defer { idle = Task { try? await Task.sleep(for: .seconds(120)); if !Task.isCancelled { close() } } }
        let web = page()
        let url = URL(string: "https://claude.ai/code/\(bridge)")!
        if web.url != url { web.load(URLRequest(url: url)) }
        // Wait for the prompt box (the page builds it after loading the chat).
        var ready = false
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(250))
            if let host = web.url?.host, host != "claude.ai" || web.url?.path.hasPrefix("/login") == true { throw Failure.signedOut }
            if (try? await web.evaluateJavaScript("!!document.querySelector('[data-testid=\"code-prompt-input\"]')")) as? Bool == true {
                ready = true
                break
            }
        }
        guard ready else { throw Failure.noPromptBox }
        let result = try await web.callAsyncJavaScript(Self.script, arguments: ["text": text, "dryRun": dryRun], contentWorld: .defaultClient)
        let outcome = result as? String ?? ""
        if dryRun { return outcome }
        guard outcome.hasPrefix("sent") else { throw Failure.notSent }
        return outcome
    }

    private func page() -> WKWebView {
        if let web { return web }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default() // the Claude tab's claude.ai sign-in
        config.preferences.inactiveSchedulingPolicy = .none // runs while off screen
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 900), configuration: config)
        web.navigationDelegate = self
        // Off screen, never shown: a page needs a window to lay out its prompt box.
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 900, height: 900), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.contentView = web
        window.orderBack(nil)
        self.web = web
        self.window = window
        return web
    }

    private func close() {
        web?.stopLoading()
        window?.orderOut(nil)
        window?.contentView = nil
        web = nil
        window = nil
    }

    /// Only claude.ai in this view: anything else (links, apps) is refused.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let host = action.request.url?.host?.lowercased() ?? ""
        decisionHandler(host == "claude.ai" || host.hasSuffix(".claude.ai") || host.hasSuffix("anthropic.com") || action.request.url?.scheme == "about" ? .allow : .cancel)
    }

    /// Puts the text into the prompt box (as a paste, so line breaks survive) and presses Send.
    private static let script = """
    const sleep = (ms) => new Promise(r => setTimeout(r, ms));
    const box = document.querySelector('[data-testid="code-prompt-input"]');
    if (!box) return 'no-box';
    box.focus();
    document.execCommand('selectAll'); document.execCommand('delete'); // a leftover draft must not go along
    const data = new DataTransfer();
    data.setData('text/plain', text);
    box.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }));
    await sleep(150);
    if (!box.textContent.trim()) { document.execCommand('insertText', false, text); await sleep(150); }
    if (!box.textContent.trim()) return 'not-typed';
    const label = (b) => (b.getAttribute('aria-label') || b.dataset.testid || b.textContent || '').trim();
    const send = [...document.querySelectorAll('button')].find(b => /^(send|submit|queue)/i.test(label(b)) && !b.disabled);
    if (dryRun) {
      const typed = box.innerText;
      document.execCommand('selectAll'); document.execCommand('delete');
      return 'dry: typed=' + JSON.stringify(typed) + ' button=' + (send ? label(send) : 'none (Enter)');
    }
    if (send) send.click();
    else box.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true }));
    for (let i = 0; i < 40; i++) {
      await sleep(100);
      if (!box.textContent.trim()) return 'sent via ' + (send ? label(send) : 'Enter');
    }
    return 'stuck';
    """
}
