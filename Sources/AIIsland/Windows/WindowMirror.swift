import AppKit
import AVFoundation
import ScreenCaptureKit

/// Live video of one window (ScreenCaptureKit), drawn by the island itself. Used over full-screen
/// apps, where macOS won't let another app's real window appear.
final class WindowMirror: NSObject, SCStreamOutput, SCStreamDelegate {
    /// Thread-safe for enqueueing from the capture queue.
    nonisolated(unsafe) let displayLayer = AVSampleBufferDisplayLayer()
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "aiisland.mirror", qos: .userInteractive)
    private(set) var windowID: CGWindowID?

    override init() {
        super.init()
        displayLayer.videoGravity = .resize
    }

    func start(windowID: CGWindowID) async -> Bool {
        await stop()
        // Ask ScreenCaptureKit directly (CGPreflightScreenCaptureAccess can lag behind a fresh grant).
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
              let window = content.windows.first(where: { $0.windowID == windowID }) else { return false }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        config.width = max(1, Int(window.frame.width * scale))
        config.height = max(1, Int(window.frame.height * scale))
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.queueDepth = 4
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.pixelFormat = kCVPixelFormatType_32BGRA
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            try await stream.startCapture()
        } catch {
            return false
        }
        self.stream = stream
        self.windowID = windowID
        return true
    }

    func stop() async {
        guard let stream else { return }
        self.stream = nil
        windowID = nil
        try? await stream.stopCapture()
        displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    }

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        // Only complete frames carry an image (idle/blank frames don't).
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let raw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: raw) != .complete {
            return
        }
        displayLayer.sampleBufferRenderer.enqueue(sampleBuffer)
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {}
}
