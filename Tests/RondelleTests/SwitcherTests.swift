import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Rondelle

private func app(_ pid: pid_t, _ name: String = "") -> SwitcherApp {
    SwitcherApp(pid: pid, name: name.isEmpty ? "App \(pid)" : name, bundleID: "test.\(pid)")
}

private func window(_ id: CGWindowID?, _ title: String, pid: pid_t = 1, row: Int = 0, canOpen: Bool = true) -> WindowEntry {
    let element = AXUIElementCreateSystemWide() // a stand-in; everything that would use it is faked
    return WindowEntry(id: row, title: title, place: .unknown, menuItem: canOpen ? element : nil,
                       window: id.map { WindowEntry.WindowRef(id: $0, pid: pid, element: element) }, windowID: id)
}

final class SwitcherOrderTests: XCTestCase {
    private func order(_ usage: WindowUsage, _ apps: [(pid_t, [WindowEntry]?)]) -> [String] {
        apps.flatMap { usage.entries(for: app($0.0), windows: $0.1) }.sorted { $0.precedes($1) }.map(\.id)
    }

    func testMostRecentlyUsedFirstAcrossApps() {
        var usage = WindowUsage()
        for (pid, id) in [(1, 11), (2, 21), (1, 12), (2, 22)] as [(pid_t, CGWindowID)] { usage.note(app: pid, window: id, at: usage.next()) }
        let apps: [(pid_t, [WindowEntry]?)] = [(1, [window(11, "a"), window(12, "b")]), (2, [window(21, "c"), window(22, "d")])]
        XCTAssertEqual(order(usage, apps), ["window-22", "window-12", "window-21", "window-11"])
        usage.note(app: 1, window: 11, at: usage.next())
        XCTAssertEqual(order(usage, apps), ["window-11", "window-22", "window-12", "window-21"])
        XCTAssertEqual(usage.current, 11)
    }

    func testAppsWithoutWindowsComeLast() {
        var usage = WindowUsage()
        usage.note(app: 2, window: 21, at: usage.next())
        usage.note(app: 1, window: nil, at: usage.next())
        XCTAssertEqual(order(usage, [(1, []), (2, [window(21, "c")])]), ["window-21", "app-1"])
        XCTAssertEqual(order(usage, [(1, nil), (2, [window(21, "c")])]), ["app-1", "window-21"], "not known yet, so it may well have some")
    }

    /// Without a word on which window it was, it is the one that was in front before.
    func testAnAppThatWasUsedBringsOneWindowAlong() {
        var usage = WindowUsage()
        usage.note(app: 1, window: 12, at: usage.next())
        usage.note(app: 2, window: 21, at: usage.next())
        usage.note(app: 1, window: nil, at: usage.next())
        XCTAssertEqual(order(usage, [(1, [window(11, "a"), window(12, "b")]), (2, [window(21, "c")])]), ["window-12", "window-21", "window-11"])
    }

    func testTheFirstGuessNeverOutranksWhatWasSeen() {
        var usage = WindowUsage()
        usage.note(app: 3, window: 31, at: usage.next())
        usage.seed([(1, 11), (2, 21), (1, 12), (3, 31)])
        XCTAssertEqual(order(usage, [(1, [window(12, "b"), window(11, "a")]), (2, [window(21, "c")]), (3, [window(31, "d")])]),
                       ["window-31", "window-11", "window-21", "window-12"])
    }

    /// The answer about a window comes a moment late, when the user has already moved on.
    func testALateAnswerKeepsItsPlace() {
        var usage = WindowUsage()
        let first = usage.next()
        usage.note(app: 1, window: nil, at: first)
        usage.note(app: 2, window: 21, at: usage.next())
        usage.note(app: 1, window: 11, at: first)
        XCTAssertEqual(order(usage, [(1, [window(11, "a")]), (2, [window(21, "c")])]), ["window-21", "window-11"])
        XCTAssertEqual(usage.current, 21)
    }

