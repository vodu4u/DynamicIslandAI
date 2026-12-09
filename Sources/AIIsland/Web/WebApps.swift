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

    var url: URL { URL(string: urlString) ?? URL(string: "about:blank")! }
    var host: String { url.host?.lowercased() ?? "" }

    static let claude = WebTab(id: "claude", title: "Claude Code", urlString: "https://claude.ai/code", isBuiltIn: true)
    /// Native tab (not a web page): Codex running on this Mac via `codex app-server`.
    static let codex = WebTab(id: "codex", title: "Codex", urlString: "aiisland://codex", isBuiltIn: true)
    static let builtIns = [claude, codex]

    /// Codex always; Claude unless the claude.ai page is chosen in Settings.
    var isNative: Bool { isAgent || id == WebTab.codex.id || (id == WebTab.claude.id && AppSettings.shared.claudeTabNative) }
    var isAgent: Bool { agentCommand != nil }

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

    var body: some View {
        HStack(spacing: 4) {
            let _ = settings.iconsVersion
            let tabs = settings.visibleTabs
            // Built in (Claude, Codex) | added by the user, and "+".
            ForEach(tabs) { button(for: $0) }
            // With no tabs the island itself is the new-tab page: "+" shows as that page's tab.
            AddTabButton(selected: tabs.isEmpty || adding, action: { if !tabs.isEmpty { onAdd() } })
        }
    }

    private func button(for tab: WebTab) -> some View {
        WebTabButton(tab: tab, selected: !adding && settings.selectedTab.id == tab.id, busy: web.busyTabs.contains(tab.id),
                     done: web.checkedTabs.contains(tab.id), tint: settings.tabColor(tab),
                     setTint: { settings.tabColors[tab.id] = $0?.rawValue }) {
            settings.selectedTab = tab
            onPick()
        } reload: {
            onReload(tab)
        } remove: {
            // Claude and Codex are only hidden (+ brings them back); added tabs go.
            if tab.isBuiltIn { settings.setEnabled(tab, false) } else { settings.removeCustomTab(tab) }
        }
        // Holding a dragged file over a tab opens it, so the file can be dropped there.
        .onDrop(of: [.fileURL, .image], delegate: SpringLoadedTab { settings.selectedTab = tab })
    }
}

/// A tab that opens when a dragged file rests on it for a moment.
private struct SpringLoadedTab: DropDelegate {
    let open: @MainActor () -> Void
    @MainActor private static var pending: Task<Void, Never>?

    func validateDrop(info: DropInfo) -> Bool { true }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }
    func dropEntered(info: DropInfo) {
        Self.pending?.cancel()
        Self.pending = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.15)) { open() } }
        }
    }
    func dropExited(info: DropInfo) { Self.pending?.cancel() }
    func performDrop(info: DropInfo) -> Bool {
        Self.pending?.cancel()
        open() // dropped right on the tab: open it; drop again on the chat to attach
        return false
    }
}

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
    @State private var hovering = false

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
    /// The colour the user gave this tab.
    var tint: TabColor? = nil
    var setTint: (TabColor?) -> Void = { _ in }
    let action: () -> Void
    let reload: () -> Void
    let remove: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Group {
                if let icon = TabIcons.icon(for: tab) {
                    if tab.isBuiltIn {
                        // App icons already include macOS's transparent margin.
                        Image(nsImage: icon).resizable().interpolation(.high).frame(width: 18, height: 18)
                    } else {
                        // Site icons fill their square: draw them a bit smaller and rounded to match.
                        Image(nsImage: icon).resizable().interpolation(.high).frame(width: 14, height: 14)
                            .clipShape(RoundedRectangle(cornerRadius: 3.5))
                    }
                } else {
                    Image(systemName: tab.isAgent ? AgentPreset.symbol(for: tab) : "globe").font(.system(size: 13, weight: .medium)).foregroundStyle(Color.ink)
                }
            }
            .opacity(selected || hovering ? 1 : 0.55) // the icon dims; a tab's colour stays clear
            .frame(width: 26, height: 26)
            .background(RoundedRectangle(cornerRadius: 7).fill(tint.map { $0.color.opacity(selected ? 0.42 : hovering ? 0.34 : 0.26) }
                ?? Color.ink.opacity(selected ? 0.16 : (hovering ? 0.08 : 0))))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(tint.map { $0.color.opacity(selected ? 0.9 : 0) } ?? .clear, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 7))
            .overlay(alignment: .bottomTrailing) {
                TabStatus(busy: busy, done: done).offset(x: 2, y: 2)
                    .animation(.spring(response: 0.3, dampingFraction: 0.7), value: busy)
                    .animation(.spring(response: 0.3, dampingFraction: 0.7), value: done)
            }
        }
        .buttonStyle(.plain)
        .onPointerHover(clickable: true) { hovering = $0 }
        .help(tab.title)
        .contextMenu {
            Picker("Color", selection: Binding(get: { tint }, set: setTint)) {
                Text("Default").tag(TabColor?.none)
                Divider()
                ForEach(TabColor.allCases) { c in
                    Label { Text(c.title) } icon: { Image(nsImage: c.swatch) }.tag(Optional(c))
                }
            }
            Divider()
            Button("Reload", action: reload)
            Button("Close", role: .destructive, action: remove)
        }
    }
}

