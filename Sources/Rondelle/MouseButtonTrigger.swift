import AppKit
import ApplicationServices

/// Opens the ring with the middle or a side mouse button, which works like the keyboard shortcut: click to open,
/// or hold, flick and let go.
///
/// The click is kept from the app underneath, where it would close a browser tab or go back a page. macOS allows
/// that only with the Accessibility permission, so without it this does nothing at all.
final class MouseButtonTrigger {
    var onPress: ((TimeInterval) -> Void)?
    var onRelease: ((TimeInterval) -> Void)?
    /// Asked on every press; when false the click goes to the app as usual.
    var isAllowed: () -> Bool = { true }
    private(set) var isDown = false

    private var button: Int64 = 0
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    deinit { stop() }

    /// Watches the given button (numbered as in `NSEvent.buttonNumber`). False without the permission.
    @discardableResult
    func start(button: Int) -> Bool {
        // Start over if the permission was taken away and maybe given back since: macOS may have switched the tap off.
        if let tap, self.button == Int64(button), AXIsProcessTrusted(), CGEvent.tapIsEnabled(tap: tap) { return true }
        watch(button: button)
        guard AXIsProcessTrusted() else { return false }
        let events = [CGEventType.otherMouseDown, .otherMouseUp].reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: events, callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let trigger = Unmanaged<MouseButtonTrigger>.fromOpaque(info).takeUnretainedValue()
            let consumed = trigger.handle(type, button: event.getIntegerValueField(.mouseEventButtonNumber))
            return consumed ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else { return false }
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        return true
    }

    /// Chooses the button, without listening yet.
    func watch(button: Int) {
        stop()
        self.button = Int64(button)
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
        isDown = false
    }

    /// Runs for every press of an extra mouse button, on the main thread. Returns whether to keep it from the app.
    func handle(_ type: CGEventType, button pressed: Int64) -> Bool {
        let time = ProcessInfo.processInfo.systemUptime
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS switches a tap off when it was slow to answer, or when the permission is taken away.
            isDown = false
            if let tap, AXIsProcessTrusted() {
                CGEvent.tapEnable(tap: tap, enable: true)
            } else {
                DispatchQueue.main.async { [weak self] in self?.stop() }
            }
            return false
        case .otherMouseDown where pressed == button && isAllowed():
            isDown = true
            // Answer macOS right away; it holds up the mouse meanwhile.
            DispatchQueue.main.async { [weak self] in self?.onPress?(time) }
            return true
        case .otherMouseUp where pressed == button && isDown:
            isDown = false
            DispatchQueue.main.async { [weak self] in self?.onRelease?(time) }
            return true
        default:
            return false
        }
    }
}
