import Foundation
import WebKit

/// Lets the user carry a sign-in over from their own browser when a service's login can't run in an
/// embedded web view (passkeys, Google). The user pastes the `cookie:` request header from their
/// browser's DevTools; the cookies go into AI Island's own web storage — the same place a normal
/// sign-in puts them — and nowhere else. Nothing is read from any browser by AI Island itself.
enum SessionImport {
    enum Service: String, CaseIterable, Identifiable {
        case chatGPT, claude
        var id: String { rawValue }
        var title: String { self == .chatGPT ? "ChatGPT & Codex (chatgpt.com)" : "Claude (claude.ai)" }
        var host: String { self == .chatGPT ? "chatgpt.com" : "claude.ai" }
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
