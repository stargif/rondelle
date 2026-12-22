import AppKit

/// Taps from the trackpad. Macs without a Force Touch trackpad, and mice, simply ignore them.
///
/// The public NSHapticFeedbackManager can't be felt here: Rondelle stays in the background so as not to take focus
/// from the current app. So this drives the trackpad's actuator directly, through the same undocumented functions
/// as HapticKey, and falls back to the public API if a future macOS drops them.
enum Haptics {
    enum Level: String, CaseIterable {
        case off, light, medium, strong

        /// The actuator's own numbers for its built-in taps.
        fileprivate var actuation: Int32? {
            switch self {
            case .off: return nil
            case .light: return 3
            case .medium: return 4
            case .strong: return 6
            }
        }
    }

    /// Each tap takes the driver a few milliseconds, so not on the main thread.
    private static let queue = DispatchQueue(label: "rondelle.haptics", qos: .userInteractive)

    /// `level` defaults to the user's setting.
    static func tap(_ level: Level = Settings.shared.hapticLevel) {
        guard let actuation = level.actuation else { return }
        queue.async {
            if let trackpad = Trackpad.shared {
                trackpad.actuate(actuation)
            } else {
                DispatchQueue.main.async { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
            }
        }
    }
}

/// The haptic actuators of the connected trackpads. Only used from the haptics queue.
private final class Trackpad {
    static let shared = Trackpad()

    typealias CopyDevices = @convention(c) () -> Unmanaged<CFArray>?
    typealias GetDeviceID = @convention(c) (CFTypeRef, UnsafeMutablePointer<UInt64>) -> Int32
    typealias CreateActuator = @convention(c) (UInt64) -> Unmanaged<CFTypeRef>?
    typealias OpenOrClose = @convention(c) (CFTypeRef) -> Int32
    typealias Actuate = @convention(c) (CFTypeRef, Int32, UInt32, Float, Float) -> Int32

    private let copyDevices: CopyDevices
    private let getDeviceID: GetDeviceID
    private let createActuator: CreateActuator
    private let open: OpenOrClose
    private let close: OpenOrClose
    private let perform: Actuate
    private var actuators: [CFTypeRef] = []
    private var lastSearch: TimeInterval = -.infinity

    private init?() {
        let library = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_LAZY)
        func find<T>(_ name: String, as type: T.Type) -> T? {
            dlsym(library, name).map { unsafeBitCast($0, to: type) }
        }
        guard library != nil,
              let copyDevices = find("MTDeviceCreateList", as: CopyDevices.self),
              let getDeviceID = find("MTDeviceGetDeviceID", as: GetDeviceID.self),
              let createActuator = find("MTActuatorCreateFromDeviceID", as: CreateActuator.self),
              let open = find("MTActuatorOpen", as: OpenOrClose.self),
              let close = find("MTActuatorClose", as: OpenOrClose.self),
              let perform = find("MTActuatorActuate", as: Actuate.self)
        else {
            NSLog("Rondelle: direct trackpad haptics unavailable on this version of macOS")
            return nil
        }
        self.copyDevices = copyDevices
        self.getDeviceID = getDeviceID
        self.createActuator = createActuator
        self.open = open
        self.close = close
        self.perform = perform
    }

    func actuate(_ actuation: Int32) {
        // Actuators go stale after sleep or when a Magic Trackpad disconnects: look for them again, once.
        if !tryActuating(actuation), findActuators() { _ = tryActuating(actuation) }
    }

    /// True if at least one trackpad took the tap and none failed.
    private func tryActuating(_ actuation: Int32) -> Bool {
        let results = actuators.map { perform($0, actuation, 0, 0, 2) }
        debugLog("haptic \(actuation): \(results)")
        return !results.isEmpty && results.allSatisfy { $0 == 0 }
    }

    private func findActuators() -> Bool {
        // With no haptic trackpad around, don't search on every tap.
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastSearch > 2 else { return false }
        lastSearch = now

        actuators.forEach { _ = close($0) }
        actuators = (copyDevices()?.takeRetainedValue() as? [CFTypeRef] ?? []).compactMap { device in
            var id: UInt64 = 0
            guard getDeviceID(device, &id) == 0, let actuator = createActuator(id)?.takeRetainedValue(), open(actuator) == 0 else { return nil }
            return actuator
        }
        return !actuators.isEmpty
    }
}
