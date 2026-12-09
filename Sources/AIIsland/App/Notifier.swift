import AppKit
import UserNotifications

/// macOS notifications when a chat finishes while the island is closed (off by default, see Settings).
/// Clicking one opens the island on that chat.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    /// Opens the island on a chat (set by the app).
    var open: ((IslandTarget) -> Void)?

    private var center: UNUserNotificationCenter { .current() }

    func start() { center.delegate = self }

    /// Asks macOS for permission (when the user turns notifications on). Returns whether they're allowed.
    func requestPermission() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    /// Whether macOS currently lets the app post notifications (false when turned off in System Settings).
    func isAllowed() async -> Bool {
        let status = await center.notificationSettings().authorizationStatus
        return status == .authorized || status == .provisional
    }

    /// System Settings → Notifications → AI Island.
    static func openSystemSettings() {
        let id = Bundle.main.bundleIdentifier ?? "local.aiisland.app"
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") { NSWorkspace.shared.open(url) }
    }

    func post(source: String, title: String?, target: IslandTarget, waiting: Bool = false) {
        let content = UNMutableNotificationContent()
        content.title = waiting ? "\(source) needs your decision" : "\(source) finished"
        content.body = title ?? (waiting ? "It can't continue until you answer." : "The reply is ready.")
        content.sound = .default
        content.userInfo = Self.encode(target)
        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let kind = info["kind"] as? String, value = info["value"] as? String
        await MainActor.run {
            guard let target = Self.decode(kind: kind, value: value) else { return }
            self.open?(target)
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions { [.banner, .sound] }

    private static func encode(_ target: IslandTarget) -> [String: String] {
        switch target {
        case .claude(let bridge): ["kind": "claude", "value": bridge ?? ""]
        case .codex(let id): ["kind": "codex", "value": id]
        case .claudeCode(let id): ["kind": "claudeCode", "value": id]
        case .tab(let id): ["kind": "tab", "value": id]
        }
    }

    nonisolated private static func decode(kind: String?, value: String?) -> IslandTarget? {
        switch kind {
        case "claude": .claude(bridgeSessionID: (value?.isEmpty ?? true) ? nil : value)
        case "codex": value.map { .codex(threadID: $0) }
        case "claudeCode": value.map { .claudeCode(threadID: $0) }
        case "tab": value.map { .tab($0) }
        default: nil
        }
    }
}
