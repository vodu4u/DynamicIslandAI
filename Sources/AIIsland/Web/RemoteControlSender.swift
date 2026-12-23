import AppKit
import WebKit
import OSLog

/// Writes into a Claude Desktop chat through its official Remote Control page (claude.ai/code/<session>),
/// the way the user would: the text goes into the page's own prompt box and is sent from there.
/// The page lives in a hidden web view that shares the Claude tab's sign-in; nothing else on it is touched.
@MainActor
final class RemoteControlSender: NSObject, WKNavigationDelegate {
    static let shared = RemoteControlSender()

    enum Failure: LocalizedError {
        case signedOut, noPromptBox, notSent, picturesNotTaken, disconnected, notAnswered
        var errorDescription: String? {
            switch self {
            case .signedOut: "sign in to claude.ai first (Settings → Tabs & AI → Claude tab shows: claude.ai page)."
            case .noPromptBox: "the Remote Control page didn't open. Is Remote Control still on for this chat?"
            case .notSent: "the Remote Control page didn't take the message."
            case .picturesNotTaken: "the Remote Control page didn't take the pictures. Add them in the Claude app."
            case .disconnected: "Remote Control for this chat isn't connected (it's off, or the Claude app is closed). Turn it on in the Claude app, then send again."
            case .notAnswered: "the Remote Control page didn't take the answer."
            }
        }
    }

    private var web: WKWebView?
    private var window: NSWindow?
    private var idle: Task<Void, Never>?

    /// Sends `text` (and pictures) into the chat with Remote Control session `bridge`.
    /// `dryRun`: put it in the box, report what the box took, then clear it again.
    func send(_ text: String, images: [URL] = [], bridge: String, dryRun: Bool = false) async throws -> String {
        let pictures: [[String: String]] = images.compactMap { url in
            guard let data = try? Data(contentsOf: url) else { return nil }
            let type = switch url.pathExtension.lowercased() {
            case "jpg", "jpeg": "image/jpeg"
            case "gif": "image/gif"
            case "webp": "image/webp"
            default: "image/png"
            }
            return ["name": url.lastPathComponent, "type": type, "data": data.base64EncodedString()]
        }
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
        // A disconnected chat takes the message on the page but never passes it on (it looked sent, Dec 2026).
        try await Task.sleep(for: .milliseconds(1200))
        if (try? await web.evaluateJavaScript("document.body.innerText.includes('Remote Control disconnected')")) as? Bool == true {
            throw Failure.disconnected
        }
        let result = try await web.callAsyncJavaScript(Self.script, arguments: ["text": text, "pictures": pictures, "dryRun": dryRun], contentWorld: .defaultClient)
        let outcome = result as? String ?? ""
        if dryRun { return outcome }
        if outcome == "pictures-not-taken" { throw Failure.picturesNotTaken }
        guard outcome.hasPrefix("sent") else { throw Failure.notSent }
        return outcome
    }

    /// Answers the question the chat is asking (AskUserQuestion), the way it's done on the page: per question,
    /// the picked options or "Something else" text, then "Send all". `answers`: [question, picks, other] in order.
    func answer(_ answers: [[String: Any]], bridge: String) async throws {
        idle?.cancel()
        defer { idle = Task { try? await Task.sleep(for: .seconds(120)); if !Task.isCancelled { close() } } }
        let web = page()
        let url = URL(string: "https://claude.ai/code/\(bridge)")!
        if web.url != url { web.load(URLRequest(url: url)) }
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
        try await Task.sleep(for: .milliseconds(1200))
        if (try? await web.evaluateJavaScript("document.body.innerText.includes('Remote Control disconnected')")) as? Bool == true {
            throw Failure.disconnected
        }
        let result = try await web.callAsyncJavaScript(Self.answerScript, arguments: ["answers": answers], contentWorld: .defaultClient)
        guard (result as? String) == "answered" else {
            Logger(subsystem: "local.aiisland.app", category: "claude").error("Answer page said: \(String(describing: result), privacy: .public)")
            throw Failure.notAnswered
        }
    }

