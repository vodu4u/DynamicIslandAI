import SwiftUI
import QuartzCore

/// How the island opens and closes. Chosen separately for opening and closing in Settings.
enum IslandAnimation: String, CaseIterable, Identifiable {
    case island   // shape grows out of the notch, content fades in after it
    case elastic  // same, with a springy overshoot
    case fade     // the whole panel snaps in/out with a quick fade
    case slide    // drops down from under the menu bar
    case zoom     // scales up from the notch
    case instant  // no animation

    var id: String { rawValue }

    var title: String {
        switch self {
        case .island: "Island"
        case .elastic: "Elastic"
        case .fade: "Fade"
        case .slide: "Slide"
        case .zoom: "Zoom"
        case .instant: "Instant"
        }
    }

    /// Styles that grow the notch shape; the others show the full panel and animate its presentation.
    var growsShape: Bool { self == .island || self == .elastic }

    // How the panel looks while hidden (only for presentation styles).
    var hiddenScale: CGFloat { self == .zoom ? 0.86 : 1 }
    var hiddenOffset: CGFloat { self == .slide ? -60 : 0 }

    /// Fade, slide and zoom show and hide the whole island at once (animated on the window's layer).
    var presentsWhole: Bool { self == .fade || self == .slide || self == .zoom }

    /// The same timing as `openAnimation` / `closeAnimation`, for Core Animation.
    func layerAnimation(opening: Bool, _ k: Double) -> CABasicAnimation {
        func spring(_ response: Double, _ damping: Double) -> CABasicAnimation {
            let a = CASpringAnimation(perceptualDuration: response * k, bounce: 1 - damping)
            a.duration = a.settlingDuration
            return a
        }
        func eased(_ duration: Double, _ name: CAMediaTimingFunctionName) -> CABasicAnimation {
            let a = CABasicAnimation()
            a.duration = duration * k
            a.timingFunction = CAMediaTimingFunction(name: name)
            return a
        }
        switch (self, opening) {
        case (.fade, true): return eased(0.12, .easeOut)
        case (.slide, true): return spring(0.32, 0.9)
        case (.zoom, true): return spring(0.3, 0.82)
        case (.fade, false): return eased(0.1, .easeIn)
        case (.slide, false): return eased(0.18, .easeIn)
        case (.zoom, false): return eased(0.15, .easeIn)
        default: return eased(0.2, .easeOut)
        }
    }

    /// `k` = 1 / animation speed setting.
    func openAnimation(_ k: Double) -> Animation {
        switch self {
        case .island: .spring(response: 0.34 * k, dampingFraction: 0.84)
        case .elastic: .spring(response: 0.42 * k, dampingFraction: 0.62)
        case .fade: .easeOut(duration: 0.12 * k)
        case .slide: .spring(response: 0.32 * k, dampingFraction: 0.9)
        case .zoom: .spring(response: 0.3 * k, dampingFraction: 0.82)
        case .instant: .linear(duration: 0)
        }
    }

    func closeAnimation(_ k: Double) -> Animation {
        switch self {
        case .island, .elastic: .spring(response: 0.26 * k, dampingFraction: 1)
        case .fade: .easeIn(duration: 0.1 * k)
        case .slide: .easeIn(duration: 0.18 * k)
        case .zoom: .easeIn(duration: 0.15 * k)
        case .instant: .linear(duration: 0)
        }
    }

    /// When the close animation is visually done and the window can shrink back to the notch.
    func closeDuration(_ k: Double) -> Double {
        switch self {
        case .island, .elastic: 0.32 * k
        case .fade: 0.11 * k
        case .slide: 0.19 * k
        case .zoom: 0.16 * k
        case .instant: 0
        }
    }
}
