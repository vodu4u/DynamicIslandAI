import SwiftUI

struct IslandRootView: View {
    @Bindable var model: IslandViewModel
    let activity: DesktopActivity
    let shelf: WindowShelf
    @Bindable var settings: AppSettings

    private let topEar: CGFloat = 8

    var body: some View {
        let expanded = model.isExpanded
        // Live: the app window sits below, on the backdrop; the island draws only its header.
        let size = !expanded ? CGSize(width: model.collapsedWidth, height: model.geometry.notchHeight)
            : model.isLive ? CGSize(width: model.expandedSize.width, height: model.headerHeight)
            : model.expandedSize
        let shape = IslandShape(topRadius: topEar,
                                bottomRadius: !expanded ? 10 : (model.isLive ? 0 : settings.cornerRadius))
        let glass = settings.liquidGlass && expanded

        ZStack(alignment: .top) {
            IslandBackground(shape: shape, glass: glass)
                .shadow(color: .black.opacity(expanded && !model.isLive ? (glass ? 0.25 : 0.45) : 0), radius: 18, y: 8)

            // With Liquid Glass the header is translucent: keep it opaque while a window's title bar lies
            // under it, or its traffic lights would show through.
            if glass, expanded, model.windowTitleBar > 0 {
                Color.black
                    .frame(width: size.width, height: model.headerHeight)
                    .frame(width: size.width, height: size.height, alignment: .top)
                    .clipShape(shape)
            }

            ZStack(alignment: .top) {
                // Always mounted at full size: opening only animates the mask (no re-layout, no flash).
                ExpandedIslandView(model: model, shelf: shelf, settings: settings)
                    .padding(.horizontal, topEar)
                    .frame(width: model.expandedSize.width, height: model.expandedSize.height, alignment: .top)
                    .opacity(model.contentVisible ? 1 : 0)
                    .offset(y: model.contentVisible ? 0 : -10)
                    .allowsHitTesting(expanded)

                CollapsedIndicatorView(indicator: model.shownIndicator, notchWidth: model.geometry.notchWidth,
                                       height: model.geometry.notchHeight, compact: settings.compactIndicator)
                    .padding(.horizontal, topEar)
                    .frame(width: model.collapsedWidth)
                    .opacity(model.wingsVisible && model.wingContentVisible && !model.dropTargeted ? 1 : 0)
                    .scaleEffect(model.wingsVisible && model.wingContentVisible ? 1 : 0.8)
                    .allowsHitTesting(false)

                DropHint(notchWidth: model.geometry.notchWidth, height: model.geometry.notchHeight)
                    .frame(width: model.collapsedWidth)
                    .opacity(model.dropTargeted && !expanded ? 1 : 0)
                    .scaleEffect(model.dropTargeted ? 1 : 0.8)
                    .allowsHitTesting(false)
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            .clipShape(shape)
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .opacity(model.presented ? 1 : 0)
        .scaleEffect(model.presented ? 1 : model.transitionStyle.hiddenScale, anchor: .top)
        .offset(y: model.presented ? 0 : model.transitionStyle.hiddenOffset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
    }
}

/// Black notch silhouette; with Liquid Glass on, the expanded panel becomes glass (macOS 26+).
/// The collapsed island stays solid black so it keeps blending into the physical notch.
struct IslandBackground: View {
    let shape: IslandShape
    let glass: Bool

    var body: some View {
        ZStack {
            if #available(macOS 26.0, *), glass {
                Color.clear.glassEffect(.regular.tint(.black.opacity(0.25)), in: shape)
            }
            shape.fill(Color.black).opacity(glass ? 0 : 1)
        }
    }
}

/// Collapsed state: invisible against the notch when idle; small "wings" only when there is news.
struct CollapsedIndicatorView: View {
    let indicator: IslandIndicator
    let notchWidth: CGFloat
    let height: CGFloat
    let compact: Bool

    var body: some View {
        HStack(spacing: 0) {
            if indicator.kind != .none {
                ClaudeMark(size: compact ? 13 : 16)
                    .frame(maxWidth: .infinity)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
                Spacer().frame(width: notchWidth)
                status
                    .id(indicator.kind) // running → done cross-fades instead of snapping
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: height)
        .animation(.spring(response: 0.36, dampingFraction: 0.8), value: indicator.kind)
    }

    @ViewBuilder private var status: some View {
        switch indicator.kind {
        case .none: EmptyView()
        case .running:
            HStack(spacing: 3) {
                // Pure SwiftUI (an AppKit spinner ignores SwiftUI opacity/scale animations).
                Image(systemName: "progress.indicator")
                    .font(.system(size: compact ? 10 : 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .symbolEffect(.variableColor.iterative.dimInactiveLayers, options: .repeating)
                if indicator.activeCount > 1, !compact {
                    Text("\(indicator.activeCount)").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                }
            }
        case .completed:
            Image(systemName: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(.green)
        }
    }
}

/// Claude's own app icon, taken from the installed Claude.app (nothing bundled).
struct ClaudeMark: View {
    let size: CGFloat
    private static let icon: NSImage? = FileManager.default.fileExists(atPath: "/Applications/Claude.app")
        ? NSWorkspace.shared.icon(forFile: "/Applications/Claude.app") : nil

    var body: some View {
        if let icon = Self.icon {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            Image(systemName: "sparkle").font(.system(size: size * 0.8, weight: .semibold)).foregroundStyle(.white)
        }
    }
}

/// Shown in the notch while a window is dragged over it: "drop to add".
struct DropHint: View {
    let notchWidth: CGFloat
    let height: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "plus.circle.fill").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity)
            Spacer().frame(width: notchWidth)
            Text("Add").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                .frame(maxWidth: .infinity)
        }
        .frame(height: height)
    }
}
