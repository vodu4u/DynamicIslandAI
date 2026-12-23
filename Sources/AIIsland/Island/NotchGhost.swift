import AppKit
import SwiftUI

/// The closed notch as it looked the moment the island opened, drawn over the opening panel: it's sucked up
/// into the notch instead of vanishing at once (fade, slide and zoom show the whole panel in its place).
/// On closing the same the other way: it flows out of the notch's middle before the real one takes over.
/// A small picture of its own moved by Core Animation, so nothing in the island is laid out for it.
final class NotchGhost: NSView {
    static let steps: [(x: CGFloat, y: CGFloat)] = [(1, 1), (0.8, 0.94), (0.42, 0.62), (0.12, 0.02)]

    init(model: IslandViewModel, compact: Bool) {
        let size = CGSize(width: model.collapsedWidth, height: model.geometry.notchHeight)
        super.init(frame: CGRect(origin: .zero, size: size))
        wantsLayer = true
        autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin] // stays under the notch when the window shrinks
        let content = ZStack {
            IslandShape(topRadius: 8, bottomRadius: 10).fill(Color.black)
            CollapsedIndicatorView(indicator: model.shownIndicator, bars: model.notchBars, notchWidth: model.geometry.notchWidth,
                                   height: size.height, compact: compact, still: true)
                .padding(.horizontal, 8)
                .opacity(model.wingContentVisible ? 1 : 0)
        }
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.frame = bounds
        addSubview(host)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Narrows towards the middle and goes up into the top edge, then removes itself.
    func suckUp(duration: Double) {
        guard let layer else { return removeFromSuperview() }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in MainActor.assumeIsolated { self?.removeFromSuperview() } }
        // Gathers speed, as if pulled in; the sides come in a little ahead of the height.
        let pull = CAKeyframeAnimation(keyPath: "transform")
        pull.values = Self.steps.map { NSValue(caTransform3D: layer.scaledFromTop(x: $0.x, y: $0.y)) }
        pull.keyTimes = [0, 0.4, 0.75, 1]
        pull.calculationMode = .cubic
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 1, 0]
        fade.keyTimes = [0, 0.7, 1]
        let group = CAAnimationGroup()
        group.animations = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? [fade] : [pull, fade]
        group.duration = duration
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        layer.add(group, forKey: "suck")
        CATransaction.commit()
    }
}

extension NotchGhost {
    /// Grows out of the top middle to the notch's full width, then calls `completion` (it stays, for the real
    /// notch to appear under it).
    func flowOut(duration: Double, completion: @escaping () -> Void) {
        guard let layer else { return completion() }
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { completion() } }
        // Held back a moment while the panel goes, then out fast and softly to a stop.
        let grow = CAKeyframeAnimation(keyPath: "transform")
        let steps: [(x: CGFloat, y: CGFloat)] = [(0.12, 0.02), (0.12, 0.02), (0.62, 0.78), (0.93, 0.98), (1, 1)]
        grow.values = steps.map { NSValue(caTransform3D: layer.scaledFromTop(x: $0.x, y: $0.y)) }
        grow.keyTimes = [0, 0.2, 0.5, 0.75, 1]
        grow.timingFunctions = [.init(name: .linear), .init(name: .easeIn), .init(name: .linear), .init(name: .easeOut)]
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 0, 1, 1]
        fade.keyTimes = [0, 0.2, 0.35, 1]
        let group = CAAnimationGroup()
        group.animations = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? [fade] : [grow, fade]
        group.duration = duration
        layer.add(group, forKey: "flow")
        CATransaction.commit()
    }

    /// Reopened while it was flowing out: gone quickly, from wherever it is.
    func vanish(duration: Double) {
        guard let layer else { return removeFromSuperview() }
        let now = layer.presentation()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in MainActor.assumeIsolated { self?.removeFromSuperview() } }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = now?.opacity ?? 1
        fade.toValue = 0
        fade.duration = duration
        if let now { layer.transform = now.transform }
        layer.removeAnimation(forKey: "flow")
        layer.opacity = 0
        layer.add(fade, forKey: "vanish")
        CATransaction.commit()
    }
}

extension CALayer {
    /// A scale (and a shift up) around the middle of the top edge, whatever the layer's own anchor.
    func scaledFromTop(x: CGFloat, y: CGFloat, up: CGFloat = 0) -> CATransform3D {
        let b = bounds
        let anchor = CGPoint(x: anchorPoint.x * b.width, y: anchorPoint.y * b.height)
        let pivot = CGPoint(x: b.midX, y: isGeometryFlipped ? b.minY : b.maxY)
        var t = CATransform3DMakeTranslation(pivot.x - anchor.x, pivot.y - anchor.y, 0)
        t = CATransform3DScale(t, x, y, 1)
        t = CATransform3DTranslate(t, anchor.x - pivot.x, anchor.y - pivot.y, 0)
        return CATransform3DConcat(t, CATransform3DMakeTranslation(0, isGeometryFlipped ? -up : up, 0))
    }
}
