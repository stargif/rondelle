import AppKit
import ApplicationServices

/// A desktop (Space), numbered the way Mission Control numbers them.
struct Desktop: Equatable {
    let number: Int
    let isFullScreen: Bool
    /// On screen right now, on whichever display it belongs to.
    let isCurrent: Bool

    /// Reads the window server's display list: `[["Current Space": [...], "Spaces": [[...], ...]], ...]`.
    static func parse(_ displays: [[String: Any]]) -> [Int: Desktop] {
        var result: [Int: Desktop] = [:]
        var desktops = 0
        for display in displays {
            let current = (display["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? Int
            for space in display["Spaces"] as? [[String: Any]] ?? [] {
                guard let id = space["ManagedSpaceID"] as? Int else { continue }
                // Type 0 is an ordinary desktop; full-screen apps get a space of their own without a number.
                let isFullScreen = (space["type"] as? Int ?? 0) != 0
                if !isFullScreen { desktops += 1 }
                result[id] = Desktop(number: desktops, isFullScreen: isFullScreen, isCurrent: id == current)
            }
        }
        return result
    }
}

/// One row in the hovered app's window list.
struct WindowEntry: Identifiable {
    enum Place: Equatable {
        case desktop(Desktop)
        case allDesktops
        /// Not on screen now, but which hidden desktop it is on can't be told.
        case elsewhere
        /// Can't be told apart from its siblings.
        case unknown
    }

    let id: Int
    /// Empty when titles can't be read.
    let title: String
    let place: Place
    /// The app's own Window menu item for this window; pressing it is how Rondelle jumps there.
    let menuItem: AXUIElement?

    var isOnScreen: Bool {
        switch place {
        case .desktop(let desktop): return desktop.isCurrent
        case .allDesktops: return true
        case .elsewhere, .unknown: return false
        }
    }
}

/// Finds an app's windows on every desktop and jumps to one.
///
/// Counting them and telling which desktop they are on needs no permission, but does need window server
/// functions that Apple doesn't document (yabai and AltTab use the same ones). They are looked up at run time:
/// if a future macOS drops them, Rondelle shows no counts and otherwise works as before.
///
/// Titles and jumping use the app's own Window menu through Accessibility. Every standard Mac app lists all its
/// windows there, wherever they are, and choosing one makes the app itself switch to that desktop.
enum AppWindows {
    /// A window as the window server knows it.
    struct Known: Equatable {
        let id: CGWindowID
        /// nil: shown on every desktop.
        let desktop: Desktop?
    }

    // MARK: - Counting (no permission needed)

    static func known(pids: [pid_t]) -> [Known] {
        guard let server = WindowServer.shared else { return [] }
        let desktops = server.desktops()
        return pids.flatMap { pid in
            server.windowIDs(pid: pid, spaces: Array(desktops.keys)).compactMap { id -> Known? in
                let spaces = server.spaces(of: id)
                guard let first = spaces.first else { return nil }
                return Known(id: id, desktop: spaces.count == 1 ? desktops[first] : nil)
            }
        }
        .sorted { ($0.sortKey, $0.id) < ($1.sortKey, $1.id) }
    }

    /// Rows for when titles aren't available.
    static func untitledEntries(_ windows: [Known]) -> [WindowEntry] {
        windows.enumerated().map { index, window in
            WindowEntry(id: index, title: "", place: window.place, menuItem: nil)
        }
    }

    // MARK: - Titles and jumping (Accessibility permission)

    static var canJump: Bool { AXIsProcessTrusted() }

    /// Asks for the Accessibility permission.
    static func requestPermission() {
        // macOS's own prompt, which also adds Rondelle to the list in System Settings.
        let granted = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        guard !granted else { return }
        // Once dismissed, that prompt may not come back, so from the second time on open the settings page too.
        if Settings.shared.askedForAccessibility, let page = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(page)
        }
        Settings.shared.askedForAccessibility = true
    }

    private static let lookupQueue = DispatchQueue(label: "rondelle.windows.lookup", qos: .userInitiated)
    /// Separate, so that choosing a window never waits behind a slow app's lookup.
    private static let jumpQueue = DispatchQueue(label: "rondelle.windows.jump", qos: .userInitiated)

    /// A lookup in progress; cancel it when the answer is no longer wanted.
    final class Lookup {
        private let lock = NSLock()
        private var cancelled = false
        func cancel() { lock.lock(); cancelled = true; lock.unlock() }
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    }

    /// What is known about an app's windows. Arrives in two steps, because the count is much quicker to get.
    enum Update {
        case count(Int)
        /// Rows to choose from; `canJump` is false when the Accessibility permission is missing.
        case entries([WindowEntry], canJump: Bool)
    }

    /// Looks up the windows in the background and reports on the main queue.
    static func load(pids: [pid_t], report: @escaping (Update) -> Void) -> Lookup {
        let lookup = Lookup()
        func send(_ update: Update) {
            DispatchQueue.main.async { if !lookup.isCancelled { report(update) } }
        }
        lookupQueue.async {
            guard !lookup.isCancelled else { return }
            let known = known(pids: pids)
            send(.count(known.count))
            guard !lookup.isCancelled else { return }
            if canJump {
                send(.entries(menuEntries(pids: pids, known: known), canJump: true))
            } else {
                send(.entries(untitledEntries(known), canJump: false))
            }
        }
        return lookup
    }

    /// Reads the app's Window menu. Empty for the few apps that don't list their windows there.
    private static func menuEntries(pids: [pid_t], known: [Known]) -> [WindowEntry] {
        // A hung app must not hold things up for the default six seconds per question.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.3)
        var menuItems: [(title: String, item: AXUIElement)] = []
        var visible: [(title: String, id: CGWindowID)] = []
        for pid in pids {
            let app = AXUIElementCreateApplication(pid)
            menuItems += windowMenuItems(of: app)
            // The windows Accessibility lists are the ones on the desktops showing now.
            for window in app.elements(kAXWindowsAttribute) {
                if let id = WindowServer.shared?.windowID(of: window) { visible.append((window.string(kAXTitleAttribute), id)) }
            }
        }
        let places = matchPlaces(menuTitles: menuItems.map(\.title), visible: visible, known: known)
        return zip(menuItems, places).enumerated().map { index, pair in
            WindowEntry(id: index, title: pair.0.title, place: pair.1, menuItem: pair.0.item)
        }
    }

    /// Brings the entry's window forward, switching desktops if needed.
    static func jump(to entry: WindowEntry) {
        guard let item = entry.menuItem else { return }
        jumpQueue.async {
            var pid: pid_t = 0
            AXUIElementGetPid(item, &pid)
            // Pick the window first, then bring the app forward: the other way round, macOS may first
            // switch to a desktop with some other window of the same app.
            let picked = AXUIElementPerformAction(item, kAXPressAction as CFString)
            let raised = AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            debugLog("jump: window \(entry.id + 1), pick=\(picked.rawValue) raise=\(raised.rawValue)")
        }
    }

    /// The items AppKit adds to an app's Window menu, one per window. They are recognised by the action they
    /// send, which is the same in every language.
    private static func windowMenuItems(of app: AXUIElement) -> [(title: String, item: AXUIElement)] {
        guard let bar = app.element(kAXMenuBarAttribute) else { return [] }
        // The Window menu comes near the end, so look from there.
        for menu in bar.elements(kAXChildrenAttribute).reversed() {
            let items = (menu.elements(kAXChildrenAttribute).first?.elements(kAXChildrenAttribute) ?? [])
                .filter { $0.string(kAXIdentifierAttribute) == "makeKeyAndOrderFront:" }
            if !items.isEmpty { return items.map { ($0.string(kAXTitleAttribute), $0) } }
        }
        return []
    }

    /// Whether a window's title is the menu's title plus the app's name, as in "Title - Google Chrome". Chrome also
    /// dresses up the menu's title while a tab plays sound: “Title”🔊.
    private static func sameTitle(window: String, menu: String) -> Bool {
        let core = menu.trimmingCharacters(in: .alphanumerics.inverted)
        let window = window.drop { !$0.isLetter && !$0.isNumber }
        guard !core.isEmpty, window.hasPrefix(core) else { return false }
        // Punctuation at the end of the title itself was trimmed from the menu's version above.
        let rest = window.dropFirst(core.count).drop { !$0.isLetter && !$0.isNumber && !$0.isWhitespace }
        return rest.isEmpty || [" - ", " – ", " — "].contains { rest.hasPrefix($0) }
    }

    /// Works out which desktop each menu entry's window is on, or `.unknown` when that would be a guess.
    ///
    /// Menu entries carry a title but no window number; windows on hidden desktops have a number but no title.
    /// Windows on the desktops showing now have both, so match those by title, and place the rest by elimination.
    static func matchPlaces(menuTitles: [String], visible: [(title: String, id: CGWindowID)], known: [Known]) -> [WindowEntry.Place] {
        var remaining = known
        var unmatched = visible.filter { window in known.contains { $0.id == window.id } }
        var places = [WindowEntry.Place?](repeating: nil, count: menuTitles.count)

        // Exact titles first; then titles the app has dressed up.
        for matches in [{ $0 == $1 }, sameTitle] as [(String, String) -> Bool] {
            let titles = Set(menuTitles.indices.filter { places[$0] == nil }.map { menuTitles[$0] })
            // A window that could belong to several titles proves nothing about any of them.
            let clear = unmatched.filter { window in titles.filter { matches(window.title, $0) }.count == 1 }
            for title in titles {
                let entries = menuTitles.indices.filter { places[$0] == nil && menuTitles[$0] == title }
                let ids = Set(clear.filter { matches($0.title, title) }.map(\.id))
                // More entries than visible windows with this title: no telling which entry is the visible one.
                guard !ids.isEmpty, entries.count == ids.count else { continue }
                let found = remaining.filter { ids.contains($0.id) }.map(\.place)
                for entry in entries {
                    // Same title, different desktops: the entries can't be told apart.
                    places[entry] = found.allSatisfy { $0 == found[0] } ? found[0] : .unknown
                }
                unmatched.removeAll { ids.contains($0.id) }
                remaining.removeAll { ids.contains($0.id) }
            }
        }

        // The rest is certain only when as many windows as entries are left, all in one place.
        let open = places.indices.filter { places[$0] == nil }
        if let first = remaining.first?.place, open.count == remaining.count {
            if remaining.allSatisfy({ $0.place == first }) {
                for i in open { places[i] = first }
            } else if remaining.allSatisfy({ $0.desktop?.isCurrent == false }) {
                for i in open { places[i] = .elsewhere }
            }
        }
        return places.map { $0 ?? .unknown }
    }
}

extension AppWindows.Known {
    var place: WindowEntry.Place { desktop.map { .desktop($0) } ?? .allDesktops }
    /// Mission Control order, full-screen spaces right after the desktop before them.
    fileprivate var sortKey: Int { desktop.map { $0.number * 2 + ($0.isFullScreen ? 1 : 0) } ?? 0 }
}

private extension AXUIElement {
    func value(_ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success ? value : nil
    }

