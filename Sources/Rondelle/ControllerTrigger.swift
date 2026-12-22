import AppKit
import GameController

/// Drives the ring with a game controller: Menu or Options opens it, either stick points at an app, A opens that app,
/// B goes back and the shoulder buttons turn pages. Needs no permission.
///
/// Everything is reported whether or not the ring is open, so apart from `onOpen` the caller should listen only while
/// it is.
final class ControllerInput {
    var onOpen: (() -> Void)?
    /// Where a stick points, in screen directions (y grows downward), from 0 to 1 in length. `.zero` once when it is let go.
    var onMove: ((CGVector) -> Void)?
    var onConfirm: (() -> Void)?
    var onBack: (() -> Void)?
    /// -1 for the left shoulder button, 1 for the right one.
    var onPage: ((Int) -> Void)?
    /// A controller was connected or disconnected; see `controllerNames`.
    var onStateChange: (() -> Void)?
    /// Asked before `onOpen`; when false the button is left to the game in front.
    var isAllowed: () -> Bool = { true }

    /// The controllers in use. Empty while stopped.
    var controllerNames: [String] { controllers.map { $0.vendorName ?? Loc.t("Controller", "手柄") } }

    private var controllers: [GCController] = []
    private var sticks: [ObjectIdentifier: StickDirection] = [:]
    private var observers: [NSObjectProtocol] = []

    deinit { stop() }

    func start() {
        guard observers.isEmpty else { return }
        // Rondelle is never the app in front, so without this it would hear nothing.
        GCController.shouldMonitorBackgroundEvents = true
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] note in
                (note.object as? GCController).map { self?.connect($0) }
            },
            center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] note in
                (note.object as? GCController).map { self?.disconnect($0) }
            },
        ]
        GCController.controllers().forEach(connect)
    }

    func stop() {
        guard !observers.isEmpty else { return }
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        controllers.forEach { listen(to: $0, false) }
        controllers = []
        sticks = [:]
        GCController.shouldMonitorBackgroundEvents = false
    }

    func connect(_ controller: GCController) {
        // Remotes and the like lack the sticks and buttons this needs.
        guard controller.extendedGamepad != nil, !controllers.contains(controller) else { return }
        controllers.append(controller)
        listen(to: controller, true)
        onStateChange?()
    }

    func disconnect(_ controller: GCController) {
        guard let index = controllers.firstIndex(of: controller) else { return }
        controllers.remove(at: index)
        listen(to: controller, false)
        // It may have gone with a stick pushed.
        if sticks.removeValue(forKey: ObjectIdentifier(controller))?.isPushed == true { onMove?(.zero) }
        onStateChange?()
    }

    /// The handlers run on the main queue, which is every controller's default.
    private func listen(to controller: GCController, _ listens: Bool) {
        guard let pad = controller.extendedGamepad else { return }
        func set(_ button: GCControllerButtonInput?, _ action: @escaping (ControllerInput) -> Void) {
            button?.pressedChangedHandler = !listens ? nil : { [weak self] _, _, isPressed in
                if let self, isPressed { action(self) }
            }
        }
        let open: (ControllerInput) -> Void = { if $0.isAllowed() { $0.onOpen?() } }
        set(pad.buttonMenu, open)
        set(pad.buttonOptions, open)
        set(pad.buttonA) { $0.onConfirm?() }
        set(pad.buttonB) { $0.onBack?() }
        set(pad.leftShoulder) { $0.onPage?(-1) }
        set(pad.rightShoulder) { $0.onPage?(1) }
        let id = ObjectIdentifier(controller)
        for stick in [pad.leftThumbstick, pad.rightThumbstick] {
            stick.valueChangedHandler = !listens ? nil : { [weak self, weak pad] _, _, _ in
                guard let pad else { return }
                self?.sticksMoved(of: id, left: pad.leftThumbstick, right: pad.rightThumbstick)
            }
        }
    }

    private func sticksMoved(of id: ObjectIdentifier, left: GCControllerDirectionPad, right: GCControllerDirectionPad) {
        func vector(_ stick: GCControllerDirectionPad) -> CGVector { CGVector(dx: CGFloat(stick.xAxis.value), dy: CGFloat(stick.yAxis.value)) }
        if let direction = sticks[id, default: StickDirection()].update(left: vector(left), right: vector(right)) { onMove?(direction) }
    }
}

/// Turns the two sticks into one direction.
struct StickDirection {
    /// How far a stick has to be pushed (0 to 1) to count: more than worn sticks drift, or swing back when let go.
    static let deadZone: CGFloat = 0.4
    /// Once pushed, a stick counts until it is nearly back, so that it doesn't flicker at the edge.
    static let release: CGFloat = 0.3

    private(set) var isPushed = false

    /// Takes both sticks as the controller reports them (y grows upward); the one pushed further counts.
    /// Returns the direction on screen (y grows downward), `.zero` when let go, or nil when there is nothing new.
    mutating func update(left: CGVector, right: CGVector) -> CGVector? {
        func length(_ vector: CGVector) -> CGFloat { hypot(vector.dx, vector.dy) }
        let stick = length(right) > length(left) ? right : left
        guard length(stick) >= (isPushed ? Self.release : Self.deadZone) else {
            defer { isPushed = false }
            return isPushed ? .zero : nil
        }
        isPushed = true
        // Some sticks reach past 1 diagonally.
        let scale = 1 / max(length(stick), 1)
        return CGVector(dx: stick.dx * scale, dy: -stick.dy * scale)
    }
}
