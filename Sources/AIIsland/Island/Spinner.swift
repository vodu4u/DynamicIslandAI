import AppKit
import SwiftUI

/// The "working" spinner. Core Animation runs it in the window server, so it costs the app nothing —
/// a SwiftUI symbol effect redraws the island on every frame (over 20% CPU for a tiny icon).
struct Spinner: NSViewRepresentable {
    var size: CGFloat = 12
    var color: NSColor = .white

    func makeNSView(context: Context) -> SpinnerView { SpinnerView(size: size, color: color) }
    func updateNSView(_ view: SpinnerView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SpinnerView, context: Context) -> CGSize? { CGSize(width: size, height: size) }
}

final class SpinnerView: NSView {
    private let spokes = CAReplicatorLayer()
    private let spoke = CALayer()
    private static let count = 8, period = 0.8

    init(size: CGFloat, color: NSColor) {
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        wantsLayer = true
        let width = max(1.4, size * 0.13)
        spoke.bounds = CGRect(x: 0, y: 0, width: width, height: size * 0.29)
        spoke.position = CGPoint(x: size / 2, y: size - spoke.bounds.height / 2)
        spoke.cornerRadius = width / 2
        spoke.backgroundColor = color.cgColor
        spoke.opacity = 0.25
        spokes.frame = bounds
        spokes.instanceCount = Self.count
        spokes.instanceTransform = CATransform3DMakeRotation(-2 * .pi / CGFloat(Self.count), 0, 0, 1)
        spokes.instanceDelay = Self.period / Double(Self.count)
        spokes.addSublayer(spoke)
        layer?.addSublayer(spokes)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        spoke.removeAnimation(forKey: "spin")
        guard let window else { return }
        spokes.contentsScale = window.backingScaleFactor
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0.2
        fade.duration = Self.period
        fade.repeatCount = .infinity
        fade.isRemovedOnCompletion = false
        fade.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 30, preferred: 24)
        spoke.add(fade, forKey: "spin")
    }
}

/// An open ring that turns: a task list's current step. Core Animation, like `Spinner`.
struct RingSpinner: NSViewRepresentable {
    var size: CGFloat = 14
    var color: NSColor = .white
    var lineWidth: CGFloat = 1.8

    func makeNSView(context: Context) -> RingSpinnerView { RingSpinnerView(size: size, color: color, lineWidth: lineWidth) }
    func updateNSView(_ view: RingSpinnerView, context: Context) { view.setColor(color) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: RingSpinnerView, context: Context) -> CGSize? { CGSize(width: size, height: size) }
}

final class RingSpinnerView: NSView {
    private let ring = CAShapeLayer()

    init(size: CGFloat, color: NSColor, lineWidth: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        wantsLayer = true
        ring.frame = bounds
        let inset = lineWidth / 2
        ring.path = CGPath(ellipseIn: bounds.insetBy(dx: inset, dy: inset), transform: nil)
        ring.fillColor = nil
        ring.strokeColor = color.cgColor
        ring.lineWidth = lineWidth
        ring.lineCap = .round
        ring.strokeEnd = 0.72
        layer?.addSublayer(ring)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setColor(_ color: NSColor) { ring.strokeColor = color.cgColor }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        ring.removeAnimation(forKey: "turn")
        guard let window else { return }
        ring.contentsScale = window.backingScaleFactor
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = -2 * Double.pi // clockwise on screen
        turn.duration = 1
        turn.repeatCount = .infinity
        turn.isRemovedOnCompletion = false
        turn.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 60, preferred: 30)
        ring.add(turn, forKey: "turn")
    }
}
