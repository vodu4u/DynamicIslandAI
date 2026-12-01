import AppKit
import ObjectiveC

/// AI Island usually isn't the active app (the panel is non-activating, so Roblox Studio keeps focus),
/// and macOS ignores cursor changes from inactive apps — the I-beam over the Codex field, the resize
/// arrows on the edges. This window-server connection flag (the one WebKit uses for web views) lets
/// our cursor changes show while the pointer is over the island. Resolved at runtime; if it's ever
/// unavailable the cursor simply stays as it was.
enum BackgroundCursor {
    private typealias DefaultConnection = @convention(c) () -> Int32
    private typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
    private typealias SetHidden = @convention(c) (AnyObject, Selector, Bool) -> Void
    private typealias IsVisible = @convention(c) () -> Int32

    private static var setHidden: SetHidden?
    private static var isVisible: IsVisible?
    private static let hideSelector = #selector(NSCursor.setHiddenUntilMouseMoves(_:))

    static func enable() {
        guard let handle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY),
              let connSym = dlsym(handle, "_CGSDefaultConnection"),
              let setSym = dlsym(handle, "CGSSetConnectionProperty") else { return }
        let conn = unsafeBitCast(connSym, to: DefaultConnection.self)()
        _ = unsafeBitCast(setSym, to: SetProperty.self)(conn, conn, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
        isVisible = dlsym(handle, "CGCursorIsVisible").map { unsafeBitCast($0, to: IsVisible.self) }
        stopHidingWhileTyping()
    }

    /// Text views and WebKit hide the cursor while typing and rely on the app being active to show it
    /// again on the next move. The island's app isn't, so the cursor could stay hidden until a click.
    private static func stopHidingWhileTyping() {
        guard let method = class_getClassMethod(NSCursor.self, hideSelector) else { return }
        let ignore: @convention(block) (AnyObject, Bool) -> Void = { _, _ in }
        setHidden = unsafeBitCast(method_setImplementation(method, imp_implementationWithBlock(ignore)), to: SetHidden.self)
    }

    /// Shows the cursor again if something left it hidden.
    static func reveal() {
        if let isVisible, isVisible() != 0 { return }
        setHidden?(NSCursor.self, hideSelector, false)
        NSCursor.arrow.set()
    }
}
