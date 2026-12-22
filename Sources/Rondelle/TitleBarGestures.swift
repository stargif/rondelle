import AppKit
import ApplicationServices

/// Makes out what a two-finger swipe means: left, right, up or down, or a corner when a second direction is added
/// before the fingers lift. Going back the way it came takes a direction back again.
struct TitleBarSwipe {
    enum Phase {
        case began, changed, ended, cancelled
        /// The scrolling that goes on after the fingers have left.
        case momentum
    }

    enum Action: Equatable {
        case snap(SnapPosition)
        case minimize
    }

    /// How far the fingers travel, in points, for a direction to count.
    static let distance: CGFloat = 40
    /// A swipe that hasn't gone anywhere by then is some other kind of scrolling.
    static let patience: TimeInterval = 1

    /// Travel along one axis.
    private struct Axis {
        /// -1 is left or up, 1 is right or down.
        var direction = 0
        var travel: CGFloat = 0

        /// Travel sideways to the axis counts against it by half, so a swipe needn't be perfectly straight.
        mutating func add(_ along: CGFloat, across: CGFloat) {
            travel += along
            let leak = abs(across) / 2
            travel = travel > 0 ? max(travel - leak, 0) : min(travel + leak, 0)
            let sign = travel > 0 ? 1 : -1
            if sign == direction {
                // Going on the same way adds nothing, or the way back would be as long.
                travel = 0
            } else if abs(travel) >= TitleBarSwipe.distance {
                direction = direction == 0 ? sign : 0
                travel = 0
            }
        }
    }

    private var horizontal = Axis(), vertical = Axis()
    private var start: TimeInterval?

    /// What letting go now would do.
    var action: Action? {
        switch (horizontal.direction, vertical.direction) {
        case (-1, 0): return .snap(.left)
        case (1, 0): return .snap(.right)
        case (0, -1): return .snap(.fill)
        case (0, 1): return .minimize
        case (-1, -1): return .snap(.topLeft)
        case (1, -1): return .snap(.topRight)
        case (-1, 1): return .snap(.bottomLeft)
        case (1, 1): return .snap(.bottomRight)
        default: return nil
        }
    }

    /// Takes the fingers' movement, right and down being positive. Returns what to do once they lift.
    mutating func feed(dx: CGFloat, dy: CGFloat, phase: Phase, time: TimeInterval) -> Action? {
        switch phase {
        case .began:
            self = TitleBarSwipe()
            start = time
            add(dx, dy)
        case .changed:
            guard let start else { return nil }
            add(dx, dy)
            if action == nil, time - start > Self.patience { self = TitleBarSwipe() }
        case .ended:
            defer { self = TitleBarSwipe() }
            return action
        case .cancelled:
            self = TitleBarSwipe()
        case .momentum:
            break
        }
        return nil
    }

    private mutating func add(_ dx: CGFloat, _ dy: CGFloat) {
        horizontal.add(dx, across: dy)
        vertical.add(dy, across: dx)
    }
}

/// Two-finger swipes on a window's title bar: left and right for the halves, up to fill the screen, down to
/// minimize, and two directions in one go for a corner.
///
/// Scrolling is kept from the app underneath only while such a swipe is under way. macOS allows that only with the
/// Accessibility permission, so without it this does nothing at all.
final class TitleBarGestures {
    /// What is needed of a scroll event.
    struct Scroll {
        var dx: CGFloat
        var dy: CGFloat
        /// nil for a mouse wheel, and for fingers that only rest on the trackpad.
        var phase: TitleBarSwipe.Phase?
        /// From the top left corner of the primary display.
        var location: CGPoint
    }

    /// Asked at the start of every swipe on a title bar; when false the app gets the scrolling as usual.
    var isAllowed: () -> Bool = { true }
    /// Space to leave around windows, in points.
    var gap: CGFloat = 0
    /// The window whose title bar is at this point. Asked only when fingers start to scroll.
    var windowAt: (CGPoint) -> AXUIElement? = TitleBarGestures.window(withTitleBarAt:)
    var perform: ((TitleBarSwipe.Action, AXUIElement) -> Void)?
    /// Whether content follows the fingers; otherwise macOS reports their movement the other way round.
    var isNaturalScrolling: () -> Bool = { UserDefaults.standard.object(forKey: "com.apple.swipescrolldirection") as? Bool ?? true }

    private var swipe = TitleBarSwipe()
    /// The window being swiped on.
    private var window: AXUIElement?
    private var direction: CGFloat = 1
    /// The app never saw the swipe, so it shouldn't see it run on either.
    private var swallowsMomentum = false
    // Main thread only; everything above belongs to the tap's thread while it runs.
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var link: Unmanaged<Link>?

    /// What the tap holds on to, so that a scroll arriving while this goes away finds nothing instead of garbage.
    private final class Link {
        weak var gestures: TitleBarGestures?
        init(_ gestures: TitleBarGestures) { self.gestures = gestures }
    }

    /// Moving a window waits for its app, which may be slow.
    private let queue = DispatchQueue(label: "rondelle.titlebar", qos: .userInteractive)

    deinit { stop() }

