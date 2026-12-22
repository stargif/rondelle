import AppKit
import IOKit

/// Opens the ring with a tap of three (or four) fingers on the trackpad.
///
/// macOS offers no public way to see such a tap from the background, so this reads the trackpad's contacts through the
/// undocumented MultitouchSupport functions. If a future macOS drops or changes them it turns itself off.
/// Needs no permission. macOS has its own three-finger tap, "Look up", which may be on as well.
final class TrackpadTapTrigger {
    /// Whether this version of macOS lets Rondelle see the trackpad's contacts. True without a trackpad, which may
    /// still be connected.
    static var isAvailable: Bool { Trackpads.shared?.isUsable ?? false }

    var onTap: (() -> Void)?
    /// Asked when a tap is recognised; when false it is ignored.
    var isAllowed: () -> Bool = { true }

    deinit { stop() }

    /// `fingers` is 3 or 4. False if unavailable.
    @discardableResult
    func start(fingers: Int = 3) -> Bool {
        guard Self.isAvailable, let trackpads = Trackpads.shared else { return false }
        trackpads.start(fingers: fingers, for: self)
        return true
    }

    func stop() { Trackpads.shared?.stop(for: self) }

    fileprivate func tapped() {
        if isAllowed() { onTap?() }
    }
}

/// Recognises a tap by a number of fingers on one trackpad, from the contacts in each frame it reports.
struct FingerTap {
    /// From the first finger to the last.
    static let landing: TimeInterval = 0.12
    /// From the first finger down to all of them up.
    static let duration: TimeInterval = 0.25
    /// How far (millimetres) a finger may slide. Swipes go much further; a finger flattening on touch, less.
    static let travel: CGFloat = 4

    struct Contact {
        let id: Int32
        /// In millimetres.
        let position: CGPoint
    }

    let fingers: Int

    private var startedAt: TimeInterval?
    /// Where the fingers were when the last one came down. Empty before that.
    private var landed: [Contact] = []
    private var isLifting = false
    /// Turned out to be something else. Nothing more until all fingers are up.
    private var isSpoiled = false

    init(fingers: Int) { self.fingers = fingers }

    /// Takes the number of fingers touching now, and returns true when the last one leaves after a tap. `contacts` is
    /// asked only when the number is right, so ordinary pointing and scrolling cost next to nothing.
    mutating func frame(touching count: Int, at now: TimeInterval, contacts: () -> [Contact]) -> Bool {
        guard count > 0 else {
            defer { if startedAt != nil { self = FingerTap(fingers: fingers) } }
            guard let startedAt, !landed.isEmpty, !isSpoiled else { return false }
            return now - startedAt <= Self.duration
        }
        let startedAt = startedAt ?? now
        self.startedAt = startedAt
        guard !isSpoiled else { return false }
        if count > fingers || now - startedAt > Self.duration {
            isSpoiled = true
        } else if count < fingers {
            isLifting = !landed.isEmpty
        } else if landed.isEmpty {
            landed = contacts()
            isSpoiled = now - startedAt > Self.landing || landed.isEmpty
        } else {
            // A finger came back, or was swapped for another, or slid.
            isSpoiled = isLifting || !contacts().allSatisfy { contact in
                landed.contains { $0.id == contact.id && hypot($0.position.x - contact.position.x, $0.position.y - contact.position.y) <= Self.travel }
            }
        }
        return false
    }
}

/// One finger's entry in a frame from MultitouchSupport: 96 bytes, of which these are used.
enum ContactRecord {
    static let size = 96
    private static let id = 16, state = 20, x = 32, y = 36

    /// Whether the finger rests on the surface, rather than hovering just above it or leaving. nil if this can't be a
    /// contact, so the layout must have changed.
    static func isTouching(_ record: UnsafeRawPointer) -> Bool? {
        let state = record.loadUnaligned(fromByteOffset: state, as: Int32.self)
        return (0...7).contains(state) ? state == 3 || state == 4 : nil
    }

