import AppKit
import WebKit

/// Files a page hands over ("Save image", an attachment, a file ChatGPT made). WebKit asks the app to save them;
/// until Dec 2026 the island just let the page go to the file, so a picture took ChatGPT's place in its tab, with no way
/// back (its address, "blob:…", dies with the page, so Reload failed too).
final class WebDownloads: NSObject, WKDownloadDelegate {
    static let shared = WebDownloads()

    /// Where to save, asked of the user (the self-check answers by itself).
    var choose: (_ name: String) async -> URL? = WebDownloads.ask
    private struct Saving { var temporary: URL; var target: URL }
    private var saving: [ObjectIdentifier: Saving] = [:]
    private var running: Set<WKDownload> = []

    func take(_ download: WKDownload) {
        running.insert(download) // nothing else keeps it
        download.delegate = self
    }

    // MARK: - What is a file, what is a page

    /// A click or script that hands over a file rather than opening a page.
    static func isFile(_ action: WKNavigationAction) -> Bool {
        if action.shouldPerformDownload { return true }
        let scheme = action.request.url?.scheme?.lowercased()
        return action.targetFrame?.isMainFrame != false && (scheme == "blob" || scheme == "data")
    }

    /// An answer that would take the page's place with a bare file.
    static func isFile(_ response: WKNavigationResponse, in web: WKWebView) -> Bool {
        guard response.isForMainFrame else { return false }
        if let http = response.response as? HTTPURLResponse {
            if http.statusCode == 204 || http.statusCode >= 400 { return false }
            if http.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") == true { return true }
        }
        if !response.canShowMIMEType { return true }
        guard web.backForwardList.currentItem != nil else { return false } // a tab that is a picture
        let type = response.response.mimeType?.lowercased() ?? ""
        return ["image/", "video/", "audio/", "application/pdf"].contains { type.hasPrefix($0) }
    }

    // MARK: - Saving

    private static func ask(_ name: String) async -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.level = .floating + 2 // above the island
        return await panel.begin() == .OK ? panel.url : nil
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        guard let target = await choose(suggestedFilename) else { finish(download); return nil }
        // Into a folder of its own first: WebKit won't write over a file, and a broken download leaves the old one alone.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AIIsland-" + UUID().uuidString, isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { finish(download); return nil }
        let temporary = folder.appendingPathComponent(target.lastPathComponent)
        saving[ObjectIdentifier(download)] = Saving(temporary: temporary, target: target)
        return temporary
    }

    func downloadDidFinish(_ download: WKDownload) {
        defer { finish(download) }
        guard let s = saving[ObjectIdentifier(download)] else { return }
        do {
            if FileManager.default.fileExists(atPath: s.target.path) { // the save panel asked about replacing it
                _ = try FileManager.default.replaceItemAt(s.target, withItemAt: s.temporary)
            } else {
                try FileManager.default.moveItem(at: s.temporary, to: s.target)
            }
        } catch { failed(error) }
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        let chosen = saving[ObjectIdentifier(download)] != nil
        finish(download)
        if chosen { failed(error) } // otherwise it was cancelled in the save panel
    }

    private func finish(_ download: WKDownload) {
        if let s = saving.removeValue(forKey: ObjectIdentifier(download)) {
            try? FileManager.default.removeItem(at: s.temporary.deletingLastPathComponent())
        }
        running.remove(download)
    }

    private func failed(_ error: any Error) {
        NSLog("AI Island: couldn't save a file from a page: %@", error.localizedDescription)
        let alert = NSAlert()
        alert.messageText = "The file wasn't saved"
        alert.informativeText = error.localizedDescription
        alert.window.level = .floating + 2
        alert.runModal()
    }
}
