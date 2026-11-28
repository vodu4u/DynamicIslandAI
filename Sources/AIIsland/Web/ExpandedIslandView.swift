import SwiftUI

/// The open island: a minimal top bar (service icons, reload, pin, settings) and the service's
/// own web app. Claude Desktop chats with Remote Control on are live here.
struct ExpandedIslandView: View {
    @Bindable var model: IslandViewModel
    @Bindable var settings: AppSettings

    var body: some View {
        VStack(spacing: 0) {
            header
            RemoteChatView(url: settings.selectedWebApp.url, model: model, visible: model.isExpanded)
                .clipShape(RoundedRectangle(cornerRadius: settings.liquidGlass ? max(settings.cornerRadius - 8, 8) : 0))
                .padding(.horizontal, settings.liquidGlass ? 6 : 0)
                .padding(.bottom, settings.liquidGlass ? 8 : 0)
        }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { model.makeKey() })
    }

    /// The strip next to the camera housing: controls sit left/right of the physical notch.
    private var header: some View {
        HStack(spacing: 10) {
            WebAppSwitcher(settings: settings)
            IconButton(symbol: "arrow.clockwise", help: "Reload \(settings.selectedWebApp.title)") {
                RemoteWebViewPool.shared.reload(settings.selectedWebApp.url)
            }
            Spacer(minLength: model.geometry.notchWidth + 16)
            IconButton(symbol: model.isPinned ? "pin.fill" : "pin", help: model.isPinned ? "Unpin" : "Keep open") {
                model.isPinned.toggle()
            }
            IconButton(symbol: "gearshape", help: "Settings") { model.openSettings() }
        }
        .padding(.horizontal, 14)
        .frame(height: max(model.geometry.notchHeight, 30))
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(hovering ? 0.1 : 0)))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .onHover { hovering = $0 }
        .help(help)
    }
}
