import AppKit
import Observation

/// Looks at GitHub for a newer release (once a day, can be turned off) and offers its page.
/// Nothing is downloaded or installed by the app itself, and nothing about the user is sent.
@Observable
final class Updater {
    static let shared = Updater()
    static let page = URL(string: "https://github.com/vodu4u/DynamicIslandAI/releases/latest")!
    private static let api = URL(string: "https://api.github.com/repos/vodu4u/DynamicIslandAI/releases/latest")!

    enum State: Equatable { case idle, checking, upToDate, failed }
    private(set) var state = State.idle
    /// The newer version, if there is one.
    private(set) var available: String?
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored private var timer: Task<Void, Never>?

    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    func start(settings: AppSettings) {
        if let known = UserDefaults.standard.string(forKey: "updateAvailable") { offer(known) }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20)) // not while launching
            while !Task.isCancelled {
                let last = UserDefaults.standard.double(forKey: "updateCheckedAt")
                if settings.checkForUpdates, Date().timeIntervalSince1970 - last > 23 * 3600 { await self?.check() }
                try? await Task.sleep(for: .seconds(3600), tolerance: .seconds(600))
            }
        }
    }

    func check() async {
        guard state != .checking else { return }
        state = .checking
        guard let latest = await Self.latest() else { state = .failed; return }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "updateCheckedAt")
        offer(latest)
        state = available == nil ? .upToDate : .idle
    }

    func openPage() { NSWorkspace.shared.open(Self.page) }

    private func offer(_ version: String) {
        available = Self.isNewer(version, than: Self.current) ? version : nil
        UserDefaults.standard.set(available, forKey: "updateAvailable")
        onChange()
    }

    static func latest() async -> String? {
        var request = URLRequest(url: api, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("AI-Island", forHTTPHeaderField: "User-Agent")
        request.httpShouldHandleCookies = false
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, let tag = data.jsonObject["tag_name"] as? String else { return nil }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        return numbers(version) == nil ? nil : version
    }

    private static func numbers(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        return parts.isEmpty || parts.contains { $0 == nil } ? nil : parts.compactMap { $0 }
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        guard let x = numbers(a), let y = numbers(b) else { return false }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }
}
