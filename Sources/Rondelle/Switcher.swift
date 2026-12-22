import AppKit
import Carbon.HIToolbox
import SwiftUI

enum SwitcherStyle: String, CaseIterable {
    case previews, icons, titles
}

/// A running app, as the switcher needs it.
struct SwitcherApp {
    let pid: pid_t
    let name: String
    var bundleID: String?
    var icon: NSImage?
    var isHidden = false
}

/// Something to switch to.
struct SwitcherEntry: Identifiable {
    enum Kind: Equatable {
        case window
        /// An app without windows, or one whose windows aren't known yet.
        case app
        case tab(BrowserTab)
    }

    /// Stays the same from one lookup to the next, so that the selection can stay where it is.
    let id: String
    let app: SwitcherApp
    let kind: Kind
    var title = ""
    var window: WindowEntry?
    /// False for an app whose windows haven't been looked up yet.
    var isSettled = true
    /// The higher, the more recently used. An app's windows that were never seen in front come after all others.
    var lastUsed = Int.min
    var appLastUsed = Int.min
    /// Among the app's own windows.
    var position = 0

    var pid: pid_t { app.pid }
    var appName: String { app.name }
    var bundleID: String? { app.bundleID }
    var icon: NSImage? { app.icon }

    var isWindowless: Bool { kind == .app && isSettled }

    /// Most recently used first, apps without windows at the end.
    func precedes(_ other: SwitcherEntry) -> Bool {
        if isWindowless != other.isWindowless { return other.isWindowless }
        return (lastUsed, appLastUsed, other.position) > (other.lastUsed, other.appLastUsed, position)
    }

    var displayTitle: String {
        title.isEmpty ? app.name : title
    }

    /// Where the window is, when that isn't obvious.
    var label: String? {
        switch kind {
        case .tab: return Loc.t("Tab", "标签页")
        case .app: return isSettled ? Loc.t("No windows", "没有窗口") : nil
        case .window:
            if app.isHidden { return Loc.t("Hidden", "已隐藏") }
            return window.flatMap { $0.isOnScreen && !$0.isMinimized ? nil : WindowCard.label(for: $0) }
        }
    }
}

/// Remembers in which order apps and windows were used.
struct WindowUsage {
    private var latest = 0
    private var apps: [pid_t: Int] = [:]
    private var windows: [CGWindowID: (pid: pid_t, used: Int)] = [:]
    private(set) var current: CGWindowID?

    /// A place in the order for something happening now, when it isn't known yet which window it is about.
    mutating func next() -> Int {
        latest += 1
        return latest
    }

    mutating func note(app pid: pid_t, window: CGWindowID?, at moment: Int) {
        apps[pid] = max(apps[pid] ?? .min, moment)
        guard let window else { return }
        if moment >= windows.values.lazy.map(\.used).max() ?? .min { current = window }
        windows[window] = (pid, max(windows[window]?.used ?? .min, moment))
    }

    /// A first guess from what is on screen, front to back. Anything noted since counts for more.
    mutating func seed(_ onScreen: [(pid: pid_t, window: CGWindowID)]) {
        for (offset, item) in onScreen.enumerated() {
            if apps[item.pid] == nil { apps[item.pid] = -offset - 1 }
            if windows[item.window] == nil { windows[item.window] = (item.pid, -offset - 1) }
        }
    }

    mutating func forget(app pid: pid_t) {
        apps[pid] = nil
        windows = windows.filter { $0.value.pid != pid }
    }

    func lastUsed(app pid: pid_t) -> Int { apps[pid] ?? .min }

    /// - Parameter windows: nil when they aren't known yet.
    func entries(for app: SwitcherApp, windows known: [WindowEntry]?) -> [SwitcherEntry] {
        let appUsed = lastUsed(app: app.pid)
        guard let known, !known.isEmpty else {
            return [SwitcherEntry(id: "app-\(app.pid)", app: app, kind: .app, isSettled: known != nil, lastUsed: appUsed, appLastUsed: appUsed)]
        }
        var seen: [String: Int] = [:]
        var entries = known.enumerated().map { position, window -> SwitcherEntry in
            let name = window.windowID.map { "window-\($0)" } ?? "\(app.pid)-\(window.title)"
            let count = seen[name, default: 0]
            seen[name] = count + 1
            return SwitcherEntry(id: count == 0 ? name : "\(name)#\(count)", app: app, kind: .window, title: window.title, window: window,
                                 lastUsed: window.windowID.flatMap { windows[$0]?.used } ?? .min, appLastUsed: appUsed, position: position)
        }
        // The app was used, so one of its windows was, even if nobody noticed which.
        if let front = entries.indices.min(by: { entries[$0].precedes(entries[$1]) }) {
            entries[front].lastUsed = max(entries[front].lastUsed, appUsed)
        }
        return entries
    }
}

/// What is known about all running apps and their windows, kept between uses so the switcher can open at once.
/// Main queue only.
///
/// Costs next to nothing in between: an app's windows are looked up when it comes to the front, not all the time.
final class SwitcherStore: NSObject {
    static let shared = SwitcherStore()

    // Replaceable so the tests need no real apps.
    var loadApps: () -> [SwitcherApp] = SwitcherStore.runningApps
    var loadWindows: (pid_t, @escaping (AppWindows.Update) -> Void) -> AppWindows.Lookup = { AppWindows.load(pids: [$0], report: $1) }
    var onScreenWindows: () -> [(pid: pid_t, window: CGWindowID)] = SwitcherStore.windowsFrontToBack

    private(set) var apps: [SwitcherApp] = []
    private(set) var windows: [pid_t: [WindowEntry]] = [:]
    private(set) var usage = WindowUsage()
    /// False when macOS doesn't let Rondelle see titles and switch windows.
    private(set) var canJump = true

    private var observers: [(pid_t) -> Void] = []
    private var lookups: [pid_t: AppWindows.Lookup] = [:]
    private var isTracking = false
    private var tokens: [NSObjectProtocol] = []
    private var pendingRefresh: [pid_t: DispatchWorkItem] = [:]
    /// The app last switched to from here, and when.
    private var chosen: (pid: pid_t, at: TimeInterval)?
    private var focusObserver: (pid: pid_t, observer: AXObserver)?
    private let focusQueue = DispatchQueue(label: "rondelle.switcher.focus", qos: .utility)

