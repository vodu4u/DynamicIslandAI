import SwiftUI

/// Something wider than the chat (a table, code, a diff): it scrolls sideways, with a bar under it that stays in
/// sight and can be dragged or clicked. macOS hides its own bars, and a plain mouse has no sideways wheel.
struct SideScroll<Content: View>: View {
    var axes: Axis.Set = .horizontal
    /// The scrolling part's height, when it's limited.
    var height: CGFloat?
    /// The bar's room at the sides and below.
    var inset: CGFloat = 0
    @ViewBuilder let content: Content

    @ViewState private var place = SidePlace()
    @ViewState private var position = ScrollPosition()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(axes, showsIndicators: false) { content }
                .scrollPosition($position)
                .onScrollGeometryChange(for: SidePlace.Values.self) {
                    .init(x: $0.contentOffset.x, y: $0.contentOffset.y, content: $0.contentSize.width, room: $0.containerSize.width)
                } action: { place.set($1) }
                .frame(height: height)
            if place.wide {
                SideBar(place: place) { x in
                    if axes.contains(.vertical) { position.scrollTo(point: CGPoint(x: x, y: place.now.y)) } else { position.scrollTo(x: x) }
                }
                .padding(.horizontal, inset).padding(.bottom, inset / 2)
            }
        }
    }
}

/// How far it's scrolled. On its own, so that scrolling redraws only the bar.
@Observable
final class SidePlace {
    nonisolated struct Values: Equatable {
        var x: CGFloat = 0, y: CGFloat = 0, content: CGFloat = 0, room: CGFloat = 0
        var most: CGFloat { max(0, content - room) }
    }
    private(set) var now = Values()
    private(set) var wide = false

    func set(_ new: Values) {
        now = new
        let wide = new.room > 0 && new.most > 1
        if wide != self.wide { self.wide = wide }
    }
}

private struct SideBar: View {
    let place: SidePlace
    let scroll: (CGFloat) -> Void
    /// Where the thumb was taken hold of, from its left end.
    @ViewState private var hold: CGFloat?
    @ViewState private var hovering = false

    var body: some View {
        GeometryReader { geo in
            let now = place.now, track = geo.size.width
            let thumb = min(track, max(36, track * now.room / max(now.content, 1)))
            let free = max(track - thumb, 1)
            let x = now.most > 0 ? free * min(max(now.x / now.most, 0), 1) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(Color.ink.opacity(0.07))
                Capsule().fill(Color.ink.opacity(hold != nil ? 0.5 : hovering ? 0.4 : 0.25)).frame(width: thumb).offset(x: x)
            }
            .frame(height: 6).frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                // On the thumb: it moves along. Beside it: it comes to the pointer.
                let start = drag.startLocation.x
                let grip = hold ?? (start >= x && start <= x + thumb ? start - x : thumb / 2)
                if hold == nil { hold = grip }
                scroll(min(max((drag.location.x - grip) / free, 0), 1) * now.most)
            }.onEnded { _ in hold = nil })
        }
        .frame(height: 16)
        .onPointerHover { hovering = $0 }
        .accessibilityHidden(true) // the content itself scrolls
    }
}
