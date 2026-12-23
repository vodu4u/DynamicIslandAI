import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// A web app hosted in the island: Claude Code and ChatGPT built in, plus any site the user adds
/// (e.g. Discord). Each keeps its own live page, so switching is instant and sign-ins persist.
struct WebTab: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var urlString: String
    var isBuiltIn = false
    /// An AI agent tab: the command that starts it in ACP mode ("gemini --acp"). Nil for web pages.
    var agentCommand: String?
    /// A link opened from another tab's page: that tab's id. It sits beside it and closes with it.
    var source: String?

    var url: URL { URL(string: urlString) ?? URL(string: "about:blank")! }
    var host: String { url.host?.lowercased() ?? "" }

    static let claude = WebTab(id: "claude", title: "Claude Code", urlString: "https://claude.ai/code", isBuiltIn: true)
    /// Native tab (not a web page): Codex running on this Mac via `codex app-server`.
    static let codex = WebTab(id: "codex", title: "Codex", urlString: "aiisland://codex", isBuiltIn: true)
    static let builtIns = [claude, codex]

    /// Codex always; Claude unless the claude.ai page is chosen in Settings.
    var isNative: Bool { isAgent || id == WebTab.codex.id || (id == WebTab.claude.id && AppSettings.shared.claudeTabNative) }
    var isAgent: Bool { agentCommand != nil }
    /// An AI (Claude, Codex, an added agent), as opposed to a web page the user added.
    var isAI: Bool { isBuiltIn || isAgent }

    static func agent(title: String, command: String) -> WebTab {
        WebTab(id: UUID().uuidString, title: title, urlString: "aiisland://agent", agentCommand: command)
    }

    /// Turns what the user typed ("discord.com/app") into a tab.
    static func custom(title: String, address: String) -> WebTab? {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), let host = url.host, url.scheme == "https" || url.scheme == "http" else { return nil }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return WebTab(id: UUID().uuidString, title: name.isEmpty ? host.replacingOccurrences(of: "www.", with: "") : name,
                      urlString: url.absoluteString)
    }
}

/// Tab icons: the installed apps' own icons for Claude/ChatGPT; for custom tabs the site's icon,
/// fetched once from the site itself and kept on disk.
enum TabIcons {
    private static var cache: [String: NSImage] = [:]

    static func icon(for tab: WebTab) -> NSImage? {
        if let cached = cache[tab.id] { return cached }
        var image: NSImage?
        switch tab.id {
        case WebTab.claude.id: image = appIcon("/Applications/Claude.app")
        case WebTab.codex.id:
            image = NSImage(contentsOfFile: "/Applications/ChatGPT.app/Contents/Resources/icon-codex-dark-color.png")
                ?? appIcon("/Applications/Codex.app") ?? appIcon("/Applications/ChatGPT.app")
        default: image = NSImage(contentsOf: file(for: tab))
        }
        if let image { cache[tab.id] = image }
        return image
    }

    /// Called once a custom tab's page has loaded: asks the page for its icon and stores it.
    static func fetchIfNeeded(for tab: WebTab, from web: WKWebView) {
        guard !tab.isBuiltIn, cache[tab.id] == nil, !FileManager.default.fileExists(atPath: file(for: tab).path) else { return }
        let js = """
        (document.querySelector('link[rel="apple-touch-icon"]') || document.querySelector('link[rel~="icon"][sizes]')
          || document.querySelector('link[rel~="icon"]'))?.href || (location.origin + '/favicon.ico')
        """
        web.evaluateJavaScript(js) { result, _ in
            MainActor.assumeIsolated {
                guard let href = result as? String, let url = URL(string: href) else { return }
                Task {
                    guard let (data, _) = try? await URLSession.shared.data(from: url), let image = NSImage(data: data),
                          let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
                    else { return }
                    try? png.write(to: file(for: tab))
                    cache[tab.id] = image
                    AppSettings.shared.iconsVersion += 1 // redraw the tab bar
                }
            }
        }
    }

    static func remove(_ tab: WebTab) {
        cache[tab.id] = nil
        try? FileManager.default.removeItem(at: file(for: tab))
    }

