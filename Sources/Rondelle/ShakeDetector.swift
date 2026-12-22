import AppKit

/// Detects a quick left-right shake of the mouse anywhere on screen, including while dragging a file.
/// Only watches the mouse (no keyboard), so it needs no special permission.
final class ShakeDetector {
    var onShake: (() -> Void)?

    /// Minimum horizontal travel (points) of one stroke for it to count.
    private let minStroke: CGFloat = 60
    /// Direction changes needed inside `window` seconds.
    private let reversalsNeeded = 4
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
            // Only shakes while dragging files count; moving a window or selecting text does not.
            guard isDraggingFiles() else { return }
            handle(NSEvent.mouseLocation)
        default:
            handle(NSEvent.mouseLocation)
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

    private func isDraggingFiles() -> Bool {
        if fileDragConfirmed { return true }
        // The drag pasteboard is filled a moment after the drag starts, so re-check at most every 0.1 s.
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastFileDragCheck >= 0.1 else { return false }
        lastFileDragCheck = now
        let pasteboard = NSPasteboard(name: .drag)
        fileDragConfirmed = pasteboard.changeCount != dragCountAtMouseDown && (pasteboard.types?.contains(.fileURL) ?? false)
        return fileDragConfirmed
    }

    private func reset() {
        lastPoint = nil
        lastDirection = 0
        strokeTravel = 0
        reversals.removeAll()
    }

    private func handle(_ point: NSPoint) {
        let now = ProcessInfo.processInfo.systemUptime
        defer { lastPoint = point }
        guard let last = lastPoint else { return }

        let dx = point.x - last.x
        guard abs(dx) >= 1 else { return }
        let direction = dx > 0 ? 1 : -1

        if direction == lastDirection || lastDirection == 0 {
            strokeTravel += abs(dx)
        } else {
            if strokeTravel >= minStroke { reversals.append(now) }
            strokeTravel = abs(dx)
        }
        lastDirection = direction

        reversals.removeAll { now - $0 > window }
        if reversals.count >= reversalsNeeded, now >= cooldownUntil {
            reversals.removeAll()
            cooldownUntil = now + cooldown
            onShake?()
        }
    }
}