    /// False without the permission.
    @discardableResult
    func start() -> Bool {
        // Start over if the permission was taken away and maybe given back since: macOS may have switched the tap off.
        if let tap, AXIsProcessTrusted(), CGEvent.tapIsEnabled(tap: tap) { return true }
        stop()
        guard AXIsProcessTrusted() else { return false }
        let link = Unmanaged.passRetained(Link(self))
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                eventsOfInterest: 1 << CGEventType.scrollWheel.rawValue, callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let gestures = Unmanaged<Link>.fromOpaque(info).takeUnretainedValue().gestures
            return gestures?.handle(type, Scroll(event)) == true ? nil : Unmanaged.passUnretained(event)
        }, userInfo: link.toOpaque())
        guard let tap else {
            link.release()
            return false
        }
        self.link = link
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(EventTapThread.scrolling.runLoop, source, .commonModes)
        return true
    }

    func stop() {
        guard let tap, let link else { return }
        let source = source
        self.tap = nil
        self.source = nil
        self.link = nil
        // Over there, so that no scroll is being looked at meanwhile.
        EventTapThread.scrolling.perform {
            if let source { CFRunLoopRemoveSource(EventTapThread.scrolling.runLoop, source, .commonModes) }
            CFMachPortInvalidate(tap)
            link.takeUnretainedValue().gestures?.forget()
            link.release()
        }
    }

    private func forget() {
        swipe = TitleBarSwipe()
        window = nil
        swallowsMomentum = false
    }

    /// Runs for every scroll event, on the taps' thread. Returns whether to keep it from the app.
    func handle(_ type: CGEventType, _ scroll: Scroll) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // macOS switches a tap off when it was slow to answer, or when the permission is taken away.
            forget()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let tap = self.tap, AXIsProcessTrusted() { CGEvent.tapEnable(tap: tap, enable: true) } else { self.stop() }
            }
            return false
        }
        guard type == .scrollWheel, let phase = scroll.phase else { return false }
        if phase == .momentum { return swallowsMomentum }
        if phase == .began {
            forget()
            window = windowAt(scroll.location)
            if window != nil, !EventTapThread.ask(start: 0.05, finish: 0.05, late: false, slow: false, isAllowed) { window = nil }
            direction = isNaturalScrolling() ? 1 : -1
        }
        guard let window else { return false }
        let action = swipe.feed(dx: scroll.dx * direction, dy: scroll.dy * direction, phase: phase, time: ProcessInfo.processInfo.systemUptime)
        if phase == .ended || phase == .cancelled {
            self.window = nil
            swallowsMomentum = true
            // Answer macOS right away; it holds up all scrolling meanwhile.
            if let action { DispatchQueue.main.async { [weak self] in self?.carryOut(action, on: window) } }
        }
        return true
    }

    private func carryOut(_ action: TitleBarSwipe.Action, on window: AXUIElement) {
        if let perform { return perform(action, window) }
        let visibleFrames = WindowSnap.visibleFrames(), gap = gap
        queue.async {
            switch action {
            case .snap(let position):
                _ = WindowSnap.apply(position, to: window, visibleFrames: visibleFrames, gap: gap)
            case .minimize:
                AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
            }
        }
    }

    // MARK: - Finding the title bar

    /// No title bar is taller, not even one with a toolbar in it.
    private static let tallestBar: CGFloat = 60

    /// The title bar is as tall as it takes to have the close button in its middle.
    static func isTitleBar(_ point: CGPoint, window: CGRect, closeButton: CGRect) -> Bool {
        guard window.contains(point), window.contains(closeButton) else { return false }
        return point.y - window.minY <= min(2 * (closeButton.midY - window.minY), tallestBar)
    }

    private static func window(withTitleBarAt point: CGPoint) -> AXUIElement? {
        // The window server answers at once, so apps are asked only about points near the top of a window.
        guard let pid = appWithWindowTop(at: point) else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success, let hit else { return nil }
        AXUIElementSetMessagingTimeout(hit, 0.1)
        // The window itself has no window attribute.
        let window = hit.value(kAXRoleAttribute) as? String == kAXWindowRole ? hit : hit.element(kAXWindowAttribute)
        guard let window else { return nil }
        AXUIElementSetMessagingTimeout(window, 0.1)
        guard window.value(kAXSubroleAttribute) as? String == kAXStandardWindowSubrole, let close = window.element(kAXCloseButtonAttribute) else { return nil }
        AXUIElementSetMessagingTimeout(close, 0.1)
        guard let frame = WindowSnap.frame(of: window), let button = WindowSnap.frame(of: close),
              isTitleBar(point, window: frame, closeButton: button), !WindowSnap.isFullScreen(window)
        else { return nil }
        return window
    }

    /// The app whose window gets clicks at this point, if the point is near the window's top. This looks through the
    /// invisible windows some utilities put over everything, but not through a video or a note floating on top.
    private static func appWithWindowTop(at point: CGPoint) -> pid_t? {
        let place = NSPoint(x: point.x, y: CGDisplayBounds(CGMainDisplayID()).height - point.y)
        let number = NSWindow.windowNumber(at: place, belowWindowWithWindowNumber: 0)
        guard number > 0, let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(number)) as? [[String: Any]])?.first,
              info[kCGWindowLayer as String] as? Int == 0, let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
              let bounds = info[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds)
        else { return nil }
        return point.y - frame.minY <= tallestBar ? pid : nil
    }
}

extension TitleBarGestures.Scroll {
    init(_ event: CGEvent) {
        var phase: TitleBarSwipe.Phase?
        if event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 {
            if event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0 {
                phase = .momentum
            } else {
                switch CGScrollPhase(rawValue: UInt32(truncatingIfNeeded: event.getIntegerValueField(.scrollWheelEventScrollPhase))) {
                case .began: phase = .began
                case .changed: phase = .changed
                case .ended: phase = .ended
                case .cancelled: phase = .cancelled
                default: phase = nil
                }
            }
        }
        self.init(dx: event.getDoubleValueField(.scrollWheelEventPointDeltaAxis2), dy: event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1),
                  phase: phase, location: event.location)
    }
}

private extension AXUIElement {
    func value(_ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success ? value : nil
    }

    func element(_ attribute: String) -> AXUIElement? {
        guard let value = value(attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
}