    func string(_ attribute: String) -> String { value(attribute) as? String ?? "" }

    func elements(_ attribute: String) -> [AXUIElement] { value(attribute) as? [AXUIElement] ?? [] }

    func element(_ attribute: String) -> AXUIElement? {
        guard let value = value(attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
}

/// The undocumented window server functions Rondelle reads from. nil if this macOS lacks any of them.
private final class WindowServer {
    static let shared = WindowServer()

    typealias Connection = @convention(c) () -> Int32
    typealias CopyDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
    typealias ConnectionForPSN = @convention(c) (Int32, UnsafePointer<ProcessSerialNumber>, UnsafeMutablePointer<Int32>) -> Int32
    typealias CopyWindows = @convention(c) (Int32, UInt32, CFArray, UInt32, UnsafeMutablePointer<UInt64>, UnsafeMutablePointer<UInt64>) -> Unmanaged<CFArray>?
    typealias CopySpacesForWindows = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    typealias Query = @convention(c) (Int32, CFArray, Int32) -> Unmanaged<CFTypeRef>?
    typealias QueryResult = @convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?
    typealias Advance = @convention(c) (CFTypeRef) -> Bool
    typealias GetNumber = @convention(c) (CFTypeRef) -> UInt32
    typealias PSNForPID = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    typealias GetWindowID = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    private let connection: Int32
    private let copyDisplaySpaces: CopyDisplaySpaces
    private let connectionForPSN: ConnectionForPSN
    private let copyWindows: CopyWindows
    private let copySpacesForWindows: CopySpacesForWindows
    private let query: Query
    private let queryResult: QueryResult
    private let advance: Advance
    private let itemWindowID: GetNumber
    private let itemParentID: GetNumber
    private let psnForPID: PSNForPID
    private let getWindowID: GetWindowID

    private init?() {
        let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        let everywhere = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        func find<T>(_ name: String, in library: UnsafeMutableRawPointer?, as type: T.Type) -> T? {
            dlsym(library, name).map { unsafeBitCast($0, to: type) }
        }
        guard skyLight != nil,
              let mainConnection = find("SLSMainConnectionID", in: skyLight, as: Connection.self),
              let copyDisplaySpaces = find("SLSCopyManagedDisplaySpaces", in: skyLight, as: CopyDisplaySpaces.self),
              let connectionForPSN = find("SLSGetConnectionIDForPSN", in: skyLight, as: ConnectionForPSN.self),
              let copyWindows = find("SLSCopyWindowsWithOptionsAndTags", in: skyLight, as: CopyWindows.self),
              let copySpacesForWindows = find("SLSCopySpacesForWindows", in: skyLight, as: CopySpacesForWindows.self),
              let query = find("SLSWindowQueryWindows", in: skyLight, as: Query.self),
              let queryResult = find("SLSWindowQueryResultCopyWindows", in: skyLight, as: QueryResult.self),
              let advance = find("SLSWindowIteratorAdvance", in: skyLight, as: Advance.self),
              let itemWindowID = find("SLSWindowIteratorGetWindowID", in: skyLight, as: GetNumber.self),
              let itemParentID = find("SLSWindowIteratorGetParentID", in: skyLight, as: GetNumber.self),
              let psnForPID = find("GetProcessForPID", in: everywhere, as: PSNForPID.self),
              let getWindowID = find("_AXUIElementGetWindow", in: everywhere, as: GetWindowID.self)
        else {
            NSLog("Rondelle: window list unavailable on this version of macOS")
            return nil
        }
        connection = mainConnection()
        self.copyDisplaySpaces = copyDisplaySpaces
        self.connectionForPSN = connectionForPSN
        self.copyWindows = copyWindows
        self.copySpacesForWindows = copySpacesForWindows
        self.query = query
        self.queryResult = queryResult
        self.advance = advance
        self.itemWindowID = itemWindowID
        self.itemParentID = itemParentID
        self.psnForPID = psnForPID
        self.getWindowID = getWindowID
    }

    func desktops() -> [Int: Desktop] {
        Desktop.parse(copyDisplaySpaces(connection)?.takeRetainedValue() as? [[String: Any]] ?? [])
    }

    func spaces(of window: CGWindowID) -> [Int] {
        let everySpace: Int32 = 7
        return copySpacesForWindows(connection, everySpace, [window] as CFArray)?.takeRetainedValue() as? [Int] ?? []
    }

    func windowID(of element: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        return getWindowID(element, &id) == .success && id != 0 ? id : nil
    }

    /// The app's real windows on the given spaces: shown (not hidden or minimized), at the normal level,
    /// and not sheets or other attachments of another window.
    func windowIDs(pid: pid_t, spaces: [Int]) -> [CGWindowID] {
        var psn = ProcessSerialNumber()
        var owner: Int32 = 0
        guard !spaces.isEmpty, psnForPID(pid, &psn) == noErr, connectionForPSN(connection, &psn, &owner) == 0 else { return [] }

        var requiredTags: UInt64 = 1 // document windows
        var excludedTags: UInt64 = 0
        let shownOnly: UInt32 = 2
        guard let list = copyWindows(connection, UInt32(bitPattern: owner), spaces as CFArray, shownOnly, &requiredTags, &excludedTags)?.takeRetainedValue(),
              CFArrayGetCount(list) > 0,
              let result = query(connection, list, Int32(CFArrayGetCount(list)))?.takeRetainedValue(),
              let iterator = queryResult(result)?.takeRetainedValue()
        else { return [] }

        var ids: [CGWindowID] = []
        // The iterator reads from these; don't let the optimiser release them early.
        withExtendedLifetime((list, result)) {
            while advance(iterator) {
                if itemParentID(iterator) == 0 { ids.append(itemWindowID(iterator)) }
            }
        }
        let info = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let normal = Set(info.filter { window in
            let size = window[kCGWindowBounds as String] as? [String: CGFloat] ?? [:]
            return window[kCGWindowOwnerPID as String] as? pid_t == pid
                && window[kCGWindowLayer as String] as? Int == 0
                && (size["Width"] ?? 0) >= 60 && (size["Height"] ?? 0) >= 60
        }.compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
        return ids.filter(normal.contains)
    }
}
