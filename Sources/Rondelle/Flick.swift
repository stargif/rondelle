import Foundation

/// Decides what letting go of the shortcut means.
///
/// Tapping the shortcut leaves the ring open, to be clicked. Holding it, moving toward an app and letting go
/// opens that app in one motion; pausing there first lists its windows, to let go on one of them. Moving back to the middle before letting go cancels.
struct FlickTracker {
    /// Shorter presses are taps, even if the mouse happened to be moving.
    static let minimumHold: TimeInterval = 0.25
    /// Pointer travel (points) before a hold counts as a flick: far enough to have left the ring's middle.
    static let minimumTravel: CGFloat = RingLayout.deadZone

    enum Outcome: Equatable {
        case keepOpen
        case open(Int)
        case cancel
    }

    let start: CGPoint
    let startedAt: TimeInterval
    private(set) var hasMoved = false

    init(start: CGPoint, startedAt: TimeInterval) {
        self.start = start
        self.startedAt = startedAt
    }

    mutating func update(pointer: CGPoint) {
        if hypot(pointer.x - start.x, pointer.y - start.y) >= Self.minimumTravel { hasMoved = true }
    }

    /// Whether letting go now would act (open or cancel) rather than leave the ring open.
    func isAiming(at now: TimeInterval) -> Bool {
        hasMoved && now - startedAt >= Self.minimumHold
    }

    /// `selection` is the app the pointer is aimed at when the shortcut is released, if any.
    func outcome(selection: Int?, at now: TimeInterval) -> Outcome {
        guard isAiming(at: now) else { return .keepOpen }
        if let selection { return .open(selection) }
        return .cancel
    }
}
