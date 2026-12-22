import AppKit

/// A key that opens the ring when tapped twice by itself.
enum ModifierKey: String, Codable, CaseIterable {
    case control, option, command, shift, rightCommand, rightOption, fn

    var title: String {
        switch self {
        case .control: return "⌃ Control"
        case .option: return "⌥ Option"
        case .command: return "⌘ Command"
        case .shift: return "⇧ Shift"
        case .rightCommand: return Loc.t("Right ⌘ Command", "右侧 ⌘ Command")
        case .rightOption: return Loc.t("Right ⌥ Option", "右侧 ⌥ Option")
        case .fn: return Loc.t("fn (Globe)", "fn（地球仪键）")
        }
    }

    /// Key codes of the keys that count, on either side of the keyboard unless the name says which.
    var keyCodes: Set<UInt16> {
        switch self {
        case .control: return [59, 62]
        case .option: return [58, 61]
        case .command: return [55, 54]
        case .shift: return [56, 60]
        case .rightCommand: return [54]
        case .rightOption: return [61]
        case .fn: return [63]
        }
    }

    var flag: NSEvent.ModifierFlags {
        switch self {
        case .control: return .control
        case .option, .rightOption: return .option
        case .command, .rightCommand: return .command
        case .shift: return .shift
        case .fn: return .function
        }
    }
}

/// Notices a modifier key tapped twice, with nothing else pressed or clicked in between.
///
/// Watching the modifier keys in other apps is what takes the Accessibility permission; while Rondelle itself is in
/// front it works without. Other keys and clicks are never watched: macOS tells anyone how long ago the last one was,
/// though not which, and that is enough to recognise ⌘C followed by ⌘V as something else.
final class ModifierTapTrigger {
    var onDoubleTap: (() -> Void)?
    /// Asked when a double tap is recognised; when false it is ignored.
    var isAllowed: () -> Bool = { true }

    /// Whether the Accessibility permission is missing, so that taps in other apps go unnoticed.
    static var needsPermission: Bool { !AXIsProcessTrusted() }
    var needsPermission: Bool { Self.needsPermission }

    private var taps = ModifierTaps(key: .control)
    private var monitor: Any?
    private var localMonitor: Any?

    deinit { stop() }

    /// False without the permission. Call again when that changes: a monitor made without it stays deaf.
    @discardableResult
    func start(key: ModifierKey) -> Bool {
        stop()
        taps = ModifierTaps(key: key)
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.process(event)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.process(event)
            return event
        }
        return !needsPermission
    }

    func stop() {
        [monitor, localMonitor].compactMap { $0 }.forEach(NSEvent.removeMonitor)
        monitor = nil
        localMonitor = nil
    }

    /// Another key was pressed that macOS doesn't count, because it was kept from the apps.
    func interrupt() { taps.forget() }

    private func process(_ event: NSEvent) {
        let isDoubleTap = taps.change(keyCode: event.keyCode, flags: event.modifierFlags, at: event.timestamp, lastInput: Self.lastInput)
        if isDoubleTap, isAllowed() { onDoubleTap?() }
    }

    /// When a key other than a modifier, or a mouse button, was last pressed, in seconds since startup.
    private static func lastInput() -> TimeInterval {
        let ages = [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown].map {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
        }
        return ProcessInfo.processInfo.systemUptime - (ages.min() ?? .infinity)
    }
}

/// Recognises the double tap from the changes of the modifier keys.
struct ModifierTaps {
    /// The second tap has to start within this time of the first.
    static let interval: TimeInterval = 0.35
    /// A key held longer than this was not tapped.
    static let maximumHold: TimeInterval = 0.25

    let key: ModifierKey

    private var pressed: (keyCode: UInt16, at: TimeInterval)?
    /// When the first tap began, once it is complete.
    private var firstTap: TimeInterval?

    init(key: ModifierKey) { self.key = key }

    /// Called for each change of a modifier key, with the ones now down. `lastInput` is when another key or a mouse
    /// button was last pressed. Returns true as the second tap ends: only then is it sure not to be a shortcut.
    mutating func change(keyCode: UInt16, flags: NSEvent.ModifierFlags, at now: TimeInterval, lastInput: () -> TimeInterval) -> Bool {
        // Caps Lock may be on, but pressing it is a key like any other.
        let down = flags.intersection([.control, .option, .command, .shift, .function])
        guard key.keyCodes.contains(keyCode) else {
            forget()
            return false
        }
        if down == key.flag, pressed == nil {
            // After a tap of fn, macOS itself presses a "Globe" key, to show emoji or change the input source.
            if let first = firstTap, now - first > Self.interval || (key != .fn && lastInput() >= first) { firstTap = nil }
            pressed = (keyCode, now)
            return false
        }
        guard down.isEmpty, let pressed, pressed.keyCode == keyCode, now - pressed.at <= Self.maximumHold, lastInput() < pressed.at else {
            forget()
            return false
        }
        self.pressed = nil
        if firstTap != nil {
            firstTap = nil
            return true
        }
        firstTap = pressed.at
        return false
    }

    mutating func forget() {
        pressed = nil
        firstTap = nil
    }
}
