import AppKit

/// Detects a quick left-right shake of the mouse anywhere on screen, including while dragging a file.
/// Only watches the mouse (no keyboard), so it needs no special permission.
final class ShakeDetector {
    enum Sensitivity: String, CaseIterable {
        case low, medium, high

        /// Minimum horizontal travel (points) of one stroke for it to count.
        var minStroke: CGFloat {
            switch self {
            case .low: return 110
            case .medium: return 60
            case .high: return 40
            }
        }

        /// Direction changes needed inside `window` seconds.
        var reversalsNeeded: Int {
            switch self {
            case .low: return 5
            case .medium: return 4
            case .high: return 3
            }
        }
    }

    var onShake: (() -> Void)?
    var sensitivity = Sensitivity.medium
    /// Asked when a shake is recognised; when false it is ignored.
    var isAllowed: () -> Bool = { true }

    private let window: TimeInterval = 0.7
    private let cooldown: TimeInterval = 1.0

    private var monitor: Any?
    private var localMonitor: Any?
    private var lastPoint: NSPoint?
    private var lastDirection = 0
    private var strokeTravel: CGFloat = 0
    private var reversals: [TimeInterval] = []
    private var cooldownUntil: TimeInterval = 0
    /// Drag pasteboard change count at the last mouse-down, to tell file drags from window moves or text selection.
    private var dragCountAtMouseDown = NSPasteboard(name: .drag).changeCount
    /// Cached answer for the current drag, so the pasteboard is not queried on every mouse event.
    private var fileDragConfirmed = false
    private var lastFileDragCheck: TimeInterval = 0

    func start() {
        guard monitor == nil else { return }
        let types: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseDown]
        // Global monitors only see other apps' events; the local one covers the moments Rondelle itself is active.
        monitor = NSEvent.addGlobalMonitorForEvents(matching: types) { [weak self] event in
            self?.process(event)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: types) { [weak self] event in
            self?.process(event)
            return event
        }
    }

    private func process(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            dragCountAtMouseDown = NSPasteboard(name: .drag).changeCount
            fileDragConfirmed = false
            lastFileDragCheck = 0
            reset()
        case .leftMouseDragged:
            // Only shakes while dragging files, links or text count; moving a window or selecting text does not.
            guard isDraggingFiles() else { return }
            handle(NSEvent.mouseLocation, at: ProcessInfo.processInfo.systemUptime)
        default:
            handle(NSEvent.mouseLocation, at: ProcessInfo.processInfo.systemUptime)
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        reset()
    }

    /// What the ring can take. Moving a window or selecting text puts nothing on the drag pasteboard.
    private static let draggable: Set<NSPasteboard.PasteboardType> = [.fileURL, .URL, .string]

    private func isDraggingFiles() -> Bool {
        if fileDragConfirmed { return true }
        // The drag pasteboard is filled a moment after the drag starts, so re-check at most every 0.1 s.
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastFileDragCheck >= 0.1 else { return false }
        lastFileDragCheck = now
        let pasteboard = NSPasteboard(name: .drag)
        fileDragConfirmed = pasteboard.changeCount != dragCountAtMouseDown && !Self.draggable.isDisjoint(with: pasteboard.types ?? [])
        return fileDragConfirmed
    }

    private func reset() {
        lastPoint = nil
        lastDirection = 0
        strokeTravel = 0
        reversals.removeAll()
    }

    func handle(_ point: NSPoint, at now: TimeInterval) {
        defer { lastPoint = point }
        guard let last = lastPoint else { return }

        let dx = point.x - last.x
        guard abs(dx) >= 1 else { return }
        let direction = dx > 0 ? 1 : -1

        if direction == lastDirection || lastDirection == 0 {
            strokeTravel += abs(dx)
        } else {
            if strokeTravel >= sensitivity.minStroke { reversals.append(now) }
            strokeTravel = abs(dx)
        }
        lastDirection = direction

        reversals.removeAll { now - $0 > window }
        if reversals.count >= sensitivity.reversalsNeeded, now >= cooldownUntil {
            reversals.removeAll()
            cooldownUntil = now + cooldown
            if isAllowed() { onShake?() }
        }
    }
}