    /// Called with the app something changed about.
    func observe(_ observer: @escaping (pid_t) -> Void) { observers.append(observer) }

    private func changed(_ pid: pid_t) { observers.forEach { $0(pid) } }

    // MARK: - Contents

    func reloadApps() {
        apps = loadApps()
        for pid in windows.keys where !apps.contains(where: { $0.pid == pid }) { windows[pid] = nil }
    }

    /// All windows, most recently used first.
    func entries() -> [SwitcherEntry] {
        apps.flatMap(entries).sorted { $0.precedes($1) }
    }

    func entries(for app: SwitcherApp) -> [SwitcherEntry] {
        usage.entries(for: app, windows: windows[app.pid])
    }

    func entries(for pid: pid_t) -> [SwitcherEntry] {
        apps.first { $0.pid == pid }.map(entries) ?? []
    }

    /// Looks up the windows of these apps again, the most recently used apps first.
    func refresh(_ pids: [pid_t]) {
        for pid in pids.sorted(by: { usage.lastUsed(app: $0) > usage.lastUsed(app: $1) }) {
            lookups[pid]?.cancel()
            lookups[pid] = loadWindows(pid) { [weak self] update in
                guard let self else { return }
                let found: [WindowEntry]
                switch update {
                case .count: return
                case .entries(let entries, let canJump):
                    found = entries
                    self.canJump = canJump
                case .noAnswer(let untitled):
                    // What it said last time is better than nothing.
                    found = self.windows[pid].flatMap { $0.isEmpty ? nil : $0 } ?? untitled
                }
                self.lookups[pid] = nil
                guard self.apps.contains(where: { $0.pid == pid }) else { return }
                self.windows[pid] = found
                self.changed(pid)
            }
        }
    }

    func refreshAll() { refresh(apps.map(\.pid)) }

    /// Only the apps that weren't looked up yet.
    func refreshMissing() { refresh(apps.map(\.pid).filter { windows[$0] == nil && lookups[$0] == nil }) }

    func cancelRefresh() {
        lookups.values.forEach { $0.cancel() }
        lookups = [:]
    }

    func remove(_ window: WindowEntry, of pid: pid_t) {
        windows[pid]?.removeAll { $0.id == window.id && $0.windowID == window.windowID }
        changed(pid)
    }

    func markMinimized(_ window: WindowEntry, of pid: pid_t) {
        guard let i = windows[pid]?.firstIndex(where: { $0.id == window.id && $0.windowID == window.windowID }) else { return }
        windows[pid]?[i].isMinimized = true
        changed(pid)
    }

    func markHidden(_ pid: pid_t) {
        guard let i = apps.firstIndex(where: { $0.pid == pid }) else { return }
        apps[i].isHidden = true
        changed(pid)
    }

    // MARK: - Order of use

    /// Something was chosen here. Noted without waiting for macOS to report it, so that switching back works right away.
    func noteUse(of entry: SwitcherEntry) {
        usage.note(app: entry.pid, window: entry.window?.windowID, at: usage.next())
        chosen = (entry.pid, ProcessInfo.processInfo.systemUptime)
    }

    /// Makes sure the window in front now is known as the last one used.
    func noteFront(_ pid: pid_t?) {
        guard let pid else { return }
        usage.note(app: pid, window: onScreenWindows().first { $0.pid == pid }?.window, at: usage.next())
    }

    /// Follows which app and window are in front from here on.
    func startTracking() {
        guard !isTracking else { return }
        isTracking = true
        reloadApps()
        usage.seed(onScreenWindows())
        let center = NSWorkspace.shared.notificationCenter
        func follow(_ name: Notification.Name, _ body: @escaping (SwitcherStore, pid_t) -> Void) {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                guard let self, let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.processIdentifier != ProcessInfo.processInfo.processIdentifier
                else { return }
                body(self, app.processIdentifier)
            })
        }
        follow(NSWorkspace.didActivateApplicationNotification) { store, pid in
            store.focusChanged(in: pid)
            store.watchFocus(of: pid)
            store.refreshSoon(pid)
        }
        follow(NSWorkspace.didLaunchApplicationNotification) { store, pid in
            store.reloadApps()
            store.refreshSoon(pid)
        }
        follow(NSWorkspace.didTerminateApplicationNotification) { store, pid in store.forget(pid) }
        if let front = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            noteFront(front)
            watchFocus(of: front)
        }
        refreshAll()
    }

    /// Nothing needs it any more.
    func stopTracking() {
        guard isTracking else { return }
        isTracking = false
        tokens.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        tokens = []
        pendingRefresh.values.forEach { $0.cancel() }
        pendingRefresh = [:]
        cancelRefresh()
        if let observer = focusObserver?.observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
        focusObserver = nil
        // By the next time, all of this is out of date.
        usage = WindowUsage()
        windows = [:]
    }

    func forget(_ pid: pid_t) {
        lookups.removeValue(forKey: pid)?.cancel()
        pendingRefresh.removeValue(forKey: pid)?.cancel()
        apps.removeAll { $0.pid == pid }
        windows[pid] = nil
        usage.forget(app: pid)
        Self.icons[pid] = nil
        changed(pid)
    }

    private func focusChanged(in pid: pid_t) {
        let moment = usage.next()
        usage.note(app: pid, window: nil, at: moment)
        // Chosen here a moment ago. The window may be on its way in from another desktop, with a different one of the
        // same app still in view.
        if let chosen, chosen.pid == pid, ProcessInfo.processInfo.systemUptime - chosen.at < 1.5 { return }
        let onScreenWindows = onScreenWindows
        // The window takes a moment to come to the front, and asking for it needs no hurry.
        focusQueue.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            let window = onScreenWindows().first { $0.pid == pid }?.window
            DispatchQueue.main.async {
                guard let self, let window, self.apps.contains(where: { $0.pid == pid }) else { return }
                self.usage.note(app: pid, window: window, at: moment)
                self.changed(pid)
            }
        }
    }

    /// Hears when the user moves to another window of the same app. Only the app in front is listened to, since that is
    /// where it happens. Needs the Accessibility permission; without it
    /// only the change from one app to another is noticed.
    private func watchFocus(of pid: pid_t) {
        guard focusObserver?.pid != pid, AXIsProcessTrusted() else { return }
        if let old = focusObserver?.observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(old), .commonModes) }
        focusObserver = nil
        // In the background: an app that hangs takes its time to answer.
        focusQueue.async { [weak self] in
            var created: AXObserver?
            AXObserverCreate(pid, { _, element, _, info in
                var pid: pid_t = 0
                guard let info, AXUIElementGetPid(element, &pid) == .success else { return }
                let store = Unmanaged<SwitcherStore>.fromOpaque(info).takeUnretainedValue()
                store.focusChanged(in: pid)
            }, &created)
            guard let self, let observer = created else { return }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.3)
            // Safe unretained: `deinit` takes the observer off the run loop.
            guard AXObserverAddNotification(observer, app, kAXFocusedWindowChangedNotification as CFString, Unmanaged.passUnretained(self).toOpaque()) == .success else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, self.focusObserver == nil else { return }
                self.focusObserver = (pid, observer)
                CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            }
        }
    }

    deinit {
        if let observer = focusObserver?.observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
    }

    /// Once things have settled, so that going through several apps quickly costs nothing.
    private func refreshSoon(_ pid: pid_t) {
        pendingRefresh[pid]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingRefresh[pid] = nil
            if !self.apps.contains(where: { $0.pid == pid }) { self.reloadApps() }
            if self.apps.contains(where: { $0.pid == pid }) { self.refresh([pid]) }
        }
        pendingRefresh[pid] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    // MARK: - The real thing

    private static var icons: [pid_t: NSImage] = [:]

    private static func runningApps() -> [SwitcherApp] {
        let own = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != own && !$0.isTerminated }
            .map { app in
                let pid = app.processIdentifier
                if icons[pid] == nil {
                    // By default it is a small one, which would be blurred at the size it is shown.
                    let icon = app.icon?.copy() as? NSImage
                    icon?.size = NSSize(width: 128, height: 128)
                    icons[pid] = icon
                }
                return SwitcherApp(pid: pid, name: app.localizedName ?? "", bundleID: app.bundleIdentifier, icon: icons[pid], isHidden: app.isHidden)
            }
    }

    /// Ordinary windows on the desktops showing now. Needs no permission.
    private static func windowsFrontToBack() -> [(pid: pid_t, window: CGWindowID)] {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return info.compactMap { window in
            let size = window[kCGWindowBounds as String] as? [String: CGFloat] ?? [:]
            guard window[kCGWindowLayer as String] as? Int == 0, (size["Width"] ?? 0) >= 60, (size["Height"] ?? 0) >= 60,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t, let id = window[kCGWindowNumber as String] as? CGWindowID
            else { return nil }
            return (pid, id)
        }
    }
}

