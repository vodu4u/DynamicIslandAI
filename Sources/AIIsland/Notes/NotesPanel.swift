import AppKit
import SwiftUI

/// The notebook beside the chat (or over the whole island). When the open chat's project has its own notes, two
/// tabs switch between them and the general ones.
struct NotesPanel: View {
    let model: IslandViewModel
    /// The open chat's folder ("" when no chat with one is open).
    var folder = ""
    let expanded: Bool
    let toggleExpanded: () -> Void
    let close: () -> Void
    @ViewState private var reload = 0
    @ViewState private var project = ProjectNotebook.shared

    var body: some View {
        let own = project.exists && project.picked
        VStack(spacing: 0) {
            if project.exists {
                NotesTabs(project: Binding(get: { project.picked }, set: { project.picked = $0 }), name: (folder as NSString).lastPathComponent)
                    .padding(.top, 10).padding(.horizontal, 12)
                    .transition(.opacity)
            }
            if own, let store = project.store {
                NotesEditor(model: model, store: store, jump: project.jump, reloadToken: project.reload, expanded: expanded, toggleExpanded: toggleExpanded)
                    .id(store.file)
                    .padding(.top, 4)
            } else {
                NotesEditor(model: model, startProject: project.store != nil && !project.exists ? { project.create() } : nil,
                            reloadToken: reload, expanded: expanded, toggleExpanded: toggleExpanded)
                    .padding(.top, 4)
            }
        }
        .animation(.easeOut(duration: 0.15), value: project.exists)
        .background(Color.surface(0.115))
        .onAppear { if NotesStore.shared.changedElsewhere { reload += 1 } }
        .onChange(of: folder, initial: true) { project.follow(folder) }
    }
}

/// "General" | "This project".
private struct NotesTabs: View {
    @Binding var project: Bool
    let name: String
    @Namespace private var space

    var body: some View {
        HStack(spacing: 2) {
            tab("General", on: !project, help: "Your notes, the same in every chat") { project = false }
            tab("This project", on: project, help: "Notes of \(name): \(ProjectNotes.fileName) in its folder. Its agents can write there too") { project = true }
        }
        .padding(2)
        .background(Capsule().fill(Color.ink.opacity(0.06)))
    }

