import AppKit
import ApplicationServices

/// Opens the ring by pressing the left mouse button and holding still. From there it works like the keyboard shortcut:
/// drag toward an app and let go.
///
/// Clicks are only watched, never held up, so they stay as quick as ever. Once the ring is open, the rest of the press
/// is kept from the app underneath, where it would click, select or move something. That, and finding out what is under
/// the pointer, takes the Accessibility permission, so without it this does nothing at all.
final class LongPressTrigger {
    var onPress: ((TimeInterval) -> Void)?
    var onRelease: ((TimeInterval) -> Void)?
    /// Asked once a press has been held for a moment, and again before the ring opens.
    var isAllowed: () -> Bool = { true }
    /// How long to hold, in seconds.
    var delay: TimeInterval = 0.8
    /// Whether a long press opened the ring and the button is still down.
    var isDown: Bool { press.hasFired }

    /// Settable for tests.
    var press = LongPress()
    /// The app that got the mouse-down.
    private var pressedApp: pid_t?
    private var monitor: Any?
    /// Switched on only from the moment the ring opens until the button is let go.
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    /// Apps can be slow to answer.
    private static let hitTestQueue = DispatchQueue(label: "rondelle.longpress", qos: .userInitiated)
    /// Most clicks are over by then, and cost nothing more.
    private static let hitTestDelay: TimeInterval = 0.25

    deinit { stop() }

    /// False without the permission. Call again when that changes.
    @discardableResult
    func start() -> Bool {
        if isDown, let tap, CGEvent.tapIsEnabled(tap: tap) { return true }
        // Start over otherwise: the tap may date from before the permission was taken away and given back.
        stop()
        guard AXIsProcessTrusted() else { return false }
        let events = [CGEventType.leftMouseDragged, .leftMouseUp].reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: events, callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let trigger = Unmanaged<LongPressTrigger>.fromOpaque(info).takeUnretainedValue()
            return trigger.handle(type, event: event) ? nil : Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else { return false }
        CGEvent.tapEnable(tap: tap, enable: false)
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        // Only other apps' events: a press in Rondelle's own windows never opens the ring.
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            self?.process(event)
        }
        return true
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        monitor = nil
        source = nil
        tap = nil
        press.end()
    }

    private func process(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            // The end of the last press went missing.
            if press.hasFired { letGo() }
            // Control-click opens a menu, the other keys extend selections, and a double click selects words.
            guard event.clickCount <= 1, event.modifierFlags.isDisjoint(with: [.control, .option, .command, .shift]),
                  let point = event.cgEvent?.location
            else { return press.end() }
            let number = press.begin(at: point, time: event.timestamp)
            let delay = max(delay, 0.3), held = ProcessInfo.processInfo.systemUptime - event.timestamp
            DispatchQueue.main.asyncAfter(deadline: .now() + min(Self.hitTestDelay, delay / 2) - held) { [weak self] in self?.lookUnderneath(number) }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay - held) { [weak self] in self?.fireIfDue(number) }
        case .leftMouseDragged:
            if let point = event.cgEvent?.location { press.move(to: point) }
        case .leftMouseUp where press.hasFired:
            // The tap should have kept this one. Whatever went wrong, the button is up.
            letGo()
        default:
            if !press.hasFired { press.end() }
        }
    }

    private func lookUnderneath(_ number: Int) {
        guard press.isHeld(number), let point = press.start, isAllowed(), let pid = Self.app(at: NSEvent.mouseLocation) else { return }
        pressedApp = pid
        Self.hitTestQueue.async { [weak self] in
            let isInert = PressTarget.isInert(roles: PressTarget.roles(at: point, in: pid))
            DispatchQueue.main.async {
                guard let self else { return }
                self.press.judge(number, isInert: isInert)
                // In case the answer took longer than the hold.
                self.fireIfDue(number)
            }
        }
    }

    /// The app whose window gets clicks at this point. Unlike the list of windows on screen, this looks through the
    /// invisible ones some utilities put over everything.
    private static func app(at point: NSPoint) -> pid_t? {
        let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
        guard number > 0, let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(number)) as? [[String: Any]],
              let pid = windows.first?[kCGWindowOwnerPID as String] as? pid_t, pid != getpid()
        else { return nil }
        return pid
    }

    private func fireIfDue(_ number: Int) {
        guard press.isHeld(number), let pointer = CGEvent(source: nil)?.location else { return }
        press.move(to: pointer)
        let now = ProcessInfo.processInfo.systemUptime
        guard press.isDue(number, at: now, delay: delay), NSEvent.pressedMouseButtons == 1, isAllowed(), let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: true)
        // Not enabled: the permission is gone. Not held: let go just now, and the tap would wait for that in vain.
        guard CGEvent.tapIsEnabled(tap: tap), Self.buttonIsHeld else {
            CGEvent.tapEnable(tap: tap, enable: false)
            return press.end()
        }
        press.fire()
        onPress?(now)
    }

    private static var buttonIsHeld: Bool { CGEventSource.buttonState(.combinedSessionState, button: .left) }

    /// Runs for the rest of a press that opened the ring, on the main thread. Returns whether to keep it from the app.
    func handle(_ type: CGEventType, event: CGEvent? = nil) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS switches a tap off when it was slow to answer, or when the permission is taken away.
            guard press.hasFired else { return false }
            if let tap, AXIsProcessTrusted(), Self.buttonIsHeld { CGEvent.tapEnable(tap: tap, enable: true) } else { letGo() }
            return false
        case .leftMouseDragged:
            return press.hasFired
        case .leftMouseUp where press.hasFired:
            if let event { endPressUnderneath(event) }
            letGo()
            return true
        default:
            return false
        }
    }

    private func letGo() {
        let time = ProcessInfo.processInfo.systemUptime
        press.end()
        // Answer macOS right away; it holds up the mouse meanwhile.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let tap = self.tap, !self.press.hasFired { CGEvent.tapEnable(tap: tap, enable: false) }
            self.onRelease?(time)
        }
    }

    /// The app saw the button go down, and many wait for it to come up again before they do anything else. So tell that
    /// app alone that it did, far away from everything, which clicks nothing.
    private func endPressUnderneath(_ event: CGEvent) {
        guard let pressedApp, let end = event.copy() else { return }
        end.location = CGPoint(x: -20_000, y: -20_000)
        end.postToPid(pressedApp)
    }
}