/// Where everything in the switcher goes, in the panel's coordinates (top-left origin).
struct SwitcherLayout: Equatable {
    static let padding: CGFloat = 14
    /// The line at the top with what was typed, or the selection's full title.
    static let barHeight: CGFloat = 30
    static let noteHeight: CGFloat = 26

    enum Direction { case left, right, up, down }

    let style: SwitcherStyle
    let frame: CGRect
    let cell: CGSize
    let columns: Int
    /// How many lines show at once.
    let lines: Int

    /// As large as looks good and the screen allows; what doesn't fit is scrolled to.
    init(count: Int, style: SwitcherStyle, hasNote: Bool = false, bounds: CGRect) {
        let count = max(count, 1), extra = Self.barHeight + (hasNote ? Self.noteHeight : 0)
        let room = CGSize(width: bounds.width * 0.9 - 2 * Self.padding, height: bounds.height * 0.86 - 2 * Self.padding - extra)
        /// The full size, the smaller ones to try when there are many, and how much wider than high it should be.
        let full: CGSize, scales: [CGFloat], shape: CGFloat
        switch style {
        case .previews: (full, scales, shape) = (CGSize(width: 236, height: 182), [1, 0.85, 0.7], 1.5)
        case .icons: (full, scales, shape) = (CGSize(width: 116, height: 122), [1, 0.85, 0.7], 3)
        case .titles: (full, scales, shape) = (CGSize(width: min(640, room.width), height: 36), [1], 0)
        }
        var best = (cell: full, columns: 1, lines: 1)
        for scale in scales {
            let cell = CGSize(width: (full.width * scale).rounded(), height: (full.height * scale).rounded())
            let widest = style == .titles ? 1 : max(Int(room.width / cell.width), 1)
            let highest = max(Int(room.height / cell.height), 1)
            func needed(_ columns: Int) -> Int { (count + columns - 1) / columns }
            let columns = (1...widest).first {
                needed($0) <= highest && CGFloat($0) * cell.width >= shape * CGFloat(needed($0)) * cell.height
            } ?? min(widest, count)
            best = (cell, columns, min(needed(columns), highest))
            if needed(columns) <= highest { break }
        }
        self.style = style
        cell = best.cell
        columns = best.columns
        lines = best.lines
        let size = CGSize(width: max(CGFloat(columns) * cell.width, min(360, room.width)) + 2 * Self.padding,
                          height: CGFloat(lines) * cell.height + 2 * Self.padding + extra)
        frame = CGRect(x: (bounds.midX - size.width / 2).rounded(), y: (bounds.midY - size.height / 2).rounded(), width: size.width, height: size.height)
    }

    /// The first cell's corner. A few cells sit in the middle.
    var origin: CGPoint {
        CGPoint(x: frame.midX - CGFloat(columns) * cell.width / 2, y: frame.minY + Self.padding + Self.barHeight)
    }

    /// The entry under a point.
    func index(at point: CGPoint, firstLine: Int, count: Int) -> Int? {
        let x = point.x - origin.x, y = point.y - origin.y
        guard x >= 0, y >= 0, x < CGFloat(columns) * cell.width, y < CGFloat(lines) * cell.height else { return nil }
        let index = (Int(y / cell.height) + firstLine) * columns + Int(x / cell.width)
        return index < count ? index : nil
    }

    func lastFirstLine(count: Int) -> Int { max((count + columns - 1) / columns - lines, 0) }

    /// Scrolls no further than needed to show the entry.
    func firstLine(showing index: Int, from first: Int, count: Int) -> Int {
        let line = index / columns
        return min(min(max(first, line - lines + 1), line), lastFirstLine(count: count))
    }