    static func contact(_ record: UnsafeRawPointer, surface: CGSize) -> FingerTap.Contact {
        // Positions run from 0 to 1 across the trackpad.
        FingerTap.Contact(id: record.loadUnaligned(fromByteOffset: id, as: Int32.self),
                          position: CGPoint(x: CGFloat(record.loadUnaligned(fromByteOffset: x, as: Float.self)) * surface.width,
                                            y: CGFloat(record.loadUnaligned(fromByteOffset: y, as: Float.self)) * surface.height))
    }
}

/// The connected trackpads. Lives as long as Rondelle, so that a contact frame, which arrives on a thread of
/// MultitouchSupport's own, never finds it gone.
private final class Trackpads {
    static let shared = Trackpads()

    typealias FrameCallback = @convention(c) (UnsafeMutableRawPointer?, UnsafeRawPointer?, Int32, Double, Int32) -> Int32
    typealias CopyDevices = @convention(c) () -> Unmanaged<CFArray>?
    typealias SetCallback = @convention(c) (CFTypeRef, FrameCallback) -> Void
    typealias StartDevice = @convention(c) (CFTypeRef, Int32) -> Int32
    typealias StopDevice = @convention(c) (CFTypeRef) -> Int32
    typealias IsRunning = @convention(c) (CFTypeRef) -> Bool
    typealias GetSurface = @convention(c) (CFTypeRef, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32

    private struct Pad {
        var tap: FingerTap
        let surface: CGSize
    }

    private let copyDevices: CopyDevices
    private let addCallback: SetCallback
    private let removeCallback: SetCallback
    private let startDevice: StartDevice
    private let stopDevice: StopDevice
    private let isRunning: IsRunning
    private let getSurface: GetSurface

    // Main thread only.
    private weak var trigger: TrackpadTapTrigger?
    private var fingers = 3
    private var devices: [CFTypeRef] = []
    private var restart: DispatchWorkItem?
    private var wakeObserver: NSObjectProtocol?
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []

    /// Guards what the contact frames use.
    private let lock = NSLock()
    /// By the device's address, which is only compared, never followed.
    private var pads: [UnsafeMutableRawPointer: Pad] = [:]
    private var hasUnknownLayout = false

    var isUsable: Bool { lock.lock(); defer { lock.unlock() }; return !hasUnknownLayout }

    private init?() {
        let library = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_LAZY)
        func find<T>(_ name: String, as type: T.Type) -> T? {
            dlsym(library, name).map { unsafeBitCast($0, to: type) }
        }
        guard library != nil,
              let copyDevices = find("MTDeviceCreateList", as: CopyDevices.self),
              let addCallback = find("MTRegisterContactFrameCallback", as: SetCallback.self),
              let removeCallback = find("MTUnregisterContactFrameCallback", as: SetCallback.self),
              let startDevice = find("MTDeviceStart", as: StartDevice.self),
              let stopDevice = find("MTDeviceStop", as: StopDevice.self),
              let isRunning = find("MTDeviceIsRunning", as: IsRunning.self),
              let getSurface = find("MTDeviceGetSensorSurfaceDimensions", as: GetSurface.self)
        else {
            NSLog("Rondelle: trackpad taps unavailable on this version of macOS")
            return nil
        }
        self.copyDevices = copyDevices
        self.addCallback = addCallback
        self.removeCallback = removeCallback
        self.startDevice = startDevice
        self.stopDevice = stopDevice
        self.isRunning = isRunning
        self.getSurface = getSurface
    }

    func start(fingers: Int, for trigger: TrackpadTapTrigger) {
        // Asked again with every change of any setting.
        if self.trigger === trigger, self.fingers == fingers, !devices.isEmpty { return }
        self.trigger = trigger
        self.fingers = fingers
        connect()
        watchForChanges()
    }

    func stop(for trigger: TrackpadTapTrigger) {
        // A weak reference already reads as nil while the trigger is being deallocated.
        guard self.trigger == nil || self.trigger === trigger else { return }
        self.trigger = nil
        restart?.cancel()
        restart = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        iterators.forEach { IOObjectRelease($0) }
        iterators = []
        if let port { IONotificationPortDestroy(port) }
        port = nil
        disconnect()
    }