    /// Tried on a test chat (Dec 2026): options are buttons (single) or role=checkbox (several) holding a <bdi>
    /// with the label; one question shows at a time; a single choice moves on by itself; "Send all" sends.
    private static let answerScript = """
    const wait = ms => new Promise(r => setTimeout(r, ms));
    const norm = s => (s || '').replace(/\\s+/g, ' ').trim();
    const shown = q => [...document.querySelectorAll('main bdi')].some(b => norm(b.textContent) === norm(q));
    const option = l => [...document.querySelectorAll('main bdi')].filter(b => norm(b.textContent) === norm(l))
        .map(b => b.closest('button,[role=checkbox]')).find(Boolean);
    const on = e => (e.getAttribute('aria-pressed') || e.getAttribute('aria-checked')) === 'true';
    const visible = e => e && e.offsetParent !== null;
    for (let i = 0; i < answers.length; i++) {
        const a = answers[i];
        for (let t = 0; t < 24 && !shown(a.question); t++) {
            if (t % 4 === 3) { const n = document.querySelector('button[aria-label="Next question"]'); if (n && !n.disabled) n.click(); }
            await wait(250);
        }
        if (!shown(a.question)) return 'no-question-' + i;
        for (const p of a.picks) { const e = option(p); if (!e) return 'no-option-' + p; if (!on(e)) e.click(); await wait(350); }
        if (a.other) {
            const box = [...document.querySelectorAll('main textarea[aria-label="Something else"]')].filter(visible).pop();
            if (!box) return 'no-other-box';
            box.focus();
            Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value').set.call(box, a.other);
            box.dispatchEvent(new Event('input', { bubbles: true }));
            await wait(400);
        }
        await wait(500);
        if (i < answers.length - 1 && shown(a.question)) {
            const n = document.querySelector('button[aria-label="Next question"]'); if (n && !n.disabled) n.click();
            await wait(600);
        }
    }
    await wait(500);
    const buttons = () => [...document.querySelectorAll('main button')].filter(b => b.getAttribute('data-testid') !== 'code-prompt-send');
    let send = buttons().find(b => norm(b.textContent) === 'Send all' && !b.disabled)
        || buttons().find(b => ['Send', 'Submit'].includes(norm(b.textContent)) && !b.disabled);
    const last = answers[answers.length - 1];
    if (send) send.click();
    else if (shown(last.question)) {
        const box = [...document.querySelectorAll('main textarea[aria-label="Something else"]')].filter(visible).pop();
        if (box) box.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', code: 'Enter', keyCode: 13, bubbles: true }));
    }
    // Answered: the page stops asking for input (the question itself stays in the conversation).
    const asking = () => !!document.querySelector('button[aria-label^="Needs your input"]')
        || [...document.querySelectorAll('main textarea[aria-label="Something else"]')].some(visible);
    for (let t = 0; t < 20; t++) { await wait(250); if (!asking()) return 'answered'; }
    return 'still-open';
    """

