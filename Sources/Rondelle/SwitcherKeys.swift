import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Decides what the switcher's keys do: ⌥Tab, ⌥` for the windows of the app in front and, if wanted, ⌘Tab.
/// ⇧ goes backwards. Everything else is left alone.
struct SwitcherKeyLogic {
    enum Action: Equatable {
        case none
        case open(onlyFrontApp: Bool, backwards: Bool)
        case advance(Int)
        case commit
    }

    struct Decision: Equatable {
        var action = Action.none
        /// Keep the key from the app in front, and from macOS.
        var consumes = false
        static let pass = Decision()
    }

    var replacesCommandTab = false
    /// The modifier that opened the switcher, while it is down. Letting go of it chooses.
    private(set) var held: CGEventFlags?
    /// The key whose press was last kept, for its repeats.
    private var keptKey: Int?

    static func isSwitcherKey(_ key: Int) -> Bool { key == kVK_Tab || key == kVK_ANSI_Grave }

    /// The modifier of a shortcut that is ours, or nil. Others held as well make it a different shortcut.
    private func shortcut(_ key: Int, _ flags: CGEventFlags) -> CGEventFlags? {
        switch (key, flags.intersection([.maskAlternate, .maskCommand, .maskControl])) {
        case (kVK_Tab, .maskAlternate), (kVK_ANSI_Grave, .maskAlternate): return .maskAlternate
        case (kVK_Tab, .maskCommand) where replacesCommandTab: return .maskCommand
        default: return nil
        }
    }

    /// - Parameters:
    ///   - isOpen: the switcher is showing, however it was opened.
    ///   - isSecure: a password is being typed somewhere; then no key is ours.
    mutating func keyDown(_ key: Int, flags: CGEventFlags, isRepeat: Bool, isOpen: Bool, isSecure: Bool) -> Decision {
        guard !isSecure, let modifier = shortcut(key, flags) else {
            if !isRepeat { keptKey = nil }
            return .pass
        }
        let backwards = flags.contains(.maskShift)
        if isOpen {
            keptKey = key
            return Decision(action: .advance(backwards ? -1 : 1), consumes: true)
        }
        // Still down after Esc: doesn't open the switcher again, and isn't meant for the app either.
        if isRepeat { return Decision(consumes: key == keptKey) }
        keptKey = key
        held = modifier
        return Decision(action: .open(onlyFrontApp: key == kVK_ANSI_Grave, backwards: backwards), consumes: true)
    }

    mutating func flagsChanged(_ flags: CGEventFlags, isOpen: Bool) -> Action {
        guard let held, !flags.contains(held) else { return .none }
        reset()
        return isOpen ? .commit : .none
    }

    /// The switcher didn't open, or the keys can't be watched any more.
    mutating func reset() {
        held = nil
        keptKey = nil
    }
}

/// Watches the keyboard for the switcher's keys.
///
/// macOS allows that only with the Accessibility permission, so without it this does nothing at all. The system's own
/// ⌘Tab is never switched off, just not reached while the key is kept here: once this stops, for whatever reason,
/// it is back.
final class SwitcherKeys {
    static let shared = SwitcherKeys()

    /// Also take over ⌘Tab.
    var replacesCommandTab: Bool {
        get { logic.replacesCommandTab }
        set { logic.replacesCommandTab = newValue }
    }

    // Replaceable so the tests need no keyboard, permission or window. All on the main thread.
    var isSecure: () -> Bool = { IsSecureEventInputEnabled() }
    var isOpen: () -> Bool = { SwitcherController.shared.isVisible }
    /// Returns whether the switcher did open. If not, the key goes where it would have gone.
    var open: (_ onlyFrontApp: Bool, _ backwards: Bool) -> Bool = { onlyFrontApp, backwards in
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        SwitcherController.shared.show(stayOpen: false, onlyApp: onlyFrontApp ? front : nil, backwards: backwards)
        return SwitcherController.shared.isVisible
    }
    var advance: (Int) -> Void = { SwitcherController.shared.advance(by: $0) }
    var commit: () -> Void = { SwitcherController.shared.commit() }
    /// A key was kept from everyone else.
    var onConsume: () -> Void = {}

