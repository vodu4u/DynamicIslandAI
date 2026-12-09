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
    var onAdd: () -> Void = {}
    var onReload: (WebTab) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 4) {
            let _ = settings.iconsVersion
            let tabs = settings.visibleTabs
            // Built in (Claude, Codex) | added by the user, and "+".
            ForEach(tabs) { button(for: $0) }
            // With no tabs the island itself is the new-tab page: "+" shows as that page's tab.
            AddTabButton(selected: tabs.isEmpty, action: { if !tabs.isEmpty { onAdd() } })
        }
    }

    private func button(for tab: WebTab) -> some View {
        WebTabButton(tab: tab, selected: settings.selectedTab.id == tab.id, busy: web.busyTabs.contains(tab.id)) {
            settings.selectedTab = tab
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

private struct WebTabButton: View {
    let tab: WebTab
    let selected: Bool
    let busy: Bool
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
            .frame(width: 26, height: 26)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.ink.opacity(selected ? 0.16 : (hovering ? 0.08 : 0))))
            .opacity(selected || hovering ? 1 : 0.55)
            .contentShape(RoundedRectangle(cornerRadius: 7))
            .overlay(alignment: .topTrailing) {
                if busy { Circle().fill(Color.blue).frame(width: 6, height: 6).offset(x: -1, y: 1) } // working
            }
        }
        .buttonStyle(.plain)
        .onPointerHover(clickable: true) { hovering = $0 }
        .help(tab.title)
        .contextMenu {
            Button("Reload", action: reload)
            Button("Close", role: .destructive, action: remove)
        }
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

/// Inline form (inside the island, so typing works in the non-activating panel) to add a tab:
/// an AI agent (Claude, Codex, or any ACP agent) or a web page.
struct AddTabForm: View {
    @Bindable var settings: AppSettings
    let close: () -> Void
    @State private var agent = true
    @State private var address = ""
    @State private var name = ""
    @State private var command = ""
    @State private var picked: String?
    @State private var invalid = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New tab").font(.system(size: 14, weight: .semibold))
            Picker("", selection: $agent) {
                Text("AI agent").tag(true)
                Text("Web page").tag(false)
            }
            .pickerStyle(.segmented).labelsHidden()
            if agent { agentForm } else { webForm }
            if invalid {
                Text(agent ? "Pick an agent or type the command that starts it." : "That doesn't look like a web address.")
                    .font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Cancel", action: close)
                Button("Add", action: add).buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 380)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.surface(0.12)))
        .onChange(of: agent) { invalid = false }
    }

    private var hiddenBuiltIns: [WebTab] { WebTab.builtIns.filter { !settings.isEnabled($0) } }

    @ViewBuilder private var agentForm: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(hiddenBuiltIns) { tab in
                choice(tab.title, detail: "Built in", id: tab.id) { name = tab.title; command = "" }
            }
            ForEach(AgentPreset.all) { p in
                choice(p.name, detail: p.command, id: p.id) { name = p.name; command = p.command }
            }
            choice("Other agent…", detail: "Any agent that speaks ACP", id: "other") { name = ""; command = "" }
        }
        if picked != nil, !hiddenBuiltIns.contains(where: { $0.id == picked }) {
            TextField("Command, e.g. gemini --acp", text: $command).textFieldStyle(.roundedBorder).onSubmit(add)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).onSubmit(add)
            Text(AgentPreset.all.first { $0.id == picked }.map { "Runs on this Mac with your own sign-in. Not installed yet? \($0.note)" }
                 ?? "It runs on this Mac in the chat's folder, started with this command.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func choice(_ title: String, detail: String, id: String, fill: @escaping () -> Void) -> some View {
        Button {
            picked = id
            invalid = false
            fill()
        } label: {
            HStack {
                Image(systemName: picked == id ? "largecircle.fill.circle" : "circle").foregroundStyle(picked == id ? Color.accentColor : .secondary)
                Text(title)
                Spacer()
                Text(detail).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.vertical, 4).padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var webForm: some View {
        TextField("Address, e.g. discord.com/app", text: $address)
            .textFieldStyle(.roundedBorder)
            .onSubmit(add)
        TextField("Name (optional)", text: $name)
            .textFieldStyle(.roundedBorder)
            .onSubmit(add)
    }

    private func add() {
        if agent {
            if let builtIn = hiddenBuiltIns.first(where: { $0.id == picked }) {
                settings.setEnabled(builtIn, true)
                settings.selectedTab = builtIn
                return close()
            }
            let cmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard picked != nil, !cmd.isEmpty else { invalid = true; return }
            let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
            settings.addCustomTab(.agent(title: title.isEmpty ? String(cmd.split(separator: " ")[0]) : title, command: cmd))
        } else {
            guard let tab = WebTab.custom(title: name, address: address) else { invalid = true; return }
            settings.addCustomTab(tab)
        }
        close()
    }
}

/// The island with no tabs at all (every AI turned off): a place to add the first site.
struct EmptyIslandView: View {
    @Bindable var settings: AppSettings
    let model: IslandViewModel
    @State private var address = ""
    @State private var name = ""
    @State private var invalid = false

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 6) {
                Text("Start building something new").font(.system(size: 24, weight: .medium, design: .serif))
                Text("Add any site as a tab, or turn on Claude or Codex in Settings → AI.")
                    .font(.system(size: 12.5)).foregroundStyle(.secondary)
            }
            VStack(spacing: 8) {
                field("Address, e.g. discord.com/app", text: $address)
                field("Name (optional)", text: $name)
                if invalid { Text("That doesn't look like a web address.").font(.caption).foregroundStyle(.orange) }
                Button(action: add) {
                    Text("Add tab").font(.system(size: 13, weight: .medium)).frame(maxWidth: .infinity).padding(.vertical, 3)
                }
                .buttonStyle(PillButtonStyle(prominent: true))
                .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .frame(width: 320)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
    }

    private func field(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.plain).font(.system(size: 13))
            .padding(.horizontal, 11).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.ink.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Color.ink.opacity(0.12)))
            .simultaneousGesture(TapGesture().onEnded { model.makeKey() }) // typing needs keyboard focus
            .onSubmit(add)
    }

    private func add() {
        guard let tab = WebTab.custom(title: name, address: address) else { invalid = true; return }
        settings.addCustomTab(tab)
        address = ""
        name = ""
        invalid = false
    }
}
