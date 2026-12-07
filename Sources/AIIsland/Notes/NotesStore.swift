import AppKit
import UniformTypeIdentifiers

/// The notebook: one Markdown file plus its pictures, in a normal folder, so it also opens in Finder,
/// Obsidian or any editor (and syncs if the folder is in iCloud). No database.
final class NotesStore {
    static let shared = NotesStore()

    static var folder: URL {
        if let dir = ProcessInfo.processInfo.environment["AIISLAND_NOTES_DIR"], dir.hasPrefix("/") { return URL(fileURLWithPath: dir) } // self-check
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("AI Island Notes", isDirectory: true)
    }
    static var file: URL { folder.appendingPathComponent("Notes.md") }
    static var images: URL { folder.appendingPathComponent("images", isDirectory: true) }

    private var saveTask: Task<Void, Never>?
    private var pending: String?
    private var savedAt: Date?

    /// The notebook's text ("" before anything was written).
    func load() -> String {
        savedAt = (try? FileManager.default.attributesOfItem(atPath: Self.file.path))?[.modificationDate] as? Date
        return (try? String(contentsOf: Self.file, encoding: .utf8)) ?? ""
    }

    /// Changed on disk by another app since this one last read or wrote it.
    var changedElsewhere: Bool {
        guard pending == nil, let date = (try? FileManager.default.attributesOfItem(atPath: Self.file.path))?[.modificationDate] as? Date
        else { return false }
        return savedAt.map { date > $0.addingTimeInterval(0.5) } ?? true
    }

    /// Saved shortly after typing stops (and right away with `now`).
    func save(_ text: String, now: Bool = false) {
        pending = text
        saveTask?.cancel()
        if now { return write() }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.write()
        }
    }

    func flush() { if pending != nil { write() } }

    private func write() {
        guard let text = pending else { return }
        pending = nil
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        try? text.write(to: Self.file, atomically: true, encoding: .utf8)
        savedAt = Date()
    }

    /// Copies or writes a picture into the notebook's folder; returns its path relative to the notebook.
    func addImage(_ image: NSImage) -> String? {
        guard let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { return nil }
        return store(png, ext: "png")
    }

    func addImage(file url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension.lowercased()
        return store(data, ext: ext)
    }

    private func store(_ data: Data, ext: String) -> String? {
        try? FileManager.default.createDirectory(at: Self.images, withIntermediateDirectories: true)
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: "-")
        let name = "\(stamp)-\(UUID().uuidString.prefix(4)).\(ext)"
        guard (try? data.write(to: Self.images.appendingPathComponent(name))) != nil else { return nil }
        return "images/" + name
    }

    static func url(for relative: String) -> URL? {
        guard !relative.contains(".."), !relative.hasPrefix("/") else { return nil }
        return folder.appendingPathComponent(relative)
    }

    static func isImage(_ url: URL) -> Bool { UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true }
}
