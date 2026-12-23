import SwiftUI

struct IslandRootView: View {
    @Bindable var model: IslandViewModel
    let web: WebActivity
    let codex: ChatStore
    let claude: ChatStore
    @Bindable var settings: AppSettings

    private let topEar: CGFloat = 8

    var body: some View {
        let expanded = model.isExpanded
        let size = expanded ? model.expandedSize : CGSize(width: model.collapsedWidth + model.finishGrow.width, height: model.geometry.notchHeight + model.finishGrow.height)
        let shape = IslandShape(topRadius: topEar, bottomRadius: expanded ? settings.cornerRadius : 10)
        let glass = settings.liquidGlass && expanded

        ZStack(alignment: .top) {
            IslandBackground(shape: shape, glass: glass, light: expanded && !model.darkTheme)
                .shadow(color: .black.opacity(expanded ? (glass ? 0.25 : 0.45) : 0), radius: 18, y: 8)

            ZStack(alignment: .top) {
                // Always mounted at full size: opening only animates the mask, so the hosted web page
                // is never torn down or re-laid out (no flash, no reload).
                ExpandedIslandView(model: model, web: web, codex: codex, claude: claude, settings: settings)
                    .padding(.horizontal, topEar)
                    .frame(width: model.expandedSize.width, height: model.expandedSize.height, alignment: .top)
                    // It never moves or fades itself: that touched every text field and web page in it on every
                    // frame (dropped frames). A cover in the island's own colour fades away instead.
                    .overlay {
                        IslandBackground(shape: shape, glass: glass, light: expanded && !model.darkTheme)
                            .opacity(model.contentVisible ? 0 : 1)
                            .allowsHitTesting(false)
                    }
                    .allowsHitTesting(expanded)

                CollapsedIndicatorView(indicator: model.shownIndicator, bars: model.notchBars, notchWidth: model.geometry.notchWidth,
                                       height: model.geometry.notchHeight, compact: settings.compactIndicator)
                    .environment(\.colorScheme, .dark) // on the black notch whatever the theme
                    .padding(.horizontal, topEar)
                    .frame(width: model.collapsedWidth)
                    .opacity(model.wingsVisible && model.wingContentVisible ? 1 : 0)
                    .scaleEffect(model.wingsVisible && model.wingContentVisible ? 1 : 0.8)
                    .allowsHitTesting(false)
            }
            // The content keeps its full size and place; only the mask grows. Resizing a frame around it
            // relaid out the whole open island on every frame of the animation.
            .frame(width: model.expandedSize.width, height: max(model.expandedSize.height, size.height), alignment: .top)
            .mask(alignment: .top) { shape.frame(width: size.width, height: size.height) }
            .frame(width: size.width, height: size.height, alignment: .top)
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .overlay(alignment: .top) {
            if !expanded && (model.finishGlow > 0 || model.finishOrbit != nil) {
                FinishGlowView(size: size, topRadius: topEar, bottomRadius: 10,
                               glow: model.finishGlow, orbit: model.finishOrbit)
            }
        }
        // Fade, slide and zoom are on the window's layer (IslandController.present): done here, they moved
        // every text field and page inside on every frame.
        .scaleEffect(x: model.finishScale.width, y: model.finishScale.height, anchor: .top)
        .offset(model.finishOffset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, model.darkTheme ? .dark : .light)
    }
}

/// Black notch silhouette; with Liquid Glass on, the expanded panel becomes glass (macOS 26+).
/// The collapsed island stays solid black so it keeps blending into the physical notch.
struct IslandBackground: View {
    let shape: IslandShape
    let glass: Bool
    /// The open island on the light theme: a light panel (the notch itself stays black).
    var light = false

    var body: some View {
        ZStack {
            if #available(macOS 26.0, *), glass {
                Color.clear.glassEffect(.regular.tint(light ? .white.opacity(0.35) : .black.opacity(0.25)), in: shape)
            }
            shape.fill(Color.black).opacity(glass || light ? 0 : 1)
            shape.fill(Color(white: 0.985)).opacity(light && !glass ? 1 : 0)
        }
        .animation(.easeOut(duration: 0.2), value: light)
    }
}

/// Collapsed state: invisible against the notch when idle; small "wings" only when there is news.
struct CollapsedIndicatorView: View {
    let indicator: IslandIndicator
    var bars: [NotchBar] = []
    let notchWidth: CGFloat
    let height: CGFloat
    let compact: Bool
    /// Drawn as it already stands: the check mark doesn't pop in again.
    var still = false

