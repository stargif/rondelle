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

        var isCurrentDesktop: Bool {
            if case .desktop(let desktop) = self { return desktop.isCurrent }
            return false
        }
    }

    let id: Int
    /// Empty when titles can't be read.
    let title: String
    let place: Place
    /// The app's own Window menu item for this window; pressing it is how Rondelle jumps there.
    let menuItem: AXUIElement?
    /// The window itself, when it is certain which one this is; needed to close it.
    var window: WindowRef?
    /// The window's number, for its picture. Known without any permission.
    var windowID: CGWindowID?
    var isMinimized = false
    /// Has a close button. Some windows, such as a game's, don't.
    var isClosable = true
    /// Go to `window` directly, because the menu has several items with this title or none at all.
    var skipsMenu = false

    /// Whether choosing this entry can go to the window.
    var canOpen: Bool { menuItem != nil || (skipsMenu && window != nil) }

    struct WindowRef {
        let id: CGWindowID
        let pid: pid_t
        let element: AXUIElement
    }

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
            WindowEntry(id: index, title: "", place: window.place, menuItem: nil, windowID: window.id)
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

    /// A few at a time: the switcher asks about every app at once, and one that hangs shouldn't hold up the others.
    private static let lookupQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "rondelle.windows.lookup"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 4
        return queue
    }()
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
        /// The app has windows but is too busy to say more about them. Rows without titles, for want of better.
        case noAnswer([WindowEntry])
    }

    /// Looks up the windows in the background and reports on the main queue.
    static func load(pids: [pid_t], report: @escaping (Update) -> Void) -> Lookup {
        let lookup = Lookup()
        func send(_ update: Update) {
            DispatchQueue.main.async { if !lookup.isCancelled { report(update) } }
        }
        lookupQueue.addOperation {
            guard !lookup.isCancelled else { return }
            let known = known(pids: pids)
            send(.count(known.count))
            guard !lookup.isCancelled else { return }
            if canJump {
                let entries = menuEntries(pids: pids, known: known, lookup: lookup)
                if entries.isEmpty, !known.isEmpty, !pids.allSatisfy(answers) {
                    send(.noAnswer(untitledEntries(known)))
                } else {
                    send(.entries(entries, canJump: true))
                }
            } else {
                send(.entries(untitledEntries(known), canJump: false))
            }
        }
        return lookup
    }

    private static func answers(_ pid: pid_t) -> Bool {
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXRoleAttribute as CFString, &role) != .cannotComplete
    }

    /// Reads the app's Window menu. Empty for the few apps that don't list their windows there.
    private static func menuEntries(pids: [pid_t], known: [Known], lookup: Lookup) -> [WindowEntry] {
        // A hung app must not hold things up for the default six seconds per question.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.3)
        var menuItems: [(title: String, item: AXUIElement)] = []
        var windows: [(title: String, ref: WindowEntry.WindowRef)] = []
        for pid in pids {
            let app = AXUIElementCreateApplication(pid)
            menuItems += windowMenuItems(of: app)
            windows += self.windows(of: app, pid: pid, known: known, lookup: lookup).map { ($0.element.string(kAXTitleAttribute), $0) }
        }
        let titles = menuItems.map(\.title), found = windows.map { (title: $0.title, id: $0.ref.id) }
        let places = matchPlaces(menuTitles: titles, visible: found, known: known)
        let ids = matchWindows(menuTitles: titles, windows: found)
        let paired = pairSameTitles(menuTitles: titles, windows: found, matched: ids)
        // An app may have no element for a window on another desktop until that desktop has been shown. The window
        // server knows its title all the same, which is enough for its picture and place, though not to close it.
        let others = known.map(\.id).filter { id in !found.contains { $0.id == id } }
        let named = others.isEmpty || menuItems.isEmpty ? [] : serverTitles(of: others)
        let withoutElement = matchOthers(menuTitles: titles, windows: found, others: named)
        func entry(_ id: Int, title: String, place: WindowEntry.Place, menuItem: AXUIElement?, window number: CGWindowID?, skipsMenu: Bool) -> WindowEntry {
            let ref = number.flatMap { number in windows.first { $0.ref.id == number }?.ref }
            return WindowEntry(id: id, title: title, place: place, menuItem: menuItem, window: ref, windowID: number,
                               isMinimized: ref?.element.value(kAXMinimizedAttribute) as? Bool ?? false,
                               isClosable: ref?.element.element(kAXCloseButtonAttribute) != nil, skipsMenu: skipsMenu)
        }
        func place(of number: CGWindowID) -> WindowEntry.Place { known.first { $0.id == number }?.place ?? .unknown }
        // A few apps don't list their windows in a menu. Then the windows themselves will do.
        if menuItems.isEmpty {
            return windows.enumerated().map { i, window in
                entry(i, title: window.title, place: place(of: window.ref.id), menuItem: nil, window: window.ref.id, skipsMenu: true)
            }
        }
        return menuItems.indices.map { i in
            if let number = paired[i] {
                return entry(i, title: titles[i], place: place(of: number), menuItem: menuItems[i].item, window: number, skipsMenu: true)
            }
            if let number = withoutElement[i] {
                return entry(i, title: titles[i], place: place(of: number), menuItem: menuItems[i].item, window: number, skipsMenu: false)
            }
            return entry(i, title: titles[i], place: places[i], menuItem: menuItems[i].item, window: ids[i], skipsMenu: false)
        }
    }

    /// For the entries that none of `windows` belongs to: which of `others`, known only by title, each stands for.
    static func matchOthers(menuTitles: [String], windows: [(title: String, id: CGWindowID)], others: [(title: String, id: CGWindowID)]) -> [Int: CGWindowID] {
        guard !others.isEmpty else { return [:] }
        // Among all of them, so that a title that would fit two windows still says nothing.
        let matched = matchWindows(menuTitles: menuTitles, windows: windows + others)
        return matched.enumerated().reduce(into: [:]) { result, match in
            if let id = match.element, others.contains(where: { $0.id == id }) { result[match.offset] = id }
        }
    }

    /// Titles as the window server has them, on every desktop. It tells them only with the Screen Recording permission.
    private static func serverTitles(of ids: [CGWindowID]) -> [(title: String, id: CGWindowID)] {
        let info = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return info.compactMap { window in
            guard let id = window[kCGWindowNumber as String] as? CGWindowID, ids.contains(id),
                  let title = window[kCGWindowName as String] as? String, !title.isEmpty else { return nil }
            return (title, id)
        }
    }

    /// Entries with the same title can't be told apart, but if there is a window for each, every entry can be made to
    /// stand for one of them. Such an entry must go to its window directly instead of through the menu.
    static func pairSameTitles(menuTitles: [String], windows: [(title: String, id: CGWindowID)], matched: [CGWindowID?]) -> [Int: CGWindowID] {
        var result: [Int: CGWindowID] = [:]
        for (title, entries) in Dictionary(grouping: menuTitles.indices, by: { menuTitles[$0] }) where entries.count > 1 {
            let same = windows.filter { window in window.title == title && !matched.contains { $0 == window.id } }
            guard same.count == entries.count else { continue }
            for (entry, window) in zip(entries, same) { result[entry] = window.id }
        }
        return result
    }

    /// The windows found last time, by app. Used only with `foundLock` held.
    private static var foundWindows: [pid_t: [WindowEntry.WindowRef]] = [:]
    /// Windows that going through the numbers hasn't found, how far it got, and when. Some have no element at all, and
    /// looking for them takes a tenth of a second every time.
    private static var unfoundWindows: [pid_t: (ids: Set<CGWindowID>, next: Int, at: TimeInterval)] = [:]
    private static let foundLock = NSLock()

    /// The app's windows as Accessibility elements, on every desktop as far as they can be found.
    private static func windows(of app: AXUIElement, pid: pid_t, known: [Known], lookup: Lookup) -> [WindowEntry.WindowRef] {
        guard let server = WindowServer.shared else { return [] }
        var missing = Set(known.map(\.id))
        var result: [WindowEntry.WindowRef] = []
        // Accessibility lists only the ones on the desktops showing now.
        for window in app.elements(kAXWindowsAttribute) {
            guard let id = server.windowID(of: window), !result.contains(where: { $0.id == id }) else { continue }
            // The window server leaves minimized windows out, and those of a hidden app.
            if missing.remove(id) != nil || (window.string(kAXSubroleAttribute) == kAXStandardWindowSubrole && isPutAway(window, app: app)) {
                result.append(.init(id: id, pid: pid, element: window))
            }
        }
        foundLock.lock()
        let found = foundWindows[pid] ?? [], unfound = unfoundWindows[pid]
        foundLock.unlock()
        for ref in found where missing.contains(ref.id) && server.windowID(of: ref.element) == ref.id {
            missing.remove(ref.id)
            result.append(ref)
        }
        // An app numbers its elements from zero as it goes, so try the numbers for the others; one that has
        // been running for days gets into the thousands. A thousand take some 15 ms.
        let started = ProcessInfo.processInfo.systemUptime, deadline = started + 0.1
        let last = 10_000
        // The same windows as last time: go on from there, and once through them all, not again for a minute.
        var next = 0
        if let unfound, missing.isSubset(of: unfound.ids), unfound.next < last || started - unfound.at < 60 { next = unfound.next }
        while next < last, !missing.isEmpty {
            guard ProcessInfo.processInfo.systemUptime < deadline, !lookup.isCancelled, let element = server.element(pid: pid, number: next) else {
                // The last one may have had no time to answer.
                next = max(next - 1, 0)
                break
            }
            next += 1
            guard element.string(kAXRoleAttribute) == kAXWindowRole, let id = server.windowID(of: element), missing.remove(id) != nil else { continue }
            result.append(.init(id: id, pid: pid, element: element))
        }
        // An app that is busy says nothing about any window, which doesn't mean they aren't there.
        let isAnswering = missing.isEmpty || answers(pid)
        foundLock.lock()
        defer { foundLock.unlock() }
        if isAnswering {
            foundWindows[pid] = result
            unfoundWindows[pid] = missing.isEmpty ? nil : (missing, next, started)
        } else {
            foundWindows[pid] = result + found.filter { old in missing.contains(old.id) }
        }
        return result
    }

    private static func isPutAway(_ window: AXUIElement, app: AXUIElement) -> Bool {
        window.value(kAXMinimizedAttribute) as? Bool == true || app.value(kAXHiddenAttribute) as? Bool == true
    }

    /// The window each menu entry stands for, or nil when that would be a guess: closing the wrong one is worse
    /// than not offering to.
    static func matchWindows(menuTitles: [String], windows: [(title: String, id: CGWindowID)]) -> [CGWindowID?] {
        menuTitles.map { title in
            guard menuTitles.filter({ $0 == title }).count == 1 else { return nil }
            let exact = windows.filter { $0.title == title }
            if !exact.isEmpty { return exact.count == 1 ? exact[0].id : nil }
            // Dressed up, but by no other entry's title.
            let dressed = windows.filter { window in
                sameTitle(window: window.title, menu: title)
                    && !menuTitles.contains { $0 != title && ($0 == window.title || sameTitle(window: window.title, menu: $0)) }
            }
            return dressed.count == 1 ? dressed[0].id : nil
        }
    }

    enum CloseResult {
        case closed
        /// The app has something to ask first, such as whether to save.
        case asking
        /// Still there after a while, for no visible reason.
        case stillOpen
    }

    /// Presses the window's own close button and reports on the main queue what came of it.
    static func close(_ entry: WindowEntry, report: @escaping (CloseResult) -> Void) {
        guard let window = entry.window else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            // Some apps ask in a sheet on the window, others in a separate dialog.
            let app = AXUIElementCreateApplication(window.pid)
            func dialogs() -> Int {
                app.elements(kAXWindowsAttribute).filter {
                    $0.value(kAXModalAttribute) as? Bool == true || $0.string(kAXSubroleAttribute) == kAXDialogSubrole
                }.count
            }
            let dialogsBefore = dialogs()
            // The window server doesn't list a minimized window, so its number says nothing there.
            let isListed = known(pids: [window.pid]).contains { $0.id == window.id }
            func isGone() -> Bool {
                isListed ? !known(pids: [window.pid]).contains { $0.id == window.id } : window.element.string(kAXRoleAttribute).isEmpty
            }
            if let button = window.element.element(kAXCloseButtonAttribute) {
                AXUIElementPerformAction(button, kAXPressAction as CFString)
            }
            var result = CloseResult.stillOpen
            for _ in 0..<30 where result == .stillOpen {
                usleep(100_000)
                if isGone() {
                    result = .closed
                } else if window.element.elements(kAXChildrenAttribute).contains(where: { $0.string(kAXRoleAttribute) == kAXSheetRole })
                            || dialogs() > dialogsBefore {
                    result = .asking
                }
            }
            debugLog("close: window \(entry.id + 1), \(result)")
            DispatchQueue.main.async { report(result) }
        }
    }

    enum WindowAction {
        case minimize, toggleFullScreen
    }

    static func perform(_ action: WindowAction, on window: WindowEntry.WindowRef) {
        jumpQueue.async {
            switch action {
            case .minimize:
                AXUIElementSetAttributeValue(window.element, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
            case .toggleFullScreen:
                let attribute = "AXFullScreen"
                let isFull = window.element.value(attribute) as? Bool ?? false
                // macOS plays the change only for the window in front.
                focus(window)
                AXUIElementSetAttributeValue(window.element, attribute as CFString, isFull ? kCFBooleanFalse : kCFBooleanTrue)
            }
        }
    }

    /// Brings one particular window forward, wherever it is.
    static func focus(_ window: WindowEntry.WindowRef) {
        if window.element.value(kAXMinimizedAttribute) as? Bool == true {
            AXUIElementSetAttributeValue(window.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        let app = AXUIElementCreateApplication(window.pid)
        if app.value(kAXHiddenAttribute) as? Bool == true { AXUIElementSetAttributeValue(app, kAXHiddenAttribute as CFString, kCFBooleanFalse) }
        // Naming the window keeps macOS from switching to a desktop with some other window of the same app.
        WindowServer.shared?.bringForward(pid: window.pid, window: window.id)
        AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(window.element, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }

    /// For an app that is too busy to answer. The window server brings it forward right away; the window follows when
    /// the app is back, unless the user has gone elsewhere by then.
    private static func focusOnceReady(_ window: WindowEntry.WindowRef) {
        WindowServer.shared?.bringForward(pid: window.pid, window: window.id)
        DispatchQueue.global(qos: .userInitiated).async {
            let deadline = ProcessInfo.processInfo.systemUptime + 10
            while !answers(window.pid) {
                guard ProcessInfo.processInfo.systemUptime < deadline else { return }
                usleep(100_000)
            }
            DispatchQueue.main.async {
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid else { return }
                jumpQueue.async { focus(window) }
            }
        }
    }

    /// Brings the entry's window forward, switching desktops if needed.
    static func jump(to entry: WindowEntry) {
        jumpQueue.async {
            // By its number there is no mistaking it.
            if let window = entry.window {
                let number = WindowServer.shared?.windowID(of: window.element)
                if number == window.id { return focus(window) }
                if number == nil, known(pids: [window.pid]).contains(where: { $0.id == window.id }) { return focusOnceReady(window) }
            }
            guard var item = entry.menuItem else { return }
            var pid: pid_t = 0
            AXUIElementGetPid(item, &pid)
            // A menu item is remembered by its place in the menu. Since then the menu may have changed, and another
            // window, or another command, may be in that place.
            if answers(pid), item.string(kAXIdentifierAttribute) != windowMenuAction || item.string(kAXTitleAttribute) != entry.title {
                let same = windowMenuItems(of: AXUIElementCreateApplication(pid)).filter { $0.title == entry.title }
                guard same.count == 1 else {
                    debugLog("jump: window \(entry.id + 1) is gone from the menu")
                    AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                    return
                }
                item = same[0].item
            }
            // Pick the window first, then bring the app forward: the other way round, macOS may first
            // switch to a desktop with some other window of the same app.
            let picked = AXUIElementPerformAction(item, kAXPressAction as CFString)
            let raised = AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            debugLog("jump: window \(entry.id + 1), pick=\(picked.rawValue) raise=\(raised.rawValue)")
        }
    }

    private static let windowMenuAction = "makeKeyAndOrderFront:"

    /// The items AppKit adds to an app's Window menu, one per window. They are recognised by the action they
    /// send, which is the same in every language.
    private static func windowMenuItems(of app: AXUIElement) -> [(title: String, item: AXUIElement)] {
        guard let bar = app.element(kAXMenuBarAttribute) else { return [] }
        // The Window menu comes near the end, so look from there.
        for menu in bar.elements(kAXChildrenAttribute).reversed() {
            let items = (menu.elements(kAXChildrenAttribute).first?.elements(kAXChildrenAttribute) ?? [])
                .filter { $0.string(kAXIdentifierAttribute) == windowMenuAction }
            if !items.isEmpty { return items.map { ($0.string(kAXTitleAttribute), $0) } }
        }
        return []
    }

    /// Whether a window's title is the menu's title plus the app's name, as in "Title - Google Chrome". Chrome also
    /// dresses up the menu's title while a tab plays sound: “Title”🔊.
    private static func sameTitle(window: String, menu: String) -> Bool {
        let core = menu.trimmingCharacters(in: .alphanumerics.inverted)
        let window = window.drop { !$0.isLetter && !$0.isNumber }
        guard !core.isEmpty else { return false }
        func isDressing(_ rest: Substring) -> Bool {
            // Punctuation at the end of the title itself was trimmed from the menu's version above.
            let rest = rest.drop { !$0.isLetter && !$0.isNumber && !$0.isWhitespace }
            return rest.isEmpty || [" - ", " – ", " — "].contains { rest.hasPrefix($0) }
        }
        if window.hasPrefix(core), isDressing(window.dropFirst(core.count)) { return true }
        // Chrome also leaves out the middle of a long title: “The start of a long…end of it”.
        return core.indices.contains { i in
            guard core[i] == "…" else { return false }
            let start = core[..<i], end = core[core.index(after: i)...]
            guard start.count >= minElidedPart, end.count >= minElidedPart, window.hasPrefix(start) else { return false }
            var rest = window.dropFirst(start.count)
            while let found = rest.range(of: end) {
                if isDressing(rest[found.upperBound...]) { return true }
                rest = rest[rest.index(after: found.lowerBound)...]
            }
            return false
        }
    }

    /// How much must be left on either side of what was left out to tell a title by it.
    private static let minElidedPart = 10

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
                    places[entry] = found.allSatisfy { $0 == found[0] } ? found[0]
                        : found.contains { $0 == .allDesktops || $0.isCurrentDesktop } ? .unknown : .elsewhere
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
    typealias CreateElement = @convention(c) (CFData) -> Unmanaged<AXUIElement>?
    typealias SetFrontProcess = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
    typealias PostEvent = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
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
    /// Only needed for closing windows on other desktops, so its absence spoils nothing else.
    private let createElement: CreateElement?
    /// Likewise only needed to go to a window without its menu item.
    private let setFrontProcess: SetFrontProcess?
    private let postEvent: PostEvent?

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
        createElement = find("_AXUIElementCreateWithRemoteToken", in: everywhere, as: CreateElement.self)
        setFrontProcess = find("_SLPSSetFrontProcessWithOptions", in: skyLight, as: SetFrontProcess.self)
        postEvent = find("SLPSPostEventRecordTo", in: skyLight, as: PostEvent.self)
    }

    /// Makes the app the front one with this window, and not whichever it used last.
    func bringForward(pid: pid_t, window: CGWindowID) {
        var psn = ProcessSerialNumber()
        guard let setFrontProcess, psnForPID(pid, &psn) == noErr else { return }
        let userGenerated: UInt32 = 0x200
        _ = setFrontProcess(&psn, window, userGenerated)
        // A press and release that hit nothing in the window, which is how it gets the keyboard.
        guard let postEvent else { return }
        for kind in [0x01, 0x02] as [UInt8] {
            var record = [UInt8](repeating: 0, count: 0xf8)
            record[0x04] = 0xf8
            record[0x08] = kind
            record[0x3a] = 0x10
            for i in 0x20..<0x30 { record[i] = 0xff }
            withUnsafeBytes(of: window) { for (i, byte) in $0.enumerated() { record[0x3c + i] = byte } }
            _ = postEvent(&psn, &record)
        }
    }

    /// The app's Accessibility element with the given number, whether or not there is one.
    func element(pid: pid_t, number: Int) -> AXUIElement? {
        var token = Data()
        withUnsafeBytes(of: pid) { token.append(contentsOf: $0) }
        withUnsafeBytes(of: Int32(0)) { token.append(contentsOf: $0) }
        withUnsafeBytes(of: Int32(0x636f_636f)) { token.append(contentsOf: $0) } // "coco"
        withUnsafeBytes(of: UInt64(number)) { token.append(contentsOf: $0) }
        return createElement?(token as CFData)?.takeRetainedValue()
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
