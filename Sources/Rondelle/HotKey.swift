import Carbon.HIToolbox
import Foundation

/// Registers one system-wide keyboard shortcut through Carbon's hot key API.
/// Works while Rondelle is in the background and needs no Accessibility permission.
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    fileprivate var onPress: ((TimeInterval) -> Void)?
    fileprivate var onRelease: ((TimeInterval) -> Void)?

    private init() {
        let specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            let released = GetEventKind(event) == UInt32(kEventHotKeyReleased)
            // When the key actually moved, so a busy moment can't make a tap look like a hold.
            let time = GetEventTime(event)
            DispatchQueue.main.async {
                if released { HotKeyCenter.shared.onRelease?(time) } else { HotKeyCenter.shared.onPress?(time) }
            }
            return noErr
        }, specs.count, specs, nil, &handlerRef)
    }

    /// Replaces the current shortcut. Pass nil to turn it off.
    /// The callbacks get the time of the key event, in seconds since startup (like `systemUptime`).
    /// Returns false when macOS refuses the combination.
    @discardableResult
    func register(_ preset: HotKeyPreset?, onPress: @escaping (TimeInterval) -> Void, onRelease: @escaping (TimeInterval) -> Void) -> Bool {
        unregister()
        self.onPress = onPress
        self.onRelease = onRelease
        guard let preset else { return true }
        let id = EventHotKeyID(signature: OSType(0x524E_444C), id: 1) // 'RNDL'
        let status = RegisterEventHotKey(preset.keyCode, preset.modifiers, id, GetApplicationEventTarget(), 0, &hotKeyRef)
        if status != noErr { hotKeyRef = nil }
        return status == noErr
    }

    func unregister() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
    }
}