    func testEveryEntryHasItsOwnName() {
        let entries = WindowUsage().entries(for: app(1), windows: [window(nil, "Same"), window(nil, "Same"), window(7, "Same")])
        XCTAssertEqual(entries.map(\.id), ["1-Same", "1-Same#1", "window-7"])
    }
}

final class SwitcherModelTests: XCTestCase {
    private var usage = WindowUsage()
    private let model = SwitcherModel()

    private func windows(_ pid: pid_t, _ ids: CGWindowID...) -> [SwitcherEntry] {
        usage.entries(for: app(pid), windows: ids.map { window($0, "W\($0)", pid: pid) })
    }
    private func pending(_ pid: pid_t) -> [SwitcherEntry] { usage.entries(for: app(pid), windows: nil) }
    private func begin(_ entries: [SwitcherEntry], front: pid_t? = 1) {
        model.layout = SwitcherLayout(count: 20, style: .icons, bounds: CGRect(x: 0, y: 0, width: 1400, height: 900))
        model.begin(entries.sorted { $0.precedes($1) }, front: front)
    }
    private var ids: [String] { model.visible.map(\.id) }

    override func setUp() {
        for (pid, id) in [(3, 31), (2, 21), (1, 11)] as [(pid_t, CGWindowID)] { usage.note(app: pid, window: id, at: usage.next()) }
    }

    func testStartsAtThePreviousWindow() {
        begin(windows(1, 11) + windows(2, 21))
        XCTAssertEqual(model.selectedID, "window-21")
        begin(windows(1, 11) + windows(2, 21), front: 9)
        XCTAssertEqual(model.selectedID, "window-11", "the app in front has no windows, so the first is already another one")
        begin(windows(1, 11))
        XCTAssertEqual(model.selectedID, "window-11")
        model.begin(windows(1, 11) + windows(2, 21, 22), front: 1, backwards: true)
        XCTAssertEqual(model.selectedID, "window-22")
        begin([])
        XCTAssertNil(model.selected)
    }

    /// Nothing known at first: every answer arrives in the worst order.
    func testStreamingInNeverMovesTheSelection() {
        begin(pending(1) + pending(2) + pending(3))
        XCTAssertEqual(model.selectedID, "app-2")
        model.receive(windows(3, 32, 31), for: 3)
        XCTAssertEqual(ids, ["app-1", "app-2", "window-31", "window-32"])
        XCTAssertEqual(model.selectedIndex, 1)
        model.receive(windows(1, 11, 12), for: 1)
        XCTAssertEqual(ids.first, "window-11")
        XCTAssertEqual(model.selectedIndex, 1)
        model.receive(windows(2, 22, 21), for: 2)
        XCTAssertEqual(model.selectedID, "window-21", "the app's front window takes its place")
        XCTAssertEqual(model.selectedIndex, 1)
        XCTAssertEqual(Set(ids), ["window-11", "window-12", "window-21", "window-22", "window-31", "window-32"])
        XCTAssertEqual(ids.count, 6)
    }

    func testANewWindowNeverGoesBeforeTheSelection() {
        begin(windows(1, 11) + windows(2, 21) + windows(3, 31))
        usage.note(app: 3, window: 39, at: usage.next())
        model.receive(windows(3, 31, 39), for: 3)
        XCTAssertEqual(ids, ["window-11", "window-21", "window-39", "window-31"])
        XCTAssertEqual(model.selectedID, "window-21")
    }

    func testTheOrderStaysWhileOpen() {
        begin(windows(1, 11) + windows(2, 21) + windows(3, 31))
        usage.note(app: 3, window: 31, at: usage.next())
        model.receive(windows(3, 31), for: 3)
        XCTAssertEqual(ids, ["window-11", "window-21", "window-31"])
    }

