import AppKit
import ApplicationServices

/// A saved arrangement of windows. It knows apps and places, not documents: no window titles are kept.
struct WindowLayout: Codable, Hashable, Identifiable {
    struct Entry: Codable, Hashable {
        /// Bundle id.
        var app: String
        /// Fractions of the display's visible frame, measured from its top left corner.
        var frame: CGRect
        /// Counted as in `NSScreen.screens`: 0 is the primary display.
        var display: Int
        /// 0 is the window in front.
        var order: Int

        /// Where the window goes on the displays there are now. A display that is gone is replaced by the
        /// primary one, and a window always ends up entirely on screen.
        func place(on visibleFrames: [CGRect]) -> (frame: CGRect, screen: CGRect)? {
            guard let screen = visibleFrames.indices.contains(display) ? visibleFrames[display] : visibleFrames.first else { return nil }
            return (WindowSnap.inside(WindowSnap.rect(of: frame, in: screen), screen), screen)
        }
    }

    var id = UUID()
    var name: String
    var entries: [Entry] = []
}

/// The user's saved arrangements, kept in the app's preferences.
final class WindowLayoutStore {
    static let shared = WindowLayoutStore()
    static let changed = Notification.Name("RondelleWindowLayoutsChanged")

    private let defaults: UserDefaults
    private(set) var layouts: [WindowLayout]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        layouts = Self.read(defaults)
    }

    func layout(_ id: UUID) -> WindowLayout? { layouts.first { $0.id == id } }

    func save(_ layouts: [WindowLayout]) {
        guard layouts != self.layouts else { return }
        self.layouts = layouts
        defaults.set(try? JSONEncoder().encode(layouts), forKey: "windowLayouts")
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    func update(_ layout: WindowLayout) {
        var layouts = layouts
        if let i = layouts.firstIndex(where: { $0.id == layout.id }) { layouts[i] = layout } else { layouts.append(layout) }
        save(layouts)
    }

    func remove(_ id: UUID) { save(layouts.filter { $0.id != id }) }

    /// After the preferences were replaced from outside, by an import or a sync.
    func reload() {
        layouts = Self.read(defaults)
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    private static func read(_ defaults: UserDefaults) -> [WindowLayout] {
        defaults.data(forKey: "windowLayouts").flatMap { try? JSONDecoder().decode([WindowLayout].self, from: $0) } ?? []
    }
}

/// Saves where the windows are, and puts them back there. Both need the Accessibility permission.
enum WindowLayouts {
    /// A window of some app, as found now.
    struct Window {
        let element: AXUIElement
        let frame: CGRect
    }

    // MARK: - Capturing

    /// The windows on the desktops showing now. Minimized and full-screen windows, dialogs, panels and Rondelle's
    /// own windows are left out. No entries without the permission. Call on the main thread.
    static func capture(name: String) -> WindowLayout {
        layout(name: name, windows: windowsOnScreen(), visibleFrames: WindowSnap.visibleFrames())
    }

    /// `windows` from front to back.
    static func layout(name: String, windows: [(app: String, frame: CGRect)], visibleFrames: [CGRect]) -> WindowLayout {
        WindowLayout(name: name, entries: windows.enumerated().compactMap { order, window in
            guard let display = WindowSnap.displayIndex(of: window.frame, in: visibleFrames) else { return nil }
            return .init(app: window.app, frame: WindowSnap.fractions(of: window.frame, in: visibleFrames[display]), display: display, order: order)
        })
    }

    /// Only the window server knows the order across apps, and only Accessibility which windows are ordinary ones.
    /// The two are matched by their frames: should two windows of an app share one, either will do.
    private static func windowsOnScreen() -> [(app: String, frame: CGRect)] {
        guard AXIsProcessTrusted() else { return [] }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var standard: [pid_t: (app: String, frames: [CGRect])] = [:]
        var result: [(app: String, frame: CGRect)] = []
        for info in list where info[kCGWindowLayer as String] as? Int == 0 {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds)
            else { continue }
            if standard[pid] == nil {
                let app = NSRunningApplication(processIdentifier: pid)
                let isOrdinary = app?.activationPolicy == .regular
                standard[pid] = (app?.bundleIdentifier ?? "", isOrdinary && app?.bundleIdentifier != nil ? standardWindows(pid: pid).shown.map(\.frame) : [])
            }
            guard let app = standard[pid]?.app, let match = standard[pid]?.frames.firstIndex(where: { WindowSnap.isClose($0, frame) }) else { continue }
            standard[pid]?.frames.remove(at: match)
            result.append((app, frame))
        }
        return result
    }

    /// The app's ordinary windows on the desktops showing now, front to back. Not the full-screen ones.
    private static func standardWindows(pid: pid_t) -> (shown: [Window], minimized: [Window]) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var shown: [Window] = [], minimized: [Window] = []
        for element in app.value(kAXWindowsAttribute) as? [AXUIElement] ?? [] {
            AXUIElementSetMessagingTimeout(element, 0.3)
            guard element.value(kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
                  !WindowSnap.isFullScreen(element), let frame = WindowSnap.frame(of: element)
            else { continue }
            if element.value(kAXMinimizedAttribute) as? Bool == true {
                minimized.append(Window(element: element, frame: frame))
            } else {
                shown.append(Window(element: element, frame: frame))
            }
        }
        return (shown, minimized)
    }

    // MARK: - Restoring

    /// What restoring does to the Mac, apart from deciding what to do. Replaced in tests.
    struct System {
        /// Asked on the main thread; everything else is called off it.
        var visibleFrames: () -> [CGRect]
        var isRunning: (_ app: String) -> Bool
        /// Starts the app, or asks a running one without windows for a new one. False if it isn't installed.
        var open: (_ app: String) -> Bool
        /// The app's windows, those in front first.
        var windows: (_ app: String) -> [Window]
        var move: (AXUIElement, _ target: CGRect, _ screen: CGRect) -> Bool
        var raise: (AXUIElement) -> Void
        var frontApp: () -> String?
        var bringForward: (_ app: String) -> Void
        var now: () -> TimeInterval
        var sleep: (TimeInterval) -> Void
    }

    /// How long to wait for the windows of an app that had to be started.
    static let launchLimit: TimeInterval = 15
    /// How long to wait for a new window of an app that was running without one.
    static let windowLimit: TimeInterval = 4
    /// Once a started app shows a window, how long to give it to show the rest.
    static let settleTime: TimeInterval = 2

    /// The restore under way. Used only on the main thread.
    private static var current: AppWindows.Lookup?

    /// Puts the windows back, starting apps that aren't running. Windows that aren't part of the layout are left
    /// alone, and nothing is ever closed. Reports on the main thread, with the entries no window was found for.
    ///
    /// Call on the main thread; the work happens off it. Restoring another layout meanwhile ends this one.
    static func restore(_ layout: WindowLayout, completion: @escaping (_ missing: [WindowLayout.Entry]) -> Void = { _ in }) {
        guard AXIsProcessTrusted() else {
            DispatchQueue.main.async { completion(layout.entries) }
            return
        }
        restore(layout, system: .live, completion: completion)
    }

    static func restore(_ layout: WindowLayout, system: System, completion: @escaping (_ missing: [WindowLayout.Entry]) -> Void) {
        current?.cancel()
        let job = AppWindows.Lookup()
        current = job
        let visibleFrames = system.visibleFrames()
        DispatchQueue.global(qos: .userInitiated).async {
            let missing = run(layout, on: visibleFrames, system: system, job: job)
            // Given up for another layout, so what is missing doesn't matter.
            DispatchQueue.main.async { if !job.isCancelled { completion(missing) } }
        }
    }

    /// Apps whose windows are there are done at once; the others are looked at again until theirs are.
    private static func run(_ layout: WindowLayout, on visibleFrames: [CGRect], system: System, job: AppWindows.Lookup) -> [WindowLayout.Entry] {
        struct Waiting {
            let app: String
            let entries: [WindowLayout.Entry]
            /// Had to be started, or asked for a window.
            let isNew: Bool
            let deadline: TimeInterval
            var firstSeen: TimeInterval?
        }
        var missing: [WindowLayout.Entry] = []
        var placed: [(order: Int, app: String, element: AXUIElement)] = []
        let frontBefore = system.frontApp()

        var waiting: [Waiting] = []
        for (app, entries) in Dictionary(grouping: layout.entries, by: \.app).sorted(by: { $0.key < $1.key }) {
            let isRunning = system.isRunning(app)
            let isNew = !isRunning || system.windows(app).isEmpty
            if isNew, !system.open(app) {
                missing += entries
                continue
            }
            waiting.append(Waiting(app: app, entries: entries.sorted { $0.order < $1.order }, isNew: isNew,
                                   deadline: system.now() + (isRunning ? windowLimit : launchLimit)))
        }

        /// The app of the front window comes forward, with the others behind it in their old order.
        func arrange() {
            let placed = placed.sorted { $0.order < $1.order }
            guard let front = placed.first else { return }
            for window in placed.reversed() { system.raise(window.element) }
            system.bringForward(front.app)
        }

        var isFirstRound = true, someCameLate = false
        while !waiting.isEmpty, !job.isCancelled {
            var still: [Waiting] = []
            for var item in waiting {
                guard !job.isCancelled else { still.append(item); continue }
                let windows = system.windows(item.app), now = system.now()
                if !windows.isEmpty, item.firstSeen == nil { item.firstSeen = now }
                let shownFor = item.firstSeen.map { now - $0 } ?? 0
                // An app that is still starting puts its windows where it remembers them, so let it finish first.
                let isReady = item.isNew ? shownFor >= (windows.count >= item.entries.count ? 0.4 : settleTime) : true
                guard isReady || now >= item.deadline else { still.append(item); continue }

                let places = item.entries.map { $0.place(on: visibleFrames) }
                let choice = pair(windows.map(\.frame), with: places.map { $0?.frame ?? .null })
                for (n, entry) in item.entries.enumerated() {
                    guard let index = choice[n], let place = places[n], system.move(windows[index].element, place.frame, place.screen) else {
                        missing.append(entry)
                        continue
                    }
                    placed.append((entry.order, item.app, windows[index].element))
                    if !isFirstRound { someCameLate = true }
                }
            }
            waiting = still
            if isFirstRound, !job.isCancelled { arrange() }
            isFirstRound = false
            if !waiting.isEmpty { system.sleep(0.2) }
        }
        // Arrange the latecomers too, unless the user has gone on to something else in the meantime.
        if someCameLate, !job.isCancelled, let front = system.frontApp(),
           front == frontBefore || placed.contains(where: { $0.app == front }) {
            arrange()
        }
        missing += waiting.flatMap(\.entries)
        debugLog("layout: \(placed.count) windows placed, \(missing.count) missing")
        return missing.sorted { $0.order < $1.order }
    }

    /// Which window takes which place. One that is there already stays, so that restoring twice doesn't swap two
    /// windows of an app; the others follow in order.
    static func pair(_ windows: [CGRect], with places: [CGRect]) -> [Int?] {
        var free = Array(windows.indices)
        var result = places.map { place -> Int? in
            guard let i = free.firstIndex(where: { WindowSnap.isClose(windows[$0], place) }) else { return nil }
            return free.remove(at: i)
        }
        for i in result.indices where result[i] == nil && !free.isEmpty { result[i] = free.removeFirst() }
        return result
    }
}

