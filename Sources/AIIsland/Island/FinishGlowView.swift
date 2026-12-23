import SwiftUI

/// The "a chat finished" light of the closed notch, in the spirit of Apple Intelligence:
/// a glowing rim just inside the island's edge whose colours flow around it, and (Orbit) a bright
/// dot running along it. Drawn over the island and masked to its shape, so it is exactly as wide as the island.
/// Mounted only while it plays, so the timeline costs nothing the rest of the time.
struct FinishGlowView: View {
    let size: CGSize
    let topRadius: CGFloat
    let bottomRadius: CGFloat
    /// 0…1: how bright the light is.
    let glow: Double
    /// 0…1: where the dot is on the outline (left side down, along the bottom, right side up); nil = no dot.
    let orbit: Double?
    /// How fast the colours flow, in degrees per second.
    private let spin: Double = 180

    static let colors: [Color] = [
        Color(red: 0.74, green: 0.51, blue: 0.95), // violet
        Color(red: 0.96, green: 0.45, blue: 0.76), // pink
        Color(red: 1.00, green: 0.42, blue: 0.47), // coral
        Color(red: 1.00, green: 0.73, blue: 0.44), // amber
        Color(red: 0.55, green: 0.63, blue: 1.00), // periwinkle
        Color(red: 0.32, green: 0.80, blue: 1.00), // cyan
        Color(red: 0.74, green: 0.51, blue: 0.95),
    ]

    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let turn = Angle.degrees((t * spin).truncatingRemainder(dividingBy: 360))
            let rim = AngularGradient(colors: Self.colors, center: .center, angle: turn)
            let edge = IslandShape(topRadius: topRadius, bottomRadius: bottomRadius, open: true)

            // Everything stays inside the island's own outline: the light glows inward from its edge,
            // like Siri's light along the screen edges, never past the island's real width.
            ZStack(alignment: .top) {
                // A wide soft halo and a thin bright line (doubled widths: the outer half is masked away).
                edge.stroke(rim, style: StrokeStyle(lineWidth: 18, lineCap: .round, lineJoin: .round))
                    .blur(radius: 7)
                    .opacity(0.85 * glow)
                edge.stroke(rim, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                    .blur(radius: 0.8)
                    .opacity(glow)

                if let orbit {
                    CometTrail(progress: orbit, length: 0.28, topRadius: topRadius, bottomRadius: bottomRadius)
                        .stroke(rim, style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
                        .blur(radius: 3)
                    CometTrail(progress: orbit, length: 0.012, topRadius: topRadius, bottomRadius: bottomRadius)
                        .stroke(Color.white, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                        .shadow(color: .white.opacity(0.9), radius: 3)
                        .shadow(color: Color(red: 0.74, green: 0.51, blue: 0.95), radius: 7)
                }
            }
            .blendMode(.plusLighter)
            .mask(IslandShape(topRadius: topRadius, bottomRadius: bottomRadius))
            .frame(width: size.width, height: size.height, alignment: .top)
        }
        .allowsHitTesting(false)
    }
}

/// A piece of the notch's outline ending at `progress`, so the dot and its tail can be animated along it.
private nonisolated struct CometTrail: Shape {
    var progress: Double
    let length: Double
    let topRadius: CGFloat
    let bottomRadius: CGFloat

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let outline = IslandShape(topRadius: topRadius, bottomRadius: bottomRadius, open: true).path(in: rect)
        let end = min(max(progress, 0), 1)
        return outline.trimmedPath(from: max(end - length, 0), to: end)
    }
}
