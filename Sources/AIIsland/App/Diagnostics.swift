import WebKit
import AppKit
import SwiftUI

/// Headless self-check, run against the built app:
///   "AI Island.app/Contents/MacOS/AIIsland" --diag-activity
/// Loads a test page whose "Stop" button appears and disappears, like a reply being generated,
/// and prints the busy/idle states the island sees.
enum Diagnostics {
    static func runIfRequested() -> Bool {
        if let i = CommandLine.arguments.firstIndex(of: "--diag-codex"), i + 1 < CommandLine.arguments.count {
            let prompt = i + 2 < CommandLine.arguments.count ? CommandLine.arguments[i + 2] : "Reply with exactly: pong"
            Task { await codex(folder: CommandLine.arguments[i + 1], prompt: prompt); exit(0) }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-claude-code"), i + 1 < CommandLine.arguments.count {
            let prompts = Array(CommandLine.arguments[(i + 2)...])
            Task { await claudeCode(folder: CommandLine.arguments[i + 1], prompts: prompts.isEmpty ? ["Reply with exactly: pong"] : prompts); exit(0) }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-browser-signin"), i + 1 < CommandLine.arguments.count {
            // Which browser profiles hold a sign-in (no key, no cookie values), and the banner, drawn to a picture.
            setvbuf(stdout, nil, _IOLBF, 0)
            let out = CommandLine.arguments[i + 1]
            Task {
                for service in SessionImport.Service.known {
                    let host = service.host
                    let found = await Task.detached { BrowserSignIn.sources(for: host) }.value
                    print("\(host):", found.isEmpty ? "none" : found.map { "\($0.title) (\($0.cookies) cookies)" }.joined(separator: ", "))
                }
                // A Firefox profile made up here: read and turned into cookies without any key.
                let fake = FileManager.default.temporaryDirectory.appendingPathComponent("diag-firefox-\(UUID().uuidString)")
                try? FileManager.default.createDirectory(at: fake, withIntermediateDirectories: true)
                let make = Process()
                make.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
                let future = Int(Date().timeIntervalSince1970) + 86400, past = Int(Date().timeIntervalSince1970) - 86400
                make.arguments = [fake.appendingPathComponent("cookies.sqlite").path, """
                CREATE TABLE moz_cookies (id INTEGER PRIMARY KEY, originAttributes TEXT, name TEXT, value TEXT, host TEXT, path TEXT, expiry INTEGER,
                  lastAccessed INTEGER, creationTime INTEGER, isSecure INTEGER, isHttpOnly INTEGER, inBrowserElement INTEGER, sameSite INTEGER);
                INSERT INTO moz_cookies (name, value, host, path, expiry, lastAccessed, isSecure, isHttpOnly, sameSite) VALUES
                  ('session', 'abc', '.example.com', '/', \(future), 1, 1, 1, 1),
                  ('ms', 'def', 'app.example.com', '/', \(future * 1000), 1, 1, 0, 0),
                  ('old', 'x', '.example.com', '/', \(past), 1, 1, 0, 0),
                  ('other', 'y', '.notexample.org', '/', \(future), 1, 1, 0, 0);
                """]
                try? make.run(); make.waitUntilExit()
                let firefox = BrowserSignIn.browsers.first { $0.name == "Firefox" }!
                let source = BrowserSignIn.Source(browser: firefox, profileFolder: fake, profileName: "diag", cookies: 0, lastUsed: Date())
                let got = (try? BrowserSignIn.cookies(from: source, host: "example.com")) ?? []
                let names = got.map(\.name).sorted()
                print("firefox profile: \(names) httpOnly session \(got.first { $0.name == "session" }?.isHTTPOnly == true) →",
                      names == ["ms", "session"] ? "pass" : "FAIL")
                try? FileManager.default.removeItem(at: fake)
                let pasted = SessionImport.cookies(from: "cookie: a=1; __Host-b=2", for: SessionImport.Service(host: "https://www.Example.com/login"))
                print("pasted for any site: \(pasted.map { "\($0.name)@\($0.domain)" }) →",
                      pasted.map(\.domain) == [".example.com", "example.com"] ? "pass" : "FAIL")
                for (u, want) in [("https://claude.ai/login", true), ("https://claude.ai/code", false), ("https://auth.openai.com/log-in", true),
                                  ("https://chatgpt.com/", false), ("https://accounts.google.com/v3/signin", true)] {
                    let got = SessionImport.isSignInPage(URL(string: u))
                    print("sign-in page \(u): \(got)", got == want ? "" : "← FAIL")
                }
                let host = NSHostingView(rootView: BrowserSignInBanner(service: .chatGPT).padding(20).frame(width: 700)
                    .background(Color.black).environment(\.colorScheme, .dark))
                let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 700, height: 110), styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: .darkAqua)
                window.contentView = host
                window.orderFrontRegardless()
                try? await Task.sleep(for: .seconds(0.8))
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                }
                exit(0)
            }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-newtab-switch"), i + 1 < CommandLine.arguments.count {
            // Flips AI agent → Web page and grabs frames while it moves: the frames must differ (an animation),
            // not jump from the first look straight to the last.
            setvbuf(stdout, nil, _IOLBF, 0)
            let dir = CommandLine.arguments[i + 1]
            Task {
                let saved = UserDefaults.standard.object(forKey: "newTabAgent")
                UserDefaults.standard.set(true, forKey: "newTabAgent")
                let size = NSSize(width: 700, height: 420)
                let host = NSHostingView(rootView: NewTabPage(settings: .shared, model: IslandViewModel())
                    .frame(width: size.width, height: size.height).environment(\.colorScheme, .dark))
                let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -3000, y: -3000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: .darkAqua)
                window.contentView = host
                window.orderFrontRegardless()
                try? await Task.sleep(for: .seconds(0.8))
                @MainActor func grab(_ n: Int) -> Data? {
                    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
                    host.cacheDisplay(in: host.bounds, to: rep)
                    let png = rep.representation(using: .png, properties: [:])
                    try? png?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("newtab-\(n).png"))
                    return png
                }
                var frames: [Data] = []
                if let f = grab(0) { frames.append(f) }
                NotificationCenter.default.post(name: .aiislandDiagNewTabSwitch, object: nil)
                for n in 1...8 {
                    try? await Task.sleep(for: .milliseconds(60))
                    if let f = grab(n) { frames.append(f) }
                }
                let distinct = Set(frames).count
                print("new tab switch: \(distinct) different frames of \(frames.count) →", distinct >= 4 ? "pass (animates)" : "FAIL (jumps)")
                if let saved { UserDefaults.standard.set(saved, forKey: "newTabAgent") } else { UserDefaults.standard.removeObject(forKey: "newTabAgent") }
                exit(0)
            }
            return true
        }
        if CommandLine.arguments.contains("--claude-hooks-install") { // what the Settings switch does
            do { try ClaudeHooks.install(); print("installed:", ClaudeHooks.isInstalled) } catch { print("failed:", error.localizedDescription) }
            exit(0)
        }
        if CommandLine.arguments.contains("--diag-claude-hooks") {
            // Run with CLAUDE_CONFIG_DIR set to a scratch folder: never touches the real ~/.claude.
            let folder = ClaudeHooks.configFolder
            guard folder.path.contains("diag") else { print("set CLAUDE_CONFIG_DIR to a scratch folder with 'diag' in its name"); exit(1) }
            var ok = true
            func check(_ name: String, _ pass: Bool) { print(name, pass ? "pass" : "FAIL"); ok = ok && pass }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let mine = #"{"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]},"permissions":{"allow":["Bash(ls:*)"]}}"#
            try? mine.write(to: ClaudeHooks.settingsFile, atomically: true, encoding: .utf8)
            check("not installed at first:", !ClaudeHooks.isInstalled)
            try? ClaudeHooks.install()
            try? ClaudeHooks.install() // twice: still one entry each
            let after = (try? JSONSerialization.jsonObject(with: Data(contentsOf: ClaudeHooks.settingsFile))) as? [String: Any] ?? [:]
            let hooks = after["hooks"] as? [String: Any] ?? [:]
            check("installed:", ClaudeHooks.isInstalled)
            check("other settings kept:", after["model"] as? String == "opus" && after["permissions"] != nil)
            check("their own Stop hook kept, ours once:", (hooks["Stop"] as? [Any])?.count == 2 && (hooks["UserPromptSubmit"] as? [Any])?.count == 1)
            check("backup made:", FileManager.default.fileExists(atPath: ClaudeHooks.settingsFile.path + ".aiisland-backup"))
            // The command itself, with a scratch HOME.
            let home = folder.appendingPathComponent("home")
            func runHook(_ json: String, own: Bool = false) {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/bin/sh")
                p.arguments = ["-c", ClaudeHooks.command]
                var env = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
                if own { env["AIISLAND_OWN"] = "1" }
                p.environment = env
                let pipe = Pipe()
                p.standardInput = pipe
                try? p.run()
                pipe.fileHandleForWriting.write(Data(json.utf8)); try? pipe.fileHandleForWriting.close()
                p.waitUntilExit()
            }
            runHook(#"{"session_id":"s1","hook_event_name":"UserPromptSubmit","prompt":"hi\\nthere"}"#)
            runHook(#"{"session_id":"s1","hook_event_name":"Notification","message":"Claude needs your permission to use Bash"}"#)
            runHook(#"{"session_id":"own","hook_event_name":"UserPromptSubmit"}"#, own: true)
            runHook("{\n \"session_id\": \"s1\",\n \"hook_event_name\": \"Stop\"\n}") // spread over lines
            let log = (try? String(contentsOf: home.appendingPathComponent("Library/Application Support/AI Island/claude-hooks.log"), encoding: .utf8)) ?? ""
            let events = log.split(separator: "\n").compactMap(ClaudeHooks.parse)
            check("events written, own chat skipped:", events.map(\.name) == ["UserPromptSubmit", "Notification", "Stop"])
            var status: String?
            var trail: [String] = []
            for e in events { status = ClaudeHooks.status(after: e, from: status); trail.append(status ?? "gone") }
            check("status busy → waiting → idle: \(trail)", trail == ["busy", "waiting", "idle"])
            check("question reason:", events.count > 1 && ClaudeHooks.reason(events[1]) == "permission")
            let reminder = ClaudeHooks.Event(time: Date(), session: "s1", name: "Notification", message: "Claude is waiting for your input")
            check("idle reminder stays idle:", ClaudeHooks.status(after: reminder, from: "idle") == "idle")
            try? ClaudeHooks.uninstall()
            let back = (try? JSONSerialization.jsonObject(with: Data(contentsOf: ClaudeHooks.settingsFile))) as? [String: Any] ?? [:]
            let left = back["hooks"] as? [String: Any] ?? [:]
            check("removed, theirs kept:", !ClaudeHooks.isInstalled && (left["Stop"] as? [Any])?.count == 1 && left["UserPromptSubmit"] == nil)
            try? "{ // comment\n}".write(to: ClaudeHooks.settingsFile, atomically: true, encoding: .utf8)
            var refused = false
            do { try ClaudeHooks.install() } catch { refused = true }
            check("file with comments left alone:", refused && (try? String(contentsOf: ClaudeHooks.settingsFile, encoding: .utf8)) == "{ // comment\n}")
            print(ok ? "claude hooks: all pass" : "claude hooks: FAIL")
            exit(ok ? 0 : 1)
        }
        if CommandLine.arguments.contains("--diag-spinwatch") {
            // A view that re-lays itself out forever: the watch must notice and the notice must get through.
            setvbuf(stdout, nil, _IOLBF, 0)
            SpinWatch.shared.start()
            // The main thread kept busy the way a layout loop keeps it: one heavy pass after another, each
            // queued by the last. The watch must notice, and its notice must get through between passes.
            @MainActor final class Flag { var stopped = false; var heard: Date?; var passes = 0 }
            let flag = Flag()
            let start = Date()
            NotificationCenter.default.addObserver(forName: .aiislandSpinning, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { flag.stopped = true; flag.heard = Date() }
            }
            @MainActor func pass() {
                guard !flag.stopped else { return }
                flag.passes += 1
                let until = Date().addingTimeInterval(0.03)
                var x = 1.0
                while Date() < until { x = sin(x) + 1 }
                DispatchQueue.main.async { pass() }
            }
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                pass()
                try? await Task.sleep(for: .seconds(10))
                print(flag.heard.map { String(format: "spinwatch: heard after %.1fs of %d busy passes, loop stopped → pass", $0.timeIntervalSince(start), flag.passes) } ?? "spinwatch: FAIL (never heard)")
                exit(0)
            }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-switch-time"), i + 1 < CommandLine.arguments.count {
            // "--diag-switch-time id1,id2,…": how long switching between these Claude chats keeps the main thread.
            setvbuf(stdout, nil, _IOLBF, 0)
            let ids = CommandLine.arguments[i + 1].split(separator: ",").map(String.init)
            Task {
                let store = ChatStore(backend: ClaudeBackend())
                await store.connect()
                for id in ids { await store.open(id) }
                let host = NSHostingView(rootView: ChatConversation(store: store, model: IslandViewModel())
                    .environment(\.chatAccent, store.info.accent).background(ChatTheme.background).environment(\.colorScheme, .dark))
                let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 900, height: 760), styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host
                window.orderFrontRegardless()
                try? await Task.sleep(for: .seconds(2))
                for round in 0..<(Int(ProcessInfo.processInfo.environment["ROUNDS"] ?? "3") ?? 3) {
                    for id in ids {
                        let t0 = CFAbsoluteTimeGetCurrent()
                        store.selectedID = id
                        host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
                        let t1 = CFAbsoluteTimeGetCurrent()
                        // What else lands in the next moments (deferred layout, scroll pinning).
                        let c0 = clock()
                        try? await Task.sleep(for: .milliseconds(600))
                        let cpu = Double(clock() - c0) / Double(CLOCKS_PER_SEC)
                        print(String(format: "round %d  %@  %4d entries  switch %6.1f ms  next 0.6s CPU %5.0f ms", round, String(id.prefix(8)),
                                     store.entries[id]?.count ?? 0, (t1 - t0) * 1000, cpu * 1000))
                    }
                }
                if let shot = ProcessInfo.processInfo.environment["SHOT"] {
                    for (n, width) in [900.0, 560.0].enumerated() {
                        window.setContentSize(NSSize(width: width, height: 760))
                        try? await Task.sleep(for: .seconds(4))
                        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                            host.cacheDisplay(in: host.bounds, to: rep)
                            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: shot + "-\(n).png"))
                        }
                    }
                }
                exit(0)
            }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-transcript-live"), i + 1 < CommandLine.arguments.count {
            // A real Claude chat in a live window, scrolled, resized and added to; after each step the app
            // must go quiet (it once spun forever re-laying out the messages).
            setvbuf(stdout, nil, _IOLBF, 0)
            let chatID = CommandLine.arguments[i + 1]
            Task {
                let store = ChatStore(backend: ClaudeBackend())
                await store.connect()
                await store.open(chatID)
                let size = NSSize(width: 820, height: 760)
                let host = NSHostingView(rootView: ChatConversation(store: store, model: IslandViewModel())
                    .environment(\.chatAccent, store.info.accent).background(ChatTheme.background).environment(\.colorScheme, .dark))
                let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -3000, y: -3000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host
                window.orderFrontRegardless()
                func scroller() -> NSScrollView? {
                    func find(_ v: NSView) -> NSScrollView? {
                        if let s = v as? NSScrollView, s.documentView != nil, (s.documentView?.frame.height ?? 0) > 1500 { return s }
                        for c in v.subviews { if let s = find(c) { return s } }
                        return nil
                    }
                    return find(host)
                }
                var failed = 0
                func quiet(_ step: String) async {
                    try? await Task.sleep(for: .seconds(1.5)) // settle
                    let t0 = clock()
                    try? await Task.sleep(for: .seconds(2))
                    let used = Double(clock() - t0) / Double(CLOCKS_PER_SEC)
                    if used > 0.5 { failed += 1 }
                    print(String(format: "%-34@ CPU over 2s idle: %.2fs %@", step as NSString, used, used > 0.5 ? "← SPINNING" : ""))
                }
                await quiet("opened (\(store.entries[chatID]?.count ?? 0) entries)")
                let pics = (try? FileManager.default.contentsOfDirectory(at: FileManager.default.temporaryDirectory, includingPropertiesForKeys: nil))?
                    .filter { ["png", "jpg"].contains($0.pathExtension.lowercased()) }.prefix(3) ?? []
                for (n, fraction) in [0.0, 0.5, 0.15, 1.0, 0.7, 1.0].enumerated() {
                    if let s = scroller(), let doc = s.documentView {
                        let y = max(0, (doc.frame.height - s.contentView.bounds.height) * fraction)
                        s.contentView.scroll(to: NSPoint(x: 0, y: doc.isFlipped ? y : doc.frame.height - s.contentView.bounds.height - y))
                        s.reflectScrolledClipView(s.contentView)
                    }
                    await quiet("scrolled to \(Int(fraction * 100))% (\(n))")
                }
                for width in [600.0, 1000.0, 820.0] {
                    window.setContentSize(NSSize(width: width, height: 760))
                    await quiet("width \(Int(width))")
                }
                store.upsert(chatID, ChatEntry(id: "diag-u", kind: .user, text: "with pictures", images: Array(pics), pending: true))
                await quiet("user row with \(pics.count) pictures")
                store.appendError(chatID, "Not sent: pictures can't go through Remote Control. Add them in the Claude app.")
                await quiet("error row")
                for k in 0..<5 { store.upsert(chatID, ChatEntry(id: "diag-a\(k)", kind: .agent, text: String(repeating: "Line of text that wraps. ", count: 20 * (k + 1)))) }
                await quiet("5 answers added")
                // Working in the Claude app: its steps arrive one by one into the "working" line.
                store.setElsewhere([chatID: ChatElsewhere(status: "busy", bridge: "diag")])
                await quiet("working elsewhere")
                for k in 0..<12 {
                    store.upsert(chatID, ChatEntry(id: "diag-s\(k)", kind: k % 3 == 0 ? .tool : .command, text: "", title: "Step \(k) " + String(repeating: "x", count: k * 9),
                                                   finished: false, images: k % 4 == 1 ? Array(pics) : []))
                    try? await Task.sleep(for: .milliseconds(150))
                    var done = store.entries[chatID]?.last { $0.id == "diag-s\(k)" }
                    done?.finished = true
                    if let done { store.upsert(chatID, done) }
                }
                await quiet("12 live steps")
                for (n, fraction) in [0.6, 1.0].enumerated() {
                    if let s = scroller(), let doc = s.documentView {
                        let y = max(0, (doc.frame.height - s.contentView.bounds.height) * fraction)
                        s.contentView.scroll(to: NSPoint(x: 0, y: doc.isFlipped ? y : doc.frame.height - s.contentView.bounds.height - y))
                        s.reflectScrolledClipView(s.contentView)
                    }
                    await quiet("working, scrolled \(Int(fraction * 100))% (\(n))")
                }
                store.setElsewhere([chatID: ChatElsewhere(status: "idle", bridge: "diag")])
                await quiet("finished elsewhere")
                print(failed == 0 ? "transcript-live: pass" : "transcript-live: FAIL (\(failed) spinning)")
                exit(0)
            }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-sidebar"), i + 1 < CommandLine.arguments.count {
            // The chat list of an engine ("claude"/"codex"), drawn off screen to a picture.
            let out = CommandLine.arguments[i + 1]
            let engine = i + 2 < CommandLine.arguments.count ? CommandLine.arguments[i + 2] : "claude"
            Task {
                let store = ChatStore(backend: engine == "codex" ? CodexBackend() as ChatBackend : ClaudeBackend())
                let activity = DesktopActivity() // chats working in the Claude app show as working here too
                if engine != "codex" { activity.onStatuses = { store.setElsewhere($0) }; activity.start() }
                await store.connect()
                if let id = ProcessInfo.processInfo.environment["AIISLAND_DIAG_CHAT"] { await store.open(id) }
                if ProcessInfo.processInfo.environment["AIISLAND_DIAG_SPENT"] != nil { // out of the 5 hours: the countdown shows
                    try? await Task.sleep(for: .seconds(2))
                    store.setLimits([ChatLimit(usedPercent: 100, windowMinutes: 300, resetsAt: Date().addingTimeInterval(2 * 3600 + 14 * 60 + 5)),
                                     ChatLimit(usedPercent: 64, windowMinutes: 10080, resetsAt: Date().addingTimeInterval(5 * 86400))], group: "claude", reached: true)
                }
                try? await Task.sleep(for: .milliseconds(500)) // the registry's statuses
                // "--diag-sidebar out.png claude chat": the open chat instead of the list.
                // "… claude full": the whole tab (list, pinned bar, chat) with the first chats pinned.
                let full = CommandLine.arguments.contains("full")
                let chat = CommandLine.arguments.contains("chat")
                let size = full ? NSSize(width: 1100, height: 1000) : chat ? NSSize(width: 820, height: 1100) : NSSize(width: 260, height: 760)
                let saved = store.pins.map(\.id)
                if full { for t in store.threads.prefix(2) { store.pin(t.id) } }
                if full, ProcessInfo.processInfo.environment["AIISLAND_DIAG_TABCOLOR"] != nil, store.threads.count > 1 { // coloured chat tabs
                    store.setColor(.purple, for: store.threads[0].id); store.setColor(.teal, for: store.threads[1].id)
                }
                if full, ProcessInfo.processInfo.environment["AIISLAND_DIAG_DRAG"] != nil { store.draggingChat = store.threads.last?.id } // the drop slot
                let view = full ? AnyView(ChatView(store: store, model: IslandViewModel()))
                    : chat ? AnyView(ChatConversation(store: store, model: IslandViewModel()))
                    : AnyView(ChatSidebar(store: store, model: IslandViewModel(), hide: {}))
                // AIISLAND_DIAG_THEME=light, AIISLAND_DIAG_SCALE=1.2: how it looks with other settings.
                let env = ProcessInfo.processInfo.environment
                let light = env["AIISLAND_DIAG_THEME"] == "light"
                let savedScale = AppSettings.shared.textScale, savedTheme = AppSettings.shared.theme
                if let theme = env["AIISLAND_DIAG_THEME"] { AppSettings.shared.theme = theme }
                if let scale = env["AIISLAND_DIAG_SCALE"].flatMap(Double.init) { AppSettings.shared.textScale = scale }
                let host = NSHostingView(rootView: view.environment(\.chatAccent, store.info.accent)
                    .frame(width: size.width, height: size.height).background(ChatTheme.background).environment(\.colorScheme, light ? .light : .dark))
                let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -3000, y: -3000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
                window.contentView = host
                window.orderFrontRegardless()
                try? await Task.sleep(for: .seconds(1.5))
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                }
                if full, ProcessInfo.processInfo.environment["AIISLAND_DIAG_DONE"] != nil, store.threads.count > 1 {
                    // The second chat finishes while the first is open: frames of its tab and row lighting up.
                    let other = store.threads.first { $0.id != store.selectedID }!.id
                    // Off screen the window stops redrawing after a moment: on screen (bottom-left) while it plays.
                    window.setFrameOrigin(NSPoint(x: 0, y: 0))
                    window.level = .floating
                    try? await Task.sleep(for: .milliseconds(300))
                    store.markDone(other)
                    var frames: [Data] = []
                    for (n, ms) in [0, 120, 300, 550, 800, 1100, 1500, 2300].enumerated() {
                        try? await Task.sleep(for: .milliseconds(n == 0 ? 30 : ms - [0, 120, 300, 550, 800, 1100, 1500, 2300][n - 1]))
                        // Through the window server: it shows what's really on screen, animations included.
                        let file = out.replacingOccurrences(of: ".png", with: "-done\(n).png")
                        let shot = Process()
                        shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                        shot.arguments = ["-x", "-o", "-l", String(host.window?.windowNumber ?? 0), file]
                        try? shot.run(); shot.waitUntilExit()
                        if let png = try? Data(contentsOf: URL(fileURLWithPath: file)) { frames.append(png) }
                    }
                    window.setFrameOrigin(NSPoint(x: -3000, y: -3000))
                    print("done glow: \(Set(frames).count) different frames of \(frames.count); still lit:", store.doneChats.contains(other))
                    store.selectedID = other
                    print("opened it, still lit:", store.doneChats.contains(other))
                }
                AppSettings.shared.textScale = savedScale
                AppSettings.shared.theme = savedTheme
                if full { for p in store.visiblePins where !saved.contains(p.id) { store.unpin(p.id) } }
                exit(0)
            }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-rc-js"), i + 2 < CommandLine.arguments.count {
            // "--diag-rc-js <bridge> <script.js> [picture…]": runs the script on a Remote Control page (for looking).
            setvbuf(stdout, nil, _IOLBF, 0)
            let bridge = CommandLine.arguments[i + 1]
            let js = (try? String(contentsOfFile: CommandLine.arguments[i + 2], encoding: .utf8)) ?? "return 'no script'"
            let pictures = CommandLine.arguments.dropFirst(i + 3).map { URL(fileURLWithPath: $0) }
            Task {
                do { print(try await RemoteControlSender.shared.probe(js, images: Array(pictures), bridge: bridge)) }
                catch { print("error:", error.localizedDescription) }
                exit(0)
            }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-rc-answer"), i + 2 < CommandLine.arguments.count {
            // "--diag-rc-answer <bridge> <answers.json>": answers the chat's open question through its Remote Control page.
            setvbuf(stdout, nil, _IOLBF, 0)
            let bridge = CommandLine.arguments[i + 1]
            let answers = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[i + 2])))) as? [[String: Any]] ?? []
            Task {
                do { try await RemoteControlSender.shared.answer(answers, bridge: bridge); print("answered") }
                catch { print("error:", error.localizedDescription) }
                exit(0)
            }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-rc-dry"), i + 1 < CommandLine.arguments.count {
            // Types into a Remote Control page and clears it again (sends nothing).
            setvbuf(stdout, nil, _IOLBF, 0)
            let bridge = CommandLine.arguments[i + 1]
            Task {
                // "--diag-rc-dry <bridge> picture.png": with a picture too.
                let pictures = CommandLine.arguments.dropFirst(i + 2).map { URL(fileURLWithPath: $0) }
                do { print(try await RemoteControlSender.shared.send("diag line 1\ndiag line 2", images: Array(pictures), bridge: bridge, dryRun: true)) }
                catch { print("error:", error.localizedDescription) }
                exit(0)
            }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-askcard"), i + 1 < CommandLine.arguments.count {
            // Claude's question card, rendered to a picture.
            var a = ChatApproval(requestID: "1", threadID: "t", kind: .question, title: "Claude asks", detail: "")
            a.fields = [ChatField(id: "q", title: "Где поставить большую скамейку в новом парке? (По краям уже стоят 5 маленьких скамеек, а середина парка пока пустая.)",
                                  kind: .choice, options: [
                                    .init(value: "A", label: "Новая в центре парка (Recommended)", detail: "Круглая деревянная скамейка с подсветкой в пустой середине парка; дорожки сходятся к ней, вечером она видна отовсюду."),
                                    .init(value: "B", label: "Существующие скамейки", detail: "Большую не строим: чиним те, что уже стоят по краям, и красим их в один цвет.")],
                                  allowsOther: true)]
            let view = ApprovalCard(approval: a, more: 0, model: IslandViewModel()) { _, _ in }
                .frame(width: 620).padding(20).background(Color(white: 0.11)).environment(\.colorScheme, .dark)
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(x: 0, y: 0, width: 660, height: host.fittingSize.height)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            Task {
                try? await Task.sleep(for: .seconds(0.6))
                host.layoutSubtreeIfNeeded()
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
                }
                exit(0)
            }
            return true
        }
        if CommandLine.arguments.contains("--diag-webmask") {
            // A page like ChatGPT's picture viewer (full-page backdrop blur over a moving picture), hosted plain,
            // under the island's mask, and under a rounded clip: CPU of WindowServer, this app and the page.
            setvbuf(stdout, nil, _IOLBF, 0)
            Task { await webMask(); exit(0) }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-rc-dom"), i + 1 < CommandLine.arguments.count {
            // Loads a Remote Control page off screen and describes its composer (reads only, sends nothing).
            setvbuf(stdout, nil, _IOLBF, 0)
            let url = URL(string: "https://claude.ai/code/" + CommandLine.arguments[i + 1])!
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .default()
            let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 900), configuration: config)
            let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 900, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = web
            window.orderFrontRegardless()
            web.load(URLRequest(url: url))
            Task {
                try? await Task.sleep(for: .seconds(12))
                let js = """
                (() => {
                  const d = (e) => e ? (e.tagName + ' ' + [...e.attributes].map(a => a.name + '=' + JSON.stringify(a.value.slice(0, 80))).join(' ')) : null;
                  const out = { url: location.href, title: document.title };
                  out.editors = [...document.querySelectorAll('[contenteditable="true"], textarea, input[type=text]')].map(d);
                  out.files = [...document.querySelectorAll('input[type=file]')].map(d);
                  out.buttons = [...document.querySelectorAll('button')].filter(b => b.getAttribute('aria-label') || b.dataset.testid)
                    .map(d).slice(-40);
                  return JSON.stringify(out, null, 1);
                })()
                """
                let result = try? await web.evaluateJavaScript(js)
                print(result as? String ?? "no result")
                exit(0)
            }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-follow"), i + 1 < CommandLine.arguments.count {
            // Opens a Claude Code chat and reports what's added to it while it runs elsewhere.
            setvbuf(stdout, nil, _IOLBF, 0)
            let id = CommandLine.arguments[i + 1]
            Task {
                let store = ChatStore(backend: ClaudeBackend())
                let activity = DesktopActivity()
                activity.onStatuses = { store.setElsewhere($0) }
                activity.start()
                await store.connect()
                await store.open(id)
                print("folder:", store.threads.first { $0.id == id }?.cwd ?? "-", "elsewhere:", store.elsewhere[id]?.status ?? "-",
                      "working:", store.isWorking(id))
                _ = await store.send("diag: must not be sent", images: [], to: id)
                print("send guard:", store.entries[id]?.last.map { "\($0.kind) \($0.text)" } ?? "")
                print("opened:", store.entries[id]?.count ?? 0, "model:", store.modelID ?? "-", "mode:", store.permissionID,
                      "ccd steps:", (store.entries[id] ?? []).filter { $0.title.contains("ccd_") }.count)
                for _ in 0..<2 {
                    try? await Task.sleep(for: .seconds(5))
                    let list = store.entries[id] ?? []
                    print("entries:", list.count, "last:", list.last.map { "\($0.kind) \(($0.title.isEmpty ? $0.text : $0.title).prefix(70))" } ?? "")
                }
                exit(0)
            }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-sidescroll"), i + 1 < CommandLine.arguments.count {
            // A wide and a narrow table, wide code: the bar under them, dragged with real mouse events.
            setvbuf(stdout, nil, _IOLBF, 0)
            Task { await sideScroll(CommandLine.arguments[i + 1]); exit(0) }
            return true
        }
        if CommandLine.arguments.contains("--diag-web-files") {
            setvbuf(stdout, nil, _IOLBF, 0)
            Task { await webFiles(); exit(0) }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-history") {
            // How much of each chat shows (no text printed): the given sessions, or every chat file.
            let picked = Array(CommandLine.arguments[(i + 1)...])
            let files = picked.isEmpty ? ClaudeHistory.threads(limit: 60).map(\.id) : picked
            for id in files {
                guard let url = ClaudeHistory.file(for: id) else { continue }
                let start = Date(), e = ClaudeHistory.load(url).mapper.entries
                print(id.prefix(8), "entries", e.count, "yours", e.filter { $0.kind == .user }.count, "from", e.first?.date?.formatted(.iso8601) ?? "-",
                      String(format: "%.2f s", Date().timeIntervalSince(start)))
            }
            exit(0)
        }
        if CommandLine.arguments.contains("--diag-tab-click") {
            setvbuf(stdout, nil, _IOLBF, 0)
            Task { await tabClick(); exit(0) }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-link-tabs"), i + 1 < CommandLine.arguments.count {
            setvbuf(stdout, nil, _IOLBF, 0)
            Task { await linkTabs(CommandLine.arguments[i + 1]); exit(0) }
            return true
        }
        if CommandLine.arguments.contains("--diag-models") {
            // Which Claude Code is used, its models as the menu shows them, and which one older chats get.
            Task {
                print("engine:", ClaudeProcess.executable() ?? "none")
                let store = ChatStore(backend: ClaudeBackend())
                await store.connect()
                print("menu:", store.models.filter { !$0.older }.map(\.name).joined(separator: ", "))
                print("more:", store.models.filter(\.older).map(\.name).joined(separator: ", "))
                print("default:", store.models.first(where: \.isDefault)?.name ?? "none", "| shown now:", store.currentModel?.name ?? "none")
                // An older chat goes on in its model; a new one starts with the one picked in the menu.
                if let newest = store.models.first(where: \.isDefault), let old = store.models.first(where: \.older) {
                    let saved = ["claudeModel", "claudePickedModel", "claudeLastChat"].map { ($0, UserDefaults.standard.object(forKey: $0)) }
                    store.simulateChats(["old", "new"])
                    store.pickModel(newest)
                    store.selectedID = "old"
                    store.setChatModel("old", old.id)
                    let a = store.modelID == old.id
                    store.selectedID = nil
                    let b = store.modelID == newest.id
                    store.selectedID = "new"
                    let c = store.modelID == newest.id
                    store.selectedID = "old"
                    print("old chat keeps its model, new ones get the picked one →", a && b && c && store.modelID == old.id ? "pass" : "FAIL")
                    for (key, value) in saved { UserDefaults.standard.set(value, forKey: key) }
                }
                for m in ["claude-opus-5-6", "claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-4-5-20251001", "claude-opus-5", "claude-opus-4-1", "claude-fable-5-2"] {
                    print("  chat on", m, "→", ClaudeBackend.match(m, in: store.models)?.name ?? "none")
                }
                exit(0)
            }
            return true
        }
        if CommandLine.arguments.contains("--diag-heights") {
            // Answers written into a chat, also behind another tab and at changing widths: does each text have the room it needs?
            setvbuf(stdout, nil, _IOLBF, 0)
            Task { await heights(); exit(0) }
            return true
        }
        if CommandLine.arguments.contains("--diag-behind") {
            // A web tab on screen, a long Claude chat writing behind it: what that costs the main thread (off screen).
            setvbuf(stdout, nil, _IOLBF, 0)
            Task { await behind(); exit(0) }
            return true
        }
        if CommandLine.arguments.contains("--diag-open-fps") {
            // Opens and closes a real island a few times and reports the frames its window got.
            setvbuf(stdout, nil, _IOLBF, 0)
            Task {
                let settings = AppSettings.shared
                let web = WebActivity()
                RemoteWebViewPool.shared.activity = web
                let claude = ChatStore(backend: ClaudeBackend()), codex = ChatStore(backend: CodexBackend())
                let island = IslandController(activity: DesktopActivity(), web: web, codex: codex, claude: claude, settings: settings)
                island.start()
                await claude.connect()
                if let first = claude.threads.first?.id { await claude.open(first) }
                try? await Task.sleep(for: .seconds(2))
                final class Ticks: NSObject {
                    var times: [CFTimeInterval] = []
                    @objc func tick(_ link: CADisplayLink) { times.append(link.timestamp) }
                }
                let ticks = Ticks()
                guard let view = island.panel.contentView else { exit(1) }
                let link = view.displayLink(target: ticks, selector: #selector(Ticks.tick(_:)))
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
                link.add(to: .main, forMode: .common)
                func report(_ what: String) {
                    let gaps = zip(ticks.times.dropFirst(), ticks.times).map { ($0 - $1) * 1000 }.sorted()
                    guard !gaps.isEmpty else { print(what, "no frames"); return }
                    let fps = Double(gaps.count) / (ticks.times.last! - ticks.times.first!)
                    print(String(format: "%-6@ frames %3d  ~%3.0f fps  median %5.1f ms  worst %5.1f ms  over 20 ms: %d", what as NSString,
                                 gaps.count, fps, gaps[gaps.count / 2], gaps.last!, gaps.filter { $0 > 20 }.count))
                }
                for _ in 0..<(Int(ProcessInfo.processInfo.environment["ROUNDS"] ?? "4") ?? 4) {
                    ticks.times = []
                    LayoutTimer.since = CFAbsoluteTimeGetCurrent()
                    print("open…")
                    island.expand(focusComposer: false)
                    for ms in [30, 60, 120] {
                        try? await Task.sleep(for: .milliseconds(ms == 30 ? 30 : ms / 2))
                        if let l = island.panel.contentView?.subviews.first?.layer, let p = l.presentation() {
                            print(String(format: "  +%d ms: window %.0fx%.0f, picture x %.1f…%.1f y %.1f…%.1f, opacity %.2f, flipped %@", ms,
                                         l.bounds.width, l.bounds.height, p.frame.minX, p.frame.maxX, p.frame.minY, p.frame.maxY, p.opacity,
                                         l.isGeometryFlipped ? "yes" : "no"))
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(410))
                    report("open")
                    try? await Task.sleep(for: .milliseconds(400))
                    ticks.times = []
                    LayoutTimer.since = CFAbsoluteTimeGetCurrent()
                    print("close…")
                    island.collapse()
                    try? await Task.sleep(for: .milliseconds(450))
                    report("close")
                    try? await Task.sleep(for: .milliseconds(500))
                }
                island.expand(focusComposer: false)
                try? await Task.sleep(for: .seconds(1.5))
                if CommandLine.arguments.contains("--full-size") {
                    // Double-click on an edge: to full size and back.
                    let was = settings.panelFullSize
                    island.expand(focusComposer: false)
                    island.model.isPinned = true
                    try? await Task.sleep(for: .seconds(1))
                    for _ in 0..<4 {
                        ticks.times = []
                        LayoutTimer.since = CFAbsoluteTimeGetCurrent()
                        island.toggleFullSize()
                        island.model.isPinned = true
                        print(String(format: "full size %@: main thread %.0f ms", settings.panelFullSize ? "on" : "off", (CFAbsoluteTimeGetCurrent() - LayoutTimer.since) * 1000))
                        for _ in 0..<8 {
                            if let l = island.panel.contentView?.subviews.first?.layer, let p = l.presentation() {
                                print(String(format: "  +%3.0f ms: window %.0fx%.0f, scale %.2f × %.2f, top %.1f", (CFAbsoluteTimeGetCurrent() - LayoutTimer.since) * 1000,
                                             island.panel.frame.width, island.panel.frame.height, p.transform.m11, p.transform.m22, island.panel.frame.height - p.frame.maxY))
                            }
                            try? await Task.sleep(for: .milliseconds(50))
                        }
                        report("zoom")
                        try? await Task.sleep(for: .seconds(1))
                        print("  settled: window \(island.panel.frame.size), problem:", island.inconsistency(settled: true) ?? "none")
                    }
                    settings.panelFullSize = was
                    exit(0)
                }
                if CommandLine.arguments.contains("--notes") {
                    // Notes opening and closing beside the chat: where the chat and the notes are on every frame.
                    guard ProcessInfo.processInfo.environment["AIISLAND_NOTES_DIR"] != nil else { print("set AIISLAND_NOTES_DIR"); exit(1) }
                    let d = UserDefaults.standard
                    print("panel \(island.panel.frame.size), chat tab native: \(settings.selectedTab.isNative)")
                    d.set(false, forKey: "notesOpen")
                    island.model.isPinned = true
                    island.expand(focusComposer: false)
                    try? await Task.sleep(for: .seconds(1.5))
                    func all<T: NSView>(_ v: NSView, _ type: T.Type) -> [T] { ((v as? T).map { [$0] } ?? []) + v.subviews.flatMap { all($0, type) } }
                    func x(_ v: NSView?) -> Int { // as seen on screen, with what Core Animation is moving
                        guard let v else { return -1 }
                        var at = v.convert(v.bounds, to: nil).minX, up: NSView? = v
                        while let u = up { if let l = u.layer?.presentation() { at += l.transform.m41 }; up = u.superview }
                        return Int(at.rounded())
                    }
                    for round in 0..<4 {
                        for open in [true, false] {
                            ticks.times = []
                            let start = CFAbsoluteTimeGetCurrent()
                            d.set(open, forKey: "notesOpen")
                            var line: [String] = []
                            while CFAbsoluteTimeGetCurrent() - start < 0.75 {
                                guard round == 1 else { try? await Task.sleep(for: .milliseconds(50)); continue } // looking costs frames: once only
                                let notes = all(view, NotesTextView.self).first
                                let box = all(view, ComposerScrollView.self).first { !($0.documentView is NotesTextView) && !$0.isHiddenOrHasHiddenAncestor }
                                line.append("\(Int((CFAbsoluteTimeGetCurrent() - start) * 1000)):\(x(box))/\(x(notes))")
                                try? await Task.sleep(for: .milliseconds(16))
                            }
                            report(open ? "notes+" : "notes-")
                            if round == 1 { print("  ms:chat/notes", line.joined(separator: " ")) }
                            if !island.model.isExpanded { print("the island closed: nothing measured"); exit(1) }
                            try? await Task.sleep(for: .milliseconds(300))
                            if round == 1, let out = ProcessInfo.processInfo.environment["AIISLAND_DIAG_PNG"], let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                                view.cacheDisplay(in: view.bounds, to: rep)
                                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out + (open ? "-open.png" : "-closed.png")))
                            }
                        }
                    }
                    d.removeObject(forKey: "notesOpen")
                    exit(0)
                }
                // Switching tabs in the open island.
                let tabs = settings.visibleTabs
                print("tabs:", tabs.map(\.id).joined(separator: ", "), "animation:", settings.tabAnimation)
                for round in 0..<2 {
                    for tab in tabs + [tabs[0]] where tab != settings.selectedTab {
                        ticks.times = []
                        LayoutTimer.since = CFAbsoluteTimeGetCurrent()
                        print("tab → \(tab.id) (\(round))")
                        settings.selectedTab = tab
                        try? await Task.sleep(for: .milliseconds(450))
                        report("tab")
                        try? await Task.sleep(for: .milliseconds(300))
                    }
                }
                exit(0)
            }
            return true
        }
        if CommandLine.arguments.contains("--diag-island") {
            Task { await island(); exit(0) }
            return true
        }
        if CommandLine.arguments.contains("--diag-claude") {
            Task { await claude(); exit(0) }
            return true
        }
        if CommandLine.arguments.contains("--diag-update") {
            Task {
                print("newer:", Updater.isNewer("1.10.0", than: "1.9.9"), Updater.isNewer("2.0", than: "1.9"), Updater.isNewer("1.2.1", than: "1.2"),
                      "not newer:", Updater.isNewer("1.2.0", than: "1.2.0"), Updater.isNewer("1.2", than: "1.2.0"), Updater.isNewer("1.1.9", than: "1.2.0"),
                      Updater.isNewer("2.0-beta", than: "1.0"))
                for u in ["https://claude.ai/code/session_01AbCdEfGh", "https://claude.ai/code/session_01AbCdEfGh?x=1", "https://claude.ai/code", "https://claude.ai/login",
                          "https://claude.ai/code/settings", "https://evil.ai/code/session_01AbCdEfGh", "https://claude.ai/chat/5D3C9E0A-1111-2222-3333-444455556666"] {
                    print("chat page:", u, LastChat.isChat(URL(string: u)!))
                }
                print("latest on GitHub:", await Updater.latest() ?? "failed")
                exit(0)
            }
            return true
        }
        if CommandLine.arguments.contains("--diag-composer-switch") {
            // A long draft in one chat, then an empty chat: the box must shrink back.
            setvbuf(stdout, nil, _IOLBF, 0)
            Task {
                let store = ChatStore(backend: ACPBackend(tab: WebTab(id: "diag-switch", title: "Switch", urlString: "aiisland://agent", agentCommand: "true")))
                let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
                let a = await store.newChat(in: tmp) ?? "", b = await store.newChat(in: tmp) ?? ""
                store.drafts[a] = (1...12).map { "line \($0)" }.joined(separator: "\n")
                await store.open(a)
                let size = NSSize(width: 820, height: 600)
                let host = NSHostingView(rootView: ChatComposer(store: store, model: IslandViewModel(), active: true) {}
                    .frame(width: size.width).frame(maxHeight: .infinity, alignment: .bottom).frame(height: size.height)
                    .background(ChatTheme.background).environment(\.colorScheme, .dark))
                let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -3000, y: -3000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host
                window.orderFrontRegardless()
                func boxHeight() -> CGFloat {
                    func find(_ v: NSView) -> NSView? { v is ComposerScrollView ? v : v.subviews.lazy.compactMap(find).first }
                    return find(host)?.frame.height ?? -1
                }
                try? await Task.sleep(for: .seconds(0.6))
                let tall = boxHeight()
                if let out = ProcessInfo.processInfo.environment["AIISLAND_DIAG_PNG"], let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                }
                await store.open(b)
                try? await Task.sleep(for: .seconds(0.6))
                let after = boxHeight()
                print("long draft: \(tall), empty chat after switch: \(after) →", after <= 30 ? "pass" : "FAIL")
                func field(_ v: NSView) -> NSTextView? { (v as? NSTextView) ?? v.subviews.lazy.compactMap(field).first }
                if let tv = field(host) {
                    window.makeFirstResponder(tv)
                    tv.insertText("лщд", replacementRange: tv.selectedRange())
                }
                try? await Task.sleep(for: .seconds(0.6))
                print("typed in it: \(boxHeight()), draft:", store.drafts[b] ?? "nil")
                // Back to the long one and out again by clearing it (sent).
                await store.open(a)
                try? await Task.sleep(for: .seconds(0.4))
                print("back to long: \(boxHeight())")
                store.drafts[a] = ""
                try? await Task.sleep(for: .seconds(0.4))
                print("long one sent (cleared): \(boxHeight())")
                // Text right at the wrap: the height must hold still (a classic scroller made it flip every frame).
                var words = ""
                let one = boxHeight()
                while boxHeight() <= one + 1, words.count < 400 {
                    words += "слово "
                    store.drafts[a] = words
                    try? await Task.sleep(for: .milliseconds(60))
                }
                var heights: [CGFloat] = []
                for _ in 0..<20 { try? await Task.sleep(for: .milliseconds(100)); heights.append(boxHeight()) }
                let changes = zip(heights, heights.dropFirst()).filter { abs($0 - $1) > 0.5 }.count
                func scroll(_ v: NSView) -> NSScrollView? { (v as? ComposerScrollView) ?? v.subviews.lazy.compactMap(scroll).first }
                let s = scroll(host)
                print("at the wrap: \(Set(heights).sorted()) changes \(changes), scroller \(s?.scrollerStyle == .overlay ? "overlay" : "classic"),",
                      "text width \(s?.contentView.bounds.width ?? 0) of \(s?.frame.width ?? 0) →", changes == 0 ? "pass" : "FAIL")
                store.drafts[a] = ""
                try? await Task.sleep(for: .milliseconds(300))
                // A picture in A's box survives going to B and back.
                let png = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("diag-pic.png")
                let img = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { r in NSColor.systemRed.setFill(); r.fill(); return true }
                if let tiff = img.tiffRepresentation, let data = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) { try? data.write(to: png) }
                NotificationCenter.default.post(name: .aiislandAttachPicture, object: png)
                try? await Task.sleep(for: .seconds(0.3))
                let before = store.attachments[a]?.count ?? 0
                await store.open(b)
                try? await Task.sleep(for: .seconds(0.3))
                let inB = store.attachments[b]?.count ?? 0
                await store.open(a)
                try? await Task.sleep(for: .seconds(0.3))
                let back = store.attachments[a]?.count ?? 0
                print("picture in A: \(before), in B: \(inB), back in A: \(back) →", before == 1 && inB == 0 && back == 1 ? "pass" : "FAIL")
                let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AI Island/Agents/diag-switch")
                try? FileManager.default.removeItem(at: dir)
                exit(0)
            }
            return true
        }
        if CommandLine.arguments.contains("--diag-stream-links") {
            // An answer full of links streaming into an open chat: the main thread must keep up (it hung once).
            setvbuf(stdout, nil, _IOLBF, 0)
            Task {
                let store = ChatStore(backend: ACPBackend(tab: WebTab(id: "diag-stream", title: "Stream", urlString: "aiisland://agent", agentCommand: "true")))
                let id = await store.newChat(in: URL(fileURLWithPath: NSTemporaryDirectory())) ?? ""
                store.upsert(id, ChatEntry(id: "u", kind: .user, text: "go"))
                store.setActive(id, "t")
                let size = NSSize(width: 820, height: 700)
                let host = NSHostingView(rootView: ChatConversation(store: store, model: IslandViewModel())
                    .frame(width: size.width, height: size.height).background(ChatTheme.background).environment(\.colorScheme, .dark))
                let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -3000, y: -3000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host
                window.orderFrontRegardless()
                // A heartbeat: how late the main thread gets to it while text streams.
                final class Beat { var worst = 0.0; var beats = 0; var on = true }
                let beat = Beat()
                Task { @MainActor in
                    while beat.on {
                        let s = Date()
                        try? await Task.sleep(for: .milliseconds(50))
                        beat.worst = max(beat.worst, Date().timeIntervalSince(s) - 0.05); beat.beats += 1
                    }
                }
                let start = Date()
                for n in 0..<600 {
                    let piece = n % 7 == 0 ? "\n\n- see [file \(n)](Sources/AIIsland/Chat/MarkdownView.swift:\(n)) and `code` " : "word [link](https://example.com/\(n)) text "
                    store.buffer(piece, item: "a", thread: id)
                    try? await Task.sleep(for: .milliseconds(8))
                }
                store.flushText()
                try? await Task.sleep(for: .seconds(1.5))
                beat.on = false
                print(String(format: "streamed 600 pieces in %.1fs; heartbeat %d, worst delay %.0f ms", Date().timeIntervalSince(start), beat.beats, beat.worst * 1000))
                // Then idle: nothing should keep redrawing.
                let t0 = clock()
                try? await Task.sleep(for: .seconds(2))
                let used = Double(clock() - t0) / Double(CLOCKS_PER_SEC)
                print(String(format: "idle 2s after: %.2fs of CPU (should be near 0)", used))
                let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AI Island/Agents/diag-stream")
                try? FileManager.default.removeItem(at: dir)
                exit(0)
            }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-tabstatus"), i + 1 < CommandLine.arguments.count {
            // Tab icons idle, working and done, big enough to look at.
            let out = CommandLine.arguments[i + 1]
            let tabs = [WebTab.claude, WebTab.codex, WebTab.agent(title: "Gemini", command: "gemini --acp")]
            let row = HStack(spacing: 10) {
                ForEach(Array(tabs.enumerated()), id: \.offset) { n, tab in
                    WebTabButton(tab: tab, selected: n == 0, busy: n == 1, done: n == 2, action: {}, reload: {}, remove: {})
                }
            }
            .padding(10).background(Color.black).scaleEffect(4).frame(width: 520, height: 180).background(Color.black)
            let host = NSHostingView(rootView: row.environment(\EnvironmentValues.colorScheme, ColorScheme.dark))
            host.frame = NSRect(x: 0, y: 0, width: 520, height: 180)
            let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 520, height: 180), styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            window.orderFrontRegardless()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                }
                exit(0)
            }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-notchbars"), i + 1 < CommandLine.arguments.count {
            // The closed notch with sample bars: "--diag-notchbars out.png".
            Task {
                let c = AIColor.claude, x = AIColor.codex
                func bar(_ id: String, _ tab: String, _ color: Color, _ ai: Color, _ p: Double?, _ s: NotchBar.State) -> NotchBar {
                    NotchBar(id: id, tab: tab, color: ai, progress: p, state: s, chat: id)
                }
                let cases: [[NotchBar]] = [
                    [bar("a", "claude", c, c, 0.4, .running)],
                    [bar("a", "claude", c, c, 0.4, .running), bar("b", "claude", .green, c, 0.8, .running)],
                    [bar("a", "claude", c, c, 0.6, .running), bar("b", "codex", x, x, 0.3, .running)],
                    [bar("a", "claude", c, c, 0.6, .running), bar("b", "claude", .green, c, 1, .done), bar("c", "codex", x, x, nil, .waiting),
                     bar("d", "codex", x, x, 0.2, .running), bar("e", "codex", x, x, 0.2, .running)],
                ]
                if CommandLine.arguments.contains("--ghost") {
                    // The steps of the notch being sucked up on opening, one under another.
                    let model = IslandViewModel()
                    model.notchBars = cases[2]; model.shownIndicator = IslandIndicator(kind: .running); model.wingContentVisible = true
                    model.collapsedWidth = model.geometry.notchWidth + 108
                    let size = NSSize(width: 460, height: 230)
                    let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -3000, y: -3000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                    let stage = NSView(frame: NSRect(origin: .zero, size: size))
                    stage.wantsLayer = true
                    stage.layer?.backgroundColor = NSColor(white: 0.75, alpha: 1).cgColor
                    window.contentView = stage
                    window.orderFrontRegardless()
                    let ghosts = NotchGhost.steps.enumerated().map { i, _ in
                        let g = NotchGhost(model: model, compact: false)
                        g.setFrameOrigin(NSPoint(x: (size.width - g.frame.width) / 2, y: size.height - 20 - CGFloat(i) * 50 - g.frame.height))
                        stage.addSubview(g)
                        return g
                    }
                    try? await Task.sleep(for: .seconds(1))
                    for (g, s) in zip(ghosts, NotchGhost.steps) { g.layer?.transform = g.layer!.scaledFromTop(x: s.x, y: s.y) }
                    if let ctx = CGContext(data: nil, width: 920, height: 460, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                        ctx.scaleBy(x: 2, y: 2)
                        stage.layer?.render(in: ctx)
                        if let cg = ctx.makeImage() { try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1])) }
                    }
                    exit(0)
                }
                let rows = VStack(spacing: 14) {
                    ForEach(Array(cases.enumerated()), id: \.offset) { _, bars in
                        let ais = Set(bars.map(\.tab)).count
                        let wing = max(36, NotchBars.width(bars) + 24, NotchAIStack.width(ais, size: 16) + 24)
                        CollapsedIndicatorView(indicator: IslandIndicator(kind: .running), bars: bars, notchWidth: 180, height: 32, compact: false)
                            .padding(.horizontal, 8)
                            .frame(width: 180 + wing * 2 + 16, height: 32)
                            .background(UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10).fill(Color.black))
                    }
                }
                .padding(20)
                let size = NSSize(width: 460, height: 230)
                let host = NSHostingView(rootView: rows.frame(width: size.width, height: size.height).background(Color(white: 0.75)).environment(\.colorScheme, .dark))
                let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -3000, y: -3000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host
                window.orderFrontRegardless()
                try? await Task.sleep(for: .seconds(1))
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
                }
                exit(0)
            }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-diff"), i + 1 < CommandLine.arguments.count {
            // The end-of-turn changes card with every diff open: "--diag-diff out.png".
            Task {
                let a = ChatFileChange(path: "/tmp/demo/Sources/App.swift", kind: .update,
                                       diff: "@@ -10,6 +10,7 @@\n import Foundation\n \n-let name = \"old\"\n+let name = \"new\"\n+let count = 3 // added\n func run() {\n     print(name)\n }\n@@ -40,3 +41,3 @@\n struct A {\n-    var x = 1\n+    var x = 2\n }")
                let b = ChatFileChange(path: "/tmp/demo/README.md", kind: .add, diff: "# Demo\n\nA new file.")
                let card = TurnChangesCard(files: TurnChangesCard.merge([a, b]), open: true).padding(20)
                let size = NSSize(width: 760, height: 560)
                let host = NSHostingView(rootView: card.frame(width: size.width, height: size.height, alignment: .top)
                    .background(ChatTheme.background).environment(\.colorScheme, .dark))
                let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -3000, y: -3000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: .darkAqua)
                window.contentView = host
                window.orderFrontRegardless()
                try? await Task.sleep(for: .seconds(1))
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
                }
                exit(0)
            }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-addtab"), i + 1 < CommandLine.arguments.count {
            Task {
                let size = NSSize(width: 900, height: 560)
                let host = NSHostingView(rootView: NewTabPage(settings: .shared, model: IslandViewModel(), close: {}).frame(width: size.width, height: size.height)
                    .background(Color.black).environment(\.colorScheme, .dark))
                let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -3000, y: -3000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: .darkAqua)
                window.contentView = host
                window.orderFrontRegardless()
                try? await Task.sleep(for: .seconds(1))
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
                }
                exit(0)
            }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-agent"), i + 2 < CommandLine.arguments.count {
            // An ACP agent tab end to end: "--diag-agent '<command>' <folder> [out.png]". Approves its prompts (test agents only).
            setvbuf(stdout, nil, _IOLBF, 0)
            let args = CommandLine.arguments
            Task {
                let tab = WebTab(id: "diag-agent", title: "Test agent", urlString: "aiisland://agent", agentCommand: args[i + 1])
                let store = ChatStore(backend: ACPBackend(tab: tab))
                await store.connect()
                print("connected:", store.isConnected, store.lastError ?? "")
                guard let id = await store.newChat(in: URL(fileURLWithPath: args[i + 2])) else { print("no chat"); exit(1) }
                let sent = await store.send("hi there", images: [])
                print("sent:", sent)
                for _ in 0..<100 {
                    try? await Task.sleep(for: .milliseconds(100))
                    if let a = store.approvals.first { print("approval:", a.kind, a.title, "|", a.detail, "| remember:", a.canRemember); store.answer(a, .allow) }
                    if !store.isRunning(id) { break }
                }
                for e in store.entries[id] ?? [] { print("entry:", e.kind, "|", e.title, "|", e.text.prefix(60), "|", e.detail.prefix(40).replacingOccurrences(of: "\n", with: "⏎"), "| files:", e.files.map { "\($0.name) +\($0.added) -\($0.removed)" }, e.finished ? "" : "(open)") }
                print("plan:", store.plans[id]?.map { "\($0.text)=\($0.status)" } ?? [])
                print("usage:", store.tokenUsage[id].map { "\($0.lastTokens)/\($0.contextWindow ?? 0)" } ?? "none", "| title:", store.threads.first?.title ?? "")
                if i + 3 < args.count {
                    let size = NSSize(width: 820, height: 900)
                    let host = NSHostingView(rootView: ChatConversation(store: store, model: IslandViewModel()).environment(\.chatAccent, store.info.accent)
                        .frame(width: size.width, height: size.height).background(ChatTheme.background).environment(\.colorScheme, .dark))
                    let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -3000, y: -3000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                    window.appearance = NSAppearance(named: .darkAqua)
                    window.contentView = host
                    window.orderFrontRegardless()
                    try? await Task.sleep(for: .seconds(1.2))
                    if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                        host.cacheDisplay(in: host.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[i + 3]))
                    }
                }
                // Read back from disk, as after a restart.
                let again = ChatStore(backend: ACPBackend(tab: tab))
                await again.refreshThreads()
                await again.open(id)
                print("after restart:", again.threads.map(\.title), (again.entries[id] ?? []).map { "\($0.kind)" })
                AgentStores.shared.remove(tab.id)
                (store.backend as? ACPBackend)?.stop()
                let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AI Island/Agents/diag-agent")
                try? FileManager.default.removeItem(at: dir)
                exit(0)
            }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-notes-look"), i + 1 < CommandLine.arguments.count {
            // The notebook in AIISLAND_NOTES_DIR as it is, on AIISLAND_DIAG_THEME (dark, gray, light).
            Task {
                let theme = ProcessInfo.processInfo.environment["AIISLAND_DIAG_THEME"] ?? "dark"
                let saved = AppSettings.shared.theme
                AppSettings.shared.theme = theme
                let light = theme == "light"
                let model = IslandViewModel()
                let size = NSSize(width: 340, height: 620)
                let host = NSHostingView(rootView: NotesPanel(model: model, expanded: false, toggleExpanded: {}, close: {})
                    .frame(width: size.width, height: size.height)
                    .background(IslandBackground(shape: IslandShape(topRadius: 0, bottomRadius: 0), glass: false, light: light))
                    .environment(\.colorScheme, light ? .light : .dark))
                let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -3000, y: -3000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
                window.contentView = host
                window.orderFrontRegardless()
                try? await Task.sleep(for: .seconds(1.2))
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
                }
                AppSettings.shared.theme = saved
                exit(0)
            }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-notes"), i + 1 < CommandLine.arguments.count {
            Task { await notes(out: CommandLine.arguments[i + 1]); exit(0) }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-engines"), i + 1 < CommandLine.arguments.count {
            Task {
                let snap = await EngineSnapshot.read()
                print("studio:", snap.studio.map { "\($0.instances) open, MCP: \($0.mcpClients), rojo: \(String(describing: $0.rojo))" } ?? "closed")
                print("unity:", snap.unity.map { "\($0.projects)" } ?? "closed")
                for m in snap.mcp { print("mcp:", m.name, "| in", m.configuredIn, "| running for", m.runningFor, "| remote", m.remote) }
                let view = EngineBadges(visible: true, showCards: true).frame(width: 320, height: 230, alignment: .topTrailing).padding(8)
                    .background(Color.black).environment(\.colorScheme, .dark)
                let host = NSHostingView(rootView: view)
                let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 336, height: 246), styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host
                window.orderFrontRegardless()
                try? await Task.sleep(for: .seconds(2))
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
                }
                exit(0)
            }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-settings"), i + 1 < CommandLine.arguments.count {
            Task {
                do { // the island with no tabs
                    let host = NSHostingView(rootView: NewTabPage(settings: .shared, model: IslandViewModel())
                        .frame(width: 700, height: 420).background(Color.black).environment(\.colorScheme, .dark))
                    let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 700, height: 420), styleMask: [.borderless], backing: .buffered, defer: false)
                    window.contentView = host
                    window.orderFrontRegardless()
                    try? await Task.sleep(for: .seconds(1))
                    if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                        host.cacheDisplay(in: host.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1] + "-empty.png"))
                    }
                }
                for tab in [2] {
                    let host = NSHostingView(rootView: SettingsView(settings: .shared, codex: ChatStore(backend: CodexBackend()), claude: ChatStore(backend: ClaudeBackend()), tab: tab).frame(height: 900))
                    let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 720, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
                    window.contentView = host
                    window.orderFrontRegardless()
                    try? await Task.sleep(for: .seconds(1))
                    if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                        host.cacheDisplay(in: host.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1] + "-\(tab).png"))
                    }
                }
                exit(0)
            }
            return true
        }
        if CommandLine.arguments.contains("--diag-fork") {
            // Forks the latest Claude chat without sending anything (nothing is saved): history there, and kept on a refresh.
            Task {
                let store = ChatStore(backend: ClaudeBackend())
                await store.connect()
                guard let source = store.threads.first else { print("no chats"); exit(1) }
                await store.open(source.id)
                let before = store.entries[source.id]?.count ?? 0
                let id = await store.fork(source.id)
                let again = await { if let id { return await store.fork(id) } else { return nil } }()
                @MainActor func state(_ id: String?) -> String {
                    guard let id else { return "FAIL" }
                    return "entries \(store.entries[id]?.count ?? -1) of \(before), listed \(store.threads.contains { $0.id == id }), "
                        + "marked \(store.threads.first { $0.id == id }?.title.hasSuffix(" (fork)") == true)"
                }
                print("fork:", state(id), "| fork of it:", state(again))
                // From the middle: the fork ends with that very answer.
                let list = store.entries[source.id] ?? []
                for answer in [list.first { $0.kind == .agent }, list.filter { $0.kind == .agent }.dropLast(3).last].compactMap({ $0 }) {
                    let mid = await store.fork(source.id, through: answer.id)
                    let got = mid.flatMap { store.entries[$0] } ?? []
                    let at = list.firstIndex { $0.id == answer.id } ?? -1
                    print("from answer \(at + 1) of \(list.count):", got.last?.id == answer.id ? "ends with it" : "FAIL ends with \(got.last?.id ?? "nothing")", "entries \(got.count)")
                }
                let reloaded = ChatStore(backend: ClaudeBackend()) // what the next launch reads
                let made = store.branches(of: source.id)
                print("links:", made.count, "branches,", made.allSatisfy { reloaded.forks[$0.id] == store.forks[$0.id] } ? "saved" : "FAIL not saved",
                      "| fork of the fork under it:", again.flatMap { store.forks[$0]?.parent } == id)
                if let project = ChatProject.group(store.threads, forks: store.forks).first(where: { $0.threads.contains { $0.id == source.id } }) {
                    for t in project.threads.prefix(6) { print("  ", String(repeating: "    ", count: project.depth[t.id] ?? 0) + (t.id == source.id ? "the chat" : project.depth[t.id] != nil ? "fork" : "another chat")) }
                }
                if let i = CommandLine.arguments.firstIndex(of: "--diag-fork"), i + 1 < CommandLine.arguments.count, let fork = made.first {
                    // Pictures: the list, the fork's end, and its chat after going back to the shared answer.
                    let out = CommandLine.arguments[i + 1]
                    await store.open(fork.id)
                    @MainActor func shot(_ view: some View, _ size: NSSize, _ name: String, then: (@MainActor () async -> Void)? = nil) async {
                        let host = NSHostingView(rootView: view.environment(\.chatAccent, store.info.accent).frame(width: size.width, height: size.height)
                            .background(ChatTheme.background).environment(\.colorScheme, .dark))
                        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -3000, y: -3000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                        window.appearance = NSAppearance(named: .darkAqua)
                        window.contentView = host
                        window.orderFrontRegardless()
                        try? await Task.sleep(for: .seconds(1.2))
                        if let then { await then(); try? await Task.sleep(for: .seconds(1.8)) }
                        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                            host.cacheDisplay(in: host.bounds, to: rep)
                            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out + name + ".png"))
                        }
                        window.orderOut(nil)
                    }
                    await shot(ChatSidebar(store: store, model: IslandViewModel(), hide: {}), NSSize(width: 260, height: 460), "-list")
                    await shot(ChatConversation(store: store, model: IslandViewModel()), NSSize(width: 760, height: 520), "-fork")
                    await shot(ChatConversation(store: store, model: IslandViewModel()), NSSize(width: 760, height: 520), "-back") {
                        if let link = store.forks[fork.id] { await store.openSource(of: link) }
                    }
                }
                if let again { await store.open(again) }
                await store.refreshThreads()
                print("after refresh:", state(id), "| fork of it:", state(again), "| open:", store.selectedID == again)
                exit(0)
            }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-spotlight"), i + 1 < CommandLine.arguments.count, let pid = pid_t(CommandLine.arguments[i + 1]) {
            // Another program's window stands in for Spotlight's: prints when it's seen to open and close.
            func now() -> String { String(format: "%.3f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 100)) }
            let watch = SpotlightWatch.shared
            watch.pid = { pid }
            watch.onChange = { print($0 ? "opened" : "closed", now()) }
            let start = clock()
            watch.start()
            print("looking it up: \(Double(clock() - start) / Double(CLOCKS_PER_SEC) * 1000) ms of CPU")
            Task { try? await Task.sleep(for: .seconds(8)); print("open at the end:", watch.isOpen); exit(0) }
            return true
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-git-hide") {
            for folder in CommandLine.arguments[(i + 1)...] { ProjectNotes.hideFromGit(folder) }
            exit(0)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--diag-project-notes"), i + 1 < CommandLine.arguments.count {
            Task { await projectNotes(CommandLine.arguments[i + 1]); exit(0) }
            return true
        }
        if CommandLine.arguments.contains("--diag-undo") {
            Task { await undo(); exit(0) }
            return true
        }
        if CommandLine.arguments.contains("--diag-chat") {
            Task { await chat(); requests(); lists(); groups(); await pictures(); exit(0) }
            return true
        }
        guard CommandLine.arguments.contains("--diag-activity") else { return false }
        Task { await activity(); exit(0) }
        return true
    }

    /// Opens and closes the real island many times with bad timing (reopening mid-close, closing
    /// mid-open, settings and status changes in between) and checks it never ends up broken.
    private static func island() async {
        let settings = AppSettings.shared
        let web = WebActivity()
        RemoteWebViewPool.shared.activity = web
        let island = IslandController(activity: DesktopActivity(), web: web, codex: ChatStore(backend: CodexBackend()), claude: ChatStore(backend: ClaudeBackend()), settings: settings)
        island.start()
        try? await Task.sleep(for: .seconds(2))
        if let i = CommandLine.arguments.firstIndex(of: "--search"), i + 1 < CommandLine.arguments.count, let pid = pid_t(CommandLine.arguments[i + 1]) {
            // The open, pinned island while another program's window (standing in for Spotlight's) comes and goes.
            SpotlightWatch.shared.pid = { pid }
            island.togglePinnedOpen()
            let start = Date()
            var last = ""
            while Date().timeIntervalSince(start) < 7 {
                let now = island.lookSummary + (SpotlightWatch.shared.isOpen ? ", search open" : "")
                if now != last { print(String(format: "%.3f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 100)), now); last = now }
                try? await Task.sleep(for: .milliseconds(5))
            }
            print("wrong at the end:", island.inconsistency(settled: true) ?? "nothing")
            island.collapse()
            try? await Task.sleep(for: .seconds(1.5))
            print("closed:", island.lookSummary, "| wrong:", island.inconsistency(settled: true) ?? "nothing")
            return
        }
        var problems: [String: Int] = [:]
        var worstGap = 0.0, lateFrames = 0
        func watch(_ seconds: Double) async {
            let end = Date().addingTimeInterval(seconds)
            var last = Date()
            while Date() < end {
                try? await Task.sleep(for: .milliseconds(4))
                let gap = Date().timeIntervalSince(last)
                worstGap = max(worstGap, gap)
                if gap > 0.034 { lateFrames += 1 }
                last = Date()
                if let p = island.inconsistency(settled: false) { problems[p, default: 0] += 1 }
            }
        }
        let open = settings.openAnimationRaw, close = settings.closeAnimationRaw
        for style in IslandAnimation.allCases {
            settings.openAnimation = style
            settings.closeAnimation = style
            for round in 0..<24 {
                if round % 3 == 0 { // a chat finished while closed: opening jumps to it
                    web.update(tab: WebTab.claude.id, busy: true)
                    web.update(tab: WebTab.claude.id, busy: false)
                }
                island.expand(focusComposer: false)
                if round % 2 == 0 { settings.selectedTab = settings.selectedTab } // settings listener mid-open
                await watch([0, 0.005, 0.03, 0.12, 0.5][round % 5])
                island.collapse()
                if round % 4 == 0 { settings.selectedTab = settings.selectedTab }
                if round % 3 == 1 { web.update(tab: WebTab.claude.id, busy: true) } // status change mid-close
                await watch([0.01, 0.06, 0.1, 0.2][round % 4])
            }
            island.expand(focusComposer: false)
            await watch(1.2)
            if let p = island.inconsistency(settled: true) { problems["\(style) settled open: " + p, default: 0] += 1 }
            island.collapse()
            web.update(tab: WebTab.claude.id, busy: false)
            web.markAllSeen()
            await watch(2.5)
            if let p = island.inconsistency(settled: true) { problems["\(style) settled closed: " + p, default: 0] += 1 }
        }
        settings.openAnimationRaw = open
        settings.closeAnimationRaw = close
        print("problems:", problems.isEmpty ? "none" : "\(problems)")
        print(String(format: "main thread: worst pause %.0f ms, %d pauses over 34 ms", worstGap * 1000, lateFrames))
    }

    /// The Codex conversation in an off-screen window: scrolling, streaming speed and hover highlights.
    /// Tab groups: pins per group, their order and colours, moving, deleting, the open chat taking the row
    /// along, and all of it surviving a restart. Uses the Codex store's saved keys, put back afterwards.
    private static func groups() {
        let keys = ["codexPinned", "codexGroups", "codexGroup", "codexLastChat"]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        defer { for (k, v) in zip(keys, saved) { if let v { UserDefaults.standard.set(v, forKey: k) } else { UserDefaults.standard.removeObject(forKey: k) } } }

        var failed: [String] = []
        func check(_ name: String, _ ok: Bool) { if !ok { failed.append(name) } }
        let store = ChatStore(backend: CodexBackend())
        store.simulateChats(["a", "b", "c", "d", "e"])
        func row() -> [String] { store.visiblePins.map(\.id) }

        ["a", "b", "c"].forEach { store.pin($0) }
        check("pins without groups", row() == ["a", "b", "c"])
        let g = store.addGroup("Roblox")
        store.currentGroup = g
        check("new group starts empty", row().isEmpty)
        store.pin("b"); store.pin("a")
        check("own order per group", row() == ["b", "a"])
        store.setColor(.red, for: "a")
        check("colour in its group", store.tabColor("a") == .red)
        store.pin("c", before: "b")
        check("pin before a tab", row() == ["c", "b", "a"])
        store.move("c", to: nil)
        check("moved out of the group", row() == ["b", "a"])
        store.unpin("a")
        check("unpin in this group only", row() == ["b"])
        store.currentGroup = nil
        check("other group untouched (no duplicate)", row() == ["a", "b", "c"])
        check("colour stays with its group", store.tabColor("a") == nil)
        store.currentGroup = g
        store.pin("d")
        store.currentGroup = nil
        store.selectedID = "d"
        check("opening a chat of another group shows that group", store.currentGroup == g)
        store.selectedID = "e"
        check("unpinned open chat first in the row", store.rowTabs.first == "e" && store.currentGroup == g)
        store.renameGroup(g, to: "   ")
        check("blank name ignored", store.groups.first?.name == "Roblox")
        store.renameGroup(g, to: "Life")
        check("renamed", store.groups.first?.name == "Life")
        store.setGroupColor(.green, for: g)
        check("group colour", store.groupColor(g) == .green)

        let reloaded = ChatStore(backend: CodexBackend())
        check("groups survive a restart", reloaded.groups == store.groups && reloaded.currentGroup == g)
        check("pins survive a restart", reloaded.pins == store.pins)

        store.deleteGroup(g)
        check("deleted group's tabs join no group, once", row() == ["a", "b", "c", "d"] && store.currentGroup == nil && store.groups.isEmpty)
        print("groups:", failed.isEmpty ? "all pass" : "FAILED " + failed.joined(separator: ", "))
    }

    private struct MaskProbeWeb: NSViewRepresentable {
        let web: WKWebView
        func makeNSView(context: Context) -> WKWebView { web }
        func updateNSView(_ view: WKWebView, context: Context) {}
    }

    static func sideScroll(_ out: String) async {
        let wide = """
        | В Chrome | В Safari |
        |---|---|
        | Первый | есть версия для сада, нужна, только если нравится такая дорожка вместо обычной плитки |
        | Второй, третий, четвёртый, пятый с длинным названием, шестой | для сада, скорее всего, нет точных аналогов, конец |

        Узкая таблица:

        | Да | Нет |
        |---|---|
        | 1 | 2 |

        ```swift
        let line = "a long line of code that surely does not fit into the width of this chat, however wide the island is, end"
        ```
        """
        let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 640, height: 470), styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: MiniMarkdown(text: wide).padding(16).frame(width: 640, height: 470, alignment: .top)
            .background(ChatTheme.background).environment(\.colorScheme, .dark))
        window.contentView = host
        window.orderFrontRegardless()
        try? await Task.sleep(for: .seconds(1))
        func scrolls(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(scrolls) }
        func shot(_ name: String) {
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out.replacingOccurrences(of: ".png", with: name + ".png")))
        }
        func send(_ type: NSEvent.EventType, _ p: NSPoint) {
            if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                          context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { window.sendEvent(e) }
        }
        shot("")
        for (i, s) in scrolls(host).enumerated() {
            let box = s.convert(s.bounds, to: nil), most = (s.documentView?.frame.width ?? 0) - s.contentView.bounds.width
            print(String(format: "%d: %.0f wide in %.0f", i, s.documentView?.frame.width ?? 0, s.contentView.bounds.width))
            guard most > 1 else { continue }
            let y = box.minY - 8
            send(.leftMouseDown, NSPoint(x: box.minX + 20, y: y))
            for k in 1...10 { send(.leftMouseDragged, NSPoint(x: box.minX + 20 + CGFloat(k) * 60, y: y)); try? await Task.sleep(for: .milliseconds(16)) }
            send(.leftMouseUp, NSPoint(x: box.minX + 620, y: y))
            try? await Task.sleep(for: .milliseconds(200))
            print(String(format: "   dragged to the right end: %.0f of %.0f", s.contentView.bounds.minX, most), abs(s.contentView.bounds.minX - most) < 1)
        }
        shot("-end")
    }

    /// A press on a tab with the pointer moving a little, through the app's own event queue: opens it, isn't a drag.
    private static func tabClick() async {
        let settings = AppSettings.shared, selected = settings.selectedTab
        defer { settings.selectedTab = selected }
        var clicks = 0, drags = 0
        let view = HStack(spacing: 0) {
            WebTabButton(tab: .claude, selected: false, busy: false, action: { clicks += 1 }, reload: {}, remove: {}, drag: { drags += 1; return "x" })
        }.frame(width: 100, height: 100)
        let window = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 100, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: view)
        window.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(500))
        func press(_ steps: [(CGFloat, CGFloat)], pace: Int) async {
            func post(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
                let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: 50 + x, y: 50 + y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
                NSApp.postEvent(e, atStart: false)
            }
            post(.leftMouseDown, 0, 0)
            for s in steps { try? await Task.sleep(for: .milliseconds(pace)); post(.leftMouseDragged, s.0, s.1) }
            try? await Task.sleep(for: .milliseconds(pace))
            post(.leftMouseUp, steps.last?.0 ?? 0, steps.last?.1 ?? 0)
            try? await Task.sleep(for: .milliseconds(200))
        }
        for (name, steps, pace) in [("still", [], 30), ("moved 1", [(1, 0)], 60), ("moved 4", [(2, 1), (4, 1)], 80), ("moved 8, slowly", [(4, 0), (8, 0)], 200),
                                    ("a jerk of 12", [(12, 0)], 40)] as [(String, [(CGFloat, CGFloat)], Int)] {
            clicks = 0; drags = 0
            await press(steps, pace: pace)
            print(clicks == 1 && drags == 0 ? "ok  " : "FAIL", name, "clicks", clicks, "drags", drags)
        }
        clicks = 0; drags = 0
        await press([(8, 0), (30, 0)], pace: 120)
        print(clicks == 0 && drags == 1 ? "ok  " : "FAIL", "moved 30: a drag", "clicks", clicks, "drags", drags)
    }

    /// Links on a web page: which open tabs of their own, where those stand, and what closing does.
    private static func linkTabs(_ out: String) async {
        let settings = AppSettings.shared, pool = RemoteWebViewPool.shared, model = IslandViewModel()
        let saved = settings.customTabs, selected = settings.selectedTab, order = settings.tabOrder
        defer { settings.customTabs = saved; settings.tabOrder = order; settings.selectedTab = selected }
        let source = WebTab(id: "diag-source", title: "Source", urlString: "https://app.example.com/diag")
        let other = WebTab(id: "diag-other", title: "Other", urlString: "https://example.net/other")
        settings.customTabs = [source, other]
        settings.tabOrder = []
        settings.selectedTab = source
        let web = pool.webView(for: source, model: model)
        try? await Task.sleep(for: .seconds(1))
        web.stopLoading()
        let page = """
        <title>page</title><script>
        const link = (u, t) => { const a = document.createElement('a'); a.href = u; if (t) a.target = t; a.textContent = 'x'; document.body.append(a); a.click(); };
        const wheel = () => 1;
        </script><body>page</body>
        """
        func links() -> [WebTab] { settings.customTabs.filter { $0.source == source.id } }
        func step(_ name: String, _ js: String, new: Int, selects: Bool, stays: Bool = true) async {
            web.loadHTMLString(page, baseURL: source.url)
            try? await Task.sleep(for: .milliseconds(500))
            settings.selectedTab = source
            let before = links().count
            _ = try? await web.evaluateJavaScript(js + "; 1")
            try? await Task.sleep(for: .milliseconds(700))
            let here = (try? await web.evaluateJavaScript("typeof wheel")) as? String == "function"
            let ok = links().count - before == new && (settings.selectedTab.id != source.id) == selects && here == stays
            print(ok ? "ok  " : "FAIL", name, ok ? "" : "new \(links().count - before), on \(settings.selectedTab.urlString), page stays \(here)")
        }
        await step("another site", "link('https://www.iana.org/a')", new: 1, selects: true)
        await step("the same link again", "link('https://www.iana.org/a')", new: 0, selects: true)
        await step("same site, in a new window", "link('https://example.com/b', '_blank')", new: 1, selects: true)
        await step("window.open", "window.open('https://www.iana.org/c')", new: 1, selects: true)
        // Real mouse events: a page's own can't carry ⌘.
        let stage = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        web.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        stage.contentView = web
        stage.orderFrontRegardless()
        for (name, down, up, flags) in [("⌘-click, same site", NSEvent.EventType.leftMouseDown, NSEvent.EventType.leftMouseUp, NSEvent.ModifierFlags.command),
                                        ("wheel button, same site", .otherMouseDown, .otherMouseUp, [])] {
            web.loadHTMLString("<a href='https://app.example.com/\(down.rawValue)' style='position:fixed;inset:0'>x</a><script>const wheel=()=>1</script>", baseURL: source.url)
            try? await Task.sleep(for: .milliseconds(600))
            settings.selectedTab = source
            let before = links().count
            for type in [down, up] {
                if let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: 200, y: 150), modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: stage.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == down ? 1 : 0) {
                    let cg = e.cgEvent
                    if down == .otherMouseDown { cg?.setIntegerValueField(.mouseEventButtonNumber, value: 2) }
                    let sent = down == .otherMouseDown ? cg.flatMap(NSEvent.init(cgEvent:)) ?? e : e
                    switch type {
                    case .leftMouseDown: web.mouseDown(with: sent)
                    case .leftMouseUp: web.mouseUp(with: sent)
                    case .otherMouseDown: web.otherMouseDown(with: sent)
                    default: web.otherMouseUp(with: sent)
                    }
                }
            }
            try? await Task.sleep(for: .milliseconds(700))
            print(links().count == before + 1 && settings.selectedTab.id == source.id ? "ok  " : "FAIL", name, "new", links().count - before)
        }
        await step("same site stays", "link('https://app.example.com/elsewhere')", new: 0, selects: false)
        await step("sign-in stays", "link('https://accounts.google.com/x')", new: 0, selects: false, stays: false)
        print(settings.visibleTabs.filter { $0.id.hasPrefix("diag") || $0.source != nil }.map { $0.source == nil ? $0.id : "link" } == ["diag-source"] + links().map { _ in "link" } + ["diag-other"] ? "ok  " : "FAIL", "beside their source")
        if let first = links().first {
            settings.openLink(URL(string: "https://www.iana.org/deep")!, from: first, background: false, model: model)
            print(settings.selectedTab.source == source.id ? "ok  " : "FAIL", "a link of a link: the same source")
            settings.removeCustomTab(settings.selectedTab)
            print(settings.selectedTab.id == source.id ? "ok  " : "FAIL", "closing goes back to the source")
        }
        settings.selectedTab = links().last ?? source
        let bar = WebAppSwitcher(settings: settings, web: WebActivity()).padding(14).background(Color.black).environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: bar)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame.offsetBy(dx: -4000, dy: -4000), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(600))
        print("bar width:", Int(host.fittingSize.width))
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
        }
        for i in 0..<10 { settings.openLink(URL(string: "https://www.iana.org/many\(i)")!, from: source, background: true, model: model) }
        print(links().count == LinkTabs.limit ? "ok  " : "FAIL", "no more than \(LinkTabs.limit)")
        settings.removeCustomTab(source)
        print(settings.customTabs.map(\.id) == ["diag-other"] ? "ok  " : "FAIL", "the source closes with its links")
    }

    /// A page hands over a picture in every way ChatGPT might: it's saved, and the page stays.
    static func webFiles() async {
        final class Before: NSObject, WKNavigationDelegate { // as it was: everything allowed
            func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) { decisionHandler(.allow) }
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("aiisland-web-files", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var asked: [String] = []
        WebDownloads.shared.choose = { name in asked.append(name); return folder.appendingPathComponent("\(asked.count)-" + name) }
        let page = """
        <canvas id=c width=40 height=30></canvas><script>
        c.getContext('2d').fillRect(0,0,9,9);
        const blob = f => c.toBlob(b => f(URL.createObjectURL(b)));
        const click = (u, set) => { const a = document.createElement('a'); a.href = u; set(a); document.body.append(a); a.click(); };
        const ways = {
          save: () => blob(u => click(u, a => a.download = 'photo.png')),
          open: () => blob(u => location.href = u),
          newTab: () => blob(u => click(u, a => a.target = '_blank')),
          data: () => click(c.toDataURL(), a => a.download = 'data.png') };
        </script>
        """
        let before = Before(), pool = RemoteWebViewPool.shared
        for (label, old) in [("before", true), ("now", false)] {
            for way in ["save", "open", "newTab", "data"] {
                let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
                web.configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
                web.navigationDelegate = old ? before : pool
                if !old { web.uiDelegate = pool }
                web.loadHTMLString(page, baseURL: URL(string: "https://chatgpt.com/"))
                try? await Task.sleep(for: .milliseconds(700))
                let count = asked.count
                _ = try? await web.evaluateJavaScript("ways.\(way)(); 1")
                try? await Task.sleep(for: .milliseconds(1200))
                let stays = (try? await web.evaluateJavaScript("typeof ways")) as? String == "object"
                let file = asked.count > count ? (try? Data(contentsOf: folder.appendingPathComponent("\(asked.count)-" + asked[asked.count - 1]))).flatMap(NSImage.init(data:)) : nil
                print("\(label) \(way): page \(stays ? "stays" : "GONE, now " + String((web.url?.absoluteString ?? "nothing").prefix(30))), saved \(file.map { "\(Int($0.size.width))×\(Int($0.size.height))" } ?? "no")",
                      old ? "" : stays && file != nil ? "→ pass" : "→ FAIL")
            }
        }
        // A closed tab lets go of its page.
        let settings = AppSettings.shared, saved = settings.customTabs, selected = settings.selectedTab
        let tab = WebTab(id: "diag-files", title: "Diag", urlString: "https://example.com/diag")
        settings.customTabs.append(tab)
        weak var view: RemoteWebView?
        autoreleasepool { view = pool.webView(for: tab, model: IslandViewModel()) }
        let there = view != nil
        settings.removeCustomTab(tab)
        try? await Task.sleep(for: .seconds(1))
        print("closed tab's page let go →", there && view == nil ? "pass" : "FAIL")
        settings.customTabs = saved
        settings.selectedTab = selected
        try? FileManager.default.removeItem(at: folder)
    }

    static func heights() async {
        let settings = AppSettings.shared, web = WebActivity(), old = settings.selectedTab
        let claude = ChatStore(backend: ClaudeBackend()), codex = ChatStore(backend: CodexBackend())
        let island = IslandController(activity: DesktopActivity(), web: web, codex: codex, claude: claude, settings: settings)
        await claude.connect()
        guard let page = settings.visibleTabs.first(where: { !$0.isNative }), let chat = claude.threads.first?.id else { print("needs a web tab and a chat"); return }
        await claude.open(chat)
        let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 1442, height: 935), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: ExpandedIslandView(model: island.model, web: web, codex: codex, claude: claude, settings: settings))
        window.orderFrontRegardless()
        settings.selectedTab = WebTab.claude
        try? await Task.sleep(for: .seconds(1.5))
        func texts(_ v: NSView) -> [MarkdownTextView] { ((v as? MarkdownTextView).map { [$0] } ?? []) + v.subviews.flatMap(texts) }
        var bad = 0, looked = 0, loose = 0
        func look(_ when: String) {
            for t in texts(window.contentView!) where !t.isHiddenOrHasHiddenAncestor && !t.string.isEmpty {
                guard let lm = t.layoutManager, let tc = t.textContainer else { continue }
                lm.ensureLayout(for: tc)
                let copy = MarkdownTextView(usingTextLayoutManager: false) // laid out afresh: the truth
                copy.textContainer?.lineFragmentPadding = 0
                copy.textStorage?.setAttributedString(t.attributedString())
                let needs = max(ceil(lm.usedRect(for: tc).height), ceil(copy.measure(at: t.frame.width).height)), has = t.frame.height
                if abs(needs - has) > 1.5, needs < has { loose += 1 }
                looked += 1
                guard needs > has + 1 else { continue }
                bad += 1
                if bad <= 12 { print(String(format: "  %@: needs %.0f, has %.0f, wraps at %.0f, is %.0f wide: %@", when, needs, has, tc.containerSize.width, t.frame.width, String(t.string.prefix(30)))) }
            }
        }
        let words = "Готово: остров собран под новую систему и установлен, лишняя копия удалена, а всё остальное осталось как было раньше".split(separator: " ")
        for round in 0..<6 {
            var text = ""
            for i in 0..<36 {
                text += i % 9 == 0 ? "\n\n**Часть \(i)**\n" : i % 3 == 0 ? "\n- " : " "
                text += words[(i * 5 % words.count)...].prefix(5).joined(separator: " ")
                claude.upsert(chat, ChatEntry(id: "diag\(round)", kind: .agent, text: text))
                if round == 1, i == 10 { settings.selectedTab = page }
                if round == 1, i == 30 { settings.selectedTab = WebTab.claude }
                if round == 2 { window.setContentSize(NSSize(width: 1442 - Double(i) * 18, height: 935)) }
                if round == 3 { window.setContentSize(NSSize(width: 812 + Double(i) * 18, height: 935)) }
                if round == 4, i % 6 == 0 { window.setContentSize(NSSize(width: i % 12 == 0 ? 700 : 1442, height: 935)) }
                try? await Task.sleep(for: .milliseconds(60))
                look("round \(round) step \(i)")
            }
            claude.upsert(chat, ChatEntry(id: "diag\(round)-next", kind: .nextStep, text: "Recap of the turn, two lines long when the island is narrow."))
            try? await Task.sleep(for: .milliseconds(300))
            look("round \(round) end")
        }
        print("texts looked at: \(looked), too little room: \(bad), too much: \(loose)")
        settings.selectedTab = old
    }

    static func behind() async {
        let settings = AppSettings.shared, web = WebActivity(), old = settings.selectedTab
        let claude = ChatStore(backend: ClaudeBackend()), codex = ChatStore(backend: CodexBackend())
        let island = IslandController(activity: DesktopActivity(), web: web, codex: codex, claude: claude, settings: settings)
        await claude.connect()
        guard let page = settings.visibleTabs.first(where: { !$0.isNative }), let chat = claude.threads.first?.id else { print("needs a web tab and a chat"); return }
        await claude.open(chat)
        func cpu() -> Double {
            var info = thread_basic_info(), count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
            let me = mach_thread_self()
            defer { mach_port_deallocate(mach_task_self_, me) }
            _ = withUnsafeMutablePointer(to: &info) { p in p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(me, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) } }
            return Double(info.user_time.seconds + info.system_time.seconds) * 1000 + Double(info.user_time.microseconds + info.system_time.microseconds) / 1000
        }
        let window = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 1442, height: 935), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: ExpandedIslandView(model: island.model, web: web, codex: codex, claude: claude, settings: settings).frame(width: 1442, height: 935))
        window.orderFrontRegardless()
        settings.selectedTab = WebTab.claude
        try? await Task.sleep(for: .seconds(2))
        for tab in [WebTab.claude, page] {
            settings.selectedTab = tab
            try? await Task.sleep(for: .seconds(4))
            for (name, writing) in [("quiet", false), ("a chat writing", true)] {
                let start = cpu(), t0 = CFAbsoluteTimeGetCurrent()
                var worst = 0.0, text = ""
                for i in 0..<40 {
                    if writing {
                        text += "word \(i) of an answer that goes on, "
                        claude.upsert(chat, ChatEntry(id: "diag", kind: .agent, text: text))
                        if i % 8 == 0 { claude.upsert(chat, ChatEntry(id: "diag-tool\(i)", kind: .command, text: "ls", title: "Ran `ls`")); claude.bump(chat) }
                    }
                    let was = cpu()
                    try? await Task.sleep(for: .milliseconds(100))
                    worst = max(worst, cpu() - was)
                }
                let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
                print(String(format: "%@ on screen, %@: main thread %.1f%%, worst update %.0f ms", tab.isNative ? "chat" : "page", name, (cpu() - start) / ms * 100, worst))
            }
        }
        // The whole island as in the app, a chat at work shown beside the notch (covered while it's open).
        let root = NSWindow(contentRect: NSRect(x: -6000, y: -6000, width: 1442, height: 935), styleMask: [.borderless], backing: .buffered, defer: false)
        island.model.isExpanded = true; island.model.contentVisible = true; island.model.wingContentVisible = true
        root.contentView = NSHostingView(rootView: IslandRootView(model: island.model, web: web, codex: codex, claude: claude, settings: settings).frame(width: 1442, height: 935))
        window.contentView = nil
        root.orderFrontRegardless()
        try? await Task.sleep(for: .seconds(3))
        for on in [false, true] {
            island.model.notchBars = on ? [NotchBar(id: "a", tab: "claude", color: AIColor.claude, progress: 0.4, state: .running, chat: "a")] : []
            try? await Task.sleep(for: .seconds(1))
            let start = cpu(), t0 = CFAbsoluteTimeGetCurrent()
            try? await Task.sleep(for: .seconds(3))
            print(String(format: "open island, page on screen, %@: main thread %.1f%%", on ? "a chat at work" : "nothing at work", (cpu() - start) / (CFAbsoluteTimeGetCurrent() - t0) / 10))
        }
        window.contentView = NSHostingView(rootView: ExpandedIslandView(model: island.model, web: web, codex: codex, claude: claude, settings: settings).frame(width: 1442, height: 935))
        root.contentView = nil
        try? await Task.sleep(for: .seconds(1))
        // Back to the chat: all of what was written meanwhile is there.
        claude.upsert(chat, ChatEntry(id: "diag-last", kind: .agent, text: "the very last words"))
        let t = cpu()
        settings.selectedTab = WebTab.claude
        try? await Task.sleep(for: .milliseconds(400))
        func texts(_ v: NSView) -> [String] { ((v as? NSTextView).map { [$0.string] } ?? []) + v.subviews.flatMap(texts) }
        print("back: caught up", texts(window.contentView!).contains { $0.contains("the very last words") }, String(format: "| main thread %.0f ms", cpu() - t))
        if let out = ProcessInfo.processInfo.environment["AIISLAND_DIAG_PNG"], let v = window.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
        }
        settings.selectedTab = old
    }

    private static func webMask() async {
        let html = """
        <html><body style="margin:0;overflow:hidden;background:#222">
        <div style="position:fixed;inset:0;display:grid;grid-template-columns:repeat(8,1fr);gap:6px">
        \((0..<64).map { "<div style='background:hsl(\($0 * 23 % 360),60%,50%);height:80px;border-radius:8px'></div>" }.joined())</div>
        <div style="position:fixed;inset:0;backdrop-filter:blur(24px);background:rgba(0,0,0,.55)"></div>
        <div id=pic style="position:fixed;left:15%;top:15%;width:70%;height:70%;border-radius:12px;
          background:linear-gradient(135deg,#4af,#fa4);animation:z 1.2s ease-in-out infinite alternate"></div>
        <style>@keyframes z{from{transform:scale(.9) translateX(-20px)}to{transform:scale(1.05) translateX(20px)}}</style>
        <script>let n=0;(function f(){n++;requestAnimationFrame(f)})();setInterval(()=>{document.title=String(n);n=0},1000)</script>
        </body></html>
        """
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 760, height: 560))
        web.loadHTMLString(html, baseURL: nil)
        let screen = NSScreen.main!.visibleFrame
        let window = NSWindow(contentRect: NSRect(x: screen.minX + 20, y: screen.minY + 20, width: 800, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = .statusBar
        window.orderFrontRegardless()
        func pids(_ name: String) -> [String] {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep"); p.arguments = ["-x", name]
            let out = Pipe(); p.standardOutput = out; try? p.run(); p.waitUntilExit()
            return String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.split(separator: "\n").map(String.init) ?? []
        }
        func cpu() -> String {
            let ws = pids("WindowServer"), wc = pids("com.apple.WebKit.WebContent").suffix(1), me = String(getpid())
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/top")
            p.arguments = ["-l", "2", "-s", "4", "-stats", "pid,cpu"] + (ws + wc + [me]).flatMap { ["-pid", $0] }
            let out = Pipe(); p.standardOutput = out; try? p.run(); p.waitUntilExit()
            let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let last = text.components(separatedBy: "PID").last ?? ""
            var parts: [String] = []
            for line in last.split(separator: "\n") {
                let f = line.split(separator: " ", omittingEmptySubsequences: true)
                guard f.count >= 2 else { continue }
                let name = ws.contains(String(f[0])) ? "WindowServer" : wc.contains(String(f[0])) ? "page" : f[0] == Substring(me) ? "island" : nil
                if let name { parts.append("\(name) \(f[1])%") }
            }
            return parts.joined(separator: ", ")
        }
        let shape = IslandShape(topRadius: 8, bottomRadius: 24)
        let variants: [(String, AnyView)] = [
            ("plain", AnyView(MaskProbeWeb(web: web).padding(.horizontal, 8))),
            ("island mask", AnyView(MaskProbeWeb(web: web).padding(.horizontal, 8).mask(alignment: .top) { shape })),
            ("rounded clip", AnyView(MaskProbeWeb(web: web).padding(.horizontal, 8).clipShape(RoundedRectangle(cornerRadius: 24)))),
        ]
        for (name, view) in variants {
            window.contentView = NSHostingView(rootView: view.frame(width: 776, height: 560).padding(12))
            try? await Task.sleep(for: .seconds(2.5))
            let usage = cpu()
            let fps = (try? await web.evaluateJavaScript("document.title")) as? String ?? "?"
            print("\(name): \(usage), page \(fps) fps")
        }
        window.orderOut(nil)
    }

    private static func chat() async {
        let store = ChatStore(backend: CodexBackend()), id = "diag"
        store.simulateChat(id)
        func item(_ i: [String: Any]) { store.simulate("item/completed", ["threadId": id, "item": i]) }
        for n in 0..<80 {
            item(["id": "u\(n)", "type": "userMessage", "content": [["type": "text", "text": "Question \(n)"]]])
            item(["id": "c\(n)", "type": "commandExecution", "command": "/bin/zsh -lc 'git status'", "status": "completed", "exitCode": 0])
            item(["id": "a\(n)", "type": "agentMessage", "text": "## Answer \(n)\n\nSome **bold** text with `code`.\n\n- one\n- two\n\n```lua\nprint(\(n))\n```"])
        }
        let host = NSHostingView(rootView: ChatTranscript(store: store, chatID: store.selectedID ?? "", sendToken: 0).frame(width: 640, height: 520).environment(\.colorScheme, .dark))
        let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 640, height: 520), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        try? await Task.sleep(for: .seconds(1.5))
        func scrolls(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(scrolls) }
        func sensors(_ v: NSView) -> [HoverSensorView] { ((v as? HoverSensorView).map { [$0] } ?? []) + v.subviews.flatMap(sensors) }
        guard let scroll = scrolls(host).max(by: { $0.frame.height < $1.frame.height }), let doc = scroll.documentView else { return print("no scroll view") }
        func toEnd() -> Int { Int(doc.frame.height - scroll.documentVisibleRect.maxY) }
        print("opens at the end:", abs(toEnd()) < 4, "(\(toEnd()) pt away, content \(Int(doc.frame.height)) pt)")

        func shot() -> Data? {
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
            host.cacheDisplay(in: host.bounds, to: rep)
            return rep.representation(using: .png, properties: [:])
        }
        let list = sensors(host)
        func lit(at p: NSPoint) -> Int { // point in window coordinates
            for s in list { s.update(mouse: window.convertPoint(toScreen: p)) }
            return list.filter(\.hovering).count
        }
        let outside = lit(at: NSPoint(x: 320, y: 900)), margin = lit(at: NSPoint(x: 4, y: 260))
        var counts: [Int: Int] = [:]
        for y in stride(from: 5, to: 520, by: 3) { counts[lit(at: NSPoint(x: 120, y: CGFloat(y))), default: 0] += 1 }
        let before = shot()
        _ = lit(at: list.lazy.map { $0.convert(NSPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: nil) }.first { (50...470).contains($0.y) } ?? .zero)
        try? await Task.sleep(for: .milliseconds(400))
        print("hover: \(list.count) sensors; lit outside: \(outside), in the margin: \(margin), down a column (lit: points): \(counts.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }); highlight drawn:", before != shot())

        func stream(_ name: String) async -> (worst: Double, late: Int, farthest: Int) {
            var worst = 0.0, late = 0, farthest = 0, last = Date()
            store.simulate("turn/started", ["threadId": id, "turn": ["id": name]])
            for n in 0..<500 {
                store.simulate("item/agentMessage/delta", ["threadId": id, "itemId": name, "delta": n % 12 == 11 ? "word.\n\n" : "some **words** "])
                try? await Task.sleep(for: .milliseconds(4))
                let gap = Date().timeIntervalSince(last)
                last = Date()
                worst = max(worst, gap)
                if gap > 0.034 { late += 1 }
                farthest = max(farthest, abs(toEnd()))
            }
            store.simulate("turn/completed", ["threadId": id, "turn": ["id": name]])
            try? await Task.sleep(for: .milliseconds(300))
            return (worst * 1000, late, farthest)
        }
        let a = await stream("s1")
        print(String(format: "streaming: worst pause %.0f ms, %d over 34 ms, at most %d pt behind, ends at the end: ", a.worst, a.late, a.farthest), abs(toEnd()) < 4)

        NotificationCenter.default.post(name: .aiislandScrolledUp, object: NSNumber(true)) // as if by the wheel
        try? await Task.sleep(for: .milliseconds(50))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.documentVisibleRect.minY - 600))
        scroll.reflectScrolledClipView(scroll.contentView)
        try? await Task.sleep(for: .milliseconds(300))
        let y = scroll.documentVisibleRect.minY
        _ = await stream("s2")
        print("scrolled up stays put:", abs(scroll.documentVisibleRect.minY - y) < 2, "(moved \(Int(scroll.documentVisibleRect.minY - y)) pt)")
    }

    /// The notebook, in the folder AIISLAND_NOTES_DIR names: file round trip, checklists, a picture, the panel.
    private static func notes(out: String) async {
        guard ProcessInfo.processInfo.environment["AIISLAND_NOTES_DIR"] != nil else { return print("set AIISLAND_NOTES_DIR") }
        let red = NSImage(size: NSSize(width: 400, height: 240), flipped: false) { r in NSColor.systemTeal.setFill(); r.fill(); return true }
        let path = NotesStore.shared.addImage(red) ?? "?"
        let text = "# Lobby\n- [ ] Park path along the fence\n- [x] Trees near the paths\n\n![](\(path))\nAfter the picture **bold** and `code`."
        NotesStore.shared.save(text, now: true)
        let model = IslandViewModel()
        let panel = NotesPanel(model: model, expanded: false, toggleExpanded: {}, close: {})
        let host = NSHostingView(rootView: panel.frame(width: 340, height: 420).environment(\.colorScheme, .dark))
        let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 340, height: 420), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        try? await Task.sleep(for: .seconds(1))
        func find<T: NSView>(_ v: NSView) -> T? { (v as? T) ?? v.subviews.lazy.compactMap { find($0) }.first }
        guard let tv: NotesTextView = find(host), let storage = tv.textStorage else { return print("no editor") }
        if let lm = tv.layoutManager, let tc = tv.textContainer {
            var at = 0
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { v, r, _ in if v != nil { at = r.location } }
            let rect = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: NSRange(location: at, length: 1), actualCharacterRange: nil), in: tc)
            let mid = NSPoint(x: rect.midX + tv.textContainerOrigin.x, y: rect.midY + tv.textContainerOrigin.y)
            let screen = window.convertPoint(toScreen: tv.convert(mid, to: nil))
            let text = window.convertPoint(toScreen: tv.convert(NSPoint(x: 30, y: 20), to: nil))
            print("hand over picture:", tv.cursor(atScreen: screen) == .pointingHand, "| text cursor over text:", tv.cursor(atScreen: text) == .iBeam)
        }
        print("round trip unchanged:", NotesFormat.markdown(storage) == text, "| picture shown:", storage.containsAttachments)
        // Enter on a checklist line → new unticked item.
        let end = (tv.string as NSString).range(of: "fence").upperBound
        tv.setSelectedRange(NSRange(location: end, length: 0))
        _ = tv.delegate?.textView?(tv, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        print("new checklist item:", tv.string.contains("fence\n- [ ] \n- [x]"))
        await notesMenu(tv, in: window)
        // Ticking.
        let box = (tv.string as NSString).range(of: "[ ] Park")
        if let mark = NotesStyle.checkbox(in: tv.string, at: box.location + 1) {
            _ = tv.perform(ListEditing.Edit(range: mark, text: "[x]", selection: tv.selectedRange()))
        }
        print("ticked:", tv.string.contains("- [x] Park"))
        try? await Task.sleep(for: .milliseconds(800))
        let saved = (try? String(contentsOf: NotesStore.shared.file, encoding: .utf8)) ?? ""
        print("saved to file:", saved.contains("- [x] Park") && saved.contains("![](\(path))"))
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
        }
    }

    /// The right-click menu's formatting, item by item, on scratch text; puts the text back after.
    private static func notesMenu(_ tv: NotesTextView, in window: NSWindow) async {
        let kept = tv.string, storage = tv.textStorage!, before = NSAttributedString(attributedString: storage)
        let event = NSEvent.mouseEvent(with: .rightMouseDown, location: tv.convert(NSPoint(x: 30, y: 20), to: nil), modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        print("menu:", (tv.menu(for: event)?.items ?? []).map { $0.isSeparatorItem ? "—" : $0.title + ($0.submenu.map { "(" + $0.items.map(\.title).joined(separator: ",") + ")" } ?? "") }.joined(separator: " | "))
        // "<" and ">" stand for the selection's ends, or "|" for the cursor.
        func check(_ path: [String], _ from: String, _ to: String) {
            let s = from as NSString
            var a = s.range(of: "|"), b = a
            if a.location == NSNotFound { a = s.range(of: "«"); b = s.range(of: "»"); b.location -= 1 }
            tv.selectAll(nil)
            tv.insertText(from.filter { !"|«»".contains($0) }, replacementRange: tv.selectedRange())
            tv.setSelectedRange(NSRange(location: a.location, length: b.location - a.location))
            var items = tv.formattingItems(at: nil)
            for name in path.dropLast() { items = items.first { $0.title == name }?.submenu?.items ?? [] }
            guard let item = items.first(where: { $0.title == path.last }), let action = item.representedObject as? GroupMenuAction else { return print("  no item", path) }
            action.fire()
            let cursor = to.contains("|") ? (to as NSString).range(of: "|").location : nil
            let ok = tv.string == to.filter { $0 != "|" } && (cursor == nil || tv.selectedRange() == NSRange(location: cursor!, length: 0))
            print(ok ? "  ok  " : "  FAIL", path.joined(separator: " > "), ok ? "" : "→ \(tv.string.debugDescription) \(tv.selectedRange())")
        }
        check(["Heading", "Large"], "Plan|", "# Plan|")
        check(["Heading", "Medium"], "# Plan|", "## Plan|")
        check(["Heading", "Medium"], "## Plan|", "Plan|")
        check(["Heading", "Small"], "- [ ] «a\n\nb»", "### a\n\n### b")
        check(["Heading", "Plain Text"], "1. a|", "a|")
        check(["Bold"], "one «two» three", "one **two** three")
        check(["Bold"], "one **«two»** three", "one two three")
        check(["Bold"], "- «one\n- two»", "- **one**\n- **two**")
        check(["Italic"], "«one»", "*one*")
        check(["Code"], "«one»", "`one`")
        check(["Code"], "«one\ntwo»\nx", "```\none\ntwo\n```\nx")
        check(["Strikethrough"], "- one|", "- ~~one~~")
        check(["Bulleted List"], "- [ ] a|", "- a|")
        check(["Bulleted List"], "# a|", "- a|")
        check(["Numbered List"], "«a\nb»", "1. a\n2. b")
        check(["Checkmark"], "## a|", "- [ ] a|")
        check(["Add Link"], "see «docs» now", "see [docs](|) now")
        check(["Add Link"], "see |", "see [link](|)")
        check(["Remove Link"], "see [do|cs](https://a.com/x) now", "see docs now")
        check(["Edit Link Address"], "[do|cs](https://a.com)", "[docs](https://a.com)")
        print("  address selected:", (tv.string as NSString).substring(with: tv.selectedRange()) == "https://a.com")
        // Back, and pictures survive an edit over their lines (and its undo).
        storage.setAttributedString(before)
        tv.didChangeText()
        let file = NotesFormat.markdown(storage)
        try? await Task.sleep(for: .milliseconds(100)) // everything above was one step of undo
        tv.undoManager?.removeAllActions()
        tv.selectAll(nil)
        tv.toggleList(numbered: false)
        print("  picture kept in a list:", NotesFormat.markdown(storage).contains("![](images/") && NotesFormat.markdown(storage).contains("After the picture"))
        tv.undoManager?.undo()
        print("  picture kept after undo:", NotesFormat.markdown(storage) == file)
        if NotesFormat.markdown(storage) != file { print(NotesFormat.markdown(storage).debugDescription, file.debugDescription) }
        storage.setAttributedString(before)
        tv.didChangeText()
        print("  text put back:", tv.string == kept)
    }

    /// A project's notes in a scratch project (AIISLAND_NOTES_DIR/project): tabs, an agent's edits, merging, links.
    private static func projectNotes(_ out: String) async {
        guard let dir = ProcessInfo.processInfo.environment["AIISLAND_NOTES_DIR"] else { return print("set AIISLAND_NOTES_DIR") }
        let project = dir + "/project", file = URL(fileURLWithPath: project + "/ISLAND.md")
        try? FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: file)
        let kept = ProjectNotebook.shared.picked
        defer { ProjectNotebook.shared.picked = kept }
        ProjectNotebook.shared.picked = true
        func disk() -> String { (try? String(contentsOf: file, encoding: .utf8)) ?? "" }
        func agent(_ text: String, atomically: Bool = true) { try? text.write(to: file, atomically: atomically, encoding: .utf8) }

        let base = "a\nb\nc\nd"
        print("merge apart:", NotesStore.merge(base: base, mine: "a!\nb\nc\nd", theirs: "a\nb\nc\nd\ne") == "a!\nb\nc\nd\ne")
        print("merge same line:", NotesStore.merge(base: base, mine: "a\nmine\nc\nd", theirs: "a\ntheirs\nc\nd") == "a\ntheirs\nmine\nc\nd")
        print("merge both at the end:", NotesStore.merge(base: base, mine: base + "\nmine", theirs: base + "\ntheirs") == base + "\ntheirs\nmine")

        let model = IslandViewModel()
        let host = NSHostingView(rootView: NotesPanel(model: model, folder: project, expanded: false, toggleExpanded: {}, close: {})
            .frame(width: 340, height: 300).environment(\.colorScheme, .dark))
        let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 340, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(600))
        func find<T: NSView>(_ v: NSView) -> T? { (v as? T) ?? v.subviews.lazy.compactMap { find($0) }.first }
        func editor() -> NotesTextView? { find(host) }
        print("no file, no tabs:", !ProjectNotebook.shared.exists, "| can be started:", editor()?.coordinator?.startProject != nil)
        let tasks = (1...30).map { "- [ ] Task \($0)" }.joined(separator: "\n")
        agent("# Этапы\n- [ ] Собрать прототип\n- [x] Выбрать название\n\n# Launch plan\n\(tasks)\n\n# Сроки 2027\n- [ ] 15 января: показать")
        try? await Task.sleep(for: .milliseconds(700))
        print("an agent's file shows by itself:", ProjectNotebook.shared.exists && editor()?.string.contains("прототип") == true)
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
        }
        agent(disk().replacingOccurrences(of: "прототип", with: "прототип сегодня"), atomically: false)
        try? await Task.sleep(for: .milliseconds(500))
        print("written in place shows:", editor()?.string.contains("прототип сегодня") == true)
        if let tv = editor() {
            tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
            tv.insertText("\n- [ ] typed by the user", replacementRange: tv.selectedRange())
            agent("- [ ] from the agent\n" + disk())
            try? await Task.sleep(for: .milliseconds(1100))
            let text = disk()
            print("typed while the agent wrote, both kept:", text.hasPrefix("- [ ] from the agent") && text.hasSuffix("typed by the user") && editor()?.string == text)
        }
        // A link in a chat, as an agent writes it.
        for (link, heading) in [("ISLAND.md#сроки-2027", "Сроки 2027"), ("ISLAND.md#launch-plan", "Launch plan"), (file.path + "#этапы", "Этапы")] {
            let text = MarkdownText.inline("Записал: [тут](\(link)).", font: .systemFont(ofSize: 13), color: .labelColor, folder: project)
            var url: URL?, asked: String?
            text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { v, _, _ in url = v as? URL ?? url }
            let watch = NotificationCenter.default.addObserver(forName: .aiislandOpenProjectNotes, object: nil, queue: nil) { asked = $0.object as? String }
            if let url { _ = LinkOpener.open(url, folder: project) }
            NotificationCenter.default.removeObserver(watch)
            ProjectNotebook.shared.open(asked ?? "")
            try? await Task.sleep(for: .milliseconds(400))
            guard let tv = editor(), let range = ProjectNotes.range(of: asked ?? "", in: tv.string), let lm = tv.layoutManager, let tc = tv.textContainer else { print("link \(link): not found (\(asked ?? "nothing asked"))"); continue }
            let y = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: tc).midY + tv.textContainerOrigin.y
            print("link \(link):", (tv.string as NSString).substring(with: range).hasSuffix(heading) && tv.enclosingScrollView!.documentVisibleRect.contains(NSPoint(x: 5, y: y)))
        }
        // What an agent formats: headings, links, a file beside the notes.
        try? "x".write(toFile: project + "/Запросы.md", atomically: true, encoding: .utf8)
        agent("# Поход\n- [ ] 2 мая — заполнить [Анкета](https://example.com/a/very/long/address/that/used/to/leave/a/gap/index.html) при встрече 4 мая\n"
              + "- [ ] [Черновики № 2, 6 и 5](Запросы.md)\n- [ ] [Сайт](example.com)\n- [ ] [К походу](#поход)\n")
        try? await Task.sleep(for: .milliseconds(600))
        if let tv = editor(), let lm = tv.layoutManager, let tc = tv.textContainer, let storage = tv.textStorage {
            let s = tv.string as NSString
            func rect(_ r: NSRange) -> NSRect {
                lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: r, actualCharacterRange: nil), in: tc).offsetBy(dx: tv.textContainerOrigin.x, dy: tv.textContainerOrigin.y)
            }
            func at(_ text: String) -> NSRange { s.range(of: text) }
            tv.window?.makeFirstResponder(nil)
            try? await Task.sleep(for: .milliseconds(100))
            let one = (" " as NSString).size(withAttributes: [.font: NotesStyle.font]).width
            let gap = rect(at("при встрече")).minX - rect(at("Анкета")).maxX
            print("gap after a link:", gap, "| one space:", one, gap < one * 2)
            let start = rect(at("Поход")).minX
            print("heading without #:", start < tv.textContainerOrigin.x + 2)
            tv.window?.makeFirstResponder(tv)
            tv.setSelectedRange(NSRange(location: 4, length: 0))
            try? await Task.sleep(for: .milliseconds(100))
            print("# while editing it:", rect(at("Поход")).minX > start + 5)
            tv.setSelectedRange(NSRange(location: s.length, length: 0))
            try? await Task.sleep(for: .milliseconds(100))
            print("hidden again:", abs(rect(at("Поход")).minX - start) < 1, "| text unchanged:", NotesFormat.markdown(storage) == disk())
            func cursor(_ text: String) -> NSCursor {
                let r = rect(at(text))
                return tv.cursor(atScreen: window.convertPoint(toScreen: tv.convert(NSPoint(x: r.midX, y: r.midY), to: nil)))
            }
            print("hand over links:", cursor("Анкета") == .pointingHand && cursor("Черновики") == .pointingHand, "| not over text:", cursor("заполнить") == .iBeam)
            func link(_ text: String) -> URL? { storage.attribute(.link, at: at(text).location, effectiveRange: nil) as? URL }
            let named = link("Черновики")
            print("file link:", named?.isFileURL == true && named?.lastPathComponent == "Запросы.md" && LinkOpener.file(for: named!, folder: project) != nil, named?.path ?? "-", "| site:", link("Сайт")?.absoluteString ?? "-",
                  "| own heading:", link("К походу")?.fragment(percentEncoded: false) ?? "-", link("К походу")?.lastPathComponent ?? "-")
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out.replacingOccurrences(of: ".png", with: "-links.png")))
            }
        }
        // A click on a heading: nothing below it moves, the click only places the cursor. Dots, code, bold.
        agent("# После двух недель в саду\n- [ ] Сравнить две дорожки в будни\n- [ ] Решить, нужна ли ещё одна скамейка\n\n"
              + "- первый пункт\n- второй пункт, такой длинный, что переносится на другую строку\n  - вложенный\n\nСообщение `вот такое` и **жирное** слово")
        try? await Task.sleep(for: .milliseconds(600))
        if let tv = editor(), let lm = tv.layoutManager, let tc = tv.textContainer {
            window.makeFirstResponder(nil)
            try? await Task.sleep(for: .milliseconds(100))
            func rect(_ text: String) -> NSRect {
                lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: (tv.string as NSString).range(of: text), actualCharacterRange: nil), in: tc)
                    .offsetBy(dx: tv.textContainerOrigin.x, dy: tv.textContainerOrigin.y)
            }
            func shot(_ name: String) {
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out.replacingOccurrences(of: ".png", with: name + ".png")))
            }
            func click(_ text: String) {
                let r = rect(text), at = tv.convert(NSPoint(x: r.midX, y: r.midY), to: nil)
                func event(_ type: NSEvent.EventType) -> NSEvent? {
                    NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                }
                guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return }
                NSApp.postEvent(up, atStart: false)
                window.makeFirstResponder(tv) // as the window does with a click
                tv.mouseDown(with: down)
            }
            shot("-marks")
            let lines = ["Сравнить", "Решить", "первый", "вложенный", "Сообщение"], before = lines.map { rect($0).minY }, code = rect("вот такое").minX
            for round in 1...3 {
                click("недель")
                try? await Task.sleep(for: .milliseconds(150))
                let same = zip(lines, before).allSatisfy { abs(rect($0).minY - $1) < 0.5 }
                let caret = tv.selectedRange(), word = (tv.string as NSString).range(of: "недель")
                print("click on a heading \(round): lines stay", same, "| only the cursor:", caret.length == 0 && NSLocationInRange(caret.location, word),
                      "| scroll:", tv.enclosingScrollView!.contentView.bounds.minY == 0)
                if round == 1 { shot("-heading") }
                click("Сообщение")
                try? await Task.sleep(for: .milliseconds(150))
                if round == 1 {
                    print("` shown while editing:", rect("вот такое").minX > code + 3)
                    tv.scrollRangeToVisible(NSRange(location: (tv.string as NSString).length, length: 0))
                    shot("-code"); window.makeFirstResponder(nil)
                    try? await Task.sleep(for: .milliseconds(150))
                    shot("-code2")
                    tv.scroll(.zero)
                }
            }
            print("file unchanged:", tv.textStorage.map { NotesFormat.markdown($0) } == disk() && disk().contains("- первый"))
        }
        try? ProjectNotes.instructions(project)?.write(toFile: dir + "/instructions.txt", atomically: true, encoding: .utf8)
        try? FileManager.default.removeItem(at: file)
        try? await Task.sleep(for: .milliseconds(500))
        print("file removed, back to General:", !ProjectNotebook.shared.exists)
    }

    /// The crash from Dec 8: type in the message box, the box is cleared (message sent), then ⌘Z in a web
    /// page undoes through the window's undo manager. Must not crash.
    private static func undo() async {
        var draft = ""
        let field = ComposerField(text: Binding(get: { draft }, set: { draft = $0 }), height: .constant(22), isFocused: .constant(false),
                                  placeholder: "", focusToken: 0, onSubmit: {}, onAttachImages: { _ in }, onType: {})
        let host = NSHostingView(rootView: field.frame(width: 300, height: 60))
        let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 300, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(400))
        func find(_ v: NSView) -> NSTextView? { (v as? NSTextView) ?? v.subviews.lazy.compactMap(find).first }
        guard let tv = find(host) else { return print("no text view") }
        window.makeFirstResponder(tv)
        tv.insertText("hello there", replacementRange: tv.selectedRange())
        tv.breakUndoCoalescing()
        FileHandle.standardError.write("typed: \(tv.string) | window undo steps: \(window.undoManager?.canUndo == true ? "some" : "none")\n".data(using: .utf8)!)
        tv.string = "" // what clearing the box after sending does
        window.makeFirstResponder(nil) // focus moves to the page
        window.undoManager?.undo() // the page's ⌘Z
        FileHandle.standardError.write("undo through the window: no crash\n".data(using: .utf8)!)
    }

    /// Claude's chat registry: run with CLAUDE_CONFIG_DIR set to an empty folder; writes a fake chat there.
    private static func claude() async {
        guard let dir = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], dir.hasPrefix("/") else { return print("set CLAUDE_CONFIG_DIR") }
        let folder = URL(fileURLWithPath: dir).appendingPathComponent("sessions")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("1.json")
        func write(_ status: String, _ reason: String? = nil) async {
            var o: [String: Any] = ["sessionId": "s", "pid": Int(getpid()), "kind": "interactive", "status": status, "name": "Test", "bridgeSessionId": "session_x"]
            o["waitingFor"] = reason
            try? JSONSerialization.data(withJSONObject: o).write(to: file)
            try? await Task.sleep(for: .milliseconds(700))
        }
        let activity = DesktopActivity()
        var events: [String] = []
        activity.onWaiting = { events.append("waiting(\($0.reason ?? "-"))") }
        activity.onCompleted = { title, _ in events.append("done(\(title ?? "-"))") }
        await write("idle")
        activity.start()
        for (status, reason) in [("busy", nil), ("waiting", "permission prompt"), ("busy", nil), ("waiting", "input needed"), ("waiting", "input needed"), ("busy", nil), ("idle", nil)] as [(String, String?)] {
            await write(status, reason)
            print(status, "→", activity.indicator.kind)
        }
        print("events:", events)
    }

    /// Requests from Codex → the card shown → the exact reply.
    private static func requests() {
        let store = ChatStore(backend: CodexBackend())
        func reply(_ method: String, _ params: [String: Any], _ answer: ChatAnswer, _ values: [String: String] = [:]) -> String {
            var p = params
            p["threadId"] = "t"
            store.simulateRequest(1, method, p)
            guard let a = store.approvals.last else { return "not recognised" }
            store.answer(a, answer)
            let data = (try? JSONSerialization.data(withJSONObject: a.response(answer, values: values), options: .sortedKeys)) ?? Data()
            return "\(a.isComplete(values) ? "" : "(incomplete) ")\(a.unsupported ? "(unsupported) " : "")" + (String(data: data, encoding: .utf8) ?? "")
        }
        print("command:", reply("item/commandExecution/requestApproval", ["command": "/bin/zsh -lc 'ls'"], .allowForChat))
        print("permissions:", reply("item/permissions/requestApproval", ["permissions": ["network": ["enabled": true], "fileSystem": NSNull()]], .allow))
        print("permissions declined:", reply("item/permissions/requestApproval", ["permissions": ["network": ["enabled": true]]], .decline))
        let tool: [String: Any] = ["serverName": "Roblox", "mode": "form", "message": "Run?", "_meta": ["persist": ["session"]],
                                   "requestedSchema": ["type": "object", "properties": [String: Any]()]]
        print("mcp tool:", reply("mcpServer/elicitation/request", tool, .allowForChat))
        let form: [String: Any] = ["mode": "form", "message": "Fill", "requestedSchema": ["type": "object", "required": ["n", "c"], "properties": [
            "n": ["type": "integer"], "c": ["type": "string", "enum": ["a", "b"]], "b": ["type": "boolean", "default": true]]]]
        print("mcp form:", reply("mcpServer/elicitation/request", form, .allow, ["n": "5", "c": "b"]))
        print("mcp form, empty:", reply("mcpServer/elicitation/request", form, .decline))
        print("question:", reply("item/tool/requestUserInput", ["questions": [["id": "q", "header": "h", "question": "Which?",
            "options": [["label": "A", "description": "x"]]]]], .allow, ["q": "A"]))
        print("left waiting:", store.approvals.count)
    }

    /// List editing: "|" marks the caret.
    private static func lists() {
        func run(_ input: String, _ f: (String, NSRange) -> ListEditing.Edit?) -> String {
            let at = (input as NSString).range(of: "|").location
            let text = (input as NSString).replacingOccurrences(of: "|", with: "")
            guard let e = f(text, NSRange(location: at, length: 0)) else { return "nil" }
            let out = (text as NSString).replacingCharacters(in: e.range, with: e.text) as NSString
            return out.replacingCharacters(in: NSRange(location: e.selection.location, length: 0), with: "|")
        }
        var bad = 0
        func expect(_ input: String, _ want: String, _ f: (String, NSRange) -> ListEditing.Edit?) {
            let got = run(input, f)
            if got != want { bad += 1; print("list FAIL", [input], "→", [got], "wanted", [want]) }
        }
        expect("1. one|", "1. one\n2. |", ListEditing.newline)
        expect("Hi\n1. one|\n2. two\n3. три\nend", "Hi\n1. one\n2. |\n3. two\n4. три\nend", ListEditing.newline)
        expect("1. on|e\n2. two", "1. on\n2. |e\n3. two", ListEditing.newline)
        expect("9) a|\n10) b", "9) a\n10) |\n11) b", ListEditing.newline)
        expect("1. one\n2. |", "1. one\n|", ListEditing.newline)
        expect("- раз|", "- раз\n- |", ListEditing.newline)
        expect("- [x] a|", "- [x] a\n- [ ] |", ListEditing.newline)
        expect("1. a\n  1. b|\n2. c", "1. a\n  1. b\n  2. |\n2. c", ListEditing.newline)
        expect("1. a\n  2. |", "1. a\n2. |", ListEditing.newline)
        expect("plain|", "nil", ListEditing.newline)
        expect("|1. a", "nil", ListEditing.newline)
        expect("1. a\n2. b|", "1. a\n  1. b|") { ListEditing.indent($0, $1, out: false) }
        expect("1. a\n  1. b|", "1. a\n2. b|") { ListEditing.indent($0, $1, out: true) }
        expect("1. |a", "|a", ListEditing.backspace)
        expect("a|", "1. a|") { ListEditing.toggleList($0, $1, numbered: true) }
        expect("1. a|", "a|") { ListEditing.toggleList($0, $1, numbered: true) }
        expect("|", "- |") { ListEditing.toggleList($0, $1, numbered: false) }
        expect("a|", "a**|**") { ListEditing.wrap($0, $1, with: "**") }
        expect("a**|**", "a|") { ListEditing.wrap($0, $1, with: "**") }
        print("lists:", bad == 0 ? "all pass" : "\(bad) failed")
    }

    /// Pictures of the chat with a plan and with a request, saved next to the binary's working folder.
    private static func pictures() async {
        guard let i = CommandLine.arguments.firstIndex(of: "--diag-chat"), i + 1 < CommandLine.arguments.count else { return }
        let store = ChatStore(backend: CodexBackend()), id = "diag"
        store.simulateChat(id)
        store.simulate("item/completed", ["threadId": id, "item": ["id": "u", "type": "userMessage", "content": [["type": "text", "text": "Make the **door** open:\n1. Find `Hinge`\n2. Tween it, half a second, easing out so that it feels heavy and nice\n3. Test\n- and a bullet"]]]])
        store.simulate("turn/started", ["threadId": id, "turn": ["id": "t"]])
        store.simulate("item/completed", ["threadId": id, "item": ["id": "a", "type": "agentMessage", "text": """
        I'll tween the hinge. See [the door script](src/Door.luau:12) and [docs](https://create.roblox.com/docs) first, then this quite long [link that wraps onto the next line](https://example.com).
        ```luau
        -- open the door
        local TweenService = game:GetService("TweenService")
        local function open(door: Model, seconds: number)
            if door:GetAttribute("Open") then return end
            TweenService:Create(door.Hinge, TweenInfo.new(0.5), { CFrame = target }):Play()
        end
        ```
        """]])
        store.simulate("item/completed", ["threadId": id, "item": ["id": "f", "type": "fileChange", "status": "completed", "changes": [
            ["path": "/tmp/Door.luau", "kind": ["type": "update"], "diff": "@@ -1 +1,2 @@\n-a\n+b\n+c"], ["path": "/tmp/New.luau", "kind": ["type": "add"], "diff": "x"]]]])
        store.simulate("item/completed", ["threadId": id, "item": ["id": "m", "type": "mcpToolCall", "server": "Roblox_Studio", "tool": "screen_capture", "status": "completed"]])
        store.simulate("item/reasoning/summaryTextDelta", ["threadId": id, "delta": "**Checking the hinge script**"])
        store.simulate("turn/plan/updated", ["threadId": id, "plan": [["step": "Read the door script", "status": "completed"],
            ["step": "Tween the hinge", "status": "inProgress"], ["step": "Test in Play", "status": "pending"]]])
        let host = NSHostingView(rootView: ChatConversation(store: store, model: IslandViewModel()).background(ChatTheme.background)
            .frame(width: 640, height: 560).environment(\.colorScheme, .dark))
        let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 640, height: 560), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.orderFrontRegardless()
        func save(_ name: String) async {
            try? await Task.sleep(for: .seconds(1.2))
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]).appendingPathComponent(name))
        }
        store.drafts[id] = "Also **please**:\n1. Add a `sound`\n2. Keep it *quiet*, this one is a long item that has to wrap onto a second line to show the indent\n- done"
        await save("plan.png")
        func sensors(_ v: NSView) -> [HoverSensorView] { ((v as? HoverSensorView).map { [$0] } ?? []) + v.subviews.flatMap(sensors) }
        var links: [String] = []
        for sensor in sensors(host) where sensor.clickable {
            let r: NSRect = sensor.convert(sensor.bounds, to: host)
            if r.height < 22, r.minX > 20, r.minY < 140 { links.append("x \(Int(r.minX))–\(Int(r.maxX)) y \(Int(r.minY))–\(Int(r.maxY))") }
        }
        print("link areas near the top:", links)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("aiisland-link-test")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        try? Data().write(to: tmp.appendingPathComponent("a b.md")); try? Data().write(to: tmp.appendingPathComponent("src.md"))
        for link in ["a%20b.md", "a%20b.md#part", "src.md:12", "./a%20b.md", tmp.path + "/a%20b.md", "missing.md", "javascript:alert(1)"] {
            print("link", link.replacingOccurrences(of: tmp.path, with: "…"), "→", URL(string: link).flatMap { LinkOpener.file(for: $0, folder: tmp.path) }?.lastPathComponent ?? "nothing")
        }
        try? FileManager.default.removeItem(at: tmp)
        store.simulateRequest(7, "mcpServer/elicitation/request", ["threadId": id, "serverName": "Roblox_Studio", "mode": "form",
            "message": "Allow Roblox_Studio to run tool “execute_luau”?", "_meta": ["persist": ["session"], "tool_params": ["code": "print(workspace.Door)"]],
            "requestedSchema": ["type": "object", "properties": [String: Any]()]])
        await save("request.png")
        for a in store.approvals { store.answer(a, .decline) }
        store.simulate("turn/completed", ["threadId": id, "turn": ["id": "t", "status": "interrupted"]])
        await save("stopped.png")
        // A long, varied chat at two widths, and an empty one.
        store.simulateChat("rich")
        func add(_ item: [String: Any]) { store.simulate("item/completed", ["threadId": "rich", "item": item]) }
        add(["id": "u1", "type": "userMessage", "content": [["type": "text", "text": "Оформи лобби под парк: дорожка по краям, обводка, материалы получше"]]])
        add(["id": "a1", "type": "agentMessage", "text": "Сделаю из двора парк: проложу замкнутую дорожку вдоль забора и добавлю газоны."])
        add(["id": "c1", "type": "commandExecution", "command": "/bin/zsh -lc 'git status'", "status": "completed", "exitCode": 0])
        add(["id": "c2", "type": "commandExecution", "command": "/bin/zsh -lc 'ls'", "status": "completed", "exitCode": 0])
        add(["id": "f1", "type": "fileChange", "status": "completed", "changes": [["path": "/p/Park.luau", "kind": ["type": "update"], "diff": "@@ -1 +1,2 @@\n-a\n+b\n+c"]]])
        add(["id": "m1", "type": "mcpToolCall", "server": "Roblox_Studio", "tool": "screen_capture", "status": "completed"])
        add(["id": "c3", "type": "commandExecution", "command": "/bin/zsh -lc 'npm test'", "status": "failed", "exitCode": 1])
        add(["id": "a2", "type": "agentMessage", "text": """
        ## Готово
        Вдоль забора теперь идёт **замкнутая дорожка из тёплой брусчатки**. Скрипт в `main` (`6314178`), [посмотреть парк](park.png).

        ### Что изменилось
        1. Светлый гранит обводит дорожку и клумбы
        2. Для главной аллеи выбран сланец, вокруг глобуса круглое каменное мощение
           - лавки у входа
           - фонари через каждые 12 studs
        3. Газон без повторов

        > Открытие карты проверить не удалось: в плейсе нет `CityScreen`.

        | Зона | Материал | Статус |
        |---|---|---|
        | Дорожка | Cobblestone | готово |
        | Аллея | Slate | готово |
        | Площадка | Granite | проверить |

        ```luau
        local park = workspace.Lobby.Park -- корень
        for _, lamp in park.Lamps:GetChildren() do
            lamp.Light.Brightness = 1.4
        end
        ```
        """])
        add(["id": "u2", "type": "userMessage", "content": [["type": "text", "text": "Отлично!\n1. Добавь фонтан\n2. И деревья погуще"]]])
        add(["id": "a3", "type": "agentMessage", "text": "Добавлю фонтан в центр и уплотню деревья по краям."])
        for (name, width, height) in [("rich.png", 640.0, 1080.0), ("wide.png", 1150.0, 900.0)] {
            window.setContentSize(NSSize(width: width, height: height))
            let view = NSHostingView(rootView: ChatConversation(store: store, model: IslandViewModel()).background(ChatTheme.background).environment(\.colorScheme, .dark))
            window.contentView = view
            try? await Task.sleep(for: .seconds(1.2))
            if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]).appendingPathComponent(name))
            }
        }
        store.simulateChat("empty")
        window.setContentSize(NSSize(width: 640, height: 480))
        try? await Task.sleep(for: .seconds(1))
        if let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]).appendingPathComponent("empty.png"))
        }
    }

    /// Runs inside the real app: switches Claude ↔ Codex and records whether the page reloads or redraws.
    static func tabs(island: IslandController, settings: AppSettings, log path: String) async {
        let original = settings.selectedTab
        let start = Date()
        var lines: [String] = []
        func note(_ s: String) { lines.append(String(format: "%6.2f  ", Date().timeIntervalSince(start)) + s) }
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        settings.selectedTab = .claude
        island.expand(focusComposer: false)
        island.model.isPinned = true
        let web = RemoteWebViewPool.shared.webView(for: .claude, model: island.model)
        await wait(12)
        _ = try? await web.evaluateJavaScript("""
        window.__probe = { events: [], t: performance.now() };
        document.addEventListener('visibilitychange', () => __probe.events.push('vis:' + document.visibilityState));
        addEventListener('focus', () => __probe.events.push('focus'));
        const f = window.fetch; window.fetch = (...a) => { __probe.events.push('fetch'); return f(...a); }; 0
        """)
        func sample(_ label: String) async {
            let r = try? await web.evaluateJavaScript("""
            (() => { const e = window.__probe ? __probe.events.splice(0) : ['PAGE RELOADED'];
              const n = {}; e.forEach(x => n[x] = (n[x] || 0) + 1);
              return JSON.stringify({ path: location.pathname.slice(0, 12), chars: document.body.innerText.length, nodes: document.querySelectorAll('*').length, vis: document.visibilityState, events: n }); })()
            """)
            note("\(label): inWindow \(web.window != nil) hidden \(web.isHiddenOrHasHiddenAncestor) \(r as? String ?? "no answer")")
        }
        await sample("start")
        for away in CommandLine.arguments.contains("--quick") ? [] : [2.0, 20.0, 45.0] {
            settings.selectedTab = .codex
            await wait(away)
            await sample("after \(Int(away)) s on Codex")
            settings.selectedTab = .claude
            for d in [0.03, 0.1, 0.3, 0.6, 2.0, 4.0] { await wait(d); await sample("  back") }
        }
        // How long switching blocks the main thread.
        for _ in 0..<4 {
            for tab in [WebTab.codex, .claude] {
                let t = Date()
                settings.selectedTab = tab
                await wait(0.001)
                var worst = Date().timeIntervalSince(t), last = Date()
                while Date().timeIntervalSince(t) < 1 {
                    await wait(0.004)
                    worst = max(worst, Date().timeIntervalSince(last))
                    last = Date()
                }
                note(String(format: "switch to %@: main thread blocked %.0f ms", tab.id, worst * 1000))
            }
        }
        settings.selectedTab = .codex
        await wait(4)
        func scrolls(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(scrolls) }
        if let root = web.window?.contentView, let chat = scrolls(root).filter({ $0.frame.width > 300 }).max(by: { $0.frame.height < $1.frame.height }),
           let doc = chat.documentView {
            note("Codex history: content \(Int(doc.frame.height)) pt, \(Int(doc.frame.height - chat.documentVisibleRect.maxY)) pt from the end, overlay scroller \(chat.scrollerStyle == .overlay)")
            if let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
                root.cacheDisplay(in: root.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + ".png"))
            }
        }
        settings.selectedTab = original
        try? lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }

    private static func activity() async {
        let html = """
        <html><body><div id=c></div><script>
        setTimeout(() => { document.getElementById('c').innerHTML = '<button data-testid="stop-button">Stop</button>' }, 800);
        setTimeout(() => { document.getElementById('c').innerHTML = '' }, 2200);
        </script></body></html>
        """
        let tab = WebTab(id: "diag", title: "Diag", urlString: "data:text/html;charset=utf-8," +
                         (html.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))
        let activity = WebActivity()
        RemoteWebViewPool.shared.activity = activity
        let web = RemoteWebViewPool.shared.webView(for: tab, model: IslandViewModel())
        let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = web
        window.orderFrontRegardless()
        var last: Bool?
        for _ in 0..<40 {
            let busy = activity.busyTabs.contains("diag")
            if busy != last { print(String(format: "%.1fs", Double(0)), busy ? "busy" : "idle"); last = busy }
            try? await Task.sleep(for: .milliseconds(100))
        }
        print("finished-unseen:", activity.unseenDone.contains("diag"))
    }

    /// End-to-end Codex tab logic: new chat in a folder, one message, the reply; then deletes the chat.
    private static func codex(folder: String, prompt: String) async {
        let store = ChatStore(backend: CodexBackend())
        var busyLog: [Bool] = []
        store.onBusyChanged = { busyLog.append($0) }
        await store.connect()
        print("connected:", store.isConnected, store.lastError ?? "")
        guard let id = await store.newChat(in: URL(fileURLWithPath: folder)) else { return print("no chat") }
        store.onNeedsUser = { approval, _ in // never approves anything: shows the request, then declines it
            print("request:", approval.kind, approval.title, "|", approval.detail, "| fields:", approval.fields.map(\.id), approval.canRemember)
            store.answer(approval, .decline)
        }
        print("sent:", await store.send(prompt, images: []))
        for _ in 0..<600 where store.isRunning(id) || busyLog.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        print("busy transitions:", busyLog)
        print("account:", store.account.map { "\($0.plan), email: \($0.email != nil)" } ?? "none")
        print("limits:", store.limits.map { "\($0.label) \($0.leftPercent)% left" })
        print("tokens:", store.tokenUsage[id].map { "\($0.totalTokens) total, context \($0.contextWindow ?? 0)" } ?? "none")
        for e in store.entries[id] ?? [] { print(" ", e.kind, e.title.isEmpty ? e.text : e.title) }
        if let thread = store.selected { await store.delete(thread) }
        UserDefaults.standard.removeObject(forKey: "codexNewChatFolder") // don't leave the test folder as default
        print("test chat deleted:", !store.threads.contains { $0.id == id })
    }

    /// Claude Code engine, live: account, chat list, a new chat with these messages (approvals are
    /// always declined), the history read back from Claude Code's file, a fork, then cleanup.
    private static func claudeCode(folder: String, prompts: [String]) async {
        setvbuf(stdout, nil, _IOLBF, 0)
        let store = ChatStore(backend: ClaudeBackend())
        var busyLog: [Bool] = []
        store.onBusyChanged = { busyLog.append($0) }
        store.onNeedsUser = { approval, _ in
            print("request:", approval.kind, approval.title, "|", approval.detail.prefix(120), "| fields:", approval.fields.map(\.id), approval.canRemember)
            store.answer(approval, .decline)
        }
        let t0 = Date()
        await store.connect()
        print("connected:", store.isConnected, store.lastError ?? "", String(format: "%.1fs", Date().timeIntervalSince(t0)))
        print("account:", store.account.map { "\($0.plan), email: \($0.email != nil)" } ?? "none")
        print("models:", store.models.map { "\($0.id) \($0.efforts)" })
        print("limits:", store.limits.map { "\($0.label) \($0.leftPercent)% left, resets \($0.resetsAt.map { "\($0)" } ?? "?")" })
        print("groups:", store.limitGroups.map { "\($0.name): \($0.limits.count)" })
        print("chats:", store.threads.count, "first:", store.threads.first.map { "\($0.title.prefix(40)) @ \($0.folderName)" } ?? "none")
        if let open = store.selectedID { print("open chat entries:", store.entries[open]?.count ?? 0, "kinds:", Set((store.entries[open] ?? []).map { "\($0.kind)" }).sorted()) }
        store.modelID = store.models.first { $0.id.lowercased().contains("haiku") }?.id // cheapest for tests
        store.selectedID = nil
        guard let id = await store.newChat(in: URL(fileURLWithPath: folder)) else { return print("no chat") }
        for prompt in prompts {
            busyLog = []
            if prompt.hasPrefix("!stop:") { // stops it after a few seconds
                print("sent:", await store.send(String(prompt.dropFirst(6)), images: []))
                try? await Task.sleep(for: .seconds(3))
                print("running before stop:", store.isRunning(id))
                await store.stop()
            } else if prompt.hasPrefix("!queue:") { // a second message while the first runs
                let parts = prompt.dropFirst(7).components(separatedBy: "|")
                print("sent:", await store.send(parts[0], images: []))
                try? await Task.sleep(for: .seconds(1))
                print("sent while running:", store.isRunning(id), await store.send(parts[1], images: []))
            } else {
                print("sent:", await store.send(prompt, images: []))
            }
            for _ in 0..<1200 where store.isRunning(id) || busyLog.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            print("busy transitions:", busyLog)
        }
        print("tokens:", store.tokenUsage[id].map { "\($0.lastTokens) of \($0.contextWindow ?? 0)" } ?? "none")
        for e in store.entries[id] ?? [] { print("  live", e.kind, e.finished ? "" : "(running)", e.failed ? "(failed)" : "", (e.title.isEmpty ? e.text : e.title).prefix(100)) }
        let reread = ClaudeHistory.file(for: id).map { ClaudeHistory.entries($0) } ?? []
        print("history read back:", reread.map { "\($0.kind)" }, "same text:", reread.filter { $0.kind == .agent }.map(\.text) == (store.entries[id] ?? []).filter { $0.kind == .agent }.map(\.text))
        busyLog = []
        print("fork sent:", await store.fork(with: "What was my previous message? Quote it.", images: []))
        let forkID = store.selectedID ?? ""
        for _ in 0..<1200 where store.isRunning(forkID) || busyLog.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        print("fork:", forkID != id, store.entries[forkID]?.last { $0.kind == .agent }?.text.prefix(120) ?? "none")
        await store.refreshThreads()
        print("listed:", store.threads.contains { $0.id == id }, store.threads.contains { $0.id == forkID })
        for t in store.threads where t.id == id || t.id == forkID { await store.delete(t) }
        UserDefaults.standard.removeObject(forKey: "claudeNewChatFolder")
        UserDefaults.standard.removeObject(forKey: "claudeLastChat")
        print("deleted:", ClaudeHistory.file(for: id) == nil, ClaudeHistory.file(for: forkID) == nil)
    }
}