    private func tab(_ title: String, on: Bool, help: String, pick: @escaping () -> Void) -> some View {
        Button { withAnimation(.smooth(duration: 0.2)) { pick() } } label: {
            Text(title).font(.system(size: ChatTheme.s(12), weight: .medium)).lineLimit(1)
                .foregroundStyle(Color.ink.opacity(on ? 0.95 : 0.55))
                .frame(maxWidth: .infinity).padding(.vertical, 5)
                .background { if on { Capsule().fill(Color.ink.opacity(0.14)).matchedGeometryEffect(id: "tab", in: space) } }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onPointerHover(clickable: true) { _ in }
        .help(help)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A picture from the notebook over the whole island; a click or Esc closes it.
struct ImageViewer: View {
    let url: URL
    /// The pictures around it: a click on the right third shows the next, on the left third the previous,
    /// in the middle closes (← → too). The grid button shows them all.
    var gallery: [URL] = []
    var show: (URL) -> Void = { _ in }
    let close: () -> Void

    @ViewState private var keys: Any?
    @ViewState private var direction: CGFloat = 1
    @ViewState private var grid = false
    @ViewState private var image: NSImage?
    @ViewState private var appeared = false
    /// Where the pointer is (in the viewer's space) and the frames of what's clickable, for hover and the cursor
    /// (the island's own hover tracking is switched off underneath).
    @ViewState private var mouse: CGPoint?
    @ViewState private var targets: [String: CGRect] = [:]
    @ViewState private var size: CGSize = .zero

    private static let space = "imageViewer"
    private var list: [URL] { gallery.contains(url) ? gallery : [url] }
    private var index: Int { list.firstIndex(of: url) ?? 0 }
    private var hasPrevious: Bool { index > 0 }
    private var hasNext: Bool { index < list.count - 1 }

    /// -1 / 1 over the left / right third (when there's a picture that way), 0 elsewhere.
    private var side: Int {
        guard !grid, let mouse, hovered == nil, size.width > 0 else { return 0 }
        if mouse.x < size.width / 3, hasPrevious { return -1 }
        if mouse.x > size.width * 2 / 3, hasNext { return 1 }
        return 0
    }
    private var hovered: String? {
        guard let mouse else { return nil }
        return targets.first { $0.value.contains(mouse) }?.key
    }

    /// The hand over anything that does something on click except closing: arrows' thirds, buttons, thumbnails.
    private func wantsHand(at p: CGPoint?) -> Bool {
        guard let p else { return false }
        if targets.values.contains(where: { $0.contains(p) }) { return true }
        guard !grid, size.width > 0 else { return false }
        return (p.x < size.width / 3 && hasPrevious) || (p.x > size.width * 2 / 3 && hasNext)
    }

    private func step(_ by: Int) {
        let i = index + by
        guard list.indices.contains(i) else { return }
        direction = by > 0 ? 1 : -1
        withAnimation(.smooth(duration: 0.22)) { show(list[i]) }
    }

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).overlay(Color.black.opacity(0.72))
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .named(Self.space)) { p in
                    if grid { withAnimation(.smooth(duration: 0.2)) { grid = false }; return }
                    if p.x < size.width / 3, hasPrevious { step(-1) }
                    else if p.x > size.width * 2 / 3, hasNext { step(1) }
                    else { close() }
                }
                .contextMenu { if !grid { PictureMenu(url: url, viewer: true) } }
            if grid { gridView.transition(.opacity.combined(with: .scale(scale: 0.98))) }
            else { picture.transition(.opacity) }
        }
        .overlay(alignment: .top) { toolbar }
        .overlay {
            if !grid, list.count > 1 {
                HStack {
                    arrow("chevron.left", shown: hasPrevious, lit: side < 0)
                    Spacer()
                    arrow("chevron.right", shown: hasNext, lit: side > 0)
                }
                .padding(.horizontal, 14)
                .allowsHitTesting(false)
            }
        }
        .coordinateSpace(.named(Self.space))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .background(CoverProbe(moved: { mouse = $0 }, cursor: { wantsHand(at: $0) ? .pointingHand : .arrow }))
        .onChange(of: grid) { Pointer.shared.refresh() }
        .onChange(of: url) { Pointer.shared.refresh() }
        .scaleEffect(appeared ? 1 : 0.985)
        .transition(.opacity)
        .task(id: url) { await load() }
        .onAppear {
            withAnimation(.smooth(duration: 0.2)) { appeared = true }
            keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
                switch e.keyCode {
                case 123 where !grid: step(-1); return nil // ←
                case 124 where !grid: step(1); return nil  // →
                default: return e
                }
            }
        }
        .onDisappear { if let keys { NSEvent.removeMonitor(keys) }; keys = nil }
    }

    // MARK: Parts

    private var picture: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 1))
                    .shadow(color: .black.opacity(0.45), radius: 24, y: 8)
                    .id(url)
                    .transition(.asymmetric(insertion: .offset(x: 36 * direction).combined(with: .opacity),
                                            removal: .offset(x: -24 * direction).combined(with: .opacity)))
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, list.count > 1 ? 64 : 28).padding(.top, 50).padding(.bottom, 36)
        .overlay(alignment: .bottom) {
            Text(url.lastPathComponent).font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
                .lineLimit(1).truncationMode(.middle).padding(.horizontal, 80).padding(.bottom, 12)
                .allowsHitTesting(false)
        }
    }

    private var gridView: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 132, maximum: 200), spacing: 12)], spacing: 12) {
                ForEach(Array(list.enumerated()), id: \.offset) { i, item in
                    let key = "pic\(i)"
                    let lit = hovered == key
                    FileThumbnail(url: item, size: 132)
                        .frame(maxWidth: .infinity)
                        .frame(height: 104)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(item == url ? Color.white.opacity(0.85) : .white.opacity(lit ? 0.35 : 0.1), lineWidth: item == url ? 2 : 1))
                        .scaleEffect(lit ? 1.025 : 1)
                        .animation(.smooth(duration: 0.15), value: lit)
                        .track(key, in: Self.space, into: $targets)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            direction = i >= index ? 1 : -1
                            show(item)
                            withAnimation(.smooth(duration: 0.2)) { grid = false }
                        }
                        .onDisappear { targets[key] = nil }
                        .contextMenu { PictureMenu(url: item, viewer: true) }
                }
            }
            .padding(.horizontal, 20).padding(.top, 54).padding(.bottom, 20)
        }
        .scrollIndicators(.never)
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            if list.count > 1 {
                Text(grid ? "\(list.count) pictures" : "\(index + 1) of \(list.count)")
                    .font(.system(size: 11.5, weight: .medium)).monospacedDigit().foregroundStyle(.white.opacity(0.75))
                    .padding(.horizontal, 10).frame(height: 26)
                    .background(Capsule().fill(.white.opacity(0.08)))
                    .contentTransition(.numericText())
            }
            Spacer()
            HStack(spacing: 2) {
                if list.count > 1 {
                    tool("grid", grid ? "photo" : "square.grid.2x2", help: grid ? "Back to the picture" : "All pictures") {
                        withAnimation(.smooth(duration: 0.2)) { grid.toggle() }
                    }
                }
                tool("open", "arrow.up.forward.square", help: "Open in Preview") { NSWorkspace.shared.open(url) }
                tool("close", "xmark", help: "Close (Esc)", action: close)
            }
            .padding(2)
            .background(Capsule().fill(.white.opacity(0.08)))
        }
        .padding(10)
    }

    private func tool(_ key: String, _ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(hovered == key ? 1 : 0.72))
                .frame(width: 26, height: 22)
                .background(Capsule().fill(.white.opacity(hovered == key ? 0.14 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .track(key, in: Self.space, into: $targets)
        .animation(.easeOut(duration: 0.12), value: hovered == key)
    }

    private func arrow(_ symbol: String, shown: Bool, lit: Bool) -> some View {
        Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 34, height: 34)
            .background(Circle().fill(.white.opacity(lit ? 0.2 : 0.08)))
            .scaleEffect(lit ? 1.06 : 1)
            .opacity(shown ? (lit ? 1 : 0.5) : 0)
            .animation(.smooth(duration: 0.15), value: lit)
    }

    private func load() async {
        let url = url
        let cg = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            let source = url.isFileURL ? CGImageSourceCreateWithURL(url as CFURL, nil)
                : (try? Data(contentsOf: url)).flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
            guard let source else { return nil }
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                         kCGImageSourceThumbnailMaxPixelSize: 3200]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary)
        }.value
        guard !Task.isCancelled else { return }
        let next = cg.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
        withAnimation(.smooth(duration: 0.22)) { image = next }
    }
}

