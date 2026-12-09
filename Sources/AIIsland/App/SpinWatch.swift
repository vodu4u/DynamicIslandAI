import AppKit
import Darwin

extension Notification.Name {
    /// The main thread has been busy for seconds on end: views that can loop (the chat's message list) rebuild.
    static let aiislandSpinning = Notification.Name("aiislandSpinning")
}

/// Notices when the main thread stays fully busy (SwiftUI re-laying out a list over and over froze the app
/// twice in Dec 2026, and it couldn't be reproduced). It tells the views so they can break the loop, and
/// keeps a `sample` of the first one under ~/Library/Logs/AI Island for finding the cause.
nonisolated final class SpinWatch: @unchecked Sendable {
    static let shared = SpinWatch()
    private var main: thread_act_t = 0
    private var started = false
    /// Seconds of full use in a row before speaking up.
    var patience = 3

    /// Call on the main thread.
    func start() {
        guard !started else { return }
        started = true
        main = mach_thread_self()
        let thread = Thread { [self] in watch() }
        thread.qualityOfService = .utility
        thread.name = "AI Island spin watch"
        thread.start()
    }

    private func cpuSeconds() -> Double? {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(main, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
        }
        guard result == KERN_SUCCESS else { return nil }
        return Double(info.user_time.seconds + info.system_time.seconds)
            + Double(info.user_time.microseconds + info.system_time.microseconds) / 1_000_000
    }

    private func watch() {
        var last = cpuSeconds() ?? 0
        var busy = 0
        var sampled = false
        while true {
            Thread.sleep(forTimeInterval: 1)
            guard let now = cpuSeconds() else { continue }
            let used = now - last
            last = now
            busy = used > 0.9 ? busy + 1 : 0
            guard busy >= patience else { continue }
            busy = 0
            DispatchQueue.main.async { NotificationCenter.default.post(name: .aiislandSpinning, object: nil) }
            if !sampled { sampled = true; record() }
        }
    }

    static var logs: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/AI Island") }

    /// A line in ~/Library/Logs/AI Island/spin.log.
    static func note(_ line: String) {
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let url = logs.appendingPathComponent("spin.log")
        let text = "\(ISO8601DateFormatter().string(from: Date())) \(line)\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
        else { try? text.write(to: url, atomically: true, encoding: .utf8) }
    }

    /// A 2-second `sample` of the app, once per run: enough to see what kept it busy.
    private func record() {
        let dir = Self.logs
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Self.note("main thread busy for \(patience)s; sample in spin-….txt")
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let file = dir.appendingPathComponent("spin-\(stamp).txt")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        p.arguments = [String(getpid()), "2", "-file", file.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }
}