    private static func file(for tab: WebTab) -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AIIsland/TabIcons", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(tab.id + ".png")
    }

    private static func appIcon(_ path: String) -> NSImage? {
        FileManager.default.fileExists(atPath: path) ? NSWorkspace.shared.icon(forFile: path) : nil
    }
}

/// Minimal row of tab icons; one click switches, "+" adds a custom web tab.
struct WebAppSwitcher: View {
    @Bindable var settings: AppSettings
    let web: WebActivity
    /// The "+" page is open.
    var adding = false
    var onAdd: () -> Void = {}
    var onReload: (WebTab) -> Void = { _ in }
    /// A tab was clicked (also the open one: it leaves the "+" page).
    var onPick: () -> Void = {}
    /// Some chat in the tab waits for your decision.
    var waiting: (WebTab) -> Bool = { _ in false }
    /// The tab being dragged to a new place.
    @ViewState private var dragging: String?

    var body: some View {
        HStack(spacing: 4) {
            let _ = settings.iconsVersion
            let tabs = settings.tabGroups
            // Built in (Claude, Codex) | added by the user, and "+". A faint line where AIs give way to web pages.
            ForEach(Array(tabs.enumerated()), id: \.element.tab.id) { i, group in
                if i > 0, tabs[i - 1].tab.isAI != group.tab.isAI {
                    Capsule().fill(Color.ink.opacity(0.18)).frame(width: 1, height: 16).padding(.horizontal, 3)
                }
                // A page and the links opened from it, on one tray.
                HStack(spacing: 1) {
                    button(for: group.tab)
                    ForEach(group.links) { button(for: $0).transition(.scale(scale: 0.4, anchor: .leading).combined(with: .opacity)) }
                }
                .padding(.trailing, group.links.isEmpty ? 0 : 3)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.ink.opacity(group.links.isEmpty ? 0 : 0.07)))
                .animation(.spring(response: 0.3, dampingFraction: 0.8), value: group.links.map(\.id))
            }
            // With no tabs the island itself is the new-tab page: "+" shows as that page's tab.
            AddTabButton(selected: tabs.isEmpty || adding, action: { if !tabs.isEmpty { onAdd() } })
        }
    }

    private func button(for tab: WebTab) -> some View {
        WebTabButton(tab: tab, selected: !adding && settings.selectedTab.id == tab.id, busy: web.busyTabs.contains(tab.id),
                     done: web.checkedTabs.contains(tab.id), waiting: waiting(tab)) {
            settings.selectedTab = tab
            onPick()
        } reload: {
            onReload(tab)
        } remove: {
            // Claude and Codex are only hidden (+ brings them back); added tabs go.
            if tab.isBuiltIn { settings.setEnabled(tab, false) } else { settings.removeCustomTab(tab) }
        } drag: {
            // To another place: the others move over as it passes them.
            dragging = tab.id
            return tab.title
        } settings: {
            // AIs with settings of their own (Claude's; an agent's command) open them.
            tab.id == WebTab.claude.id || tab.isAgent ? { NotificationCenter.default.post(name: .aiislandOpenSettings, object: 1) } : nil
        }
        // Holding a dragged file over a tab opens it, so the file can be dropped there.
        .onDrop(of: [.fileURL, .image, .plainText, .utf8PlainText],
                delegate: TabDrop(tab: tab.id, dragging: $dragging, files: SpringLoaded { settings.selectedTab = tab }) { id in
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { settings.moveTab(id, to: tab.id) }
                })
    }
}

/// A tab of the island's top bar as a drop place: a dragged tab takes its place, a file opens it after a second.
private struct TabDrop: DropDelegate {
    let tab: String
    @Binding var dragging: String?
    let files: SpringLoaded
    let move: @MainActor (String) -> Void

    private func isFiles(_ info: DropInfo) -> Bool { info.hasItemsConforming(to: [.fileURL, .image]) }
    func validateDrop(info: DropInfo) -> Bool { isFiles(info) || dragging != nil }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: isFiles(info) ? .copy : .move) }
    func dropEntered(info: DropInfo) {
        if isFiles(info) { files.dropEntered(info: info) } else if let dragging, dragging != tab { move(dragging) }
    }
    func dropExited(info: DropInfo) { files.dropExited(info: info) }
    func performDrop(info: DropInfo) -> Bool {
        if isFiles(info) { return files.performDrop(info: info) }
        dragging = nil
        return true
    }
}

