import AppKit
import SwiftUI
import UniformTypeIdentifiers

private struct ChatOpenPictureKey: EnvironmentKey {
    static let defaultValue: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
}

extension EnvironmentValues {
    /// Shows a picture inside the island (set by the chat; outside it, the default app opens it).
    var chatOpenPicture: @MainActor (URL) -> Void {
        get { self[ChatOpenPictureKey.self] }
        set { self[ChatOpenPictureKey.self] = newValue }
    }
}

extension Notification.Name {
    /// Files to add to the open chat's message box (object: a URL or [URL]).
    static let aiislandAttachPicture = Notification.Name("aiislandAttachPicture")
}

extension View {
    /// A picture in the chat: a click shows it in the island; right-click copies, saves, attaches, reveals it.
    func pictureActions(_ url: URL, attached: Bool = false) -> some View { modifier(PictureActions(url: url, attached: attached)) }
}

private struct PictureActions: ViewModifier {
    let url: URL
    /// Already in the message box: no "Attach as context".
    var attached = false
    @Environment(\.chatOpenPicture) private var openPicture

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onTapGesture { openPicture(url) }
            // Drag it out: into Finder, another app, or another chat tab (hold over the tab to open it).
            .onDrag { (url.isFileURL ? NSItemProvider(contentsOf: url) : nil) ?? NSItemProvider(object: url as NSURL) }
            .onPointerHover(clickable: true) { _ in }
            .help(url.lastPathComponent)
            .contextMenu { PictureMenu(url: url, attached: attached) }
    }
}

/// The right-click menu of a picture: copy, save, attach, paths, open, reveal. Used in the chat and the viewer.
struct PictureMenu: View {
    let url: URL
    /// Already in the message box: no "Attach as context".
    var attached = false
    /// Shown in the viewer: "Open in Preview" too.
    var viewer = false

    var body: some View {
        Button("Copy Image") { Self.copyImage(url) }
        Button("Save Image…") { Self.save(url) }
        Divider()
        if !attached {
            Button("Attach as Context") { NotificationCenter.default.post(name: .aiislandAttachPicture, object: url) }
                .disabled(!url.isFileURL)
        }
        Menu("Copy") {
            Button("Absolute Path") { Self.copy(url.isFileURL ? url.path : url.absoluteString) }
            Button("Filename") { Self.copy(url.lastPathComponent) }
        }
        Divider()
        if viewer { Button("Open in Preview") { NSWorkspace.shared.open(url) } }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            .disabled(!url.isFileURL)
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func copyImage(_ url: URL) {
        guard let image = NSImage(contentsOf: url) else { return }
        let board = NSPasteboard.general
        board.clearContents()
        var items: [NSPasteboardWriting] = [image]
        if url.isFileURL { items.append(url as NSURL) }
        board.writeObjects(items)
    }

    static func save(_ url: URL) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = url.lastPathComponent
        if let type = UTType(filenameExtension: url.pathExtension) { panel.allowedContentTypes = [type] }
        panel.level = .floating + 2 // above the island
        let source = url
        panel.begin { response in
            guard response == .OK, let target = panel.url else { return }
            Task.detached {
                guard let data = try? Data(contentsOf: source) else { return }
                try? data.write(to: target)
            }
        }
    }
}

/// A tab or chat that opens when something dragged rests on it for a second, so it can be dropped inside.
/// `drop` handles a drop right on it (nil: it just opens).
struct SpringLoaded: DropDelegate {
    let open: @MainActor () -> Void
    var drop: (@MainActor ([NSItemProvider]) -> Void)? = nil
    @MainActor private static var pending: Task<Void, Never>?

    func validateDrop(info: DropInfo) -> Bool { true }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }
    func dropEntered(info: DropInfo) {
        Self.pending?.cancel()
        Self.pending = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.15)) { open() } }
        }
    }
    func dropExited(info: DropInfo) { Self.pending?.cancel() }
    func performDrop(info: DropInfo) -> Bool {
        Self.pending?.cancel()
        open()
        guard let drop else { return false } // the island's tabs: drop again on the chat to attach
        drop(info.itemProviders(for: [.fileURL, .image]))
        return true
    }
}

/// A chat's tab above the conversation: chats dragged onto it are pinned in its place, files open it
/// after a second (or go into it when dropped right on it).
struct ChatTabDrop: DropDelegate {
    let files: SpringLoaded
    let chats: @MainActor ([String]) -> Void

    private func isFiles(_ info: DropInfo) -> Bool { info.hasItemsConforming(to: [.fileURL, .image]) }
    func validateDrop(info: DropInfo) -> Bool { true }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: isFiles(info) ? .copy : .move) }
    func dropEntered(info: DropInfo) { if isFiles(info) { files.dropEntered(info: info) } }
    func dropExited(info: DropInfo) { files.dropExited(info: info) }
    func performDrop(info: DropInfo) -> Bool {
        if isFiles(info) { return files.performDrop(info: info) }
        let providers = info.itemProviders(for: [.utf8PlainText, .plainText])
        for p in providers {
            _ = p.loadObject(ofClass: NSString.self) { id, _ in
                guard let id = id as? String else { return }
                Task { @MainActor in chats([id]) }
            }
        }
        return !providers.isEmpty
    }
}
