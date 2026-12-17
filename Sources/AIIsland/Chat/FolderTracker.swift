import Foundation

/// Keeps chats with their project folders when a folder is renamed or moved.
///
/// 1. While a folder still exists, a macOS bookmark of it is kept. A bookmark follows the folder itself,
///    so a renamed or moved folder is found for sure and the chat moves with it.
/// 2. Without a bookmark (the folder was renamed before AI Island saw it), the folders next to the old one
///    are compared with the files the chat worked with; the one that has them is offered.
nonisolated enum FolderTracker {
    private static let key = "folderBookmarks"
    private static let limit = 300

    /// Remembers bookmarks of these folders (the ones that exist and aren't known yet).
    static func remember(_ paths: [String]) {
        var saved = UserDefaults.standard.dictionary(forKey: key) as? [String: Data] ?? [:]
        var changed = false
        for path in Set(paths) where !path.isEmpty && saved[path] == nil && isFolder(path) {
            guard let data = try? URL(fileURLWithPath: path).bookmarkData(options: [], includingResourceValuesForKeys: nil,
                                                                          relativeTo: nil) else { continue }
            saved[path] = data
            changed = true
        }
        guard changed else { return }
        if saved.count > limit { // the folders still there are worth more than the ones long gone
            for path in saved.keys where !isFolder(path) && saved.count > limit { saved[path] = nil }
        }
        UserDefaults.standard.set(saved, forKey: key)
    }

    /// Where a missing folder is now, if its bookmark finds it. Sure: the same folder, renamed or moved.
    static func follow(_ path: String) -> String? {
        guard !isFolder(path), let data = (UserDefaults.standard.dictionary(forKey: key) as? [String: Data])?[path] else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting], relativeTo: nil,
                                 bookmarkDataIsStale: &stale) else { return nil }
        let found = url.standardizedFileURL.path
        guard found != path, isFolder(found), !found.contains("/.Trash/") else { return nil }
        return found
    }

    /// A folder next to the missing one that has the files the chat worked with (a guess: offered, not used by itself).
    /// `transcript`: the chat's saved text, where those files are named by their full paths.
    static func guess(_ path: String, transcript: URL?) -> String? {
        let parent = (path as NSString).deletingLastPathComponent
        guard isFolder(parent), let transcript, let text = try? String(contentsOf: transcript, encoding: .utf8) else { return nil }
        // "…/old-folder/src/main.lua" → "src/main.lua"
        var files = Set<String>()
        let prefix = path + "/"
        var range = text.startIndex..<text.endIndex
        while files.count < 200, let hit = text.range(of: prefix, range: range) {
            let rest = text[hit.upperBound...].prefix(240)
            let rel = rest.prefix { !"\"'`\\ \n\t)<>,;|".contains($0) }
            if !rel.isEmpty, !rel.hasPrefix(".") { files.insert(String(rel)) }
            range = hit.upperBound..<text.endIndex
        }
        guard !files.isEmpty else { return nil }
        let siblings = (try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? []
        var best: (path: String, score: Int)?
        for name in siblings where !name.hasPrefix(".") {
            let candidate = parent + "/" + name
            guard candidate != path, isFolder(candidate) else { continue }
            let score = files.filter { FileManager.default.fileExists(atPath: candidate + "/" + $0) }.count
            if score > (best?.score ?? 0) { best = (candidate, score) }
        }
        // Enough of the chat's files are there (a few, or most of them if the chat only touched a few).
        guard let best, best.score >= min(3, files.count) || Double(best.score) >= Double(files.count) * 0.5 else { return nil }
        return best.path
    }

    static func isFolder(_ path: String) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
    }
}
