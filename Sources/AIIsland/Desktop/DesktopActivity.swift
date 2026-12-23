import Darwin
import Foundation
import Observation

/// What the collapsed island shows.
struct IslandIndicator: Equatable {
    /// `attention`: something waits for the user's decision.
    enum Kind: Equatable { case none, running, completed, attention }
    var kind: Kind = .none
    var activeCount = 0
    /// Which web tab the status is about (nil = Claude Desktop) — decides the icon in the notch.
    var source: String?
    /// The chat that finished (shown next to the check mark).
    var title: String?
    /// Where opening the island takes you.
    var target: IslandTarget?
    /// Just finished: shown for a moment over the bars.
    var flash = false
}

/// A specific chat to jump to.
enum IslandTarget: Equatable {
    /// A Claude Desktop chat; with Remote Control on it has a claude.ai/code page.
    case claude(bridgeSessionID: String?)
    case codex(threadID: String)
    /// A Claude Code chat run by AI Island itself (the Claude tab's own chat screen).
    case claudeCode(threadID: String)
    case tab(String)
}

extension Notification.Name {
    /// The status hooks were turned on or off in Settings.
    static let aiislandClaudeHooksChanged = Notification.Name("aiislandClaudeHooksChanged")
}

struct WaitingChat: Equatable, Identifiable {
    var id: String
    var title: String?
    var bridgeSessionID: String?
    /// "permission prompt" or "input needed", as Claude Code writes it.
    var reason: String?
}

/// Live state of Claude Desktop chats, read (never written) from Claude Code's session registry
/// (~/.claude/sessions/<pid>.json: status "busy"/"waiting"/"idle"…). Event-driven: watches the folder, each
/// registry file and each owning process — no polling.
@Observable
final class DesktopActivity {
    private(set) var busyCount = 0
    private(set) var hasUnseenCompletion = false
    /// Chats waiting for the user: a permission prompt or a question.
    private(set) var waiting: [WaitingChat] = []
    /// The chat that finished last.
    private(set) var lastCompleted: (title: String?, bridgeSessionID: String?)?
    /// A chat finished (title, Remote Control session id).
    @ObservationIgnored var onCompleted: ((String?, String?) -> Void)?

    /// A chat started waiting for the user.
    @ObservationIgnored var onWaiting: ((WaitingChat) -> Void)?

    /// Every live chat's status, by session id ("busy", "waiting", "idle"…), whenever it changes.
    @ObservationIgnored var onStatuses: (([String: ChatElsewhere]) -> Void)?
    @ObservationIgnored private var chats: [String: ChatElsewhere] = [:]

    var indicator: IslandIndicator {
        if let chat = waiting.first {
            return IslandIndicator(kind: .attention, title: chat.title, target: .claude(bridgeSessionID: chat.bridgeSessionID))
        }
        if busyCount > 0 { return IslandIndicator(kind: .running, activeCount: busyCount) }
        if hasUnseenCompletion {
            return IslandIndicator(kind: .completed, title: lastCompleted?.title,
                                   target: .claude(bridgeSessionID: lastCompleted?.bridgeSessionID))
        }
        return IslandIndicator()
    }

    @ObservationIgnored private var statuses: [String: String] = [:] // session id → status
    @ObservationIgnored private var info: [String: (title: String?, bridge: String?)] = [:]
    @ObservationIgnored private var dirSource: DispatchSourceFileSystemObject?
    @ObservationIgnored private var fileSources: [URL: DispatchSourceFileSystemObject] = [:]
    @ObservationIgnored private var processSources: [Int32: DispatchSourceProcess] = [:]
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    /// Status as Claude Code's hooks report it (when turned on in Settings): session id → latest.
    @ObservationIgnored private var hookState: [String: (status: String, reason: String?, time: Date)] = [:]
    @ObservationIgnored private var hooksOn = false
    @ObservationIgnored private var hookOffset: UInt64 = 0
    @ObservationIgnored private var hookSource: DispatchSourceFileSystemObject?

    private var registry: URL {
        let home = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
        return home.appendingPathComponent("sessions")
    }

    func start() {
        setHooks(ClaudeHooks.isInstalled)
        NotificationCenter.default.addObserver(forName: .aiislandClaudeHooksChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setHooks(ClaudeHooks.isInstalled) }
        }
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

