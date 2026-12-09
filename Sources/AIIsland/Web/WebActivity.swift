import Foundation
import Observation
import WebKit

/// Which hosted pages are generating a reply right now, read from the page itself: while ChatGPT or
/// claude.ai streams an answer they show a "Stop" button. A tiny script watches for it (no polling)
/// and reports busy/idle to the island. Works for any tab; sites without such a button stay idle.
@Observable
final class WebActivity {
    private(set) var busyTabs: Set<String> = []
    /// Tabs that finished while the user wasn't looking at them.
    private(set) var unseenDone: Set<String> = []
    /// Tabs with a checkmark: finished, and not yet looked at in the open island.
    private(set) var checkedTabs: Set<String> = []
    /// Tabs showing a sign-in page right now (claude.ai's login, OpenAI's, Google's…).
    private(set) var signInTabs: Set<String> = []
    func setSignIn(tab: String, _ on: Bool) {
        if on { if !signInTabs.contains(tab) { signInTabs.insert(tab) } } else if signInTabs.contains(tab) { signInTabs.remove(tab) }
    }

    /// A tab finished a reply.
    @ObservationIgnored var onDone: ((String) -> Void)?

    func update(tab: String, busy: Bool) {
        if busy {
            busyTabs.insert(tab)
        } else if busyTabs.remove(tab) != nil {
            unseenDone.insert(tab)
            checkedTabs.insert(tab)
            onDone?(tab)
        }
    }

    func markSeen(_ tab: String) {
        unseenDone.remove(tab)
    }

    func markAllSeen() { unseenDone.removeAll() }

    /// Finished somewhere the tab's busy state doesn't cover (a chat running in the Claude app).
    func markDone(_ tab: String) { checkedTabs.insert(tab) }
    func clearCheck(_ tab: String) { checkedTabs.remove(tab) }

    static let script = WKUserScript(source: """
    (() => {
      const stop = '[data-testid="stop-button"], button[aria-label^="Stop" i], button[aria-label*="stop generating" i], button[aria-label*="stop response" i]';
      let last = null, timer = null;
      const report = () => {
        const busy = !!document.querySelector(stop);
        if (busy !== last) { last = busy; window.webkit.messageHandlers.aiislandStatus.postMessage(busy); }
      };
      new MutationObserver(() => { clearTimeout(timer); timer = setTimeout(report, 200); })
        .observe(document.documentElement, { subtree: true, childList: true, attributes: true,
                                             attributeFilter: ['aria-label', 'data-testid', 'disabled'] });
      report();
    })();
    """, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
}

/// Receives one tab's busy/idle reports.
final class WebStatusHandler: NSObject, WKScriptMessageHandler {
    let tabID: String
    weak var activity: WebActivity?

    init(tabID: String, activity: WebActivity) {
        self.tabID = tabID
        self.activity = activity
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let busy = message.body as? Bool else { return }
        activity?.update(tab: tabID, busy: busy)
    }
}
