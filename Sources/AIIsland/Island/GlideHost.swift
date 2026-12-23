import AppKit
import SwiftUI

/// Part of the island that moves as one picture. Its new place and size apply at once, a single layout, and Core
/// Animation carries it there from where it was. Moved by SwiftUI instead, the whole island's focus order was worked
/// out again on every frame (30-50 frames a second with a long chat open).
struct GlideHost<Content: View>: NSViewRepresentable {
    /// Where it stands, left to right. A change glides; the caller moves the frame itself, without an animation.
    let place: CGFloat
    /// Comes in from this far to the right when it's first shown (0: it's just there).
    var entersFrom: CGFloat = 0
    let content: Content

    init(place: CGFloat, entersFrom: CGFloat = 0, @ViewBuilder content: () -> Content) {
        self.place = place
        self.entersFrom = entersFrom
        self.content = content()
    }

    func makeCoordinator() -> GlidePlace { GlidePlace() }

    func makeNSView(context: Context) -> NSHostingView<AnyView> {
        let host = NSHostingView(rootView: root(context))
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.wantsLayer = true
        context.coordinator.place = place
        glide(host, from: entersFrom)
        return host
    }

    func updateNSView(_ host: NSHostingView<AnyView>, context: Context) {
        host.rootView = root(context)
        glide(host, from: context.coordinator.place - place)
        context.coordinator.place = place
    }

    /// As big as it's given. Asked by AppKit instead, it measured every view of the chat inside on each layout of
    /// the island, also with a web page on screen and the chat behind it.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSHostingView<AnyView>, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 600, height: 400))
    }

    private func root(_ context: Context) -> AnyView { AnyView(content.environment(\.self, context.environment)) }

    /// Added to whatever is still moving, so turning back halfway stays smooth.
    private func glide(_ host: NSView, from distance: CGFloat) {
        guard abs(distance) > 0.5, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let a = CASpringAnimation(keyPath: "transform.translation.x")
        a.mass = 1
        a.stiffness = pow(2 * .pi / NotesSlide.response, 2)
        a.damping = 2 * sqrt(a.stiffness) // settles without swinging past
        a.fromValue = distance
        a.toValue = 0
        a.isAdditive = true
        a.duration = NotesSlide.duration
        a.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        host.layer?.add(a, forKey: nil)
    }
}

/// Where a `GlideHost` last stood. (Not nested in it: Swift 6.3's optimizer crashes on that.)
final class GlidePlace { var place: CGFloat = 0 }

/// Notes sliding in and out beside the chat.
enum NotesSlide {
    static let response = 0.42
    /// By then it stands still.
    static let duration = 0.75
}