    func testAnAppWithoutWindowsGoesToTheEndUnlessSelected() {
        begin(pending(1) + pending(2) + windows(3, 31))
        model.receive(usage.entries(for: app(1), windows: []), for: 1)
        XCTAssertEqual(ids, ["app-2", "window-31", "app-1"])
        XCTAssertEqual(model.selectedID, "app-2")
        model.receive(usage.entries(for: app(2), windows: []), for: 2)
        XCTAssertEqual(ids, ["app-2", "window-31", "app-1"])
    }

    func testWhenTheSelectionGoesItsNeighbourIsNext() {
        begin(windows(1, 11) + windows(2, 21, 22) + windows(3, 31))
        model.receive(windows(2, 22), for: 2)
        XCTAssertEqual(model.selectedID, ids[1])
        model.select(at: 2)
        model.receive([], for: 2)
        XCTAssertEqual(ids, ["window-11", "window-31"])
        XCTAssertEqual(model.selectedIndex, 1)
    }

    func testANewTitleKeepsTheWindow() {
        begin(windows(1, 11) + windows(2, 21))
        model.receive(usage.entries(for: app(2), windows: [window(21, "Another page", pid: 2)]), for: 2)
        XCTAssertEqual(model.selected?.title, "Another page")
    }

    func testGoesAroundBothWays() {
        begin(windows(1, 11) + windows(2, 21) + windows(3, 31))
        model.advance(by: 1)
        XCTAssertEqual(model.selectedIndex, 2)
        model.advance(by: 1)
        XCTAssertEqual(model.selectedIndex, 0)
        model.advance(by: -1)
        XCTAssertEqual(model.selectedIndex, 2)
        begin([])
        model.advance(by: 1)
        XCTAssertNil(model.selectedIndex)
    }

    func testSearch() {
        let entries = usage.entries(for: app(1, "Safari"), windows: [window(11, "Trip to Kyoto")])
            + usage.entries(for: app(2, "Notes"), windows: [window(21, "Shopping")]) + usage.entries(for: app(3, "微信"), windows: [window(31, "聊天")])
        begin(entries)
        model.setQuery("kyo")
        XCTAssertEqual(ids, ["window-11"])
        model.setQuery("not")
        XCTAssertEqual(model.selectedID, "window-21")
        model.setQuery("weix")
        XCTAssertEqual(ids, ["window-31"])
        model.setQuery("zzz")
        XCTAssertNil(model.selected)
        model.advance(by: 1)
        XCTAssertNil(model.selected)
        model.setQuery("sho")
        model.setQuery("")
        XCTAssertEqual(ids.count, 3)
        XCTAssertEqual(model.selectedID, "window-21", "back in the whole list, still on what was found")
    }

    func testWindowsFoundWhileSearching() {
        begin(windows(1, 11) + pending(2))
        model.setQuery("w2")
        XCTAssertNil(model.selected)
        model.receive(windows(2, 21, 22), for: 2)
        XCTAssertEqual(model.selectedID, "window-21")
        model.select(at: 1)
        model.receive(windows(2, 23, 21, 22), for: 2)
        XCTAssertEqual(model.selectedID, "window-22")
        XCTAssertEqual(ids.count, 3)
    }
}

final class SwitcherLayoutTests: XCTestCase {
    private let screens = [CGRect(x: 0, y: 25, width: 1440, height: 800), CGRect(x: 0, y: 0, width: 1024, height: 640), CGRect(x: 0, y: 30, width: 1080, height: 1890), CGRect(x: 0, y: 0, width: 5120, height: 1400)]