    var body: some View {
        HStack(spacing: 0) {
            if !bars.isEmpty && !indicator.flash {
                // Left: who's at work; right: each chat's bar, in the order of the tabs.
                NotchAIStack(tabs: bars.map(\.tab).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }, size: compact ? 13 : 16)
                    // Held against the notch: when the bars widen the wings, the icons stay put beside it.
                    .padding(.trailing, 11)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
                Spacer().frame(width: notchWidth)
                NotchBarsView(bars: bars, height: (height * 0.5).rounded())
                    .frame(maxWidth: .infinity)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            } else if indicator.kind != .none {
                SourceMark(source: indicator.source, size: compact ? 13 : 16)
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
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: indicator.flash)
    }

    @ViewBuilder private var status: some View {
        switch indicator.kind {
        case .none: EmptyView()
        case .running:
            EmptyView() // shown as bars
        case .attention:
            Image(systemName: "hand.raised.fill").font(.system(size: compact ? 10 : 12)).foregroundStyle(.orange)
        case .completed:
            CheckPop(size: compact ? 12 : 14, still: still)
        }
    }
}

/// The icon of whoever is working: Claude (Desktop / claude.ai), ChatGPT or a custom web tab.
struct SourceMark: View {
    let source: String?
    let size: CGFloat
    /// Icons come with different empty margins; trimmed, every icon's visible part is the same size
    /// (84% of `size`, about what a macOS app icon shows).
    var even = false

    var body: some View {
        let tab = AppSettings.shared.visibleTabs.first { $0.id == (source ?? WebTab.claude.id) } ?? .claude
        if let icon = TabIcons.icon(for: tab) {
            if even {
                let inner = (size * 0.84).rounded()
                Image(nsImage: IconTrim.trimmed(icon, key: tab.id)).resizable().interpolation(.high)
                    .aspectRatio(contentMode: .fit).frame(width: inner, height: inner).frame(width: size, height: size)
            } else {
                Image(nsImage: icon).resizable().interpolation(.high).frame(width: size, height: size)
            }
        } else {
            Image(systemName: "sparkle").font(.system(size: size * 0.8, weight: .semibold)).foregroundStyle(.white)
        }
    }
}

/// The "done" check mark: pops in with a little turn, then sits.
private struct CheckPop: View {
    let size: CGFloat
    let still: Bool
    @ViewState private var shown: Bool

    init(size: CGFloat, still: Bool) {
        self.size = size
        self.still = still
        _shown = State(initialValue: still)
    }

    var body: some View {
        Image(systemName: "checkmark.circle.fill").font(.system(size: size, weight: .semibold))
            .foregroundStyle(.white, .green)
            .scaleEffect(shown ? 1 : 0.2)
            .rotationEffect(.degrees(shown ? 0 : -50))
            .opacity(shown ? 1 : 0)
            .onAppear { if !still { withAnimation(.spring(response: 0.42, dampingFraction: 0.55).delay(0.08)) { shown = true } } }
    }
}

/// An icon without its transparent margin (cached per tab).
enum IconTrim {
    private static var cache: [String: (source: ObjectIdentifier, image: NSImage)] = [:]

    static func trimmed(_ icon: NSImage, key: String) -> NSImage {
        if let hit = cache[key], hit.source == ObjectIdentifier(icon) { return hit.image }
        let image = trim(icon) ?? icon
        cache[key] = (ObjectIdentifier(icon), image)
        return image
    }

    private static func trim(_ icon: NSImage) -> NSImage? {
        let side = 256
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let cg = icon.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = ctx.data?.assumingMemoryBound(to: UInt8.self), let full = ctx.makeImage() else { return nil }
        var minX = side, minY = side, maxX = -1, maxY = -1
        for y in 0..<side {
            for x in 0..<side where data[(y * side + x) * 4 + 3] > 24 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX > minX, maxY > minY else { return nil }
        // Square, centred on what's drawn (the bitmap's rows run top-down in memory).
        let w = maxX - minX + 1, h = maxY - minY + 1, d = max(w, h)
        let rect = CGRect(x: minX - (d - w) / 2, y: minY - (d - h) / 2, width: d, height: d)
        guard let crop = full.cropping(to: rect) else { return nil }
        return NSImage(cgImage: crop, size: NSSize(width: d, height: d))
    }
}