/// A tab that opens when a dragged file rests on it for a moment.
/// Separates groups in the island's top bar.
struct HeaderDivider: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 0.5).fill(Color.ink.opacity(0.16)).frame(width: 1, height: 16).padding(.horizontal, 3)
    }
}

/// "+": just the glyph until hovered, then highlighted; the whole square is clickable either way.
private struct AddTabButton: View {
    var selected = false
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color.ink.opacity(hovering || selected ? 1 : 0.6))
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.ink.opacity(selected ? 0.16 : hovering ? 0.14 : 0)))
                .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .onPointerHover(clickable: !selected) { hovering = $0 }
        .help(selected ? "New tab" : "Add a web tab (e.g. Discord)")
    }
}

struct WebTabButton: View {
    let tab: WebTab
    let selected: Bool
    let busy: Bool
    /// Finished and not looked at yet: a checkmark on the icon.
    var done = false
    /// A chat in it waits for your decision: a hand on the icon.
    var waiting = false
    let action: () -> Void
    let reload: () -> Void
    let remove: () -> Void
    var drag: () -> String = { "" }
    var settings: () -> (() -> Void)? = { nil }
    @ViewState private var hovering = false
    private var isLink: Bool { tab.source != nil }

    var body: some View {
        Button(action: action) {
            Group {
                if let icon = TabIcons.icon(for: tab) {
                    if tab.isBuiltIn {
                        // App icons already include macOS's transparent margin.
                        Image(nsImage: icon).resizable().interpolation(.high).frame(width: 21, height: 21)
                    } else {
                        // Site icons fill their square: draw them a bit smaller and rounded to match.
                        Image(nsImage: icon).resizable().interpolation(.high).frame(width: isLink ? 14 : 16.5, height: isLink ? 14 : 16.5)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                } else {
                    Image(systemName: tab.isAgent ? AgentPreset.symbol(for: tab) : "globe").font(.system(size: isLink ? 12.5 : 15, weight: .medium)).foregroundStyle(Color.ink)
                }
            }
            .frame(width: isLink ? 24 : 29, height: isLink ? 24 : 29)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.ink.opacity(selected ? 0.16 : (hovering ? 0.08 : 0))))
            .opacity(selected || hovering ? 1 : 0.55)
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .bottomTrailing) {
                TabStatus(busy: busy, done: done, waiting: waiting).offset(x: 2, y: 2)
                    .animation(.spring(response: 0.3, dampingFraction: 0.7), value: busy)
                    .animation(.spring(response: 0.3, dampingFraction: 0.7), value: done)
                    .animation(.spring(response: 0.3, dampingFraction: 0.7), value: waiting)
            }
        }
        .buttonStyle(.plain)
        .overlay(ClickOrDrag(click: action, drag: drag))
        // Links pile up: one click closes them.
        .overlay(alignment: .topTrailing) {
            if isLink, hovering {
                Button(action: remove) {
                    Image(systemName: "xmark").font(.system(size: 6, weight: .heavy)).foregroundStyle(ChatTheme.background)
                        .frame(width: 11, height: 11).background(Circle().fill(Color.ink.opacity(0.85)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain).offset(x: 1, y: -1)
            }
        }
        .onPointerHover(clickable: true) { hovering = $0 }
        .help(tab.title)
        .contextMenu {
            if let open = settings() { Button("Settings…", action: open); Divider() }
            if let service = SessionImport.Service.of(tab) {
                Button("Sign in from Your Browser…") { Task { await BrowserSignIn.run(for: service) } }
                Divider()
            }
            Button("Reload", action: reload)
            if isLink { Button("Open in Browser") { LinkOpener.leave(for: RemoteWebViewPool.shared.page(of: tab)) } }
            Button("Close", role: .destructive, action: remove)
        }
    }
}

/// A tab's state, bottom right of its icon: a blue dot while it works, a checkmark once it's done.
/// Both sit in a ring of the island's colour, so they read over any icon.
private struct TabStatus: View {
    let busy: Bool
    let done: Bool
    var waiting = false