    func testFitsEveryScreenAndEveryEntryCanBeReached() {
        for bounds in screens {
            for style in SwitcherStyle.allCases {
                for count in [1, 2, 3, 7, 12, 30, 80, 300] {
                    let layout = SwitcherLayout(count: count, style: style, hasNote: true, bounds: bounds), name = "\(style) \(count) \(bounds.size)"
                    XCTAssertTrue(bounds.contains(layout.frame), name)
                    for index in [0, count / 2, count - 1] {
                        for from in [0, 3, 1000] {
                            let first = layout.firstLine(showing: index, from: from, count: count), line = index / layout.columns - first
                            XCTAssertTrue((0..<layout.lines).contains(line), name)
                            let point = CGPoint(x: layout.origin.x + (CGFloat(index % layout.columns) + 0.5) * layout.cell.width,
                                                y: layout.origin.y + (CGFloat(line) + 0.5) * layout.cell.height)
                            XCTAssertTrue(layout.frame.contains(point), name)
                            XCTAssertEqual(layout.index(at: point, firstLine: first, count: count), index, name)
                        }
                    }
                    XCTAssertNil(layout.index(at: CGPoint(x: layout.frame.midX, y: layout.frame.minY + 5), firstLine: 0, count: count), name)
                }
            }
        }
    }

    func testArrows() {
        let layout = SwitcherLayout(count: 10, style: .previews, bounds: CGRect(x: 0, y: 0, width: 1200, height: 800))
        XCTAssertEqual(layout.columns, 4) // lines of 4, 4 and 2
        XCTAssertEqual(layout.move(from: 9, .right, count: 10), 0)
        XCTAssertEqual(layout.move(from: 0, .left, count: 10), 9)
        XCTAssertEqual(layout.move(from: 1, .down, count: 10), 5)
        XCTAssertEqual(layout.move(from: 7, .down, count: 10), 9, "nothing right below: the last one")
        XCTAssertEqual(layout.move(from: 9, .down, count: 10), 1)
        XCTAssertEqual(layout.move(from: 1, .up, count: 10), 9)
        XCTAssertEqual(layout.move(from: 3, .up, count: 10), 7)
        XCTAssertEqual(layout.move(from: 2, .up, count: 3), 2, "only one line")
        let list = SwitcherLayout(count: 5, style: .titles, bounds: screens[0])
        XCTAssertEqual(list.move(from: 4, .down, count: 5), 0)
        XCTAssertEqual(list.move(from: 0, .up, count: 5), 4)
    }
}

/// The whole switcher with fake apps, windows, clock and keys. Nothing appears on screen.
final class SwitcherControllerTests: XCTestCase {
    private var store: SwitcherStore!
    private var switcher: SwitcherController!
    private var known: [pid_t: [WindowEntry]] = [:]
    private var reports: [pid_t: (AppWindows.Update) -> Void] = [:]
    private var asked: [pid_t] = [], log: [String] = []
    private var held = true, front: pid_t = 1, pointer = NSPoint(x: 5, y: 5), previews = false, time: TimeInterval = 100
    private var closeResult: ((AppWindows.CloseResult) -> Void)?

    override func setUp() {
        known = [1: [window(11, "One", pid: 1)], 2: [window(21, "Two", pid: 2), window(22, "Three", pid: 2, row: 1)], 3: []]
        store = SwitcherStore()
        store.loadApps = { [app(1), app(2), app(3)] }
        store.onScreenWindows = { [(1, 11), (2, 21)] }
        store.loadWindows = { [unowned self] pid, report in
            self.asked.append(pid)
            self.reports[pid] = report
            return AppWindows.Lookup()
        }
        switcher = SwitcherController(store: store, onScreen: false)
        switcher.shortcutIsHeld = { [unowned self] in self.held }
        switcher.frontApp = { [unowned self] in self.front }
        switcher.now = { [unowned self] in self.time }
        switcher.pointerLocation = { [unowned self] in self.pointer }
        switcher.screenFrames = { _ in (NSRect(x: 0, y: 0, width: 1440, height: 900), NSRect(x: 0, y: 0, width: 1440, height: 875)) }
        switcher.jump = { [unowned self] in self.log.append("jump \($0.windowID ?? 0)") }
        switcher.openApp = { [unowned self] in self.log.append("app \($0.pid)") }
        switcher.closeWindow = { [unowned self] window, report in
            self.log.append("close \(window.windowID ?? 0)")
            self.closeResult = report
        }
        switcher.performOnWindow = { [unowned self] _, ref in self.log.append("minimize \(ref.id)") }
        switcher.hideApp = { [unowned self] in self.log.append("hide \($0)") }
        switcher.quitApp = { [unowned self] in self.log.append("quit \($0)") }
        switcher.loadTabs = { [unowned self] _ in self.log.append("tabs"); return AppWindows.Lookup() }
        switcher.openTab = { [unowned self] tab, report in self.log.append("tab \(tab.position)"); report(false) }
        switcher.previewsAllowed = { [unowned self] in self.previews }
        switcher.loadPreviews = { [unowned self] ids, size, _, _ in self.log.append("previews \(ids.map(String.init).joined(separator: ",")) \(Int(size))") }
    }

