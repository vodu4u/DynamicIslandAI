import AppKit
import ObjectiveC

/// AI Island usually isn't the active app (the panel is non-activating, so Roblox Studio keeps focus),
/// and macOS ignores cursor changes from inactive apps — the I-beam over the Codex field, the resize
/// arrows on the edges. This window-server connection flag (the one WebKit uses for web views) lets
/// our cursor changes show. It's only switched on while the pointer is over the open island
/// (`setActive`, driven by `Pointer`): left on, any stray cursor change from AI Island would land on
/// whatever app is in front — a game hiding its cursor would see it flicker back. Resolved at
/// runtime; if it's ever unavailable the cursor simply stays as it was.
enum BackgroundCursor {
    private typealias DefaultConnection = @convention(c) () -> Int32
    private typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
    private typealias SetHidden = @convention(c) (AnyObject, Selector, Bool) -> Void
    private typealias IsVisible = @convention(c) () -> Int32

    private static var setHidden: SetHidden?
    private static var setProperty: SetProperty?
    private static var connection: Int32 = 0
    private static var active = false
    private static var isVisible: IsVisible?
    private static let hideSelector = #selector(NSCursor.setHiddenUntilMouseMoves(_:))

    static func enable() {
        guard let handle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY),
              let connSym = dlsym(handle, "_CGSDefaultConnection"),
              let setSym = dlsym(handle, "CGSSetConnectionProperty") else { return }
        connection = unsafeBitCast(connSym, to: DefaultConnection.self)()
        setProperty = unsafeBitCast(setSym, to: SetProperty.self)
        isVisible = dlsym(handle, "CGCursorIsVisible").map { unsafeBitCast($0, to: IsVisible.self) }
        stopHidingWhileTyping()
    }

    /// Lets AI Island's cursor changes show while it's in the background (on), or not (off).
    static func setActive(_ on: Bool) {
        guard on != active, let setProperty else { return }
        active = on
        _ = setProperty(connection, connection, "SetsCursorInBackground" as CFString, on ? kCFBooleanTrue : kCFBooleanFalse)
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
        guard active else { return }
        if let isVisible, isVisible() != 0 { return }
        setHidden?(NSCursor.self, hideSelector, false)
        NSCursor.arrow.set()
    }
}