    var body: some View {
        ZStack {
            if waiting {
                // Before "working": it can't go on without you.
                PulsingHand(size: 6.5)
                    .frame(width: 11, height: 11).background(Circle().fill(Color.orange))
                    .padding(1.2).background(Circle().fill(ChatTheme.background))
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
            } else if busy {
                Circle().fill(Color.blue).frame(width: 6, height: 6)
                    .padding(1.5).background(Circle().fill(ChatTheme.background))
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
            } else if done {
                Image(systemName: "checkmark").font(.system(size: 5, weight: .heavy)).foregroundStyle(.white)
                    .frame(width: 9, height: 9).background(Circle().fill(Color.green))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 0.8))
                    .padding(1.2).background(Circle().fill(ChatTheme.background))
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
            }
        }
    }
}

/// Each AI's own colour, so chats are told apart at a glance: the working spinner, the task list's
/// checkmarks. Agents we don't know get a quiet grey.
enum AIColor {
    static let claude = Color(red: 0.85, green: 0.47, blue: 0.34)
    static let codex = ChatTheme.accent
    static let unknown = Color(white: 0.58)
    /// By the command's first word.
    static let agents: [String: Color] = [
        "gemini": Color(red: 0.30, green: 0.56, blue: 1.0),
        "copilot": Color(red: 0.62, green: 0.45, blue: 0.97),
        "opencode": Color(red: 0.22, green: 0.74, blue: 0.86),
        "kimi": Color(red: 0.94, green: 0.42, blue: 0.64),
        "qoder": Color(red: 0.93, green: 0.76, blue: 0.24),
    ]

    static func of(_ tab: WebTab) -> Color {
        if tab.id == WebTab.claude.id { return claude }
        if tab.id == WebTab.codex.id { return codex }
        let program = (tab.agentCommand ?? "").split(separator: " ").first.map { ($0 as Substring).split(separator: "/").last.map(String.init) ?? "" } ?? ""
        return agents[program.lowercased()] ?? unknown
    }
}

/// An AI agent that speaks ACP, ready to add as a tab.
struct AgentPreset: Identifiable, Hashable {
    var name: String
    var command: String
    var note: String
    var id: String { name }

    static let all = [
        AgentPreset(name: "Gemini CLI", command: "gemini --acp", note: "brew install gemini-cli"),
        AgentPreset(name: "OpenCode", command: "opencode acp", note: "opencode.ai"),
        AgentPreset(name: "GitHub Copilot", command: "copilot --acp --stdio", note: "npm install -g @github/copilot"),
        AgentPreset(name: "Kimi CLI", command: "kimi acp", note: "Moonshot's Kimi"),
        AgentPreset(name: "Qoder", command: "qoder --acp", note: "qoder.com"),
    ]

    static func symbol(for tab: WebTab) -> String {
        let command = tab.agentCommand ?? ""
        return command.hasPrefix("gemini") ? "sparkle" : command.hasPrefix("copilot") ? "airplane" : "cpu"
    }
}

/// The "+" page, and the island when it has no tabs: add an AI agent or a web page.
/// Liquid Glass on macOS 26; the same layout on frosted material before it.
extension Notification.Name {
    /// Diagnostics: flips the New tab page between AI agent and Web page, the way its switch does.
    static let aiislandDiagNewTabSwitch = Notification.Name("aiislandDiagNewTabSwitch")
}

struct NewTabPage: View {
    @Bindable var settings: AppSettings
    let model: IslandViewModel
    /// Back to the open tab (nil when there's no tab to go back to).
    var close: (() -> Void)?
    /// Remembered between visits. The page itself follows `agent`, plain view state: a change to @AppStorage
    /// reaches the view later, outside the switch's animation, and the page jumped instead of sliding.
    @AppStorage("newTabAgent") private var savedAgent = true
    @ViewState private var agent = UserDefaults.standard.object(forKey: "newTabAgent") as? Bool ?? true
    @ViewState private var address = ""
    @ViewState private var name = ""
    @ViewState private var command = ""
    @ViewState private var other = false
    @ViewState private var invalid = false
    @Namespace private var segmentSpace