    override func tearDown() {
        switcher?.cancel()
        switcher = nil
        store = nil
    }

    private func answer(_ pids: pid_t...) {
        for pid in pids { reports[pid]?(.entries(known[pid] ?? [], canJump: true)) }
    }

    /// Opens with everything known already.
    private func open(stayOpen: Bool = false, onlyApp: pid_t? = nil, backwards: Bool = false) {
        switcher.show(stayOpen: stayOpen, onlyApp: onlyApp, backwards: backwards)
        answer(1, 2, 3)
    }

    private var ids: [String] { switcher.model.visible.map(\.id) }
    private func key(_ key: Int, _ characters: String = "", _ modifiers: NSEvent.ModifierFlags = []) { switcher.handleKey(key, characters: characters, modifiers: modifiers) }
    private func point(of index: Int) -> CGPoint {
        let layout = switcher.model.layout
        return CGPoint(x: layout.origin.x + (CGFloat(index % layout.columns) + 0.5) * layout.cell.width, y: layout.origin.y + (CGFloat(index / layout.columns) + 0.5) * layout.cell.height)
    }

    func testOpensBeforeAnyAnswerAndGoesOnRelease() {
        switcher.show(stayOpen: false)
        XCTAssertTrue(switcher.isVisible)
        XCTAssertEqual(ids, ["app-1", "app-2", "app-3"])
        XCTAssertEqual(Set(asked), [1, 2, 3])
        switcher.checkRelease()
        XCTAssertTrue(switcher.isVisible)
        held = false
        switcher.checkRelease()
        XCTAssertFalse(switcher.isVisible)
        XCTAssertEqual(log, ["app 2"])
        switcher.commit()
        XCTAssertEqual(log, ["app 2"], "only once")
    }

    func testSwitchingBackAndForth() {
        open()
        XCTAssertEqual(ids, ["window-11", "window-21", "window-22", "app-3"])
        switcher.commit()
        front = 2
        switcher.show(stayOpen: false)
        XCTAssertEqual(ids, ["window-21", "window-11", "window-22", "app-3"], "remembered from last time")
        switcher.commit()
        XCTAssertEqual(log, ["jump 21", "jump 11"])
    }

    func testShowingAgainStepsOn() {
        open()
        switcher.show(stayOpen: false)
        XCTAssertEqual(switcher.model.selectedID, "window-22")
        switcher.show(stayOpen: false, backwards: true)
        switcher.advance(by: -2)
        XCTAssertEqual(switcher.model.selectedID, "app-3")
        switcher.commit()
        XCTAssertEqual(log, ["app 3"])
    }

    func testStayingOpenIgnoresTheModifiers() {
        held = false
        open(stayOpen: true)
        switcher.checkRelease()
        XCTAssertTrue(switcher.isVisible)
        key(kVK_Return)
        XCTAssertEqual(log, ["jump 21"])
    }

    func testOnlyOneApp() {
        open(onlyApp: 2)
        XCTAssertEqual(ids, ["window-21", "window-22"])
        XCTAssertEqual(asked, [2])
        switcher.cancel()
        switcher.show(stayOpen: false, onlyApp: 99)
        XCTAssertFalse(switcher.isVisible, "nothing to show, so the key isn't swallowed either")
        XCTAssertEqual(log, [])
    }

