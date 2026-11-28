import AppKit
import SwiftUI

/// AI services the island hosts as their official web apps. Each keeps its own live page,
/// so switching is instant and sign-ins, drafts and scroll positions survive.
enum WebApp: String, CaseIterable, Identifiable {
    case claudeCode
    case chatGPT
    case codex

    var id: String { rawValue }

    var title: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .chatGPT: "ChatGPT"
        case .codex: "Codex"
        }
    }

    var url: URL {
        switch self {
        case .claudeCode: URL(string: "https://claude.ai/code")!
        case .chatGPT: URL(string: "https://chatgpt.com/")!
        case .codex: URL(string: "https://chatgpt.com/codex")!
        }
    }

    /// Real icon from the app the user has installed; nothing is bundled.
    var icon: NSImage? {
        if let cached = Self.iconCache[self] { return cached }
        var image: NSImage?
        switch self {
        case .claudeCode:
            image = Self.appIcon(["/Applications/Claude.app"])
        case .chatGPT:
            image = Self.appIcon(["/Applications/ChatGPT.app"])
        case .codex:
            image = NSImage(contentsOfFile: "/Applications/ChatGPT.app/Contents/Resources/icon-codex-dark-color.png")
                ?? Self.appIcon(["/Applications/Codex.app", "/Applications/ChatGPT.app"])
        }
        Self.iconCache[self] = image
        return image
    }

    var fallbackSymbol: String {
        switch self {
        case .claudeCode: "sparkle"
        case .chatGPT: "bubble.left.and.bubble.right"
        case .codex: "chevron.left.forwardslash.chevron.right"
        }
    }

    private static var iconCache: [WebApp: NSImage?] = [:]

    private static func appIcon(_ paths: [String]) -> NSImage? {
        paths.first { FileManager.default.fileExists(atPath: $0) }.map { NSWorkspace.shared.icon(forFile: $0) }
    }
}

/// Minimal row of app icons; one click switches the island to that service.
struct WebAppSwitcher: View {
    @Bindable var settings: AppSettings

    var body: some View {
        HStack(spacing: 4) {
            ForEach(settings.visibleWebApps) { app in
                WebAppButton(app: app, selected: settings.selectedWebApp == app) {
                    settings.selectedWebApp = app
                }
            }
        }
    }
}

private struct WebAppButton: View {
    let app: WebApp
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Group {
                if let icon = app.icon {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    Image(systemName: app.fallbackSymbol).font(.system(size: 11, weight: .semibold))
                }
            }
            .frame(width: 18, height: 18)
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(selected ? 0.16 : (hovering ? 0.08 : 0))))
            .opacity(selected || hovering ? 1 : 0.55)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(app.title)
    }
}