    var body: some View {
        ZStack {
            // A soft glow behind, so the glass has something to bend.
            RadialGradient(colors: [ChatTheme.accent.opacity(0.22), .clear], center: .init(x: 0.5, y: 0.05), startRadius: 10, endRadius: 520)
            RadialGradient(colors: [Color.purple.opacity(0.12), .clear], center: .init(x: 0.85, y: 0.9), startRadius: 10, endRadius: 420)
            ScrollView {
                VStack(spacing: 22) {
                    VStack(spacing: 6) {
                        Text("New tab").font(.system(size: 24, weight: .semibold)).tracking(-0.4)
                        Text(agent ? "An AI that works on this Mac, in the chat screen you know." : "Any site as a tab, signed in like in a browser.")
                            .font(.system(size: 12.5)).foregroundStyle(.secondary)
                            .id(agent).transition(.opacity)
                    }
                    switcher
                    // The page slides the way the switch moves: AI agent is on the left, Web page on the right.
                    ZStack(alignment: .top) {
                        if agent {
                            agents.transition(.asymmetric(insertion: .move(edge: .leading).combined(with: .opacity),
                                                          removal: .move(edge: .leading).combined(with: .opacity)))
                        } else {
                            webPage.transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                                           removal: .move(edge: .trailing).combined(with: .opacity)))
                        }
                    }
                    .frame(maxWidth: 560)
                    .clipped()
                    if invalid {
                        Text(agent ? "Type the command that starts the agent." : "That doesn't look like a web address.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    if let close { Button("Back to the tab", action: close).buttonStyle(SoftButtonStyle()).font(.system(size: 12)) }
                }
                .padding(.horizontal, 30).padding(.vertical, 34)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.never)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ChatTheme.background)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { model.makeKey() }) // typing needs keyboard focus
        .onChange(of: agent) { invalid = false; other = false; savedAgent = agent }
        .onReceive(NotificationCenter.default.publisher(for: .aiislandDiagNewTabSwitch)) { _ in
            withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) { agent.toggle() } // as the switch does
        }
    }

    // MARK: AI agent / Web page

    private var switcher: some View {
        HStack(spacing: 2) {
            segment("AI agent", symbol: "sparkles", on: agent) { agent = true }
            segment("Web page", symbol: "globe", on: !agent) { agent = false }
        }
        .padding(3)
        .glassBackground(Capsule())
    }

    private func segment(_ title: String, symbol: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button { withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) { action() } } label: {
            Label(title, systemImage: symbol)
                .font(.system(size: 13, weight: .medium)) // one weight: the switch keeps its width
                .padding(.horizontal, 16).padding(.vertical, 7)
                .foregroundStyle(on ? Color.ink : Color.ink.opacity(0.6))
                .background {
                    // One highlight that glides from one side to the other.
                    if on { Capsule().fill(Color.ink.opacity(0.14)).matchedGeometryEffect(id: "segment", in: segmentSpace) }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onPointerHover(clickable: !on) { _ in }
    }

    // MARK: Agents

    private var agents: some View {
        VStack(spacing: 12) {
            // Claude and ChatGPT on a row of their own; the other agents below.
            HStack(spacing: 10) {
                ForEach(WebTab.builtIns) { tab in
                    let open = settings.isEnabled(tab)
                    card(tab.id == WebTab.codex.id ? "ChatGPT" : "Claude",
                         detail: (tab.id == WebTab.codex.id ? "Codex" : "Claude Code") + (open ? " · open" : ""),
                         icon: TabIcons.icon(for: tab), symbol: "sparkles") {
                        settings.setEnabled(tab, true)
                        settings.selectedTab = tab
                        close?()
                    }
                }
            }
            Text("More agents").font(.system(size: 11.5, weight: .medium)).foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6).padding(.leading, 4)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 10)], spacing: 10) {
                ForEach(AgentPreset.all) { p in
                    card(p.name, detail: p.command, icon: nil, symbol: AgentPreset.symbol(for: .agent(title: p.name, command: p.command))) {
                        settings.addCustomTab(.agent(title: p.name, command: p.command))
                        close?()
                    }
                    .help("Needs \(p.name) on this Mac (\(p.note)), signed in once in Terminal")
                }
                card("Other agent", detail: "Any agent that speaks ACP", icon: nil, symbol: "terminal") {
                    withAnimation(.easeOut(duration: 0.15)) { other = true }
                }
            }
            if other {
                VStack(spacing: 8) {
                    field("Command, e.g. gemini --acp", text: $command)
                    field("Name (optional)", text: $name)
                    addButton("Add agent")
                }
                .frame(maxWidth: 340)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            Text("Agents run on this Mac with your own sign-in, in the chat's project folder.")
                .font(.system(size: 11.5)).foregroundStyle(.tertiary)
        }
    }

    private func card(_ title: String, detail: String, icon: NSImage?, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Group {
                    if let icon { Image(nsImage: icon).resizable().interpolation(.high).frame(width: 26, height: 26) }
                    else { Image(systemName: symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(Color.ink.opacity(0.85)).frame(width: 26, height: 26) }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1).foregroundStyle(Color.ink)
                    Text(detail).font(.system(size: 11)).foregroundStyle(Color.ink.opacity(0.55)).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassBackground(RoundedRectangle(cornerRadius: 14, style: .continuous), interactive: true)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .onPointerHover(clickable: true) { _ in }
    }

    // MARK: Web page

    private var webPage: some View {
        VStack(spacing: 8) {
            field("Address, e.g. discord.com/app", text: $address)
            addButton("Add tab")
        }
        .frame(maxWidth: 340)
    }

    private func field(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(Color.ink)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .glassBackground(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .onSubmit(add)
    }

    private func addButton(_ title: String) -> some View {
        Button(action: add) {
            Text(title).font(.system(size: 13, weight: .medium)).frame(maxWidth: .infinity).padding(.vertical, 3)
        }
        .buttonStyle(PillButtonStyle(prominent: true))
        .disabled((agent ? command : address).trimmingCharacters(in: .whitespaces).isEmpty)
    }

    private func add() {
        if agent {
            let cmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cmd.isEmpty else { invalid = true; return }
            let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
            settings.addCustomTab(.agent(title: title.isEmpty ? String(cmd.split(separator: " ")[0]) : title, command: cmd))
        } else {
            guard let tab = WebTab.custom(title: "", address: address) else { invalid = true; return }
            settings.addCustomTab(tab)
        }
        address = ""; name = ""; command = ""; invalid = false; other = false
        close?()
    }
}

extension View {
    /// Liquid Glass (macOS 26), frosted material before it.
    @ViewBuilder func glassBackground<S: Shape>(_ shape: S, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            // A faint fill and edge under the glass keep the shape readable on a flat dark island.
            self.background(shape.fill(Color.ink.opacity(0.05))).overlay(shape.stroke(Color.ink.opacity(0.1)))
                .glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            self.background(shape.fill(.ultraThinMaterial)).overlay(shape.stroke(Color.ink.opacity(0.12)))
        }
    }
}

