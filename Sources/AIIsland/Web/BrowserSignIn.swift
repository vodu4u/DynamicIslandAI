import AppKit
import CommonCrypto
import Foundation
import Security
import SQLite3
import SwiftUI
import WebKit

/// Carries a sign-in over from the user's own browser in one click, for when a site's sign-in can't run
/// inside the island (passkeys, Google). Chromium browsers (Chrome, Arc, Brave, Edge, Opera, Vivaldi,
/// Yandex…) and Firefox ones (Firefox, Zen, LibreWolf…). Safari and others: pasting the cookies by hand.
///
/// Only after the user agrees in a dialog that says exactly what happens. For Chromium browsers the
/// cookie key is read from the keychain (macOS asks the user); only the site's own cookies are read and
/// go into AI Island's web storage, the same place a normal sign-in puts them. Nothing leaves the Mac.
nonisolated enum BrowserSignIn {
    struct Browser: Sendable {
        enum Kind: Sendable { case chromium(keychain: String), firefox }
        let name: String
        /// Under ~/Library/Application Support.
        let folder: String
        let kind: Kind
    }

    static let browsers = [
        Browser(name: "Chrome", folder: "Google/Chrome", kind: .chromium(keychain: "Chrome Safe Storage")),
        Browser(name: "Arc", folder: "Arc/User Data", kind: .chromium(keychain: "Arc Safe Storage")),
        Browser(name: "Brave", folder: "BraveSoftware/Brave-Browser", kind: .chromium(keychain: "Brave Safe Storage")),
        Browser(name: "Edge", folder: "Microsoft Edge", kind: .chromium(keychain: "Microsoft Edge Safe Storage")),
        Browser(name: "Opera", folder: "com.operasoftware.Opera", kind: .chromium(keychain: "Opera Safe Storage")),
        Browser(name: "Opera GX", folder: "com.operasoftware.OperaGX", kind: .chromium(keychain: "Opera Safe Storage")),
        Browser(name: "Vivaldi", folder: "Vivaldi", kind: .chromium(keychain: "Vivaldi Safe Storage")),
        Browser(name: "Yandex Browser", folder: "Yandex/YandexBrowser", kind: .chromium(keychain: "Yandex Safe Storage")),
        Browser(name: "Chromium", folder: "Chromium", kind: .chromium(keychain: "Chromium Safe Storage")),
        Browser(name: "Dia", folder: "Dia/User Data", kind: .chromium(keychain: "Dia Safe Storage")),
        Browser(name: "Comet", folder: "Comet", kind: .chromium(keychain: "Comet Safe Storage")),
        Browser(name: "Firefox", folder: "Firefox/Profiles", kind: .firefox),
        Browser(name: "Zen", folder: "zen/Profiles", kind: .firefox),
        Browser(name: "LibreWolf", folder: "librewolf/Profiles", kind: .firefox),
        Browser(name: "Floorp", folder: "Floorp/Profiles", kind: .firefox),
        Browser(name: "Waterfox", folder: "Waterfox/Profiles", kind: .firefox),
    ]

    /// A browser profile signed in to the site.
    struct Source: Sendable {
        let browser: Browser
        let profileFolder: URL
        let profileName: String
        let cookies: Int
        let lastUsed: Date
        var title: String { "\(browser.name) — \(profileName)" }
    }

    enum Failure: LocalizedError {
        case keyDenied(String), noKey(String), unreadable, nothingDecrypted
        var errorDescription: String? {
            switch self {
            case .keyDenied(let item): "macOS didn't give AI Island “\(item)” (the request was denied or closed)."
            case .noKey(let item): "Your browser's key “\(item)” isn't in the keychain. Paste the cookies by hand instead."
            case .unreadable: "The browser's cookie file couldn't be read."
            case .nothingDecrypted: "The cookies couldn't be unlocked with the browser's key. Paste them by hand instead."
            }
        }
    }

    // MARK: - Finding sign-ins (reads no cookie values, needs no key)

    static func matches(_ hostKey: String, _ host: String) -> Bool {
        let h = hostKey.hasPrefix(".") ? String(hostKey.dropFirst()) : hostKey
        return h == host || h.hasSuffix("." + host)
    }

    /// Profiles of the installed browsers that hold unexpired cookies for `host`, most recently used first.
    static func sources(for host: String) -> [Source] {
        let support = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        var out: [Source] = []
        for browser in browsers {
            let root = support.appendingPathComponent(browser.folder)
            guard let folders = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { continue }
            var profiles: [(URL, String)] = []
            switch browser.kind {
            case .chromium:
                let names = profileNames(root)
                profiles = folders.filter { $0 == "Default" || $0.hasPrefix("Profile ") }.map { (root.appendingPathComponent($0), names[$0] ?? $0) }
                profiles.append((root, browser.name)) // Opera keeps its one profile right in the folder
            case .firefox:
                // "a1b2c3.default-release" → "default-release"
                profiles = folders.map { (root.appendingPathComponent($0), String($0.split(separator: ".", maxSplits: 1).last ?? Substring($0))) }
            }
            for (profile, name) in profiles {
                guard let rows = try? read(profile, browser: browser, host: host, values: false), !rows.isEmpty else { continue }
                let last = rows.map(\.lastAccess).max() ?? .distantPast
                out.append(Source(browser: browser, profileFolder: profile, profileName: name, cookies: rows.count, lastUsed: last))
            }
        }
        return out.sorted { $0.lastUsed > $1.lastUsed }
    }

    /// "Default" → "Person 1" etc., from a Chromium browser's Local State.
    private static func profileNames(_ root: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("Local State")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cache = (json["profile"] as? [String: Any])?["info_cache"] as? [String: Any] else { return [:] }
        return cache.compactMapValues { ($0 as? [String: Any])?["name"] as? String }
    }

    // MARK: - Reading the cookie file

    struct Row {
        let host: String, name: String, path: String
        let encrypted: Data, plain: String
        let expires: Date?, secure: Bool, httpOnly: Bool
        /// 0 none, 1 lax, 2 strict (both browsers), anything else unspecified.
        let sameSite: Int
        let lastAccess: Date
    }

    /// Chromium's times: microseconds since 1601.
    private static func chromeDate(_ micros: Int64) -> Date? {
        micros == 0 ? nil : Date(timeIntervalSince1970: Double(micros) / 1_000_000 - 11_644_473_600)
    }

    /// The site's unexpired cookies (values only when `values`). The file is copied first: the browser
    /// keeps it open and locked while it runs. The copy is deleted right after.
    static func read(_ profile: URL, browser: Browser, host: String, values: Bool) throws -> [Row] {
        let fm = FileManager.default
        let names: [String]
        switch browser.kind {
        case .chromium: names = ["Cookies", "Network/Cookies"]
        case .firefox: names = ["cookies.sqlite"]
        }
        guard let file = names.map({ profile.appendingPathComponent($0) }).first(where: { fm.fileExists(atPath: $0.path) }) else { return [] }
        let temp = fm.temporaryDirectory.appendingPathComponent("aiisland-cookies-\(UUID().uuidString)")
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) } // the copy holds the cookies: never left behind
        let copy = temp.appendingPathComponent(file.lastPathComponent)
        try fm.copyItem(at: file, to: copy)
        for suffix in ["-journal", "-wal"] where fm.fileExists(atPath: file.path + suffix) {
            try? fm.copyItem(atPath: file.path + suffix, toPath: copy.path + suffix)
        }
        var db: OpaquePointer?
        guard sqlite3_open_v2(copy.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { sqlite3_close(db); throw Failure.unreadable }
        defer { sqlite3_close(db) }
        let sql: String
        switch browser.kind {
        case .chromium:
            sql = "SELECT host_key, name, path, \(values ? "encrypted_value, value" : "x'', ''"), expires_utc, is_secure, is_httponly, samesite, last_access_utc FROM cookies"
        case .firefox:
            sql = "SELECT host, name, path, x'', \(values ? "value" : "''"), expiry, isSecure, isHttpOnly, sameSite, lastAccessed FROM moz_cookies"
        }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw Failure.unreadable }
        defer { sqlite3_finalize(stmt) }
        var rows: [Row] = []
        func text(_ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
        let now = Date()
        while sqlite3_step(stmt) == SQLITE_ROW {
            let hostKey = text(0)
            guard matches(hostKey, host) else { continue }
            let expires: Date?, last: Date
            switch browser.kind {
            case .chromium:
                expires = chromeDate(sqlite3_column_int64(stmt, 5))
                last = chromeDate(sqlite3_column_int64(stmt, 9)) ?? .distantPast
            case .firefox:
                let e = Double(sqlite3_column_int64(stmt, 5)) // seconds; milliseconds in newer versions
                expires = e == 0 ? nil : Date(timeIntervalSince1970: e > 100_000_000_000 ? e / 1000 : e)
                last = Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 9)) / 1_000_000)
            }
            if let expires, expires < now { continue }
            var blob = Data()
            if values, let bytes = sqlite3_column_blob(stmt, 3) { blob = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 3))) }
            rows.append(Row(host: hostKey, name: text(1), path: text(2), encrypted: blob, plain: values ? text(4) : "",
                            expires: expires, secure: sqlite3_column_int(stmt, 6) != 0, httpOnly: sqlite3_column_int(stmt, 7) != 0,
                            sameSite: Int(sqlite3_column_int(stmt, 8)), lastAccess: last))
        }
        return rows
    }

    /// Chromium's database version: from 24 on, a decrypted value starts with a 32-byte hash of its host.
    private static func version(_ profile: URL) -> Int {
        let file = [profile.appendingPathComponent("Cookies"), profile.appendingPathComponent("Network/Cookies")]
            .first { FileManager.default.fileExists(atPath: $0.path) }
        guard let file else { return 0 }
        var db: OpaquePointer?
        guard sqlite3_open_v2("file:\(file.path)?immutable=1", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { sqlite3_close(db); return 0 }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT value FROM meta WHERE key = 'version'", -1, &stmt, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? "") ?? 0 : 0
    }

    // MARK: - Unlocking (after the user agreed)

    /// A Chromium browser's cookie password from the keychain. macOS asks the user whether AI Island may use it.
    static func keychainPassword(_ item: String) throws -> Data {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: item,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { throw Failure.noKey(item) }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure.keyDenied(item) }
        return data
    }

    /// The AES key Chromium derives from that password (PBKDF2-SHA1, "saltysalt", 1003 rounds, 16 bytes).
    static func key(from password: Data) -> Data {
        var key = Data(count: kCCKeySizeAES128)
        let salt = Data("saltysalt".utf8)
        key.withUnsafeMutableBytes { k in
            password.withUnsafeBytes { p in
                salt.withUnsafeBytes { s in
                    _ = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), p.baseAddress?.assumingMemoryBound(to: CChar.self), password.count,
                                             s.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1),
                                             1003, k.baseAddress?.assumingMemoryBound(to: UInt8.self), kCCKeySizeAES128)
                }
            }
        }
        return key
    }

    /// "v10" + AES-128-CBC (IV of 16 spaces).
    static func decrypt(_ value: Data, key: Data, hashPrefix: Bool) -> String? {
        guard value.count > 3, value.prefix(3) == Data("v10".utf8) else { return nil }
        let body = value.dropFirst(3)
        let iv = Data(repeating: 0x20, count: kCCBlockSizeAES128)
        var out = Data(count: body.count + kCCBlockSizeAES128)
        var moved = 0
        let outCount = out.count
        let status = out.withUnsafeMutableBytes { o in
            body.withUnsafeBytes { b in
                key.withUnsafeBytes { k in
                    iv.withUnsafeBytes { v in
                        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                k.baseAddress, key.count, v.baseAddress, b.baseAddress, body.count, o.baseAddress, outCount, &moved)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        var plain = out.prefix(moved)
        if hashPrefix, plain.count >= 32 { plain = plain.dropFirst(32) }
        return String(data: plain, encoding: .utf8)
    }

    /// The site's cookies from `source`, unlocked, as cookies for AI Island's web storage.
    static func cookies(from source: Source, host: String) throws -> [HTTPCookie] {
        var unlock: (Data) -> String? = { _ in nil }
        if case .chromium(let item) = source.browser.kind {
            let key = key(from: try keychainPassword(item))
            let hashPrefix = version(source.profileFolder) >= 24
            unlock = { decrypt($0, key: key, hashPrefix: hashPrefix) }
        }
        let rows = try read(source.profileFolder, browser: source.browser, host: host, values: true)
        let cookies = rows.compactMap { row -> HTTPCookie? in
            guard let value = row.encrypted.isEmpty ? row.plain : unlock(row.encrypted), !value.isEmpty else { return nil }
            var props: [HTTPCookiePropertyKey: Any] = [.name: row.name, .value: value, .domain: row.host, .path: row.path.isEmpty ? "/" : row.path,
                                                       .expires: row.expires ?? Date().addingTimeInterval(30 * 24 * 3600)]
            if row.secure { props[.secure] = "TRUE" }
            if row.httpOnly { props[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
            switch row.sameSite {
            case 0: props[.sameSitePolicy] = "none"
            case 1: props[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteLax.rawValue
            case 2: props[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteStrict.rawValue
            default: break
            }
            return HTTPCookie(properties: props)
        }
        if cookies.isEmpty, !rows.isEmpty { throw Failure.nothingDecrypted }
        return cookies
    }

    // MARK: - The one button (asked in the island: a system alert can open behind it)

    /// Explains what will happen, and only on Continue carries the sign-in over and reloads the site's pages.
    /// With no browser signed in (or Safari): how else to get in, and pasting the cookies by hand.
    @MainActor static func run(for service: SessionImport.Service) async {
        let host = service.host
        let found = await Task.detached { sources(for: host) }.value
        guard let first = found.first else {
            var text = "AI Island looked in Chrome, Firefox, Arc, Brave, Edge, Opera, Vivaldi, Yandex and others on this Mac. Safari's sign-ins can't be read by apps."
            if SessionImport.Service.known.contains(service) {
                text += """


                Other ways in:
                • On the page, choose “Continue with email” and type the code from the email. This works for accounts made with Google too: use the same address.
                • If Google asks for a passkey, click “Try another way” and use your password or your phone.
                """
            }
            text += "\n\nOr copy your sign-in from Safari or any other browser by hand."
            let answer = await SignInPrompt.shared.ask(.init(symbol: "magnifyingglass", title: "No \(host) sign-in found in your browsers", text: text,
                                                             buttons: ["Close", "Paste Cookies…"]))
            if answer.button == 1 { await paste(for: service) }
            return
        }
        var bullets: [String] = []
        if case .chromium(let item) = first.browser.kind {
            bullets.append("macOS will ask whether AI Island may use “\(item)” (the key your browser locks its cookies with). Enter your Mac password and click Allow. “Always Allow” isn't needed.")
        }
        bullets.append("Only \(host) cookies are read and copied, into AI Island's own web storage. Nothing else in the browser is read, and nothing leaves this Mac.")
        bullets.append("Your browser stays signed in. To sign out of AI Island later, sign out on the page in the island.")
        let text = (found.count == 1 ? "From \(first.title).\n\n" : "")
            + "AI Island will copy your \(host) sign-in from your browser, so you don't have to sign in here.\n\n"
            + bullets.map { "• " + $0 }.joined(separator: "\n")
        let answer = await SignInPrompt.shared.ask(.init(symbol: "key.horizontal", title: "Sign in to \(service.name) with your \(first.browser.name) sign-in?",
                                                         text: text, profiles: found.count > 1 ? found.map(\.title) : [],
                                                         buttons: ["Cancel", "Paste Cookies Instead…", "Continue"]))
        if answer.button == 1 { await paste(for: service); return }
        guard answer.button == 2 else { return }
        let source = found[min(max(0, answer.profile), found.count - 1)]
        let result: Result<[HTTPCookie], Error> = await Task.detached {
            Result { try cookies(from: source, host: host) }
        }.value
        switch result {
        case .success(let cookies):
            await store(cookies, for: service)
            await finished("Signed in", "Copied \(cookies.count) \(host) cookies from \(source.title). The page reloaded.")
        case .failure(let error):
            let failed = await SignInPrompt.shared.ask(.init(symbol: "exclamationmark.triangle", title: "Couldn't sign in", text: error.localizedDescription,
                                                             buttons: ["Close", "Paste Cookies…"], warning: true))
            if failed.button == 1 { await paste(for: service) }
        }
    }

    /// Step by step: where to copy the cookies in any browser, then a field to paste them into.
    @MainActor static func paste(for service: SessionImport.Service) async {
        let host = service.host
        let text = """
        1. In your browser, open \(host) and make sure you're signed in.
        2. Open the developer tools:
            Safari: turn on Safari → Settings → Advanced → “Show features for web developers”, then press ⌥⌘I.
            Chrome, Firefox, Edge and others: press ⌥⌘I.
        3. Open the Network tab and reload the page (⌘R).
        4. Click the first request to \(host). Under Request Headers, find “Cookie” and copy its whole value.
        5. Paste it below and click Sign In.

        Keep this text private: it opens your account. AI Island keeps it only in its own web storage, like a normal sign-in.
        """
        let answer = await SignInPrompt.shared.ask(.init(symbol: "doc.on.clipboard", title: "Sign in to \(service.name) with your browser's cookies",
                                                         text: text, field: "Paste the Cookie value", buttons: ["Cancel", "Sign In"]))
        guard answer.button == 1 else { return }
        let cookies = SessionImport.cookies(from: answer.text, for: service)
        if cookies.isEmpty {
            await finished("Nothing to sign in with", "The pasted text has no cookies. Copy the whole value of the “Cookie” request header.", warning: true)
            return
        }
        await store(cookies, for: service)
        await finished("Signed in", "Added \(cookies.count) \(host) cookies. The page reloaded.")
    }

    @MainActor private static func store(_ cookies: [HTTPCookie], for service: SessionImport.Service) async {
        let jar = WKWebsiteDataStore.default().httpCookieStore
        for cookie in cookies { await jar.setCookie(cookie) }
        RemoteWebViewPool.shared.reloadAll(host: service.host)
    }

    @MainActor private static func finished(_ title: String, _ text: String, warning: Bool = false) async {
        _ = await SignInPrompt.shared.ask(.init(symbol: warning ? "exclamationmark.triangle" : "checkmark.circle", title: title, text: text,
                                                buttons: ["Done"], warning: warning))
    }
}

/// The sign-in questions, shown as a card inside the island: a system alert can open behind the island
/// and go unseen, the island is always on top. Opens the island if it's closed (e.g. asked from Settings).
@Observable final class SignInPrompt {
    static let shared = SignInPrompt()

    struct Card: Identifiable {
        let id = UUID()
        var symbol: String
        var title: String
        var text: String
        /// More than one browser profile: which one.
        var profiles: [String] = []
        /// A secure field with this placeholder (the pasted cookies).
        var field: String? = nil
        /// Left to right; the last is the main one. The first answers Esc.
        var buttons: [String]
        var warning = false
    }

    struct Answer { var button: Int; var profile = 0; var text = "" }

    private(set) var card: Card?
    private var waiting: CheckedContinuation<Answer, Never>?
    /// Set by the app: opens the island so the card is seen.
    @ObservationIgnored var reveal: (() -> Void)?

    func ask(_ card: Card) async -> Answer {
        finish(Answer(button: 0)) // one at a time: an older question counts as cancelled
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { self.card = card }
        reveal?()
        return await withCheckedContinuation { waiting = $0 }
    }

    func finish(_ answer: Answer) {
        guard let waiting else { return }
        self.waiting = nil
        withAnimation(.easeOut(duration: 0.15)) { card = nil }
        waiting.resume(returning: answer)
    }
}

/// The card itself, over the island's content.
struct SignInPromptView: View {
    let card: SignInPrompt.Card
    @ViewState private var profile = 0
    @ViewState private var text = ""

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).contentShape(Rectangle()).onTapGesture {} // the page behind isn't clickable
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: card.symbol).font(.system(size: 18, weight: .medium))
                        .foregroundStyle(card.warning ? Color.orange : ChatTheme.accent).frame(width: 26)
                    Text(card.title).font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                }
                ScrollView {
                    Text(card.text).font(.system(size: 12.5)).foregroundStyle(.secondary).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 260).fixedSize(horizontal: false, vertical: true).scrollIndicators(.never)
                if !card.profiles.isEmpty {
                    Picker("Profile", selection: $profile) {
                        ForEach(card.profiles.indices, id: \.self) { Text(card.profiles[$0]).tag($0) }
                    }
                    .pickerStyle(.menu)
                }
                if let field = card.field {
                    SecureField(field, text: $text).textFieldStyle(.roundedBorder).onSubmit { answer(card.buttons.count - 1) }
                }
                HStack(spacing: 8) {
                    Spacer()
                    ForEach(card.buttons.indices, id: \.self) { i in
                        let main = i == card.buttons.count - 1
                        Button(card.buttons[i]) { answer(i) }
                            .buttonStyle(.borderedProminent)
                            .tint(main ? ChatTheme.accent : Color.white.opacity(0.14))
                            .keyboardShortcut(main ? .defaultAction : i == 0 ? .cancelAction : nil)
                            .disabled(main && card.field != nil && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .padding(20)
            .frame(width: 480)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
            .shadow(color: .black.opacity(0.35), radius: 20, y: 6)
            .transition(.scale(scale: 0.94).combined(with: .opacity))
        }
    }

    private func answer(_ i: Int) {
        SignInPrompt.shared.finish(.init(button: i, profile: profile, text: text))
        text = "" // don't keep the cookies around
    }
}

/// Over a service's sign-in page: the one-click way in, for when passkeys or Google won't work here.
struct BrowserSignInBanner: View {
    let service: SessionImport.Service
    @ViewState private var hidden = false

    var body: some View {
        if !hidden {
            HStack(spacing: 10) {
                Image(systemName: "key.horizontal").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Signed in to \(service.name) in your browser?").font(.system(size: 12.5, weight: .semibold))
                    Text("Passkeys and Google can't run here. Use your browser's sign-in instead.")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Button("Use Browser Sign-in…") { Task { await BrowserSignIn.run(for: service) } }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                Button { hidden = true } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Hide")
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
            .shadow(color: .black.opacity(0.25), radius: 10, y: 3)
        }
    }
}
