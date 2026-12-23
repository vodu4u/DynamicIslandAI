import AppKit

/// Swipe Zones client (protocol version 1): an app tells a gesture app (MacSwiper) "three-finger swipes over
/// this rectangle are mine", and gets them as "next" / "previous" instead of the Mac switching desktops.
/// Everything goes through DistributedNotificationCenter: no permissions, and nothing happens when no gesture
/// app is installed. Self-contained, so it can be copied into any app.
///
///     let zones = SwipeZones(zoneID: "main") { direction in … }   // .next or .previous
///     zones.update(frame: window.frame, active: true)            // whenever it moves, shows or hides
final class SwipeZones {
    enum Direction: String { case next, previous }

    static let updateName = Notification.Name("swipezones.update")
    static let queryName = Notification.Name("swipezones.query")
    static let swipeName = Notification.Name("swipezones.swipe")

    private let zoneID: String
    private let bundleID = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
    private let onSwipe: (Direction) -> Void
    private var frame: CGRect = .zero
    private var active = false
    private var lastSent: String?
    private var observers: [NSObjectProtocol] = []

    init(zoneID: String, onSwipe: @escaping (Direction) -> Void) {
        self.zoneID = zoneID
        self.onSwipe = onSwipe
        let center = DistributedNotificationCenter.default()
        // A gesture app started (or wants a refresh): tell it again.
        observers.append(center.addObserver(forName: Self.queryName, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.send(force: true) }
        })
        observers.append(center.addObserver(forName: Self.swipeName, object: nil, queue: .main) { [weak self] note in
            let info = note.userInfo
            let bundle = info?["bundleID"] as? String, zone = info?["zoneID"] as? String
            let direction = (info?["direction"] as? String).flatMap(Direction.init(rawValue:))
            MainActor.assumeIsolated {
                guard let self, bundle == self.bundleID, zone == self.zoneID, self.active, let direction else { return }
                self.onSwipe(direction)
            }
        })
    }

    /// The zone in Cocoa screen coordinates (as `NSWindow.frame`); sent only when something changed.
    func update(frame: CGRect, active: Bool) {
        self.frame = frame
        self.active = active
        send(force: false)
    }

    private func send(force: Bool) {
        // Gesture apps compare with `CGEvent.location`: origin at the top left of the main display.
        let height = NSScreen.screens.first?.frame.height ?? 0
        let f = frame.integral
        let rect = "\(Int(f.minX)),\(Int(height - f.maxY)),\(Int(f.width)),\(Int(f.height))"
        let info: [String: Any] = ["version": 1, "bundleID": bundleID, "zoneID": zoneID, "frame": rect, "active": active]
        let signature = "\(rect) \(active)"
        guard force || signature != lastSent else { return }
        lastSent = signature
        DistributedNotificationCenter.default().postNotificationName(Self.updateName, object: nil, userInfo: info,
                                                                     deliverImmediately: true)
    }
}
