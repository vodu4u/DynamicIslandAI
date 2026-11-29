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
    var transitionStyle: IslandAnimation = .island
    var isPinned = false
    var expandedSize = CGSize(width: 800, height: 600)
    var collapsedWidth: CGFloat = 190

    /// The selected app window is in place below the header (the island draws only its header then).
    var isLive = false
    /// Still image shown in the content area while animating (instead of the live window).
    var snapshot: NSImage?
    /// A window is being dragged over the notch.
    var dropTargeted = false
    /// Over a full-screen app: the selected window is shown as a live mirror and typing is passed to it.
    var isMirroring = false
    @ObservationIgnored var mirrorView: MirrorView?
    @ObservationIgnored var lastKeystroke = Date.distantPast

    /// The collapsed notch's icon + status ("wings"): faded on their own timing, not snapped.
    var wingsVisible = true
    /// What the wings show. Keeps the last non-empty indicator so it can fade out before the wings
    /// retract (instead of being removed instantly).
    var shownIndicator = IslandIndicator()
    /// Fades the wing content in after the wings grow and out before they retract.
    var wingContentVisible = false

    // Interaction guards that keep the panel open.
    var isHovering = false
    var isDragging = false
    var isMenuOpen = false
    var isDialogOpen = false
    var isResizing = false

    // Actions wired by IslandController.
    @ObservationIgnored var collapse: () -> Void = {}
    @ObservationIgnored var openSettings: () -> Void = {}
    @ObservationIgnored var makeKey: () -> Void = {}
    @ObservationIgnored var selectTab: (WindowTab) -> Void = { _ in }
    @ObservationIgnored var releaseTab: (WindowTab) -> Void = { _ in }

    static let shadowMargin: CGFloat = 24

    /// The selected window's own title bar (traffic lights). The window is placed so its title bar lies
    /// in the header row, under the tabs — hidden without costing any extra space.
    var windowTitleBar: CGFloat = 0

    /// Menu-bar-high top row (tabs, pin, settings) — at least the notch.
    var baseHeaderHeight: CGFloat { max(geometry.notchHeight, 32) }
    /// The header row: menu-bar high, or as tall as the window's title bar if that's taller.
    var headerHeight: CGFloat { max(baseHeaderHeight, windowTitleBar) }
}