extension WindowLayouts.System {
    static let live = WindowLayouts.System(
        visibleFrames: WindowSnap.visibleFrames,
        isRunning: { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty },
        open: { app in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) else { return false }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            configuration.addsToRecentItems = false
            NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            return true
        },
        windows: { app in
            let found = NSRunningApplication.runningApplications(withBundleIdentifier: app).map { WindowLayouts.standardWindows(pid: $0.processIdentifier) }
            return found.flatMap(\.shown) + found.flatMap(\.minimized)
        },
        move: { window, target, screen in
            var pid: pid_t = 0
            AXUIElementGetPid(window, &pid)
            if let app = NSRunningApplication(processIdentifier: pid), app.isHidden { app.unhide() }
            if window.value(kAXMinimizedAttribute) as? Bool == true {
                AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
            return WindowSnap.move(window, to: target, on: screen)
        },
        raise: { AXUIElementPerformAction($0, kAXRaiseAction as CFString) },
        frontApp: { NSWorkspace.shared.frontmostApplication?.bundleIdentifier },
        bringForward: { app in
            guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: app).first?.processIdentifier else { return }
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        },
        now: { ProcessInfo.processInfo.systemUptime },
        sleep: { Thread.sleep(forTimeInterval: $0) }
    )
}

private extension AXUIElement {
    func value(_ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success ? value : nil
    }
}