    // MARK: - Devices

    private static let frameArrived: FrameCallback = { device, contacts, count, time, _ in
        if let device { Trackpads.shared?.frame(from: device, contacts: contacts, count: Int(count), at: time) }
        return 0
    }

    private func connect() {
        disconnect()
        for device in copyDevices()?.takeRetainedValue() as? [CFTypeRef] ?? [] {
            var width: Int32 = 0, height: Int32 = 0
            // In hundredths of a millimetre. A Magic Mouse is taller than wide, a Touch Bar hardly has any height.
            guard getSurface(device, &width, &height) == 0, width > height, height > 3000 else { continue }
            let address = Unmanaged.passUnretained(device).toOpaque()
            let surface = CGSize(width: CGFloat(width) / 100, height: CGFloat(height) / 100)
            lock.lock()
            pads[address] = Pad(tap: FingerTap(fingers: fingers), surface: surface)
            lock.unlock()
            addCallback(device, Self.frameArrived)
            guard startDevice(device, 0) == 0 else {
                removeCallback(device, Self.frameArrived)
                lock.lock()
                pads[address] = nil
                lock.unlock()
                continue
            }
            devices.append(device)
        }
        debugLog("trackpads: \(devices.count)")
    }

    private func disconnect() {
        // From here on, a frame still under way finds nothing to do.
        lock.lock()
        pads = [:]
        lock.unlock()
        guard !devices.isEmpty else { return }
        for device in devices {
            removeCallback(device, Self.frameArrived)
            if isRunning(device) { _ = stopDevice(device) }
        }
        // MultitouchSupport's thread may still be finishing a frame of theirs, so let go of them a little later.
        let stopped = devices
        devices = []
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { withExtendedLifetime(stopped) {} }
    }

    /// Devices go quiet after sleep, and Magic Trackpads come and go. Finding them all again covers every case.
    private func watchForChanges() {
        guard port == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        self.port = port
        IONotificationPortSetDispatchQueue(port, .main)
        for kind in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            let result = IOServiceAddMatchingNotification(port, kind, IOServiceMatching("AppleMultitouchDevice"), { _, iterator in
                Trackpads.drain(iterator)
                Trackpads.shared?.connectSoon()
            }, nil, &iterator)
            guard result == KERN_SUCCESS else { continue }
            iterators.append(iterator)
            // macOS reports nothing new until those already there have been gone through.
            Self.drain(iterator)
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.connectSoon()
        }
    }

    private static func drain(_ iterator: io_iterator_t) {
        while case let service = IOIteratorNext(iterator), service != 0 { IOObjectRelease(service) }
    }

    /// Changes come in bunches, and a device needs a moment before it can be used.
    private func connectSoon() {
        restart?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.trigger != nil else { return }
            self.connect()
        }
        restart = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    // MARK: - Contacts

    /// Runs about a hundred times a second while a finger is on the trackpad, on MultitouchSupport's thread.
    private func frame(from device: UnsafeMutableRawPointer, contacts: UnsafeRawPointer?, count: Int, at time: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        guard let surface = pads[device]?.surface else { return }
        var touching = 0
        if let contacts {
            for index in 0..<count {
                guard let isTouching = ContactRecord.isTouching(contacts + index * ContactRecord.size) else {
                    NSLog("Rondelle: trackpad taps turned off, this version of macOS reports contacts differently")
                    hasUnknownLayout = true
                    pads = [:]
                    return
                }
                if isTouching { touching += 1 }
            }
        }
        let tapped = pads[device]?.tap.frame(touching: touching, at: time) {
            guard let contacts else { return [] }
            return (0..<count).map { contacts + $0 * ContactRecord.size }
                .filter { ContactRecord.isTouching($0) == true }
                .map { ContactRecord.contact($0, surface: surface) }
        }
        if tapped == true { DispatchQueue.main.async { self.trigger?.tapped() } }
    }
}
