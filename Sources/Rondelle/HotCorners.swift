import AppKit

/// Opens the ring when the pointer is pushed into a corner of the screen and rests there a moment.
/// Only watches the mouse (no keyboard), so it needs no special permission.
final class HotCorners {
    enum Corner: String, Codable, CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight

        var title: String {
            switch self {
            case .topLeft: return Loc.t("Top left", "左上角")
            case .topRight: return Loc.t("Top right", "右上角")
            case .bottomLeft: return Loc.t("Bottom left", "左下角")
            case .bottomRight: return Loc.t("Bottom right", "右下角")
            }
        }
    }

    /// The corners that do something. Empty: none.
    var corners: Set<Corner> = [] {
        didSet { findSpots() }
    }
    var onHit: ((Corner) -> Void)?
    /// Asked when the pointer has rested in a corner; when false that visit is ignored.
    var isAllowed: () -> Bool = { true }
    /// Corners also work while dragging files, to drop them on an app. Other drags never count.
    var worksWhileDraggingFiles = true

    private var monitor: Any?
    private var localMonitor: Any?
    private var screenObserver: NSObjectProtocol?
    private var spots: [CornerVisit.Spot] = []
    private var visit = CornerVisit()
    /// A pointer at rest sends no events, so something has to look again once the time is up.
    private var restCheck: DispatchWorkItem?
    /// Drag pasteboard change count at the last mouse-down, to tell file drags from window moves or text selection.
    private var dragCountAtMouseDown = NSPasteboard(name: .drag).changeCount

    deinit { stop() }

    func start() {
        guard monitor == nil else { return }
        findSpots()
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.findSpots()
        }
        let types: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        // Global monitors only see other apps' events; the local one covers the moments Rondelle itself is active.
        monitor = NSEvent.addGlobalMonitorForEvents(matching: types) { [weak self] event in
            self?.process(event)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: types) { [weak self] event in
            self?.process(event)
            return event
        }
    }

    func stop() {
        [monitor, localMonitor].compactMap { $0 }.forEach(NSEvent.removeMonitor)
        monitor = nil
        localMonitor = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        restCheck?.cancel()
        restCheck = nil
        visit = CornerVisit()
    }

    private func findSpots() {
        spots = CornerVisit.spots(on: NSScreen.screens.map(\.frame)).filter { corners.contains($0.corner) }
    }

    private func process(_ event: NSEvent) {
        if event.type == .leftMouseDown { dragCountAtMouseDown = NSPasteboard(name: .drag).changeCount }
        look()
    }

    private func look() {
        let wasResting = visit.isResting
        let hit = visit.update(pointer: NSEvent.mouseLocation, at: ProcessInfo.processInfo.systemUptime, spots: spots, isBusy: isBusy)
        if visit.isResting != wasResting {
            restCheck?.cancel()
            restCheck = nil
            if visit.isResting { lookAgain() }
        }
        guard let hit, isAllowed() else { return }
        onHit?(hit)
    }

    private func lookAgain() {
        let check = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.look()
            // Still waiting if the pointer wandered around in the corner meanwhile.
            if self.visit.isResting { self.lookAgain() }
        }
        restCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + CornerVisit.rest + 0.01, execute: check)
    }

    /// Whether a held mouse button means the pointer is in the corner for some other reason.
    private func isBusy() -> Bool {
        let buttons = NSEvent.pressedMouseButtons
        guard buttons != 0 else { return false }
        guard buttons == 1, worksWhileDraggingFiles else { return true }
        let pasteboard = NSPasteboard(name: .drag)
        return pasteboard.changeCount == dragCountAtMouseDown || !(pasteboard.types?.contains(.fileURL) ?? false)
    }
}

/// Follows the pointer into a corner and out again. Coordinates are AppKit's: y grows upward.
struct CornerVisit {
    /// How long the pointer has to stay.
    static let rest: TimeInterval = 0.15
    /// How close (points) to the very corner counts. The screen's edges stop the pointer, so this needs no aim.
    static let reach: CGFloat = 2
    /// How far to go before the corner works again, so that a trembling hand doesn't leave and come back.
    static let departure: CGFloat = 12

    struct Spot: Equatable {
        let corner: HotCorners.Corner
        let point: CGPoint
    }

    /// The corners where the pointer really stops. Where another display continues it would just move on, so a push
    /// into such a corner is on its way somewhere else.
    static func spots(on screens: [CGRect]) -> [Spot] {
        screens.flatMap { screen in
            HotCorners.Corner.allCases.compactMap { corner in
                let isLeft = corner == .topLeft || corner == .bottomLeft, isTop = corner == .topLeft || corner == .topRight
                let point = CGPoint(x: isLeft ? screen.minX : screen.maxX, y: isTop ? screen.maxY : screen.minY)
                let outward: CGFloat = isLeft ? -reach : reach, upward: CGFloat = isTop ? reach : -reach
                // Beside the corner, above or below it, and diagonally across.
                let neighbours = [(outward, -upward), (-outward, upward), (outward, upward)].map { CGPoint(x: point.x + $0.0, y: point.y + $0.1) }
                return screens.contains { screen in neighbours.contains(where: screen.contains) } ? nil : Spot(corner: corner, point: point)
            }
        }
    }

    private var spot: Spot?
    /// nil while the pointer is near the corner but not in it.
    private var since: TimeInterval?
    /// This visit had its turn, or was for something else. Nothing more until the pointer leaves.
    private var isOver = false

    /// Whether the pointer is in a corner and the time is running.
    var isResting: Bool { since != nil && !isOver }

    /// Returns the corner once the pointer has rested in it. `isBusy` tells whether a mouse button is held for something
    /// else, such as moving a window or opening the menu in the corner; it is asked only in a corner.
    mutating func update(pointer: CGPoint, at now: TimeInterval, spots: [Spot], isBusy: () -> Bool) -> HotCorners.Corner? {
        func distance(_ spot: Spot) -> CGFloat { max(abs(pointer.x - spot.point.x), abs(pointer.y - spot.point.y)) }
        if let spot, distance(spot) > Self.departure || !spots.contains(spot) { self = CornerVisit() }
        if spot == nil { spot = spots.first { distance($0) <= Self.reach } }
        guard let spot, !isOver else { return nil }
        guard distance(spot) <= Self.reach else {
            since = nil
            return nil
        }
        if isBusy() {
            isOver = true
            return nil
        }
        guard let since else {
            self.since = now
            return nil
        }
        guard now - since >= Self.rest else { return nil }
        isOver = true
        return spot.corner
    }
}
