import AppKit
import Observation

/// Presentation state of the island.
@Observable
final class IslandViewModel {
    var geometry = NotchGeometry.current()
    var isExpanded = false
    /// Settings → Appearance → Theme, resolved ("Match macOS" follows the system).
    var darkTheme = true
    /// Content fades in slightly after the shape starts growing, and out before it shrinks.
    var contentVisible = false
    /// For presentation styles (fade/slide/zoom): the whole panel is shown or hidden as one piece.
    var presented = true
    /// The collapsed notch's icon + status ("wings"): faded on their own timing, not snapped.
    var wingsVisible = true
    /// What the wings show. Keeps the last non-empty indicator so it can fade out before the wings
    /// retract (instead of being removed instantly).
    var shownIndicator = IslandIndicator()
    /// The chats at work (and finished unseen), as upright bars beside the notch.
    var notchBars: [NotchBar] = []
    /// Fades the wing content in after the wings grow and out before they retract.
    var wingContentVisible = false
    var transitionStyle: IslandAnimation = .island
    /// Whether the hosted page is awake. Turned off a while after closing, not during the animation.
    var webVisible = false
    /// Tabs kept alive: switching to one shows it exactly as it was, without loading or rebuilding.
    var liveTabs: Set<String> = []
    /// A notebook picture shown over the whole island.
    var viewedImage: URL?
    /// The pictures around it (the chat's or the notebook's), for ← → in the viewer.
    var viewedGallery: [URL] = []
    /// The "done" feedback of the closed notch: scale from the top (x and y, for the liquid wobble),
    /// a shift, the coloured light (0…1), and the running dot's place on the outline (0…1).
    var finishScale = CGSize(width: 1, height: 1)
    var finishOffset: CGSize = .zero
    var finishGlow: Double = 0
    var finishOrbit: Double?
    /// Extra width and height of the closed island while its light plays (clear of the Mac's own notch).
    var finishGrow: CGSize = .zero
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