    func testAnswersAfterClosingChangeNothingOnScreen() {
        switcher.show(stayOpen: false)
        switcher.cancel()
        answer(1, 2)
        XCTAssertEqual(ids, ["app-1", "app-2", "app-3"])
    }

    func testTypingSearchesAndEscapeGoesStepByStep() {
        open(stayOpen: true)
        key(kVK_ANSI_T, "T", .shift)
        key(kVK_ANSI_W, "w")
        XCTAssertEqual(ids, ["window-21"])
        XCTAssertEqual(log, ["tabs"], "looked up once, and only now")
        key(kVK_Escape)
        XCTAssertEqual(ids.count, 4)
        key(kVK_ANSI_C, "c", .command)
        XCTAssertEqual(switcher.model.query, "")
        key(kVK_Escape)
        XCTAssertFalse(switcher.isVisible)
    }

    /// With ⌘Tab, ⌘ is down all along.
    func testTypingWhileTheShortcutIsHeld() {
        open()
        key(kVK_ANSI_O, "o", .command)
        key(kVK_ANSI_N, "n", .command)
        XCTAssertEqual(switcher.model.query, "on")
        XCTAssertEqual(ids.first, "window-11")
        key(kVK_Delete, "\u{7f}", .command)
        XCTAssertEqual(switcher.model.query, "o")
    }

    func testAWMHAndQInANameDoNothingElse() {
        open()
        for (code, letter) in [(kVK_ANSI_W, "w"), (kVK_ANSI_H, "h"), (kVK_ANSI_Q, "q"), (kVK_ANSI_M, "m")] { key(code, letter, .command) }
        XCTAssertEqual(switcher.model.query, "whqm")
        XCTAssertEqual(log, ["tabs"], "looked for, and nothing closed, hidden or quit")
    }

    func testTheOrderStartsAfreshWhenNothingWasFollowed() {
        let store = SwitcherStore()
        store.loadApps = { [1, 2, 3].map { SwitcherApp(pid: $0, name: "\($0)", bundleID: nil, icon: nil) } }
        store.loadWindows = { _, _ in AppWindows.Lookup() }
        store.onScreenWindows = { [(1, 11), (2, 21), (3, 31)] }
        store.startTracking()
        store.stopTracking()
        store.onScreenWindows = { [(3, 31), (1, 11), (2, 21)] }
        store.startTracking()
        XCTAssertEqual(store.entries().map(\.pid), [3, 1, 2])
        store.stopTracking()
    }

    func testAnAppThatDoesNotAnswerKeepsItsWindows() {
        let store = SwitcherStore()
        let app = SwitcherApp(pid: 7, name: "Busy", bundleID: nil, icon: NSImage(), isHidden: false)
        var answer = AppWindows.Update.entries([WindowEntry(id: 0, title: "Report", place: .unknown, menuItem: nil, windowID: 21)], canJump: true)
        store.loadApps = { [app] }
        store.loadWindows = { _, report in report(answer); return AppWindows.Lookup() }
        store.reloadApps()
        store.refresh([7])
        answer = .noAnswer(AppWindows.untitledEntries([.init(id: 21, desktop: nil), .init(id: 22, desktop: nil)]))
        store.refresh([7])
        XCTAssertEqual(store.entries(for: 7).map(\.title), ["Report"])
        store.loadApps = { [] }
        store.reloadApps()
        store.loadApps = { [app] }
        store.reloadApps()
        store.refresh([7])
        XCTAssertEqual(store.entries(for: 7).map(\.id).sorted(), ["window-21", "window-22"], "never heard from: at least the windows")
    }