    /// Around the edges to the other side.
    func move(from index: Int, _ direction: Direction, count: Int) -> Int {
        guard count > 0 else { return index }
        let step = columns == 1 ? 1 : columns
        switch direction {
        case .left: return (index + count - 1) % count
        case .right: return (index + 1) % count
        case .down:
            if index + step < count { return index + step }
            // Above a gap in the last line: what is there instead.
            return index / columns < (count - 1) / columns ? count - 1 : index % columns
        case .up:
            if index >= step { return index - step }
            let last = (count - 1) / columns * columns + index
            return last < count ? last : max(last - columns, index)
        }
    }
}

/// What the switcher shows. The list and the selection only change through the functions here, which keep one from
/// moving under the other.
final class SwitcherModel: ObservableObject {
    /// In the order they had when the switcher opened; that order stays while it is open.
    private(set) var entries: [SwitcherEntry] = []
    /// Found only by typing: there may be hundreds.
    private(set) var tabs: [SwitcherEntry] = []
    /// What is left of them after typing.
    @Published private(set) var visible: [SwitcherEntry] = []
    @Published private(set) var selectedID: String?
    @Published private(set) var query = ""
    @Published private(set) var firstLine = 0
    @Published var layout = SwitcherLayout(count: 0, style: .icons, bounds: .zero) { didSet { reveal() } }
    @Published var previews: [CGWindowID: CGImage] = [:]
    /// The selected window is shown large.
    @Published var isEnlarged = false
    @Published var large: (id: CGWindowID, image: CGImage)?
    @Published var closing: Set<String> = []
    @Published var note: String?

    var selectedIndex: Int? { visible.firstIndex { $0.id == selectedID } }
    var selected: SwitcherEntry? { selectedIndex.map { visible[$0] } }

    /// Starts over. `front` is the app in front: the window being used comes first, and the one to switch to second.
    func begin(_ entries: [SwitcherEntry], front: pid_t?, backwards: Bool = false) {
        self.entries = entries
        tabs = []
        previews = [:]
        closing = []
        isEnlarged = false
        large = nil
        query = ""
        firstLine = 0
        visible = entries
        guard let first = entries.first else {
            selectedID = nil
            return
        }
        let start = backwards ? entries.count - 1 : entries.count > 1 && first.pid == front && !first.isWindowless ? 1 : 0
        select(at: start)
    }

    func select(at index: Int) {
        guard visible.indices.contains(index) else { return }
        if selectedID != visible[index].id { selectedID = visible[index].id }
        reveal()
    }

    /// Goes around at both ends.
    func advance(by step: Int) {
        let count = visible.count
        guard count > 0 else { return }
        guard let index = selectedIndex else { return select(at: step < 0 ? count - 1 : 0) }
        select(at: ((index + step) % count + count) % count)
    }

    func move(_ direction: SwitcherLayout.Direction) {
        guard let index = selectedIndex else { return advance(by: 1) }
        select(at: layout.move(from: index, direction, count: visible.count))
    }

    func scroll(by lines: Int) {
        let line = min(max(firstLine + lines, 0), layout.lastFirstLine(count: visible.count))
        if line != firstLine { firstLine = line }
    }

    /// Selects the best match. Nothing typed: back to the whole list, with the selection where it is.
    func setQuery(_ query: String) {
        self.query = query
        updateVisible()
        if !query.isEmpty { select(at: 0) }
    }

    func add(tabs new: [SwitcherEntry]) {
        let known = Set(tabs.map(\.id))
        tabs += new.filter { !known.contains($0.id) }
        updateVisible()
    }

    /// Takes in what was found out about one app's windows.
    func receive(_ fresh: [SwitcherEntry], for pid: pid_t) {
        let merged = Self.merge(entries, with: fresh, of: pid, selected: selectedID)
        entries = merged.entries
        if fresh.isEmpty { tabs.removeAll { $0.pid == pid } }
        updateVisible(selecting: merged.selected)
    }

    private func updateVisible(selecting id: String? = nil) {
        let before = selectedIndex ?? 0
        visible = query.isEmpty ? entries : AppSearch.rank(query, entries + tabs) { "\($0.appName) \($0.title)" }
        if let id, id != selectedID { selectedID = id }
        if visible.isEmpty { selectedID = nil } else if selectedIndex == nil {
            // What was selected is gone. Its neighbour is there now.
            selectedID = visible[min(before, visible.count - 1)].id
        }
        reveal()
    }

    private func reveal() {
        let line = selectedIndex.map { layout.firstLine(showing: $0, from: firstLine, count: visible.count) } ?? 0
        if line != firstLine { firstLine = line }
    }

    /// Everything stays in its place, new windows go where they belong by last use, but never before the selection:
    /// that would push it along just as the user is about to let go.
    static func merge(_ old: [SwitcherEntry], with fresh: [SwitcherEntry], of pid: pid_t, selected: String?) -> (entries: [SwitcherEntry], selected: String?) {
        var selected = selected
        let known = Set(old.map(\.id))
        var added = fresh.filter { !known.contains($0.id) }.sorted { $0.precedes($1) }
        let byID = Dictionary(fresh.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [SwitcherEntry] = []
        var floor = 0
        for entry in old {
            let isSelected = entry.id == selected
            if entry.pid != pid {
                result.append(entry)
            } else if let same = byID[entry.id] {
                // An app that turns out to have no windows goes to the end, but not from under the selection.
                if isSelected || same.isWindowless == entry.isWindowless { result.append(same) } else { added.append(same) }
            } else if let i = added.firstIndex(where: { $0.kind == .window && (entry.kind == .app || $0.title == entry.title) }) {
                // The same thing under another name: the app's front window now that it is known, or a window that
                // couldn't be told apart before.
                let heir = added.remove(at: i)
                if isSelected { selected = heir.id }
                result.append(heir)
            }
            if isSelected { floor = result.count }
        }
        for entry in added.sorted(by: { $0.precedes($1) }) {
            let place = result.indices.first { $0 >= floor && entry.precedes(result[$0]) } ?? result.count
            result.insert(entry, at: place)
        }
        return (result, selected)
    }
}

/// Switches between the windows of all apps: hold the shortcut's modifiers, step through, let go.
final class SwitcherController: NSObject, NSWindowDelegate {
    static let shared = SwitcherController()

