import AppKit

/// Sends typing (reliable) and clicks/scrolls (experimental — some apps ignore input to windows that
/// aren't active) to an app whose window is shown as a mirror in the island. Uses the public
/// CGEvent API and requires Accessibility. Events go only to that app's process.
enum InputForwarder {
    static func key(_ event: NSEvent, down: Bool, to pid: pid_t) {
        guard let e = CGEvent(keyboardEventSource: nil, virtualKey: event.keyCode, keyDown: down) else { return }
        e.flags = cgFlags(event.modifierFlags)
        // Send the actual characters typed (respects the user's keyboard layout, e.g. Russian).
        if down, !event.modifierFlags.contains(.command), !event.modifierFlags.contains(.control),
           let chars = event.characters, !chars.isEmpty, !isFunctionKey(event.keyCode) {
            let utf16 = Array(chars.utf16)
            e.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
        }
        e.postToPid(pid)
    }

    static func flagsChanged(_ event: NSEvent, to pid: pid_t) {
        guard let e = CGEvent(keyboardEventSource: nil, virtualKey: event.keyCode, keyDown: true) else { return }
        e.type = .flagsChanged
        e.flags = cgFlags(event.modifierFlags)
        e.postToPid(pid)
    }

    /// `point` in global top-left coordinates (where the real window is).
    static func mouse(_ type: CGEventType, at point: CGPoint, clickCount: Int, windowID: CGWindowID?, to pid: pid_t) {
        let button: CGMouseButton = (type == .rightMouseDown || type == .rightMouseUp) ? .right : .left
        guard let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button) else { return }
        e.setIntegerValueField(.mouseEventClickState, value: Int64(clickCount))
        if let windowID {
            e.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(windowID))
            e.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(windowID))
        }
        e.postToPid(pid)
    }

    static func scroll(dx: CGFloat, dy: CGFloat, at point: CGPoint, windowID: CGWindowID?, to pid: pid_t) {
        guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                              wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()), wheel3: 0) else { return }
        e.location = point
        if let windowID {
            e.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(windowID))
            e.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(windowID))
        }
        e.postToPid(pid)
    }

    private static func cgFlags(_ f: NSEvent.ModifierFlags) -> CGEventFlags {
        var out = CGEventFlags()
        if f.contains(.shift) { out.insert(.maskShift) }
        if f.contains(.control) { out.insert(.maskControl) }
        if f.contains(.option) { out.insert(.maskAlternate) }
        if f.contains(.command) { out.insert(.maskCommand) }
        if f.contains(.capsLock) { out.insert(.maskAlphaShift) }
        return out
    }

    /// Arrows, Return, Delete, Tab, Esc, F-keys… — sent as key codes only.
    private static func isFunctionKey(_ code: UInt16) -> Bool {
        [36, 48, 51, 53, 71, 76, 115, 116, 117, 119, 121, 123, 124, 125, 126].contains(code) || (96...111).contains(code)
    }
}