/// Follows one press of the mouse button. Knows nothing of what is underneath until told.
struct LongPress {
    /// A hand holding still moves the pointer less than this (points).
    static let maximumTravel: CGFloat = 6

    /// Where the button went down; nil when no press is being followed.
    private(set) var start: CGPoint?
    private(set) var hasFired = false
    private var startedAt: TimeInterval = 0
    private var isInert = false
    /// Tells presses apart, for answers that arrive after the next one began.
    private var number = 0

    /// Returns the number of this press.
    mutating func begin(at point: CGPoint, time: TimeInterval) -> Int {
        end()
        number += 1
        start = point
        startedAt = time
        return number
    }

    /// Moving makes it a drag for good, even if the pointer comes back.
    mutating func move(to point: CGPoint) {
        guard !hasFired, let start, hypot(point.x - start.x, point.y - start.y) > Self.maximumTravel else { return }
        end()
    }

    /// Whether holding here has no meaning of its own. Until this is known, the press doesn't count.
    mutating func judge(_ number: Int, isInert: Bool) {
        guard isHeld(number) else { return }
        if isInert { self.isInert = true } else { end() }
    }

    func isHeld(_ number: Int) -> Bool { start != nil && !hasFired && number == self.number }

    func isDue(_ number: Int, at now: TimeInterval, delay: TimeInterval) -> Bool {
        isHeld(number) && isInert && now - startedAt >= delay
    }

    mutating func fire() { hasFired = true }

    mutating func end() {
        start = nil
        hasFired = false
        isInert = false
    }
}

/// Decides whether holding the mouse button on something means nothing there.
enum PressTarget {
    /// Backgrounds, and text that is only there to be read. Not a bare window: apps that keep quiet about their
    /// contents report one everywhere, over text fields too.
    private static let inert: Set<String> = [
        kAXGroupRole, kAXScrollAreaRole, kAXSplitGroupRole, kAXStaticTextRole, "AXWebArea", "AXHeading",
    ]

    /// Things to press, drag or type in. Their labels and backgrounds are part of them.
    private static let active: Set<String> = [
        kAXButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXRadioGroupRole,
        kAXDisclosureTriangleRole, "AXLink", kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, kAXSliderRole,
        kAXScrollBarRole, kAXIncrementorRole, kAXValueIndicatorRole, kAXSplitterRole, kAXHandleRole, kAXColorWellRole,
        kAXRowRole, kAXCellRole, kAXListRole, kAXOutlineRole, kAXTableRole, kAXGridRole, kAXBrowserRole,
        kAXToolbarRole, kAXMenuRole, kAXMenuItemRole, kAXMenuBarRole, kAXMenuBarItemRole, kAXDockItemRole,
    ]

    /// How far up to look for something active around the element.
    private static let levels = 5
    /// How long an app may take over each question.
    private static let timeout: Float = 0.1

    /// `roles` are those of the element under the pointer and of what contains it, innermost first. Empty: unknown.
    static func isInert(roles: [String]) -> Bool {
        guard let role = roles.first, inert.contains(role) else { return false }
        return active.isDisjoint(with: roles)
    }

    /// Asks the app what is at a point, in Core Graphics coordinates (y grows downward). Empty if it doesn't say in time.
    static func roles(at point: CGPoint, in pid: pid_t) -> [String] {
        // Asked of the app, not of the whole system: that element's timeout would apply everywhere in Rondelle.
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success else { return [] }
        var roles: [String] = []
        while let element = hit, roles.count < levels {
            AXUIElementSetMessagingTimeout(element, timeout)
            var values: CFArray?
            // A missing parent comes back as an error value in the list, while a slow app fails the whole call.
            guard AXUIElementCopyMultipleAttributeValues(element, [kAXRoleAttribute, kAXParentAttribute] as CFArray, [], &values) == .success,
                  let values = values as? [CFTypeRef], values.count == 2, let role = values[0] as? String
            else { return [] }
            roles.append(role)
            hit = CFGetTypeID(values[1]) == AXUIElementGetTypeID() ? (values[1] as! AXUIElement) : nil
        }
        return roles
    }
}
