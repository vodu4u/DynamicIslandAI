import AppKit
import UniformTypeIdentifiers

/// A notebook: one Markdown file plus its pictures, in a normal folder, so it also opens in Finder,
/// Obsidian or any editor (and syncs if the folder is in iCloud). No database. `shared` is the general one;
/// a project has its own (`ProjectNotebook`).
final class NotesStore {
    static let shared = NotesStore(file: generalFolder.appendingPathComponent("Notes.md"), pictures: "images")

    private static var generalFolder: URL {
        if let dir = ProcessInfo.processInfo.environment["AIISLAND_NOTES_DIR"], dir.hasPrefix("/") { return URL(fileURLWithPath: dir) } // self-check
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("AI Island Notes", isDirectory: true)
    }

    let file: URL
    var folder: URL { file.deletingLastPathComponent() }
    /// The pictures' folder, beside the file.
    private let pictures: String

    /// The file changed while something typed here wasn't saved yet: both went in, the editor should show it.
    var onMerged: () -> Void = {}

    private var saveTask: Task<Void, Never>?
    private var pending: String?
    /// The file's text as this last read or wrote it; nil when it couldn't be read (then it's never written over).
    private var known: String? = ""

    init(file: URL, pictures: String) { self.file = file; self.pictures = pictures }

    /// The file's text now: "" when there's no file, nil when it can't be read as text.
    private var onDisk: String? {
        FileManager.default.fileExists(atPath: file.path) ? try? String(contentsOf: file, encoding: .utf8) : ""
    }

    /// The notebook's text ("" before anything was written).
    func load() -> String {
        known = onDisk
        return known ?? ""
    }

    /// Changed on disk by an agent or another app since this last read or wrote it.
    var changedElsewhere: Bool { pending == nil && onDisk != known }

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
        guard let mine = pending else { return }
        pending = nil
        guard let base = known, let theirs = onDisk else { return NSSound.beep() } // not text we can read: leave it alone
        let gone = !FileManager.default.fileExists(atPath: file.path)
        let text = gone || theirs == base ? mine : Self.merge(base: base, mine: mine, theirs: theirs)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard (try? text.write(to: file, atomically: true, encoding: .utf8)) != nil else { return NSSound.beep() }
        known = text
        if text != mine { onMerged() }
    }

    /// Two edits of the same text at once: both go in. Where they touch the same lines, theirs come first and what
    /// only mine has follows, so nothing is lost.
    static func merge(base: String, mine: String, theirs: String) -> String {
        if mine == base || mine == theirs { return theirs }
        if theirs == base { return mine }
        let b = base.components(separatedBy: "\n")
        func change(_ text: String) -> (range: Range<Int>, lines: [String]) {
            let x = text.components(separatedBy: "\n"), most = min(b.count, x.count)
            var head = 0, tail = 0
            while head < most, b[head] == x[head] { head += 1 }
            while tail < most - head, b[b.count - 1 - tail] == x[x.count - 1 - tail] { tail += 1 }
            return (head..<(b.count - tail), Array(x[head..<(x.count - tail)]))
        }
        let m = change(mine), t = change(theirs)
        let out: [String]
        if m.range.upperBound < t.range.lowerBound || t.range.upperBound < m.range.lowerBound {
            let (first, last) = m.range.lowerBound < t.range.lowerBound ? (m, t) : (t, m)
            out = Array(b[..<first.range.lowerBound]) + first.lines + b[first.range.upperBound..<last.range.lowerBound] + last.lines + b[last.range.upperBound...]
        } else {
            let low = min(m.range.lowerBound, t.range.lowerBound), high = max(m.range.upperBound, t.range.upperBound)
            func side(_ c: (range: Range<Int>, lines: [String])) -> [String] {
                Array(b[low..<c.range.lowerBound]) + c.lines + b[c.range.upperBound..<high]
            }
            let kept = side(t), old = b[low..<high]
            let extra = side(m).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !kept.contains($0) && !old.contains($0) }
            out = Array(b[..<low]) + kept + extra + b[high...]
        }
        return out.joined(separator: "\n")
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

    private var images: URL { folder.appendingPathComponent(pictures, isDirectory: true) }

    private func store(_ data: Data, ext: String) -> String? {
        try? FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: "-")
        let name = "\(stamp)-\(UUID().uuidString.prefix(4)).\(ext)"
        guard (try? data.write(to: images.appendingPathComponent(name))) != nil else { return nil }
        return pictures + "/" + name
    }

    func url(for relative: String) -> URL? {
        guard !relative.contains(".."), !relative.hasPrefix("/") else { return nil }
        return folder.appendingPathComponent(relative)
    }

    static func isImage(_ url: URL) -> Bool { UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true }
}
