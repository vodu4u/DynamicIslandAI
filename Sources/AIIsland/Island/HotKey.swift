import AppKit
import Carbon.HIToolbox

/// System-wide shortcut via Carbon `RegisterEventHotKey` — needs no Accessibility permission
/// and never observes other keystrokes.
final class HotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void
    private let number: UInt32

    /// `number` tells several shortcuts apart (each instance reacts only to its own).
    init(number: UInt32 = 1, action: @escaping () -> Void) {
        self.action = action
        self.number = number
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let userData, let event else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &id)
            let hotKey = Unmanaged<HotKey>.fromOpaque(userData).takeUnretainedValue()
            guard id.id == hotKey.number else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated { hotKey.action() }
            return noErr
        }, 1, &type, me, &handler)
    }

    func register(_ spec: HotKeySpec?) {
        unregister()
        guard let spec else { return }
        let flags = NSEvent.ModifierFlags(rawValue: spec.modifiers)
        var carbon: UInt32 = 0
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        let id = EventHotKeyID(signature: OSType(0x4149_4C44) /* AILD */, id: number)
        RegisterEventHotKey(spec.keyCode, carbon, id, GetApplicationEventTarget(), 0, &ref)
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }
}
