import AppKit
import SwiftUI
import WebKit

/// A web app hosted in the island: Claude Code and ChatGPT built in, plus any site the user adds
/// (e.g. Discord). Each keeps its own live page, so switching is instant and sign-ins persist.
struct WebTab: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var urlString: String
    var isBuiltIn = false

    var url: URL { URL(string: urlString) ?? URL(string: "about:blank")! }
    var host: String { url.host?.lowercased() ?? "" }

    static let claude = WebTab(id: "claude", title: "Claude Code", urlString: "https://claude.ai/code", isBuiltIn: true)
    /// Native tab (not a web page): Codex running on this Mac via `codex app-server`.
    static let codex = WebTab(id: "codex", title: "Codex", urlString: "aiisland://codex", isBuiltIn: true)
    static let builtIns = [claude, codex]

    var isNative: Bool { id == WebTab.codex.id }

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

    var body: some View {
        HStack(spacing: 4) {
            let _ = settings.iconsVersion
            ForEach(settings.visibleTabs) { tab in
                WebTabButton(tab: tab, selected: settings.selectedTab.id == tab.id, busy: web.busyTabs.contains(tab.id)) {
                    settings.selectedTab = tab
                } remove: {
                    settings.removeCustomTab(tab)
                }
            }
            AddTabButton(action: onAdd)
        }
    }
}

/// "+": just the glyph until hovered, then highlighted; the whole square is clickable either way.
private struct AddTabButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white.opacity(hovering ? 1 : 0.6))
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(hovering ? 0.14 : 0)))
                .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .onPointerHover(clickable: true) { hovering = $0 }
        .help("Add a web tab (e.g. Discord)")
    }
}

private struct WebTabButton: View {
    let tab: WebTab
    let selected: Bool
    let busy: Bool
    let action: () -> Void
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
                    Image(systemName: "globe").font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                }
            }
            .frame(width: 26, height: 26)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(selected ? 0.16 : (hovering ? 0.08 : 0))))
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
            if !tab.isBuiltIn { Button("Remove \(tab.title)", role: .destructive, action: remove) }
        }
    }
}

/// Inline form (inside the island, so typing works in the non-activating panel) to add a tab.
struct AddTabForm: View {
    @Bindable var settings: AppSettings
    let close: () -> Void
    @State private var address = ""
    @State private var name = ""
    @State private var invalid = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add a web tab").font(.system(size: 14, weight: .semibold))
            TextField("Address, e.g. discord.com/app", text: $address)
                .textFieldStyle(.roundedBorder)
                .onSubmit(add)
            TextField("Name (optional)", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(add)
            if invalid { Text("That doesn't look like a web address.").font(.caption).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel", action: close)
                Button("Add", action: add).buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 360)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color(white: 0.12)))
    }

    private func add() {
        guard let tab = WebTab.custom(title: name, address: address) else { invalid = true; return }
        settings.addCustomTab(tab)
        close()
    }
}
