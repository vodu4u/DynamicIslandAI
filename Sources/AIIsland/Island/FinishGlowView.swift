import SwiftUI

/// The "a chat finished" light around the closed notch, in the spirit of Apple Intelligence:
/// a soft colour wash spreading from the top edge of the screen beside the notch, a glowing rim
/// whose colours flow around the outline, and (Orbit) a bright dot running around it.
/// Mounted only while it plays, so the timeline costs nothing the rest of the time.
struct FinishGlowView: View {
    let size: CGSize
    let topRadius: CGFloat
    let bottomRadius: CGFloat
    /// 0…1: how bright the light is.
    let glow: Double
    /// 0…1: where the dot is on the outline (left side down, along the bottom, right side up); nil = no dot.
    let orbit: Double?
    /// How fast the colours flow (turns are 90° per second per unit).
    let spin: Double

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
            let turn = Angle.degrees((t * 90 * spin).truncatingRemainder(dividingBy: 360))
            let rim = AngularGradient(colors: Self.colors, center: .center, angle: turn)
            let edge = IslandShape(topRadius: topRadius, bottomRadius: bottomRadius, open: true)

            ZStack(alignment: .top) {
                // Light from the top of the screen, spreading out on both sides of the notch.
                Ellipse()
                    .fill(LinearGradient(colors: Self.colors + Self.colors.reversed(), startPoint: .leading, endPoint: .trailing))
                    .hueRotation(turn)
                    .frame(width: size.width + 200, height: 26)
                    .offset(y: -13)
                    .blur(radius: 16)
                    .opacity(0.85 * glow)

                // The glowing rim: a wide soft halo and a thin bright line.
                edge.stroke(rim, style: StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round))
                    .blur(radius: 9)
                    .opacity(glow)
                edge.stroke(rim, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                    .blur(radius: 1.2)
                    .opacity(glow)

                if let orbit {
                    CometTrail(progress: orbit, length: 0.28, topRadius: topRadius, bottomRadius: bottomRadius)
                        .stroke(rim, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                        .blur(radius: 3)
                    CometTrail(progress: orbit, length: 0.012, topRadius: topRadius, bottomRadius: bottomRadius)
                        .stroke(Color.white, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .shadow(color: .white.opacity(0.9), radius: 4)
                        .shadow(color: Color(red: 0.74, green: 0.51, blue: 0.95), radius: 9)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .top)
        }
        .allowsHitTesting(false)
    }
}

/// A piece of the notch's outline ending at `progress`, so the dot and its tail can be animated along it.
private struct CometTrail: Shape {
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
