import SwiftUI

/// The open island: a minimal top bar (service icons, reload, pin, settings) and the service's
/// own web app. Claude Desktop chats with Remote Control on are live here.
struct ExpandedIslandView: View {
    @Bindable var model: IslandViewModel
    let web: WebActivity
    let codex: CodexStore
    @Bindable var settings: AppSettings
    @State private var addingTab = false

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack {
                let selected = settings.selectedTab
                ForEach(settings.visibleTabs.filter { $0 == selected || model.liveTabs.contains($0.id) }) { tab in
                    let active = tab == selected
                    Group {
                        if tab.isNative {
                            CodexView(store: codex, model: model, active: active)
                        } else {
                            RemoteChatView(tab: tab, model: model, active: active, visible: model.webVisible)
                        }
                    }
                    // Inactive tabs wait off to the side rather than hidden: a page that's told it was hidden
                    // and shown again refetches and redraws itself.
                    .offset(x: active ? 0 : 20_000)
                    .allowsHitTesting(active)
                    .accessibilityHidden(!active)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: settings.liquidGlass ? max(settings.cornerRadius - 8, 8) : 0))
                .padding(.horizontal, settings.liquidGlass ? 6 : 0)
                .padding(.bottom, settings.liquidGlass ? 8 : 0)
        }
        .onChange(of: settings.selectedTab.id, initial: true) { _, id in model.liveTabs.insert(id) }
        .onAppear {
            // The main page is ready before it's first opened.
            if settings.visibleTabs.contains(where: { $0.id == WebTab.claude.id }) { model.liveTabs.insert(WebTab.claude.id) }
        }
        .onChange(of: addingTab) { _, open in
            model.isDialogOpen = open // don't auto-close (cursor leaving, outside click) while adding a tab
        }
        .onChange(of: model.isExpanded) { _, expanded in
            if !expanded { addingTab = false } // closing the island (e.g. Esc) also closes the form
        }
        .overlay {
            if addingTab {
                ZStack {
                    Color.black.opacity(0.5).onTapGesture { addingTab = false }
                    AddTabForm(settings: settings) { addingTab = false }
                }
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { model.makeKey() })
    }

    /// The strip next to the camera housing: controls sit left/right of the physical notch.
    private var header: some View {
        HStack(spacing: 10) {
            WebAppSwitcher(settings: settings, web: web) {
                model.makeKey() // the form's text fields need keyboard focus
                addingTab = true
            }
            if !settings.selectedTab.isNative {
                IconButton(symbol: "arrow.clockwise", help: "Reload \(settings.selectedTab.title)") {
                    RemoteWebViewPool.shared.reload(settings.selectedTab.url)
            }
            }
            Spacer(minLength: model.geometry.notchWidth + 16)
            if settings.showRobloxStatus {
                RobloxStatusView(status: RobloxStatus.shared, visible: model.isExpanded)
            }
            IconButton(symbol: model.isPinned ? "pin.fill" : "pin", help: model.isPinned ? "Unpin" : "Keep open") {
                model.isPinned.toggle()
            }
            if let version = Updater.shared.available {
                Button("Update") { Updater.shared.openPage() }
                    .buttonStyle(SoftButtonStyle(base: 0.06)).font(.system(size: 10.5, weight: .medium))
                    .help("AI Island \(version) is available")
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
        .onPointerHover(clickable: true) { hovering = $0 }
        .help(help)
    }
}
