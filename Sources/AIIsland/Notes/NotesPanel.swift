import AppKit
import SwiftUI

/// The notebook beside the chat (or over the whole island).
struct NotesPanel: View {
    let model: IslandViewModel
    let expanded: Bool
    let toggleExpanded: () -> Void
    let close: () -> Void
    @State private var reload = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text("Notes").font(.system(size: ChatTheme.s(13), weight: .semibold))
                Spacer()
                Button { NSWorkspace.shared.activateFileViewerSelecting([NotesStore.file]) } label: {
                    Image(systemName: "folder").font(.system(size: ChatTheme.s(12))).frame(width: 16, height: 16)
                }
                .buttonStyle(SoftButtonStyle(horizontal: 4, vertical: 3)).help("Show the notes file in Finder")
                Button(action: toggleExpanded) {
                    Image(systemName: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: ChatTheme.s(11.5))).frame(width: 16, height: 16)
                }
                .buttonStyle(SoftButtonStyle(horizontal: 4, vertical: 3)).help(expanded ? "Back beside the chat" : "Use the whole island")
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: ChatTheme.s(11), weight: .medium)).frame(width: 16, height: 16)
                }
                .buttonStyle(SoftButtonStyle(horizontal: 4, vertical: 3)).help("Close notes")
            }
            .padding(.leading, 14).padding(.trailing, 8).frame(height: 36)
            Color.ink.opacity(0.07).frame(height: 1)
            NotesEditor(model: model, reloadToken: reload)
        }
        .background(Color.surface(0.115))
        .onAppear { if NotesStore.shared.changedElsewhere { reload += 1 } }
    }
}

/// A picture from the notebook over the whole island; a click or Esc closes it.
struct ImageViewer: View {
    let url: URL
    let close: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.88)
            if let image = NSImage(contentsOf: url) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit().padding(24)
            }
        }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 4) {
                Button { NSWorkspace.shared.open(url) } label: { Image(systemName: "arrow.up.forward.square").frame(width: 18, height: 18) }
                    .buttonStyle(SoftButtonStyle(base: 0.1)).help("Open in Preview")
                Button(action: close) { Image(systemName: "xmark").frame(width: 18, height: 18) }
                    .buttonStyle(SoftButtonStyle(base: 0.1)).help("Close (Esc)")
            }
            .padding(10)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: close)
        .transition(.opacity)
    }
}

/// The grip between chat and notes: drag to resize.
/// The grip between chat and notes: drag to resize. The width is saved when the drag ends, and only
/// from a real drag: a gesture cut short (e.g. the island closing under the mouse) can't shrink it.
struct NotesDivider: View {
    @Binding var width: Double
    let limits: ClosedRange<Double>
    @State private var start: Double?
    @State private var live: Double?
    @State private var hovering = false

    var body: some View {
        Rectangle().fill(Color.ink.opacity(hovering || start != nil ? 0.18 : 0.08)).frame(width: 1)
            .frame(width: 7)
            .contentShape(Rectangle())
            .onPointerHover { inside in
                hovering = inside
                if inside { NSCursor.resizeLeftRight.set() } else if start == nil { NSCursor.arrow.set() }
            }
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { value in
                    guard NSEvent.pressedMouseButtons & 1 != 0 else { return }
                    if start == nil { start = width }
                    let next = min(max((start ?? width) - value.translation.width, limits.lowerBound), limits.upperBound)
                    live = next
                    width = next
                    NSCursor.resizeLeftRight.set()
                }
                .onEnded { _ in
                    if let live { UserDefaults.standard.set(live, forKey: "notesWidthSaved") }
                    start = nil
                    live = nil
                })
            .onDisappear { start = nil; live = nil }
    }
}
