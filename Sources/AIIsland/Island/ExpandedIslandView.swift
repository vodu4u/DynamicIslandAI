import SwiftUI

/// The open island: a top bar with one icon per window tab, and the content area where the selected
/// app's real window appears (a still image of it is shown only while animating).
struct ExpandedIslandView: View {
    @Bindable var model: IslandViewModel
    let shelf: WindowShelf
    @Bindable var settings: AppSettings
    private let permissions = Permissions.shared

    var body: some View {
        VStack(spacing: 0) {
            header
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, IslandLayout.border)
                .padding(.bottom, IslandLayout.border)
        }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { model.makeKey() })
    }

    private var header: some View {
        HStack(spacing: 6) {
            ForEach(shelf.tabs) { tab in
                TabIcon(tab: tab, selected: tab.id == shelf.selected?.id,
                        select: { model.selectTab(tab) }, release: { model.releaseTab(tab) })
            }
            Spacer(minLength: model.geometry.notchWidth + 16)
            IconButton(symbol: model.isPinned ? "pin.fill" : "pin", help: model.isPinned ? "Unpin" : "Keep open") {
                model.isPinned.toggle()
            }
            IconButton(symbol: "gearshape", help: "Settings") { model.openSettings() }
        }
        .padding(.horizontal, 14)
        .frame(height: model.headerHeight)
    }

    @ViewBuilder private var content: some View {
        if !permissions.accessibility {
            PermissionPrompt()
        } else if model.isMirroring, let mirror = model.mirrorView {
            MirrorRepresentable(view: mirror)
        } else if let image = model.snapshot {
            // The window's title bar is hidden under the header, exactly as when the real window is in place.
            GeometryReader { geo in
                let scale = image.size.width > 0 ? geo.size.width / image.size.width : 1
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: geo.size.width, height: image.size.height * scale)
                    .offset(y: -model.windowTitleBar * scale)
            }
            .clipped()
        } else if let tab = shelf.selected {
            // No snapshot (Screen Recording off): the app's icon while the window moves in.
            Image(nsImage: tab.icon).resizable().frame(width: 72, height: 72).opacity(0.9)
        } else {
            EmptyShelfHint()
        }
    }
}

enum IslandLayout {
    /// Black frame around the app window inside the island.
    static let border: CGFloat = 6
}

private struct TabIcon: View {
    let tab: WindowTab
    let selected: Bool
    let select: () -> Void
    let release: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: select) {
            Image(nsImage: tab.icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 18, height: 18)
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(selected ? 0.16 : (hovering ? 0.08 : 0))))
                .opacity(selected || hovering ? 1 : 0.6)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(tab.window.title.map { "\(tab.appName) — \($0)" } ?? tab.appName)
        .contextMenu {
            Button("Put \(tab.appName) back on the desktop", action: release)
        }
    }
}

private struct EmptyShelfHint: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "macwindow.badge.plus").font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
            Text("Drag any window up to the notch").font(.system(size: 14, weight: .semibold))
            Text("Grab it by its title bar and drop it on the island. It becomes a tab here — hover the notch to open it.")
                .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 360)
        }
    }
}

private struct PermissionPrompt: View {
    private let permissions = Permissions.shared

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "hand.raised.square").font(.system(size: 34, weight: .light)).foregroundStyle(.secondary)
            Text("Allow AI Island to manage windows").font(.system(size: 14, weight: .semibold))
            Text("To show other apps' windows in the island, macOS needs Accessibility access. Screen Recording is optional and makes opening and closing smooth.")
                .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
            HStack {
                Button("Allow Accessibility") { permissions.requestAccessibility() }
                    .buttonStyle(.borderedProminent)
                Button("Allow Screen Recording") { permissions.requestScreenRecording() }
                    .disabled(permissions.screenRecording)
            }
            .controlSize(.small)
        }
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
