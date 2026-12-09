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
    func pictureActions(_ url: URL) -> some View { modifier(PictureActions(url: url)) }
}

private struct PictureActions: ViewModifier {
    let url: URL
    @Environment(\.chatOpenPicture) private var openPicture

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onTapGesture { openPicture(url) }
            // Drag it out: into Finder, another app, or another chat tab (hold over the tab to open it).
            .onDrag { (url.isFileURL ? NSItemProvider(contentsOf: url) : nil) ?? NSItemProvider(object: url as NSURL) }
            .onPointerHover(clickable: true) { _ in }
            .help(url.lastPathComponent)
            .contextMenu {
                Button("Copy image") { copyImage() }
                Button("Save image…") { save() }
                Divider()
                Button("Attach as context") { NotificationCenter.default.post(name: .aiislandAttachPicture, object: url) }
                    .disabled(!url.isFileURL)
                Menu("Copy") {
                    Button("Absolute path") { copy(url.isFileURL ? url.path : url.absoluteString) }
                    Button("Filename") { copy(url.lastPathComponent) }
                }
                Divider()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    .disabled(!url.isFileURL)
            }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func copyImage() {
        guard let image = NSImage(contentsOf: url) else { return }
        let board = NSPasteboard.general
        board.clearContents()
        var items: [NSPasteboardWriting] = [image]
        if url.isFileURL { items.append(url as NSURL) }
        board.writeObjects(items)
    }

    private func save() {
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
