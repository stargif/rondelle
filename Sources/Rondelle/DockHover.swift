import AppKit
import ApplicationServices

/// Where the Dock and its apps are, in AppKit's screen coordinates.
struct DockLayout: Equatable {
    enum Edge: String { case left, bottom, right }

    struct Item: Equatable {
        let url: URL
        let frame: CGRect
    }

    var edge = Edge.bottom
    var frame = CGRect.null
    var items: [Item] = []
    /// The displays' whole frames.
    var screens: [CGRect] = []

    /// The display the Dock is showing on. nil while it is hidden: macOS then keeps it just past the edge, which
    /// may well be on another display.
    var screen: CGRect? {
        guard !frame.isNull, !frame.isEmpty else { return nil }
        return screens.first { screen in
            let shown = screen.intersection(frame)
            guard !shown.isNull, shown.width * shown.height >= frame.width * frame.height / 2 else { return false }
            switch edge {
            case .bottom: return frame.minY - screen.minY < 20
            case .left: return frame.minX - screen.minX < 20
            case .right: return screen.maxX - frame.maxX < 20
            }
        }
    }

    /// The app at this point. The sliver between an icon and the edge of the screen belongs to the icon.
    func item(at point: CGPoint) -> Item? {
        guard let screen else { return nil }
        return items.first { reachingEdge($0.frame, of: screen).contains(point) }
    }

    /// Whether the Dock is worth looking at: the pointer is on it, or at the very edge where a hidden Dock comes out.
    func isNear(_ point: CGPoint) -> Bool {
        if let screen, reachingEdge(frame, of: screen).insetBy(dx: -8, dy: -8).contains(point) { return true }
        let sliver: CGFloat = 3
        return screens.contains { screen in
            // The pointer stops exactly on the outermost edge, which `contains` leaves out on two sides.
            guard screen.insetBy(dx: -1, dy: -1).contains(point) else { return false }
            switch edge {
            case .bottom: return point.y <= screen.minY + sliver
            case .left: return point.x <= screen.minX + sliver
            case .right: return point.x >= screen.maxX - sliver
            }
        }
    }

    private func reachingEdge(_ rect: CGRect, of screen: CGRect) -> CGRect {
        // One point further, for the same reason as above.
        switch edge {
        case .bottom: return rect.union(CGRect(x: rect.minX, y: screen.minY - 1, width: rect.width, height: 1))
        case .left: return rect.union(CGRect(x: screen.minX - 1, y: rect.minY, width: 1, height: rect.height))
        case .right: return rect.union(CGRect(x: screen.maxX, y: rect.minY, width: 1, height: rect.height))
        }
    }
}

/// Decides when the pointer has rested on an app for long enough.
struct DockDwell {
    enum Event: Equatable { case hover, leave }

    private var app: URL?
    private var since: TimeInterval = 0
    private var isReported = false, isDismissed = false

    mutating func feed(_ app: URL?, at time: TimeInterval, delay: TimeInterval) -> Event? {
        if app != self.app {
            let wasReported = isReported
            self.app = app
            since = time
            isReported = false
            isDismissed = false
            return wasReported ? .leave : nil
        }
        guard app != nil, !isReported, !isDismissed, time - since >= delay else { return nil }
        isReported = true
        return .hover
    }

    /// After a click on the icon, nothing more until the pointer has been elsewhere.
    mutating func dismiss() -> Event? {
        let wasReported = isReported
        isReported = false
        isDismissed = true
        return wasReported ? .leave : nil
    }
}

/// Tells when the pointer rests on an app in the system's Dock. Needs the Accessibility permission to know which
/// app is where.
///
/// Away from the Dock this costs one comparison per mouse movement. Near it, a timer follows the pointer and the
/// icons, which move while the Dock slides out or magnifies.
final class DockHover {
    /// The app and its icon's frame, in AppKit's screen coordinates.
    var onHover: ((URL, CGRect) -> Void)?
    /// The pointer has left the icon, for another one or altogether, or the icon was clicked.
    var onLeave: (() -> Void)?
    /// How long the pointer has to rest on an icon, in seconds.
    var delay: TimeInterval = 0.4

    private(set) var layout = DockLayout()
    private var dwell = DockDwell()
    private var monitors: [Any] = []
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private var timer: Timer?
    private var arrived: TimeInterval = 0
    private var lastPoint = NSPoint.zero
    private var lastMove: TimeInterval = 0
    /// Whether the icons may have moved since they were last read.
    private var isStale = true
    private var isReading = false
    private var lastRead: TimeInterval = 0
    private let queue = DispatchQueue(label: "rondelle.dock", qos: .userInitiated)

    deinit { stop() }