    func testTabsAreFoundByTypingOnly() {
        let tab = { BrowserTab(browser: .safari, pid: 2, window: "1", windowPosition: 1, position: $0, title: $1, address: "", isCurrent: $0 == 1) }
        switcher.loadTabs = { report in
            report([tab(1, "Kyoto map"), tab(2, "Kyoto hotels")])
            return AppWindows.Lookup()
        }
        open(stayOpen: true)
        key(kVK_ANSI_K, "k")
        XCTAssertEqual(ids, ["tab-2-1-2"], "the tab a window shows is there as that window")
        key(kVK_Return)
        XCTAssertEqual(log, ["tab 2", "app 2"], "couldn't go to the tab: at least to the browser")
    }

    func testClosing() {
        open()
        key(kVK_ANSI_W, "w", [.command, .option])
        XCTAssertEqual(switcher.model.closing, ["window-21"])
        key(kVK_ANSI_W, "w", [.command, .option])
        XCTAssertEqual(log, ["close 21"], "once is enough")
        closeResult?(.closed)
        XCTAssertEqual(ids, ["window-11", "window-22", "app-3"])
        XCTAssertEqual(switcher.model.selectedID, "window-22")
        XCTAssertTrue(switcher.isVisible)

        switcher.middleClicked(at: point(of: 1))
        closeResult?(.closed)
        XCTAssertEqual(ids.count, 3)
        XCTAssertEqual(Set(ids), ["window-11", "app-3", "app-2"], "the app is still running")
    }

    func testClosingThatRaisesAQuestionGoesThere() {
        open()
        key(kVK_ANSI_W, "w", [.command, .option])
        closeResult?(.asking)
        XCTAssertFalse(switcher.isVisible)
        XCTAssertEqual(log, ["close 21", "jump 21"])
        open()
        key(kVK_ANSI_W, "w", [.command, .option])
        switcher.cancel()
        closeResult?(.asking)
        XCTAssertEqual(log, ["close 21", "jump 21", "close 21"], "the user has moved on")
    }

    func testMinimizeHideQuit() {
        open()
        key(kVK_ANSI_M, "m", [.command, .option])
        XCTAssertEqual(switcher.model.selected?.window?.isMinimized, true)
        key(kVK_ANSI_M, "m", [.command, .option])
        key(kVK_ANSI_H, "h", [.command, .option])
        XCTAssertEqual(switcher.model.selected?.app.isHidden, true)
        key(kVK_ANSI_A, "q", [.command, .option]) // the key where Q is on a French keyboard
        XCTAssertEqual(log, ["minimize 21", "hide 2", "quit 2"])
        XCTAssertEqual(ids.count, 4, "stays until it has quit")
        store.forget(2)
        XCTAssertEqual(ids, ["window-11", "app-3"])
        XCTAssertTrue(switcher.isVisible)
    }

    func testFinderIsNeverQuit() {
        store.loadApps = { [SwitcherApp(pid: 1, name: "Finder", bundleID: "com.apple.finder")] }
        open()
        key(kVK_ANSI_Q, "q", [.command, .option])
        XCTAssertEqual(log, [])
    }

    func testThePointerSelectsOnlyOnceItMoves() {
        open()
        let p = point(of: 2)
        pointer = NSPoint(x: p.x, y: 900 - p.y)
        key(kVK_Tab, "\t", .shift)
        XCTAssertEqual(switcher.model.selectedIndex, 0)
        switcher.pointerMoved(to: CGPoint(x: p.x + 1, y: p.y))
        XCTAssertEqual(switcher.model.selectedIndex, 0)
        switcher.pointerMoved(to: CGPoint(x: p.x + 5, y: p.y))
        XCTAssertEqual(switcher.model.selectedIndex, 2)
        switcher.clicked(at: point(of: 1))
        XCTAssertEqual(log, ["jump 21"])
        open()
        switcher.clicked(at: CGPoint(x: 1, y: 1))
        XCTAssertFalse(switcher.isVisible)
        XCTAssertEqual(log, ["jump 21"])
    }

