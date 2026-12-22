import Carbon.HIToolbox
import Foundation

/// Registers system-wide keyboard shortcuts through Carbon's hot key API.
/// Works while Rondelle is in the background and needs no Accessibility permission.
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    private struct Registration {
        let name: String
        let ref: EventHotKeyRef
        let onPress: (TimeInterval) -> Void
        let onRelease: (TimeInterval) -> Void
    }

    private var registrations: [UInt32: Registration] = [:]
    private var nextID: UInt32 = 1
    private var handlerRef: EventHandlerRef?

    private init() {
        let specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &id)
            let released = GetEventKind(event) == UInt32(kEventHotKeyReleased)
            // When the key actually moved, so a busy moment can't make a tap look like a hold.
            let time = GetEventTime(event)
            let number = id.id
            DispatchQueue.main.async {
                guard let registration = HotKeyCenter.shared.registrations[number] else { return }
                if released { registration.onRelease(time) } else { registration.onPress(time) }
            }
            return noErr
        }, specs.count, specs, nil, &handlerRef)
    }

    /// Sets the shortcut kept under this name, in place of the previous one. Pass nil to turn it off.
    /// The callbacks get the time of the key event, in seconds since startup (like `systemUptime`).
    /// Returns false when macOS refuses the combination.
    @discardableResult
    func register(_ combo: KeyCombo?, as name: String, onPress: @escaping (TimeInterval) -> Void, onRelease: @escaping (TimeInterval) -> Void = { _ in }) -> Bool {
        unregister { $0 == name }
        guard let combo else { return true }
        let id = EventHotKeyID(signature: OSType(0x524E_444C), id: nextID) // 'RNDL'
        nextID += 1
        var ref: EventHotKeyRef?
        guard RegisterEventHotKey(combo.keyCode, combo.modifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr, let ref else { return false }
        registrations[id.id] = Registration(name: name, ref: ref, onPress: onPress, onRelease: onRelease)
        return true
    }

    /// Turns off every shortcut whose name matches.
    func unregister(where matches: (String) -> Bool) {
        for (id, registration) in registrations where matches(registration.name) {
            UnregisterEventHotKey(registration.ref)
            registrations[id] = nil
        }
    }
}
