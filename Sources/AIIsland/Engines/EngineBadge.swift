import AppKit
import SwiftUI

/// Game engines in the island's top bar: an app icon and a status dot, only while the engine is open.
/// Hover for details.
struct EngineBadges: View {
    let visible: Bool
    /// A divider before the badges (only shown when there are any).
    var leadingDivider = false
    /// Self-check: show the cards without hovering.
    var showCards = false
    @ViewState private var snapshot = EngineSnapshot()

    var body: some View {
        HStack(spacing: 4) {
            if leadingDivider, snapshot.studio != nil || snapshot.unity != nil || snapshot.mcp.contains(where: { !$0.runningFor.isEmpty }) {
                HeaderDivider()
            }
            if let studio = snapshot.studio { StudioBadge(studio: studio, mcp: snapshot.mcp, showCard: showCards) }
            if let unity = snapshot.unity { UnityBadge(unity: unity, mcp: snapshot.mcp, showCard: showCards) }
            // No engine open, but AI tools are running: one small icon for them.
            if snapshot.studio == nil, snapshot.unity == nil, snapshot.mcp.contains(where: { !$0.runningFor.isEmpty }) {
                MCPBadge(mcp: snapshot.mcp, showCard: showCards)
            }
        }
        .animation(.easeOut(duration: 0.15), value: snapshot)
        .task(id: visible) {
            while visible, !Task.isCancelled {
                let fresh = await Task.detached(priority: .utility) { await EngineSnapshot.read() }.value
                if fresh != snapshot { snapshot = fresh }
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }
}

private struct StudioBadge: View {
    let studio: EngineSnapshot.Studio
    let mcp: [MCPServer]
    let showCard: Bool

    private var color: Color { studio.mcpClients.isEmpty ? .yellow : .green }

    var body: some View {
        // The icon itself says Studio is open: the card is about what's connected to it.
        BadgeShell(appPath: studio.appPath, dot: color, forced: showCard) {
            MCPList(servers: mcp, divided: false)
            if studio.mcpClients.isEmpty {
                Text("No AI can see Studio yet. It connects when a chat uses a Studio tool.")
                    .font(.system(size: ChatTheme.s(11))).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let rojo = studio.rojo {
                Color.ink.opacity(0.1).frame(height: 1).padding(.vertical, 2)
                CardRow(title: "Rojo", value: rojo.running ? (rojo.project.map { "Serving \($0)" } ?? "Running") : "Not running",
                        color: rojo.running ? .green : .secondary)
            }
        }
    }
}

private struct UnityBadge: View {
    let unity: EngineSnapshot.Unity
    let mcp: [MCPServer]
    let showCard: Bool

    var body: some View {
        BadgeShell(appPath: unity.appPath, dot: nil, forced: showCard) {
            ForEach(unity.projects, id: \.self) { CardRow(title: "Project", value: $0) }
            MCPList(servers: mcp, divided: !unity.projects.isEmpty)
        }
    }
}

private struct MCPBadge: View {
    let mcp: [MCPServer]
    let showCard: Bool

    var body: some View {
        BadgeShell(symbol: "point.3.connected.trianglepath.dotted", appPath: "", dot: .green, forced: showCard) {
            MCPList(servers: mcp, divided: false)
        }
    }
}

/// Every MCP server the AI apps are set up with: who it's running for, or that it isn't.
private struct MCPList: View {
    let servers: [MCPServer]
    var divided = true

    var body: some View {
        if !servers.isEmpty {
            if divided { Color.ink.opacity(0.1).frame(height: 1).padding(.vertical, 2) }
            Text("MCP servers").font(.system(size: ChatTheme.s(10.5), weight: .semibold)).foregroundStyle(.secondary)
            ForEach(servers) { server in
                CardRow(title: server.name.replacingOccurrences(of: "_", with: " "), value: status(server),
                        color: server.runningFor.isEmpty ? .secondary : .green)
            }
        }
    }

    private func status(_ s: MCPServer) -> String {
        if !s.runningFor.isEmpty { return s.runningFor.joined(separator: ", ") }
        if s.remote { return "Online · " + s.configuredIn.joined(separator: ", ") }
        return "Not running"
    }
}

/// An app icon (with a dot) that shows a small card under it while hovered.
private struct BadgeShell<Card: View>: View {
    var symbol: String? = nil
    let appPath: String
    let dot: Color?
    var forced = false
    @ViewBuilder let card: Card
    @ViewState private var hovering = false

    var body: some View {
        Group {
            if let symbol {
                Image(systemName: symbol).font(.system(size: ChatTheme.s(12), weight: .medium)).foregroundStyle(.secondary)
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: appPath)).resizable().interpolation(.high)
            }
        }
            .frame(width: 17, height: 17)
            .overlay(alignment: .bottomTrailing) {
                if let dot {
                    Circle().fill(dot).frame(width: 6.5, height: 6.5)
                        .overlay(Circle().stroke(Color.black, lineWidth: 1.5)).offset(x: 2, y: 1)
                }
            }
            .padding(.horizontal, 5).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.ink.opacity(hovering ? 0.1 : 0)))
            .onPointerHover { hovering = $0 }
            .overlay(alignment: .topTrailing) {
                if hovering || forced {
                    VStack(alignment: .leading, spacing: 6) { card }
                        .font(.system(size: ChatTheme.s(11.5)))
                        .padding(.horizontal, 11).padding(.vertical, 9)
                        .frame(width: 270, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.surface(0.16)))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.ink.opacity(0.12)))
                        .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
                        .fixedSize()
                        .offset(y: 30)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

private struct CardRow: View {
    let title: String
    let value: String
    var color: Color = .primary

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 10)
            Text(value).foregroundStyle(color).multilineTextAlignment(.trailing)
        }
    }
}