    /// Diagnostics: runs `js` (an async function body; `pictures` holds the given files) on the chat's
    /// Remote Control page once its prompt box is there. For looking, not sending.
    func probe(_ js: String, images: [URL], bridge: String) async throws -> String {
        let web = page()
        let url = URL(string: "https://claude.ai/code/\(bridge)")!
        if web.url != url { web.load(URLRequest(url: url)) }
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(250))
            if (try? await web.evaluateJavaScript("!!document.querySelector('[data-testid=\"code-prompt-input\"]')")) as? Bool == true { break }
        }
        let pictures: [[String: String]] = images.compactMap { url in
            (try? Data(contentsOf: url)).map { ["name": url.lastPathComponent, "type": "image/png", "data": $0.base64EncodedString()] }
        }
        let result = try await web.callAsyncJavaScript(js, arguments: ["pictures": pictures], contentWorld: .defaultClient)
        return result as? String ?? String(describing: result)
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

    /// Puts the pictures and the text into the prompt box (as a paste, as when you paste there yourself:
    /// line breaks survive and pictures become attachments) and presses Send.
    private static let script = """
    const sleep = (ms) => new Promise(r => setTimeout(r, ms));
    const box = document.querySelector('[data-testid="code-prompt-input"]');
    if (!box) return 'no-box';
    // The composer around the box: where attachments show up (as cards; "Loading" while uploading).
    let area = box.closest('[data-cds="ChatComposer"]');
    if (!area) { area = box; for (let i = 0; i < 10 && area.parentElement; i++) area = area.parentElement; }
    const shown = () => area.querySelectorAll('[data-cds-attachment]').length;
    // Still uploading: the page keeps Send disabled until its pictures are in. (The cards' "Loading" shimmer
    // is no sign: on this page, never shown, it stays after the upload, Dec 2026.)
    const uploading = () => {
      const own = area.querySelector('[data-testid="code-prompt-send"]');
      if (own) return own.disabled || own.getAttribute('aria-disabled') === 'true';
      return area.querySelectorAll('[data-cds-attachment] [data-cds="Skeleton"], [data-cds-attachment] [role="status"]').length > 0;
    };
    box.focus();
    document.execCommand('selectAll'); document.execCommand('delete'); // a leftover draft must not go along
    for (const r of [...area.querySelectorAll('[data-cds-attachment-remove]')]) { r.click(); await sleep(100); }
    box.focus();
    let attached = 0;
    if (pictures.length) {
      const files = pictures.map(p => {
        const bytes = Uint8Array.from(atob(p.data), c => c.charCodeAt(0));
        return new File([bytes], p.name, { type: p.type });
      });
      const before = shown();
      const data = new DataTransfer();
      for (const f of files) data.items.add(f);
      box.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }));
      for (let i = 0; i < 30 && shown() <= before; i++) await sleep(100);
      if (shown() <= before) { // no paste support: the page's own file picker
        const input = area.querySelector('input[type=file]') || document.querySelector('input[type=file]');
        if (input) {
          const picked = new DataTransfer();
          for (const f of files) picked.items.add(f);
          input.files = picked.files;
          input.dispatchEvent(new Event('change', { bubbles: true }));
          for (let i = 0; i < 30 && shown() <= before; i++) await sleep(100);
        }
      }
      attached = shown() - before;
      if (attached <= 0) {
        if (dryRun) return 'dry: pictures not taken';
        return 'pictures-not-taken';
      }
      for (let i = 0; i < 300 && uploading(); i++) await sleep(100); // up to 30 s for big pictures
      if (uploading()) return dryRun ? 'dry: pictures still uploading' : 'pictures-not-taken';
    }
    if (text) {
      const data = new DataTransfer();
      data.setData('text/plain', text);
      box.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }));
      await sleep(150);
      if (!box.textContent.trim()) { document.execCommand('insertText', false, text); await sleep(150); }
      if (!box.textContent.trim()) return 'not-typed';
    }
    const label = (b) => (b.getAttribute('aria-label') || b.dataset.testid || b.textContent || '').trim();
    const findSend = () => { const own = area.querySelector('[data-testid="code-prompt-send"]');
      return own && !own.disabled ? own : [...document.querySelectorAll('button')].find(b => /^(send|submit|queue)/i.test(label(b)) && !b.disabled); };
    // Pictures upload first: Send stays disabled until they're in.
    let send = findSend();
    for (let i = 0; i < 150 && pictures.length && !send; i++) { await sleep(100); send = findSend(); }
    if (dryRun) {
      const typed = box.innerText;
      const removers = [...area.querySelectorAll('[data-cds-attachment-remove]')];
      for (const r of removers) { r.click(); await sleep(100); }
      document.execCommand('selectAll'); document.execCommand('delete');
      return 'dry: typed=' + JSON.stringify(typed) + ' pictures=' + attached + ' button=' + (send ? label(send) : 'none (Enter)')
        + ' cleared=' + (shown() === 0);
    }
    const sentBefore = shown();
    if (send) send.click();
    else box.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true }));
    for (let i = 0; i < 60; i++) {
      await sleep(100);
      if (!box.textContent.trim() && (!pictures.length || shown() < sentBefore)) return 'sent via ' + (send ? label(send) : 'Enter');
    }
    return 'stuck';
    """
}
