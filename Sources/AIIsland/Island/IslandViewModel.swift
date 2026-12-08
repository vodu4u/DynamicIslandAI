import AppKit
import Observation

/// Presentation state of the island.
@Observable
final class IslandViewModel {
    var geometry = NotchGeometry.current()
    var isExpanded = false
    /// Content fades in slightly after the shape starts growing, and out before it shrinks.
    var contentVisible = false
    /// For presentation styles (fade/slide/zoom): the whole panel is shown or hidden as one piece.
    var presented = true
    /// The collapsed notch's icon + status ("wings"): faded on their own timing, not snapped.
    var wingsVisible = true
    /// What the wings show. Keeps the last non-empty indicator so it can fade out before the wings
    /// retract (instead of being removed instantly).
    var shownIndicator = IslandIndicator()
    /// Fades the wing content in after the wings grow and out before they retract.
    var wingContentVisible = false
    var transitionStyle: IslandAnimation = .island
    /// Whether the hosted page is awake. Turned off a while after closing, not during the animation.
    var webVisible = false
    /// Tabs kept alive: switching to one shows it exactly as it was, without loading or rebuilding.
    var liveTabs: Set<String> = []
    /// A notebook picture shown over the whole island.
    var viewedImage: URL?
    /// The little "done" move of the closed notch (scale from the top, and a shift).
    var finishScale: CGFloat = 1
    var finishOffset: CGSize = .zero
    var isPinned = false
    var expandedSize = CGSize(width: 800, height: 600)
    var collapsedWidth: CGFloat = 190

    // Interaction guards that keep the panel open.
    var isHovering = false
    var isDragging = false
    var isMenuOpen = false
    var isDialogOpen = false
    var isResizing = false
    /// The hosted page has keyboard focus / was typed into recently (don't auto-close mid-sentence).
    var composerFocused = false
    @ObservationIgnored var lastKeystroke = Date.distantPast

    // Actions wired by IslandController.
    @ObservationIgnored var collapse: () -> Void = {}
    @ObservationIgnored var openSettings: () -> Void = {}
    @ObservationIgnored var makeKey: () -> Void = {}

    static let shadowMargin: CGFloat = 24

    var isTypingRecently: Bool { composerFocused && Date().timeIntervalSince(lastKeystroke) < 2 }
}