/// A hand that breathes softly: a chat waits for your decision. Core Animation runs the breathing (like
/// `Spinner`): a SwiftUI repeating animation re-laid out the whole island on every frame, which a busy web page
/// beside it felt as lag.
struct PulsingHand: NSViewRepresentable {
    let size: CGFloat
    var color: Color = .white

    func makeNSView(context: Context) -> PulseView { PulseView() }
    func updateNSView(_ view: PulseView, context: Context) { view.set(symbol: "hand.raised.fill", size: size, color: NSColor(color)) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PulseView, context: Context) -> CGSize? {
        CGSize(width: size * 1.15, height: size * 1.15)
    }
}

final class PulseView: NSView {
    private let symbol = CALayer()
    private var key = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(symbol)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func set(symbol name: String, size: CGFloat, color: NSColor) {
        let key = "\(name)|\(size)|\(color)"
        guard key != self.key else { return }
        self.key = key
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .semibold).applying(.init(paletteColors: [color]))
        symbol.contents = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        symbol.contentsGravity = .resizeAspect
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        symbol.frame = bounds
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        symbol.removeAllAnimations()
        guard let window else { return }
        symbol.contentsScale = window.backingScaleFactor
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.92; scale.toValue = 1.08
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.55; fade.toValue = 1
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 0.9
        group.autoreverses = true
        group.repeatCount = .infinity
        group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        group.isRemovedOnCompletion = false
        group.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 30)
        symbol.add(group, forKey: "pulse")
    }
}