    func testScrollingStopsAtTheEnds() {
        known[2] = (0..<400).map { window(CGWindowID(100 + $0), "W\($0)", pid: 2, row: $0) }
        open(stayOpen: true)
        let model = switcher.model
        XCTAssertEqual(model.firstLine, 0)
        switcher.scroll(by: -model.layout.cell.height * 1.5)
        XCTAssertEqual(model.firstLine, 1)
        switcher.scroll(by: -model.layout.cell.height * 0.5)
        XCTAssertEqual(model.firstLine, 2)
        switcher.scroll(by: -1_000_000)
        XCTAssertEqual(model.firstLine, model.layout.lastFirstLine(count: 402))
        switcher.scroll(by: 1_000_000)
        XCTAssertEqual(model.firstLine, 0)
        switcher.advance(by: -2)
        XCTAssertEqual(model.selectedIndex, 401)
        XCTAssertEqual(model.firstLine, model.layout.lastFirstLine(count: 402), "the selection is always in view")
    }

    func testPicturesOnlyWithPermission() {
        open()
        XCTAssertEqual(switcher.model.layout.style, .icons)
        key(kVK_Space, " ")
        XCTAssertFalse(switcher.model.isEnlarged)
        switcher.cancel()
        previews = true
        switcher.show(stayOpen: true)
        XCTAssertEqual(switcher.model.layout.style, .previews)
        answer(1, 2, 3)
        XCTAssertEqual(log, ["previews 11,21,22 720"], "each once")
        key(kVK_Space, " ")
        XCTAssertTrue(switcher.model.isEnlarged)
        XCTAssertEqual(log.last, "previews 21 2400")
        key(kVK_RightArrow)
        XCTAssertEqual(log.last, "previews 22 2400")
        key(kVK_Escape)
        XCTAssertFalse(switcher.model.isEnlarged)
        XCTAssertTrue(switcher.isVisible)
    }

    func testWithoutAccessibilityTheAppIsTheBestThereIs() {
        switcher.show(stayOpen: false)
        XCTAssertNil(switcher.model.note)
        reports[2]?(.entries([window(21, "", pid: 2, canOpen: false)], canJump: false))
        XCTAssertNotNil(switcher.model.note)
        switcher.commit()
        XCTAssertEqual(log, ["app 2"])
    }

    func testTheCardNeverShrinksWhileOpen() {
        known[2] = (0..<30).map { window(CGWindowID(100 + $0), "W\($0)", pid: 2, row: $0) }
        open(stayOpen: true)
        let before = switcher.model.layout
        key(kVK_ANSI_O, "o")
        XCTAssertEqual(switcher.model.layout, before)
        store.forget(2)
        XCTAssertEqual(switcher.model.layout, before)
    }
}

final class WindowSidebarTests: XCTestCase {
    func testGroupsKeepTheirPlaces() {
        var usage = WindowUsage()
        usage.note(app: 2, window: 21, at: usage.next())
        let windows: [pid_t: [WindowEntry]] = [1: [window(12, "b"), window(11, "a")], 2: [window(21, "c")], 3: []]
        let groups = WindowSidebarGroup.all(apps: [app(1), app(2), app(3), app(4)]) { usage.entries(for: $0, windows: windows[$0.pid]) }
        XCTAssertEqual(groups.map(\.id), [1, 2])
        XCTAssertEqual(groups[0].windows.map(\.id), ["window-12", "window-11"])
    }

    func testStaysAtItsEdge() {
        let screen = NSRect(x: 100, y: 50, width: 1000, height: 700)
        for isExpanded in [false, true] {
            for groups in [[], [3, 1], [40, 40]] {
                XCTAssertEqual(WindowSidebar.frame(groups: groups, edge: .left, isExpanded: isExpanded, screen: screen).minX, 100)
                let right = WindowSidebar.frame(groups: groups, edge: .right, isExpanded: isExpanded, screen: screen)
                XCTAssertEqual(right.maxX, 1100)
                XCTAssertTrue(screen.contains(right))
            }
        }
    }
}
