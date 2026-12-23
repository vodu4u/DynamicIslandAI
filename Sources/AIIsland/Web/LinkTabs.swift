import AppKit
import WebKit

/// Links on a web page that lead elsewhere open in tabs of their own, attached to the tab they came from.
enum LinkTabs {
    /// One source keeps this many; then the oldest one goes (the top bar ends at the notch).
    static let limit = 6

    /// A click on a page: nil leaves it to the page itself, otherwise it goes to a new tab.
    static func opens(_ action: WKNavigationAction, in web: WKWebView, home: URL?) -> (url: URL, background: Bool)? {
        guard action.navigationType == .linkActivated, let url = action.request.url, isWeb(url) else { return nil }
        // ⌘-click or the wheel button: any link, without leaving the page.
        if action.modifierFlags.contains(.command) || action.buttonNumber == 4 { return (url, true) }
        // "Open in a new window" links come through `createWebViewWith`; a frame's links stay in the frame.
        guard action.targetFrame?.isMainFrame == true, leaves(web.url, for: url, home: home) else { return nil }
        return (url, false)
    }

    /// Another site: not the page's, not the tab's own, and not a step of signing in.
    static func leaves(_ page: URL?, for url: URL, home: URL?) -> Bool {
        if SessionImport.isSignInPage(url) || SessionImport.isSignInPage(page) { return false }
        return site(url) != site(page) && site(url) != site(home)
    }

    static func isWeb(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased()) }

    /// "docs.example.com" → "example.com", "www.bbc.co.uk" → "bbc.co.uk".
    static func site(_ url: URL?) -> String {
        let parts = (url?.host?.lowercased() ?? "").split(separator: ".")
        guard parts.count > 2, Int(parts.last!) == nil else { return parts.joined(separator: ".") }
        let country = parts.last!.count == 2 && parts[parts.count - 2].count <= 3
        return parts.suffix(country ? 3 : 2).joined(separator: ".")
    }
}

extension AppSettings {
    /// The top bar's tabs with the links opened from each.
    var tabGroups: [(tab: WebTab, links: [WebTab])] {
        var out: [(tab: WebTab, links: [WebTab])] = []
        for tab in visibleTabs {
            if let source = tab.source, out.last?.tab.id == source { out[out.count - 1].links.append(tab) } else { out.append((tab, [])) }
        }
        return out
    }

    /// Opens a link from `tab`'s page; one that's open already is shown again. Links of links belong to the same source.
    func openLink(_ url: URL, from tab: WebTab, background: Bool, model: IslandViewModel?) {
        if let open = visibleTabs.first(where: { !$0.isNative && $0.url == url }) {
            if open.source != nil { RemoteWebViewPool.shared.goHome(open) }
            if !background { selectedTab = open }
            return
        }
        let source = tab.source ?? tab.id
        var new = WebTab(id: UUID().uuidString, title: (url.host ?? "").replacingOccurrences(of: "www.", with: ""), urlString: url.absoluteString)
        new.source = source
        let links = customTabs.filter { $0.source == source }
        if links.count >= LinkTabs.limit, let old = links.first(where: { $0.id != selectedTab.id }) { removeCustomTab(old) }
        customTabs.append(new)
        if background { model?.liveTabs.insert(new.id) } else { selectedTab = new } // in the background it loads right away
    }

    /// The page's title, once it's known.
    func nameLink(_ id: String, _ title: String?) {
        guard let title, !title.isEmpty, let i = customTabs.firstIndex(where: { $0.id == id && $0.source != nil }), customTabs[i].title != title else { return }
        customTabs[i].title = title
    }
}
