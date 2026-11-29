import AppKit

/// AI Island usually isn't the active app (the panel is non-activating, so Roblox Studio keeps focus),
/// and macOS ignores cursor changes from inactive apps — the I-beam over the Codex field, the resize
/// arrows on the edges. This window-server connection flag (the one WebKit uses for web views) lets
/// our cursor changes show while the pointer is over the island. Resolved at runtime; if it's ever
/// unavailable the cursor simply stays as it was.
enum BackgroundCursor {
    private typealias DefaultConnection = @convention(c) () -> Int32
    private typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32

    static func enable() {
        guard let handle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY),
              let connSym = dlsym(handle, "_CGSDefaultConnection"),
              let setSym = dlsym(handle, "CGSSetConnectionProperty") else { return }
        let conn = unsafeBitCast(connSym, to: DefaultConnection.self)()
        _ = unsafeBitCast(setSym, to: SetProperty.self)(conn, conn, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }
}