    /// A process AI Island started itself (its chats in the Claude tab).
    private static func isOurs(_ pid: pid_t) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
        return pid_t(info.pbi_ppid) == getpid()
    }

    private func refresh() {
        var latest: [String: String] = [:]
        var latestInfo: [String: (title: String?, bridge: String?)] = [:]
        var nowWaiting: [WaitingChat] = []
        var nowChats: [String: ChatElsewhere] = [:]
        var files: [URL] = []
        var pids = Set<Int32>()
        var reasons: [String: String] = [:]
        var statusTime: [String: Date] = [:]
        // Names, Remote Control ids and live processes come from Claude Code's session list.
        for file in (try? FileManager.default.contentsOfDirectory(at: registry, includingPropertiesForKeys: nil)) ?? []
        where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let sid = obj["sessionId"] as? String, let pid = obj["pid"] as? Int,
                  (obj["kind"] as? String ?? "interactive") == "interactive",
                  kill(pid_t(pid), 0) == 0,
                  !Self.isOurs(pid_t(pid)) else { continue } // AI Island's own chats report here directly
            latest[sid] = obj["status"] as? String ?? "idle"
            if let ms = obj["statusUpdatedAt"] as? Double { statusTime[sid] = Date(timeIntervalSince1970: ms / 1000) }
            nowChats[sid] = ChatElsewhere(status: latest[sid]!, bridge: obj["bridgeSessionId"] as? String, host: obj["hostSessionId"] as? String)
            latestInfo[sid] = ((obj["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }, obj["bridgeSessionId"] as? String)
            reasons[sid] = obj["waitingFor"] as? String
            files.append(file)
            pids.insert(Int32(pid))
        }
        // The status itself, from the hooks when they're on: Claude Code reports it officially.
        if hooksOn {
            let recent = Date().addingTimeInterval(-6 * 3600)
            for (sid, hook) in hookState {
                if nowChats[sid] != nil {
                    // Only what's newer than the list's own status: a hook from before the process was
                    // restarted (the Claude app quit mid-turn, no Stop came) would keep it "busy" for good.
                    if let listed = statusTime[sid], hook.time < listed.addingTimeInterval(-1) { continue }
                    latest[sid] = hook.status
                    nowChats[sid]?.status = hook.status
                } else if hook.status != "idle", hook.time > recent { // not in the list (yet): still shown, unnamed
                    latest[sid] = hook.status
                    nowChats[sid] = ChatElsewhere(status: hook.status, bridge: nil, host: nil)
                }
                if hook.status == "waiting" { reasons[sid] = hook.reason }
            }
        }
        for (sid, status) in latest where status == "waiting" {
            nowWaiting.append(WaitingChat(id: sid, title: latestInfo[sid]?.title, bridgeSessionID: latestInfo[sid]?.bridge, reason: reasons[sid]))
        }
        // A chat whose turn was running and isn't any more (finished, or its process went away) = completed.
        // Waiting for the user is still mid-turn.
        let midTurn: Set<String?> = ["busy", "waiting"]
        if let done = statuses.first(where: { sid, status in midTurn.contains(status) && !midTurn.contains(latest[sid]) })?.key {
            let i = latestInfo[done] ?? info[done]
            lastCompleted = (i?.title, i?.bridge)
            hasUnseenCompletion = true
            onCompleted?(i?.title, i?.bridge)
        }
        nowWaiting.sort { $0.id < $1.id }
        let before = Set(waiting.map(\.id))
        if nowWaiting != waiting { waiting = nowWaiting }
        for chat in nowWaiting where !before.contains(chat.id) { onWaiting?(chat) }
        if nowChats != chats { chats = nowChats; onStatuses?(nowChats) }
        statuses = latest
        info.merge(latestInfo) { $1 }
        let busy = latest.values.filter { $0 == "busy" }.count
        if busy != busyCount { busyCount = busy }
        watch(files: files, pids: pids)
    }

    // MARK: - Hooks

    /// Turns the hooks' events on or off as the status source (Settings).
    func setHooks(_ on: Bool) {
        hooksOn = on
        hookSource?.cancel()
        hookSource = nil
        hookState = [:]
        hookOffset = 0
        guard on else { scheduleRefresh(); return }
        let fm = FileManager.default
        let log = ClaudeHooks.logFile
        try? fm.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: log.path) { fm.createFile(atPath: log.path, contents: nil) }
        // Old events don't matter much: past half a megabyte, keep only the last ones.
        if let size = (try? fm.attributesOfItem(atPath: log.path))?[.size] as? UInt64, size > 512_000,
           let text = try? String(contentsOf: log, encoding: .utf8) {
            try? (text.split(separator: "\n").suffix(300).joined(separator: "\n") + "\n").write(to: log, atomically: true, encoding: .utf8)
        }
        readHooks()
        let fd = open(log.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if source.data.contains(.rename) || source.data.contains(.delete) { self.setHooks(true) } else { self.readHooks() }
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        hookSource = source
    }

    /// Reads the events written since last time.
    private func readHooks() {
        guard let handle = try? FileHandle(forReadingFrom: ClaudeHooks.logFile) else { return }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        if end < hookOffset { hookOffset = 0 } // cut short: start over
        try? handle.seek(toOffset: hookOffset)
        guard let data = try? handle.readToEnd(), !data.isEmpty, let text = String(data: data, encoding: .utf8),
              let lastBreak = text.lastIndex(of: "\n") else { return }
        let complete = text[...lastBreak] // a line still being written waits for next time
        hookOffset += UInt64(complete.utf8.count)
        for line in complete.split(separator: "\n") {
            guard let event = ClaudeHooks.parse(line) else { continue }
            let old = hookState[event.session]?.status
            if let status = ClaudeHooks.status(after: event, from: old) {
                hookState[event.session] = (status, event.name == "Notification" ? ClaudeHooks.reason(event) : hookState[event.session]?.reason, event.time)
            } else {
                hookState[event.session] = nil
            }
        }
        scheduleRefresh()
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
