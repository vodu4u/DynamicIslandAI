import Foundation
import Observation

/// What the collapsed island shows.
struct IslandIndicator: Equatable {
    enum Kind: Equatable { case none, running, completed }
    var kind: Kind = .none
    var activeCount = 0
}

/// Live state of Claude Desktop chats, read (never written) from Claude Code's session registry
/// (~/.claude/sessions/<pid>.json: status "busy"/"idle"). Event-driven: watches the folder, each
/// registry file and each owning process — no polling.
@Observable
final class DesktopActivity {
    private(set) var busyCount = 0
    private(set) var hasUnseenCompletion = false

    var indicator: IslandIndicator {
        if busyCount > 0 { return IslandIndicator(kind: .running, activeCount: busyCount) }
        if hasUnseenCompletion { return IslandIndicator(kind: .completed) }
        return IslandIndicator()
    }

    @ObservationIgnored private var statuses: [String: String] = [:] // session id → status
    @ObservationIgnored private var dirSource: DispatchSourceFileSystemObject?
    @ObservationIgnored private var fileSources: [URL: DispatchSourceFileSystemObject] = [:]
    @ObservationIgnored private var processSources: [Int32: DispatchSourceProcess] = [:]
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    private var registry: URL {
        let home = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
        return home.appendingPathComponent("sessions")
    }

    func start() {
        refresh()
        let fd = open(registry.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.scheduleRefresh() } }
        source.setCancelHandler { close(fd) }
        source.resume()
        dirSource = source
    }

    /// The island was opened: a finished chat has now been seen.
    func markSeen() {
        if hasUnseenCompletion { hasUnseenCompletion = false }
    }

    private func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250)) // registry files are written in bursts
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    private func refresh() {
        var latest: [String: String] = [:]
        var files: [URL] = []
        var pids = Set<Int32>()
        for file in (try? FileManager.default.contentsOfDirectory(at: registry, includingPropertiesForKeys: nil)) ?? []
        where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let sid = obj["sessionId"] as? String, let pid = obj["pid"] as? Int,
                  (obj["kind"] as? String ?? "interactive") == "interactive",
                  kill(pid_t(pid), 0) == 0 else { continue }
            latest[sid] = obj["status"] as? String ?? "idle"
            files.append(file)
            pids.insert(Int32(pid))
        }
        // A chat that was busy and isn't any more (finished, or its process went away) = completed.
        if statuses.contains(where: { sid, status in status == "busy" && latest[sid] != "busy" }) {
            hasUnseenCompletion = true
        }
        statuses = latest
        let busy = latest.values.filter { $0 == "busy" }.count
        if busy != busyCount { busyCount = busy }
        watch(files: files, pids: pids)
    }

    /// Status changes are written inside each registry file; process exits can leave a stale file.
    private func watch(files: [URL], pids: Set<Int32>) {
        let wanted = Set(files)
        for (url, source) in fileSources where !wanted.contains(url) { source.cancel(); fileSources[url] = nil }
        for url in wanted where fileSources[url] == nil {
            let fd = open(url.path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .rename, .delete],
                                                                   queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    self?.fileSources.removeValue(forKey: url)?.cancel() // re-attached on refresh
                    self?.scheduleRefresh()
                }
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            fileSources[url] = source
        }
        for (pid, source) in processSources where !pids.contains(pid) { source.cancel(); processSources[pid] = nil }
        for pid in pids where processSources[pid] == nil {
            let source = DispatchSource.makeProcessSource(identifier: pid_t(pid), eventMask: .exit, queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.scheduleRefresh() } }
            source.resume()
            processSources[pid] = source
        }
    }
}