    /// False without the permission; call again once it is there.
    @discardableResult
    func start() -> Bool {
        guard AXIsProcessTrusted() else {
            stop()
            return false
        }
        guard monitors.isEmpty else { return true }
        // Global monitors only see other apps' events; the local one covers the moments Rondelle itself is active.
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] _ in self?.pointerMoved() }) {
            monitors.append(monitor)
        }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] event in
            self?.pointerMoved()
            return event
        }) {
            monitors.append(monitor)
        }
        // The Dock grows and shrinks with the apps that are running.
        let workspace = NSWorkspace.shared.notificationCenter
        for (center, name) in [(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification),
                               (workspace, NSWorkspace.didLaunchApplicationNotification), (workspace, NSWorkspace.didTerminateApplicationNotification)] {
            observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.read() }))
        }
        read()
        return true
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        observers.forEach { $0.center.removeObserver($0.token) }
        observers = []
        leaveDock()
    }

    private func pointerMoved() {
        guard timer == nil else { return } // which is already following it
        guard layout.isNear(NSEvent.mouseLocation) else { return }
        arrived = ProcessInfo.processInfo.systemUptime
        isStale = true
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.look() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        look()
    }

    private func leaveDock() {
        timer?.invalidate()
        timer = nil
        report(dwell.feed(nil, at: 0, delay: delay))
    }

    private func look() {
        let point = NSEvent.mouseLocation, now = ProcessInfo.processInfo.systemUptime
        // A hidden Dock takes a moment to come out, while the pointer may already have moved up a little.
        guard layout.isNear(point) || now - arrived < 1 else { return leaveDock() }
        if point != lastPoint { (isStale, lastMove) = (true, now) }
        lastPoint = point
        let item = layout.item(at: point)
        // Left lying at the edge of the screen. The next movement starts this again.
        if item == nil, now - lastMove > 5 { return leaveDock() }
        // Every quarter of a second while something is going on, and now and then while the pointer rests.
        if now - lastRead >= (isStale || item == nil ? 0.25 : 1) { read() }
        if NSEvent.pressedMouseButtons != 0 { return report(dwell.dismiss()) }
        report(dwell.feed(item?.url, at: now, delay: delay), item)
    }

    private func report(_ event: DockDwell.Event?, _ item: DockLayout.Item? = nil) {
        switch event {
        case .hover: if let item { onHover?(item.url, item.frame) }
        case .leave: onLeave?()
        case nil: break
        }
    }

    // MARK: - Reading the Dock

    private func read() {
        guard !isReading, let primary = NSScreen.screens.first else { return }
        isReading = true
        isStale = false
        let screens = NSScreen.screens.map(\.frame), height = primary.frame.height
        queue.async { [weak self] in
            let layout = Self.current(screens: screens, primaryHeight: height)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isReading = false
                self.lastRead = ProcessInfo.processInfo.systemUptime
                // Keep the old one if the Dock didn't answer, but not the displays, which may have changed.
                self.layout = layout ?? DockLayout(edge: self.layout.edge, screens: screens)
            }
        }
    }

    /// Takes a few milliseconds. nil if the Dock doesn't answer, as when it is restarting.
    static func current(screens: [CGRect], primaryHeight: CGFloat) -> DockLayout? {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.3)
        guard let list = app.elements(kAXChildrenAttribute).first(where: { $0.value(kAXRoleAttribute) as? String == kAXListRole }) else { return nil }
        AXUIElementSetMessagingTimeout(list, 0.3)
        guard let frame = WindowSnap.frame(of: list) else { return nil }
        let items = list.elements(kAXChildrenAttribute).compactMap { element -> DockLayout.Item? in
            AXUIElementSetMessagingTimeout(element, 0.3)
            guard element.value(kAXSubroleAttribute) as? String == "AXApplicationDockItem",
                  let url = element.value(kAXURLAttribute) as? URL, let frame = WindowSnap.frame(of: element)
            else { return nil }
            return DockLayout.Item(url: url, frame: WindowSnap.flipped(frame, primaryHeight: primaryHeight))
        }
        let domain = "com.apple.dock" as CFString
        CFPreferencesAppSynchronize(domain)
        let edge = (CFPreferencesCopyAppValue("orientation" as CFString, domain) as? String).flatMap(DockLayout.Edge.init) ?? .bottom
        return DockLayout(edge: edge, frame: WindowSnap.flipped(frame, primaryHeight: primaryHeight), items: items, screens: screens)
    }
}

private extension AXUIElement {
    func value(_ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success ? value : nil
    }

    func elements(_ attribute: String) -> [AXUIElement] { value(attribute) as? [AXUIElement] ?? [] }
}