private extension View {
    /// Keeps this view's frame (in the viewer's space) under `key`.
    func track(_ key: String, in space: String, into frames: Binding<[String: CGRect]>) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { frames.wrappedValue[key] = $0 }
    }
}

/// While the viewer is up: takes the island's pointer tracking (nothing underneath lights up or changes the
/// cursor, its text fields' cursor rects are off) and reports where the pointer is, in the viewer's space.
private struct CoverProbe: NSViewRepresentable {
    let moved: (CGPoint?) -> Void
    let cursor: (CGPoint?) -> NSCursor

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.moved = moved; view.cursor = cursor }
    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.release() }

    final class Probe: NSView, PointerCursorOwner {
        var moved: (CGPoint?) -> Void = { _ in }
        var cursor: (CGPoint?) -> NSCursor = { _ in .arrow }
        private weak var covered: NSWindow?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return release() }
            covered = window
            window.disableCursorRects()
            Pointer.shared.cover = self
        }

        /// Every move over the island comes here while the viewer is up: where the pointer is, and its cursor.
        func pointerCursor(atScreen screen: NSPoint) -> NSCursor? {
            guard let window else { return nil }
            let p = convert(window.convertPoint(fromScreen: screen), from: nil)
            let point = bounds.contains(p) ? CGPoint(x: p.x, y: isFlipped ? p.y : bounds.height - p.y) : nil
            moved(point)
            return cursor(point)
        }

        func release() {
            covered?.enableCursorRects()
            covered?.resetCursorRects()
            covered = nil
            if Pointer.shared.cover === self { Pointer.shared.cover = nil }
            NSCursor.arrow.set()
        }
    }
}

/// The grip between chat and notes: drag to resize. The width is saved when the drag ends, and only
/// from a real drag: a gesture cut short (e.g. the island closing under the mouse) can't shrink it.
struct NotesDivider: View {
    @Binding var width: Double
    let limits: ClosedRange<Double>
    @ViewState private var start: Double?
    /// Where the drag began on screen: the notes (and this grip) move with the drag, so their own coordinates do too.
    @ViewState private var grabbed: CGFloat = 0
    @ViewState private var live: Double?
    @ViewState private var hovering = false

    var body: some View {
        Rectangle().fill(Color.ink.opacity(hovering || start != nil ? 0.18 : 0.08)).frame(width: 1)
            .frame(width: 7)
            .contentShape(Rectangle())
            .onPointerHover(cursor: .resizeLeftRight) { hovering = $0 }
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { _ in
                    guard NSEvent.pressedMouseButtons & 1 != 0 else { return }
                    if start == nil { start = width; grabbed = NSEvent.mouseLocation.x }
                    let next = min(max((start ?? width) - (NSEvent.mouseLocation.x - grabbed), limits.lowerBound), limits.upperBound)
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