/// A tab's state, bottom right of its icon: a blue dot while it works, a checkmark once it's done.
/// Both sit in a ring of the island's colour, so they read over any icon.
private struct TabStatus: View {
    let busy: Bool
    let done: Bool

    var body: some View {
        ZStack {
            if busy {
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

/// Colours a tab can be given from its right-click menu; also the accent of its chat.
enum TabColor: String, CaseIterable, Identifiable {
    case red, orange, yellow, green, mint, teal, blue, indigo, purple, pink, brown, gray
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var color: Color {
        switch self {
        case .red: Color(red: 0.95, green: 0.33, blue: 0.31)
        case .orange: Color(red: 0.97, green: 0.58, blue: 0.22)
        case .yellow: Color(red: 0.96, green: 0.80, blue: 0.22)
        case .green: Color(red: 0.30, green: 0.80, blue: 0.40)
        case .mint: Color(red: 0.30, green: 0.85, blue: 0.75)
        case .teal: Color(red: 0.22, green: 0.70, blue: 0.85)
        case .blue: Color(red: 0.30, green: 0.55, blue: 1.0)
        case .indigo: Color(red: 0.42, green: 0.42, blue: 0.95)
        case .purple: Color(red: 0.70, green: 0.42, blue: 0.95)
        case .pink: Color(red: 0.96, green: 0.40, blue: 0.62)
        case .brown: Color(red: 0.70, green: 0.53, blue: 0.38)
        case .gray: Color(white: 0.6)
        }
    }
    /// A round swatch for the menu (menus draw images, not SwiftUI shapes).
    var swatch: NSImage {
        let image = NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            NSColor(color).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        return image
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
struct NewTabPage: View {
    @Bindable var settings: AppSettings
    let model: IslandViewModel
    /// Back to the open tab (nil when there's no tab to go back to).
    var close: (() -> Void)?
    @AppStorage("newTabAgent") private var agent = true
    @State private var address = ""
    @State private var name = ""
    @State private var command = ""
    @State private var other = false
    @State private var invalid = false

    var body: some View {
        ZStack {
            // A soft glow behind, so the glass has something to bend.
            RadialGradient(colors: [ChatTheme.accent.opacity(0.22), .clear], center: .init(x: 0.5, y: 0.05), startRadius: 10, endRadius: 520)
            RadialGradient(colors: [Color.purple.opacity(0.12), .clear], center: .init(x: 0.85, y: 0.9), startRadius: 10, endRadius: 420)
            ScrollView {
                VStack(spacing: 22) {
                    VStack(spacing: 6) {
                        Text("New tab").font(.system(size: 26, weight: .medium, design: .serif))
                        Text(agent ? "An AI that works on this Mac, in the chat screen you know." : "Any site as a tab, signed in like in a browser.")
                            .font(.system(size: 12.5)).foregroundStyle(.secondary)
                    }
                    switcher
                    Group { if agent { agents } else { webPage } }
                        .frame(maxWidth: 560)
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
        .onChange(of: agent) { invalid = false; other = false }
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
        Button { withAnimation(.easeOut(duration: 0.18)) { action() } } label: {
            Label(title, systemImage: symbol)
                .font(.system(size: 13, weight: on ? .semibold : .regular))
                .padding(.horizontal, 16).padding(.vertical, 7)
                .foregroundStyle(on ? Color.ink : Color.ink.opacity(0.6))
                .background(Capsule().fill(Color.ink.opacity(on ? 0.14 : 0)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onPointerHover(clickable: !on) { _ in }
    }

    // MARK: Agents

    private var hiddenBuiltIns: [WebTab] { WebTab.builtIns.filter { !settings.isEnabled($0) } }

    private var agents: some View {
        VStack(spacing: 12) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 10)], spacing: 10) {
                ForEach(hiddenBuiltIns) { tab in
                    card(tab.title, detail: "Built in", icon: TabIcons.icon(for: tab), symbol: "sparkles") {
                        settings.setEnabled(tab, true)
                        settings.selectedTab = tab
                        close?()
                    }
                }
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
                    Text(detail).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Color.ink.opacity(0.55)).lineLimit(1)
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
            field("Name (optional)", text: $name)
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
            guard let tab = WebTab.custom(title: name, address: address) else { invalid = true; return }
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
