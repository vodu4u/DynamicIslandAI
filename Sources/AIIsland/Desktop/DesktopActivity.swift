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
        var latestInfo: [String: (title: String?, bridge: String?)] = [:]
        var nowWaiting: [WaitingChat] = []
        var nowChats: [String: ChatElsewhere] = [:]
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
            nowChats[sid] = ChatElsewhere(status: latest[sid]!, bridge: obj["bridgeSessionId"] as? String, host: obj["hostSessionId"] as? String)
            latestInfo[sid] = ((obj["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }, obj["bridgeSessionId"] as? String)
            if latest[sid] == "waiting" {
                nowWaiting.append(WaitingChat(id: sid, title: latestInfo[sid]?.title, bridgeSessionID: latestInfo[sid]?.bridge,
                                              reason: obj["waitingFor"] as? String))
            }
            files.append(file)
            pids.insert(Int32(pid))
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