    let model = SwitcherModel()
    var style = SwitcherStyle.previews
    private(set) var isVisible = false

    // Replaceable so the tests can drive the switcher without a real keyboard, clock, screen or windows.
    var shortcutIsHeld: () -> Bool = { !NSEvent.modifierFlags.isDisjoint(with: [.option, .command, .control]) }
    var frontApp: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var pointerLocation: () -> NSPoint = { NSEvent.mouseLocation }
    /// The display to appear on, and the part of it that the menu bar and the Dock leave free.
    var screenFrames: (NSPoint) -> (all: NSRect, free: NSRect)? = { point in
        let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
        return screen.map { ($0.frame, $0.visibleFrame) }
    }
    var jump: (WindowEntry) -> Void = AppWindows.jump
    var openApp: (SwitcherApp) -> Void = SwitcherController.openInWorkspace
    var closeWindow: (WindowEntry, @escaping (AppWindows.CloseResult) -> Void) -> Void = AppWindows.close
    var performOnWindow: (AppWindows.WindowAction, WindowEntry.WindowRef) -> Void = AppWindows.perform
    var hideApp: (pid_t) -> Void = { NSRunningApplication(processIdentifier: $0)?.hide() }
    var quitApp: (pid_t) -> Void = { NSRunningApplication(processIdentifier: $0)?.terminate() }
    var loadTabs: (@escaping ([BrowserTab]) -> Void) -> AppWindows.Lookup = { BrowserTabs.load(report: $0) }
    var openTab: (BrowserTab, @escaping (Bool) -> Void) -> Void = { BrowserTabs.open($0, report: $1) }
    var previewsAllowed: () -> Bool = { WindowPreviews.isAllowed }
    var loadPreviews: ([CGWindowID], CGFloat, AppWindows.Lookup, @escaping (CGWindowID, CGImage) -> Void) -> Void = { ids, size, lookup, report in
        WindowPreviews.load(ids, maxPixels: size, lookup: lookup, report: report)
    }

    private let store: SwitcherStore
    /// False in the tests: everything happens but nothing appears.
    private let onScreen: Bool
    private lazy var panel = RingPanel()
    private lazy var hostingView = SwitcherHostingView(rootView: SwitcherView(model: model))
    private var screenFrame = NSRect.zero
    private var bounds = CGRect.zero
    private var stayOpen = false
    private var onlyApp: pid_t?
    /// Tells one showing from the next, for answers that come late.
    private var showing = 0
    /// The most entries there have been during this showing. The card only grows, so that things don't move about.
    private var mostEntries = 0
    private var releaseTimer: Timer?
    private var keyMonitor: Any?
    private var outsideClickMonitor: Any?
    /// Where the pointer was when the switcher opened or a key moved the selection. Until it moves, it selects nothing.
    private var stillPointer: CGPoint?
    private var previewLookup = AppWindows.Lookup()
    private var requestedPreviews: Set<CGWindowID> = []
    private var largeLookup: AppWindows.Lookup?
    private var tabLookup: AppWindows.Lookup?
    /// When a window or app was last closed, minimized, hidden or quit from here. macOS then hands the keyboard to
    /// some other window, which doesn't mean that the user has moved on.
    private var actedAt: TimeInterval = -.infinity
    private var scrollRemainder: CGFloat = 0

    init(store: SwitcherStore = .shared, onScreen: Bool = true) {
        self.store = store
        self.onScreen = onScreen
        super.init()
        store.observe { [weak self] pid in self?.windowsChanged(of: pid) }
        guard onScreen else { return }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.cancel() }
    }

    /// Starts following which windows are used, and gets everything ready to open quickly. To be called at launch;
    /// otherwise the first switch knows only the order the windows are stacked in.
    func start() {
        store.startTracking()
        guard onScreen, panel.contentView !== hostingView else { return }
        panel.delegate = self
        hostingView.onMove = { [weak self] in self?.pointerMoved(to: $0) }
        hostingView.onClick = { [weak self] in self?.clicked(at: $0) }
        hostingView.onMiddleClick = { [weak self] in self?.middleClicked(at: $0) }
        hostingView.onScroll = { [weak self] in self?.scrolled($0) }
        panel.contentView = hostingView
    }

    // MARK: - Showing and hiding

    /// - Parameters:
    ///   - stayOpen: false chooses as soon as the shortcut's modifiers are let go of.
    ///   - onlyApp: only this app's windows.
    ///   - backwards: starts at the other end.
    func show(stayOpen: Bool, onlyApp: pid_t? = nil, backwards: Bool = false) {
        guard !isVisible else { return advance(by: backwards ? -1 : 1) }
        // While an Open panel or alert is up, the switcher could not take clicks.
        if onScreen, NSApp?.modalWindow != nil { return }
        let pointer = pointerLocation()
        guard let frames = screenFrames(pointer) else { return }
        if onScreen { start() }

        let front = frontApp()
        store.reloadApps()
        store.noteFront(front)
        let entries = store.entries().filter { onlyApp == nil || $0.pid == onlyApp }
        guard !entries.isEmpty else { return }

        self.stayOpen = stayOpen
        self.onlyApp = onlyApp
        screenFrame = frames.all
        bounds = CGRect(x: frames.free.minX - frames.all.minX, y: frames.all.maxY - frames.free.maxY, width: frames.free.width, height: frames.free.height)
        showing += 1
        mostEntries = 0
        stillPointer = panelPoint(pointer)
        scrollRemainder = 0
        actedAt = -.infinity
        previewLookup = AppWindows.Lookup()
        requestedPreviews = []
        isVisible = true
        model.begin(entries, front: front, backwards: backwards)
        updateNote()
        updateLayout()
        updatePreviews()
        if onScreen { present() }
        debugLog("switcher: \(entries.count) entries, stayOpen=\(stayOpen)")
        // What is on screen by now is from last time.
        store.refresh(Array(Set(entries.map(\.pid))))
    }