    private var logic = SwitcherKeyLogic()
    /// The switcher took a key since the modifiers went down. For the keys' thread only.
    private var mayBeOpen = false
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var link: Unmanaged<Link>?

    /// What the tap holds on to, so that a key arriving while this goes away finds nothing instead of garbage.
    private final class Link {
        weak var keys: SwitcherKeys?
        init(_ keys: SwitcherKeys) { self.keys = keys }
    }

    deinit { stop() }

    /// False without the permission. Call again whenever that may have changed.
    @discardableResult
    func start() -> Bool {
        // Start over if the permission was taken away and maybe given back since: macOS may have switched the tap off.
        if let tap, AXIsProcessTrusted(), CGEvent.tapIsEnabled(tap: tap) { return true }
        stop()
        guard AXIsProcessTrusted() else { return false }
        let events = [CGEventType.keyDown, .flagsChanged].reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
        let link = Unmanaged.passRetained(Link(self))
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: events, callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let keys = Unmanaged<Link>.fromOpaque(info).takeUnretainedValue().keys
            return keys?.receive(type, event) == true ? nil : Unmanaged.passUnretained(event)
        }, userInfo: link.toOpaque())
        guard let tap else {
            link.release()
            return false
        }
        self.link = link
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(EventTapThread.keys.runLoop, source, .commonModes)
        return true
    }

    func stop() {
        logic.reset()
        guard let tap, let link else { return }
        let source = source
        self.tap = nil
        self.source = nil
        self.link = nil
        // Over there, so that no key is being looked at meanwhile.
        EventTapThread.keys.perform {
            if let source { CFRunLoopRemoveSource(EventTapThread.keys.runLoop, source, .commonModes) }
            CFMachPortInvalidate(tap)
            link.release()
        }
    }

    /// Runs on the keyboard's thread for every key. Returns whether to keep it.
    private func receive(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let flags = event.flags
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS switches a tap off when it was slow to answer, or when the permission is taken away.
            DispatchQueue.main.async { [weak self] in self?.tapWasDisabled() }
            return false
        case .flagsChanged:
            if flags.isDisjoint(with: [.maskAlternate, .maskCommand]) { mayBeOpen = false }
            DispatchQueue.main.async { [weak self] in self?.flagsChanged(flags) }
            return false
        case .keyDown:
            let key = Int(event.getIntegerValueField(.keyboardEventKeycode))
            guard SwitcherKeyLogic.isSwitcherKey(key), !flags.isDisjoint(with: [.maskAlternate, .maskCommand]) else { return false }
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            // macOS waits for the answer, which depends on whether the switcher opens. If that takes too long the key
            // has already gone to the app, so then it must not open after all.
            // While it is open, a late key is dropped rather than passed on, or macOS's own switcher would open on top.
            return EventTapThread.ask(late: mayBeOpen, slow: true) { [weak self] in
                guard let self, self.keyDown(key, flags: flags, isRepeat: isRepeat) else { return false }
                EventTapThread.keys.perform { self.mayBeOpen = true }
                self.onConsume()
                return true
            }
        default:
            return false
        }
    }

    private func tapWasDisabled() {
        logic.reset()
        if let tap, AXIsProcessTrusted() { CGEvent.tapEnable(tap: tap, enable: true) } else { stop() }
    }

    /// Returns whether to keep the key from the app in front.
    func keyDown(_ key: Int, flags: CGEventFlags, isRepeat: Bool = false) -> Bool {
        let decision = logic.keyDown(key, flags: flags, isRepeat: isRepeat, isOpen: isOpen(), isSecure: isSecure())
        switch decision.action {
        case .open(let onlyFrontApp, let backwards):
            guard open(onlyFrontApp, backwards) else {
                logic.reset()
                return false
            }
        case .advance(let step): advance(step)
        case .commit: commit()
        case .none: break
        }
        return decision.consumes
    }

    func flagsChanged(_ flags: CGEventFlags) {
        if logic.flagsChanged(flags, isOpen: isOpen()) == .commit { commit() }
    }
}
