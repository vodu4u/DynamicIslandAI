import Foundation
import WebKit

/// Lets the user carry a sign-in over from their own browser when a service's login can't run in an
/// embedded web view (passkeys, Google). By hand: the user pastes the `cookie:` request header from
/// their browser's DevTools. In one click (after asking): `BrowserSignIn` copies it from the browser.
/// Either way the cookies go into AI Island's own web storage — where a normal sign-in puts them.
enum SessionImport {
    /// A site to sign in to: Claude, ChatGPT, or any other (a tab you added, or one typed in Settings).
    struct Service: Hashable, Identifiable, Sendable {
        /// Without "www.": cookies are set for the site and its subdomains.
        let host: String
        let name: String
        var id: String { host }
        var title: String { name == host ? host : "\(name) (\(host))" }

        init(host: String, name: String? = nil) {
            var h = host.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            if let url = URL(string: h.contains("://") ? h : "https://" + h), let only = url.host { h = only }
            if h.hasPrefix("www.") { h = String(h.dropFirst(4)) }
            self.host = h
            self.name = name ?? h
        }

        static let claude = Service(host: "claude.ai", name: "Claude")
        static let chatGPT = Service(host: "chatgpt.com", name: "ChatGPT & Codex")
        static let known = [claude, chatGPT]

        /// The site a web tab shows (not the island's own chats or agents).
        static func of(_ tab: WebTab) -> Service? {
            guard !tab.isNative, !tab.isAgent, tab.url.scheme?.hasPrefix("http") == true, !tab.host.isEmpty else { return nil }
            let site = Service(host: tab.host, name: tab.title)
            if let known = known.first(where: { site.host == $0.host || site.host.hasSuffix("." + $0.host) }) { return known }
            return site
        }

        /// Ours plus the user's own web tabs.
        static var choices: [Service] {
            var out = known
            for tab in AppSettings.shared.customTabs where tab.source == nil { if let s = of(tab), !out.contains(where: { $0.host == s.host }) { out.append(s) } }
            return out
        }
    }

    /// A page where you sign in (the service's own or a provider's it sends you to).
    static func isSignInPage(_ url: URL?) -> Bool {
        guard let url, let host = url.host?.lowercased() else { return false }
        let path = url.path.lowercased()
        switch true {
        case host == "claude.ai": return path.hasPrefix("/login") || path.hasPrefix("/magic-link")
        case host == "auth.openai.com" || host == "auth0.openai.com": return true
        case host == "chatgpt.com": return path.hasPrefix("/auth") || path.hasPrefix("/log-in")
        case host == "accounts.google.com", host == "appleid.apple.com", host.hasSuffix("login.microsoftonline.com"), host == "login.live.com": return true
        default: return false
        }
    }

    /// Parses "name=value; name2=value2" (optionally prefixed with "cookie:") into cookies for the service.
    static func cookies(from header: String, for service: Service) -> [HTTPCookie] {
        var text = header.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("cookie:") { text = String(text.dropFirst("cookie:".count)) }
        let expires = Date().addingTimeInterval(30 * 24 * 3600) // persisted; the server still decides validity
        return text.split(separator: ";").compactMap { part in
            let pair = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eq = pair.firstIndex(of: "=") else { return nil }
            let name = String(pair[..<eq]).trimmingCharacters(in: .whitespaces)
            let value = String(pair[pair.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !value.isEmpty else { return nil }
            // `__Host-` cookies must be host-only; everything else is shared with subdomains.
            let domain = name.hasPrefix("__Host-") ? service.host : "." + service.host
            return HTTPCookie(properties: [
                .name: name, .value: value, .domain: domain, .path: "/",
                .secure: "TRUE", .expires: expires,
            ])
        }
    }

    /// Stores the cookies in the island's persistent web storage and reloads that service's pages.
    @MainActor
    static func importSession(_ header: String, for service: Service) async -> Int {
        let cookies = cookies(from: header, for: service)
        let store = WKWebsiteDataStore.default().httpCookieStore
        for cookie in cookies {
            await store.setCookie(cookie)
        }
        if !cookies.isEmpty { RemoteWebViewPool.shared.reloadAll(host: service.host) }
        return cookies.count
    }
}