    private func present() {
        panel.setFrame(screenFrame, display: false)
        panel.orderFrontRegardless()
        panel.makeKey()
        stopMonitors()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, self.isVisible else { return event }
            if event.type == .flagsChanged {
                self.checkRelease()
                return event
            }
            // Swallow every key meanwhile, so nothing beeps.
            self.handleKey(event)
            return nil
        }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.cancel() }
        guard !stayOpen else { return }
        // The keyboard's own word may get lost: when a password field takes over, or the keys went up while opening.
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in self?.checkRelease() }
        RunLoop.main.add(timer, forMode: .common)
        releaseTimer = timer
    }

    private func stopMonitors() {
        releaseTimer?.invalidate()
        releaseTimer = nil
        for monitor in [keyMonitor, outsideClickMonitor].compactMap({ $0 }) { NSEvent.removeMonitor(monitor) }
        keyMonitor = nil
        outsideClickMonitor = nil
    }

    private func hide() {
        guard isVisible else { return }
        isVisible = false
        stopMonitors()
        previewLookup.cancel()
        largeLookup?.cancel()
        tabLookup?.cancel()
        tabLookup = nil
        // Whatever else asks for windows now shouldn't have to wait behind these.
        store.cancelRefresh()
        model.previews = [:]
        model.large = nil
        guard onScreen else { return }
        panel.orderOut(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, !self.isVisible else { return }
            self.store.refreshMissing()
        }
    }

    func cancel() { hide() }

    /// Goes to what is selected.
    func commit() {
        guard isVisible else { return }
        let entry = model.selected
        // Close first, so the keyboard is free for the window that is about to come forward.
        hide()
        if let entry { go(to: entry) }
    }

    func checkRelease() {
        if isVisible, !stayOpen, !shortcutIsHeld() { commit() }
    }

    func go(to entry: SwitcherEntry) {
        store.noteUse(of: entry)
        switch entry.kind {
        case .window:
            if let window = entry.window, window.canOpen { jump(window) } else { openApp(entry.app) }
        case .app:
            openApp(entry.app)
        case .tab(let tab):
            openTab(tab) { [openApp] worked in if !worked { openApp(entry.app) } }
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard isVisible else { return }
        guard now() - actedAt < 1 else { return cancel() }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isVisible else { return }
            self.panel.makeKey()
        }
    }

    /// Like a click in the Dock: an app without windows usually opens one.
    private static func openInWorkspace(_ app: SwitcherApp) {
        guard let running = NSRunningApplication(processIdentifier: app.pid) else { return }
        guard let url = running.bundleURL else {
            running.unhide()
            running.activate(options: [])
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: - Contents

    private func windowsChanged(of pid: pid_t) {
        guard isVisible, onlyApp == nil || onlyApp == pid else { return }
        let selected = model.selectedID
        model.receive(store.entries(for: pid), for: pid)
        updateNote()
        updateLayout()
        updatePreviews()
        if model.selectedID != selected { updateLarge() }
    }

    private func updateNote() {
        let note = store.canJump ? nil : Loc.t("Allow Accessibility for Rondelle to see titles and reach each window",
                                               "允许 Rondelle 使用辅助功能，才能显示标题并切换到具体窗口")
        if model.note != note { model.note = note }
    }

    private func updateLayout() {
        mostEntries = max(mostEntries, model.entries.count)
        let shown = style == .previews && !previewsAllowed() ? .icons : style
        let layout = SwitcherLayout(count: mostEntries, style: shown, hasNote: model.note != nil, bounds: bounds)
        guard layout != model.layout else { return }
        model.layout = layout
        stillPointer = panelPoint(pointerLocation())
    }

    private func updatePreviews() {
        guard model.layout.style == .previews else { return }
        let ids = model.entries.compactMap { $0.window?.windowID }.filter { !requestedPreviews.contains($0) }
        guard !ids.isEmpty else { return }
        requestedPreviews.formUnion(ids)
        loadPreviews(ids, 720, previewLookup) { [weak self, previewLookup] id, image in
            guard let self, self.isVisible, self.previewLookup === previewLookup else { return }
            self.model.previews[id] = image
        }
    }

    private func updateLarge() {
        largeLookup?.cancel()
        largeLookup = nil
        guard model.isEnlarged, let id = model.selected?.window?.windowID else { return }
        if model.large?.id != id { model.large = model.previews[id].map { (id, $0) } }
        let lookup = AppWindows.Lookup()
        largeLookup = lookup
        loadPreviews([id], 2400, lookup) { [weak self] id, image in
            guard let self, self.largeLookup === lookup else { return }
            self.model.large = (id, image)
        }
    }

    // MARK: - Choosing

    func advance(by step: Int) {
        guard isVisible else { return }
        fromKeyboard { model.advance(by: step) }
    }

    private func fromKeyboard(_ change: () -> Void) {
        stillPointer = panelPoint(pointerLocation())
        change()
        updateLarge()
    }

    func handleKey(_ event: NSEvent) {
        // Which character it would be without ⌥, as that may be held all along.
        handleKey(Int(event.keyCode), characters: event.charactersIgnoringModifiers ?? "", modifiers: event.modifierFlags)
    }

    func handleKey(_ key: Int, characters: String = "", modifiers: NSEvent.ModifierFlags = []) {
        guard isVisible else { return }
        // While ⌘ keeps the switcher open, a letter is part of a name being typed. A name with a W in it mustn't close
        // anything, so then the commands take ⌥ as well.
        if modifiers.contains(.command), stayOpen || modifiers.contains(.option), handleCommand(key, characters) { return }
        switch key {
        case kVK_Escape:
            // One step at a time.
            if model.isEnlarged { model.isEnlarged = false; updateLarge() } else if !model.query.isEmpty { setQuery("") } else { cancel() }
        case kVK_Return, kVK_ANSI_KeypadEnter: commit()
        case kVK_Tab: advance(by: modifiers.contains(.shift) ? -1 : 1)
        case kVK_LeftArrow: fromKeyboard { model.move(.left) }
        case kVK_RightArrow: fromKeyboard { model.move(.right) }
        case kVK_UpArrow: fromKeyboard { model.move(.up) }
        case kVK_DownArrow: fromKeyboard { model.move(.down) }
        case kVK_Space:
            guard model.isEnlarged || previewsAllowed() else { return }
            model.isEnlarged.toggle()
            updateLarge()
        case kVK_Delete: if !model.query.isEmpty { setQuery(String(model.query.dropLast())) }
        default:
            // Whatever ⌘ or ⌃ is held for, it isn't typing, unless it is what keeps the switcher open.
            guard !characters.isEmpty, !stayOpen || modifiers.isDisjoint(with: [.command, .control]),
                  characters.allSatisfy({ $0.isLetter || $0.isNumber })
            else { return }
            setQuery(model.query + characters.lowercased())
        }
    }

    private func setQuery(_ query: String) {
        model.isEnlarged = false
        fromKeyboard { model.setQuery(query) }
        // Not before there is something to look for: listing them all takes a while, and may bring up macOS's question.
        guard !query.isEmpty, tabLookup == nil, onlyApp == nil else { return }
        let showing = showing
        tabLookup = loadTabs { [weak self] tabs in
            guard let self, self.isVisible, self.showing == showing else { return }
            let before = self.model.selectedID
            // The tab a window is showing gives it its title, so that one is in the list already.
            self.model.add(tabs: tabs.filter { !$0.isCurrent }.compactMap { tab in
                guard let app = self.store.apps.first(where: { $0.pid == tab.pid }) else { return nil }
                return SwitcherEntry(id: "tab-\(tab.pid)-\(tab.window)-\(tab.position)", app: app, kind: .tab(tab), title: tab.title.isEmpty ? tab.address : tab.title)
            })
            if self.model.selectedID != before { self.updateLarge() }
        }
    }

    /// What ⌘ and a letter do in any app, done to the selection. True when it was one of those.
    private func handleCommand(_ key: Int, _ characters: String) -> Bool {
        // By letter, since on some keyboards Q and W are elsewhere; by key where the letters aren't Latin.
        let byKey = [kVK_ANSI_W: "w", kVK_ANSI_M: "m", kVK_ANSI_Q: "q", kVK_ANSI_H: "h"]
        let letter = characters.unicodeScalars.allSatisfy(\.isASCII) && !characters.isEmpty ? characters.lowercased() : byKey[key]
        guard let letter, ["w", "m", "q", "h"].contains(letter) else { return false }
        guard let entry = model.selected else { return true }
        switch letter {
        case "w": close(entry)
        case "m":
            guard let window = entry.window, let ref = window.window, !window.isMinimized else { break }
            actedAt = now()
            performOnWindow(.minimize, ref)
            store.markMinimized(window, of: entry.pid)
        case "h":
            actedAt = now()
            hideApp(entry.pid)
            store.markHidden(entry.pid)
        default:
            // Like the Dock, never quit Finder. The others leave the list once they have really quit.
            guard entry.bundleID != "com.apple.finder" else { break }
            actedAt = now()
            quitApp(entry.pid)
        }
        return true
    }

    /// Closes a window and leaves the switcher open, for closing several.
    private func close(_ entry: SwitcherEntry) {
        guard let window = entry.window, window.window != nil, window.isClosable, !model.closing.contains(entry.id) else { return }
        model.closing.insert(entry.id)
        actedAt = now()
        let showing = showing
        closeWindow(window) { [weak self] result in
            guard let self else { return }
            let isStillUp = self.isVisible && self.showing == showing
            if isStillUp {
                self.actedAt = self.now()
                self.model.closing.remove(entry.id)
            }
            switch result {
            case .closed: self.store.remove(window, of: entry.pid)
            // The question may be on another desktop: go and see.
            case .asking:
                guard isStillUp else { return }
                self.hide()
                self.go(to: entry)
            case .stillOpen: break
            }
        }
    }

    // MARK: - Mouse

    /// Converts a screen point to the panel's coordinates (top-left origin).
    private func panelPoint(_ point: NSPoint) -> CGPoint {
        CGPoint(x: point.x - screenFrame.minX, y: screenFrame.maxY - point.y)
    }

    private func index(at point: CGPoint) -> Int? {
        model.isEnlarged ? nil : model.layout.index(at: point, firstLine: model.firstLine, count: model.visible.count)
    }

    func pointerMoved(to point: CGPoint) {
        // A nudge of the desk is not a move.
        if let still = stillPointer, hypot(point.x - still.x, point.y - still.y) < 3 { return }
        stillPointer = nil
        guard isVisible, let index = index(at: point), index != model.selectedIndex else { return }
        model.select(at: index)
        updateLarge()
    }

    func clicked(at point: CGPoint) {
        guard isVisible else { return }
        if model.isEnlarged { return commit() }
        guard model.layout.frame.contains(point) else { return cancel() }
        guard let index = index(at: point) else { return }
        model.select(at: index)
        commit()
    }

    func middleClicked(at point: CGPoint) {
        guard isVisible, let index = index(at: point) else { return }
        close(model.visible[index])
    }

    private func scrolled(_ event: NSEvent) {
        if event.phase == .began { scrollRemainder = 0 }
        // A trackpad counts in points, a mouse wheel in lines, or tenths of one when turned slowly.
        let delta = event.scrollingDeltaY
        guard delta != 0 else { return }
        scroll(by: event.hasPreciseScrollingDeltas ? delta : (delta > 0 ? max(delta, 1) : min(delta, -1)) * model.layout.cell.height)
    }

    /// Positive: towards the start.
    func scroll(by delta: CGFloat) {
        guard isVisible, !model.isEnlarged else { return }
        scrollRemainder += delta
        let lines = Int(scrollRemainder / model.layout.cell.height)
        guard lines != 0 else { return }
        scrollRemainder -= CGFloat(lines) * model.layout.cell.height
        model.scroll(by: -lines)
    }
}

/// Hosts the switcher and passes on what the mouse does. SwiftUI's own tracking only works in the active app, which
/// Rondelle isn't.
final class SwitcherHostingView: NSHostingView<SwitcherView> {
    /// All points have their origin at the top left.
    var onMove: ((CGPoint) -> Void)?
    var onClick: ((CGPoint) -> Void)?
    var onMiddleClick: ((CGPoint) -> Void)?
    var onScroll: ((NSEvent) -> Void)?
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    private func point(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return isFlipped ? point : CGPoint(x: point.x, y: bounds.height - point.y)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseMoved(with event: NSEvent) { onMove?(point(event)) }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { onClick?(point(event)) }
    override func otherMouseDown(with event: NSEvent) {}
    override func otherMouseUp(with event: NSEvent) { if event.buttonNumber == 2 { onMiddleClick?(point(event)) } }
    override func scrollWheel(with event: NSEvent) { onScroll?(event) }
}

/// Drawing only: the controller tracks the pointer, clicks and scrolling.
struct SwitcherView: View {
    @ObservedObject var model: SwitcherModel

    private var layout: SwitcherLayout { model.layout }

    var body: some View {
        GeometryReader { geometry in
            card.position(x: layout.frame.midX, y: layout.frame.midY)
            if model.isEnlarged, let entry = model.selected { enlarged(entry, in: geometry.size) }
        }
        .ignoresSafeArea()
    }

    private var card: some View {
        VStack(spacing: 0) {
            bar.frame(height: SwitcherLayout.barHeight, alignment: .top)
            grid.frame(width: CGFloat(layout.columns) * layout.cell.width, height: CGFloat(layout.lines) * layout.cell.height, alignment: .topLeading)
            if let note = model.note {
                Text(note)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(height: SwitcherLayout.noteHeight, alignment: .bottom)
            }
        }
        .padding(SwitcherLayout.padding)
        .frame(width: layout.frame.width, height: layout.frame.height)
        .background(RoundedRectangle(cornerRadius: 18).fill(.regularMaterial).shadow(color: .black.opacity(0.35), radius: 24, y: 10))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
        .overlay(alignment: .topTrailing) { scrollBar }
    }

    /// What was typed, or else the whole title of the selection, which the cells may cut short.
    private var bar: some View {
        HStack(spacing: 6) {
            if model.query.isEmpty {
                if let entry = model.selected {
                    Text(entry.appName).fontWeight(.semibold)
                    if !entry.title.isEmpty { Text(entry.title).foregroundStyle(.secondary).truncationMode(.middle) }
                }
            } else {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                Text(model.query)
            }
        }
        .font(.system(size: 14))
        .lineLimit(1)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var grid: some View {
        if model.visible.isEmpty {
            Text(Loc.t("Nothing found", "没有找到"))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(lines) { line in
                    HStack(spacing: 0) {
                        ForEach(line.entries) { cell(for: $0) }
                    }
                }
            }
        }
    }

    private struct Line: Identifiable {
        let id: Int
        let entries: [SwitcherEntry]
    }

    /// Only the lines showing now.
    private var lines: [Line] {
        let last = min(model.firstLine + layout.lines, (model.visible.count + layout.columns - 1) / layout.columns)
        guard model.firstLine < last else { return [] }
        return (model.firstLine..<last).map { line in
            Line(id: line, entries: Array(model.visible.dropFirst(line * layout.columns).prefix(layout.columns)))
        }
    }

    private func cell(for entry: SwitcherEntry) -> some View {
        Group {
            switch layout.style {
            case .previews: preview(of: entry)
            case .icons: icon(of: entry)
            case .titles: title(of: entry)
            }
        }
        .frame(width: layout.cell.width, height: layout.cell.height)
        .background(RoundedRectangle(cornerRadius: layout.style == .titles ? 8 : 12)
            .fill(Color.primary.opacity(entry.id == model.selectedID ? 0.15 : 0)))
        .opacity(model.closing.contains(entry.id) ? 0.4 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([entry.appName, entry.title, entry.label ?? ""].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(entry.id == model.selectedID ? [.isButton, .isSelected] : .isButton)
    }

    private func preview(of entry: SwitcherEntry) -> some View {
        VStack(spacing: 6) {
            Group {
                if let image = entry.window?.windowID.flatMap({ model.previews[$0] }) {
                    Image(decorative: image, scale: 2)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                        .opacity(entry.window?.isMinimized == true || entry.app.isHidden ? 0.7 : 1)
                } else {
                    appIcon(entry, size: layout.cell.height * 0.42)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 5) {
                appIcon(entry, size: 16)
                Text(entry.displayTitle).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                label(of: entry)
            }
            .frame(height: 18)
        }
        .padding(10)
    }

    private func icon(of entry: SwitcherEntry) -> some View {
        VStack(spacing: 3) {
            appIcon(entry, size: layout.cell.height * 0.55)
                .opacity(entry.window?.isMinimized == true || entry.app.isHidden || entry.isWindowless ? 0.6 : 1)
            Text(entry.displayTitle).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
            label(of: entry).frame(height: 12)
        }
        .padding(6)
    }

    private func title(of entry: SwitcherEntry) -> some View {
        HStack(spacing: 9) {
            appIcon(entry, size: 22)
            Text(entry.appName)
                .foregroundStyle(entry.title.isEmpty ? .primary : .secondary)
                .frame(width: entry.title.isEmpty ? nil : 130, alignment: .leading)
            Text(entry.title).truncationMode(.middle)
            Spacer(minLength: 0)
            label(of: entry)
        }
        .font(.system(size: 13))
        .lineLimit(1)
        .padding(.horizontal, 10)
    }

    @ViewBuilder private func label(of entry: SwitcherEntry) -> some View {
        Text(entry.label ?? "").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).fixedSize()
    }

    private func appIcon(_ entry: SwitcherEntry, size: CGFloat) -> some View {
        Image(nsImage: entry.icon ?? NSWorkspace.shared.icon(for: .applicationBundle))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
    }

    @ViewBuilder private var scrollBar: some View {
        let all = (model.visible.count + layout.columns - 1) / layout.columns
        if all > layout.lines {
            let height = CGFloat(layout.lines) * layout.cell.height, share = height / CGFloat(all)
            Capsule()
                .fill(Color.primary.opacity(0.25))
                .frame(width: 5, height: share * CGFloat(layout.lines))
                .padding(.top, SwitcherLayout.padding + SwitcherLayout.barHeight + share * CGFloat(model.firstLine))
                .padding(.trailing, 5)
        }
    }

    private func enlarged(_ entry: SwitcherEntry, in size: CGSize) -> some View {
        VStack(spacing: 10) {
            if let large = model.large, large.id == entry.window?.windowID {
                Image(decorative: large.image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                appIcon(entry, size: 160).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack(spacing: 7) {
                appIcon(entry, size: 20)
                Text(entry.displayTitle).font(.system(size: 14)).lineLimit(1).truncationMode(.middle)
                label(of: entry)
            }
        }
        .padding(16)
        .frame(maxWidth: size.width * 0.82, maxHeight: size.height * 0.82)
        .background(RoundedRectangle(cornerRadius: 18).fill(.thickMaterial).shadow(color: .black.opacity(0.4), radius: 30, y: 12))
        .position(x: layout.frame.midX, y: layout.frame.midY)
    }
}
