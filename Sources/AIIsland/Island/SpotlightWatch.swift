import AppKit

/// Tells when Spotlight's search window comes on screen and leaves it. The window server says so itself
/// (SkyLight's "window ordered in / out", for the windows asked about), so nothing is polled. Spotlight keeps
/// its windows while closed; they're looked up when the island opens. If a macOS version drops these calls,
/// the island just stays where it is.
final class SpotlightWatch {
    static let shared = SpotlightWatch()

    var onChange: ((Bool) -> Void)?
    private(set) var isOpen = false
    /// Whose windows count (the self-check stands in for Spotlight).
    var pid: () -> pid_t? = { NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Spotlight").first?.processIdentifier }

    private var watching = false
    private var windows: Set<UInt32> = []
    private var visible: Set<UInt32> = []

    private enum Event { static let destroyed: UInt32 = 804, shown: UInt32 = 815, hidden: UInt32 = 816, created: UInt32 = 1325 }

    /// While the island is open.
    func start() {
        guard !watching, SkyLight.ready else { return }
        watching = true
        look()
    }

    func stop() {
        guard watching else { return }
        watching = false
        windows = []
        visible = []
        isOpen = false
    }

    /// Finds Spotlight's windows, asks to hear about them, and notes which are on screen now.
    func look() {
        guard watching else { return }
        windows = []
        visible = []
        if let pid = pid(), let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] {
            for w in list where w[kCGWindowOwnerPID as String] as? pid_t == pid {
                guard let id = w[kCGWindowNumber as String] as? UInt32, let layer = w[kCGWindowLayer as String] as? Int, layer > 0,
                      let bounds = w[kCGWindowBounds as String] as? [String: Double],
                      bounds["Height"] ?? 0 > 40, bounds["Width"] ?? 0 > 200 else { continue } // not its menu bar icon
                windows.insert(id)
                if w[kCGWindowIsOnscreen as String] as? Bool == true { visible.insert(id) }
            }
            if !windows.isEmpty { SkyLight.watch(Array(windows)) }
        }
        settle()
    }

    fileprivate func heard(_ event: UInt32, _ window: UInt32) {
        guard watching else { return }
        if event == Event.created {
            if windows.isEmpty { look() } // Spotlight's first use since login
            return
        }
        guard windows.contains(window) else { return }
        switch event {
        case Event.shown: visible.insert(window)
        case Event.hidden: visible.remove(window)
        default: look(); return // gone: Spotlight restarted
        }
        settle()
    }

    private func settle() {
        guard isOpen != !visible.isEmpty else { return }
        isOpen.toggle()
        onChange?(isOpen)
    }

    /// The window server's notifications: not in the public headers, looked up by name.
    private enum SkyLight {
        typealias Callback = @convention(c) (UInt32, UnsafeMutableRawPointer?, Int, UnsafeMutableRawPointer?, Int32) -> Void
        private typealias Connection = @convention(c) () -> Int32
        private typealias Register = @convention(c) (Int32, Callback, UInt32, UnsafeMutableRawPointer?) -> Int32
        private typealias Request = @convention(c) (Int32, UnsafePointer<UInt32>, Int32) -> Int32

        private static let calls: (connection: Int32, request: Request)? = {
            guard let lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
                  let main = dlsym(lib, "SLSMainConnectionID"), let register = dlsym(lib, "SLSRegisterConnectionNotifyProc"),
                  let request = dlsym(lib, "SLSRequestNotificationsForWindows") else { return nil }
            let connection = unsafeBitCast(main, to: Connection.self)()
            for event in [Event.destroyed, Event.shown, Event.hidden, Event.created] {
                guard unsafeBitCast(register, to: Register.self)(connection, spotlightEvent, event, nil) == 0 else { return nil }
            }
            return (connection, unsafeBitCast(request, to: Request.self))
        }()

        static var ready: Bool { calls != nil }

        static func watch(_ ids: [UInt32]) {
            guard let calls else { return }
            _ = calls.request(calls.connection, ids, Int32(ids.count))
        }
    }
}

private nonisolated func spotlightEvent(_ event: UInt32, _ data: UnsafeMutableRawPointer?, _ length: Int, _ context: UnsafeMutableRawPointer?, _ connection: Int32) {
    // The window's number comes alone (4 bytes); "created" puts the Space before it, and it isn't needed there.
    let window = length >= 4 ? data?.loadUnaligned(as: UInt32.self) ?? 0 : 0
    DispatchQueue.main.async { MainActor.assumeIsolated { SpotlightWatch.shared.heard(event, window) } }
}
