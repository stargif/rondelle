import AppKit
import XCTest
@testable import Rondelle

final class DesktopTests: XCTestCase {
    /// Numbers run on across displays, like in Mission Control, and full-screen apps don't take one.
    func testNumbering() {
        let parsed = Desktop.parse([
            ["Current Space": ["ManagedSpaceID": 5], "Spaces": [["ManagedSpaceID": 5, "type": 0], ["ManagedSpaceID": 40, "type": 4], ["ManagedSpaceID": 1, "type": 0]]],
            ["Current Space": ["ManagedSpaceID": 9], "Spaces": [["ManagedSpaceID": 8, "type": 0], ["ManagedSpaceID": 9, "type": 0]]],
        ])
        XCTAssertEqual(parsed[5], Desktop(number: 1, isFullScreen: false, isCurrent: true))
        XCTAssertEqual(parsed[40], Desktop(number: 1, isFullScreen: true, isCurrent: false))
        XCTAssertEqual(parsed[1], Desktop(number: 2, isFullScreen: false, isCurrent: false))
        XCTAssertEqual(parsed[8], Desktop(number: 3, isFullScreen: false, isCurrent: false))
        XCTAssertEqual(parsed[9], Desktop(number: 4, isFullScreen: false, isCurrent: true))
        XCTAssertTrue(Desktop.parse([["nonsense": 1]]).isEmpty)
    }
}

final class WindowMatchingTests: XCTestCase {
    private let one = Desktop(number: 1, isFullScreen: false, isCurrent: true)
    private let two = Desktop(number: 2, isFullScreen: false, isCurrent: false)
    private let three = Desktop(number: 3, isFullScreen: false, isCurrent: false)
    private func known(_ list: (CGWindowID, Desktop?)...) -> [AppWindows.Known] { list.map { .init(id: $0.0, desktop: $0.1) } }

    func testVisibleWindowsMatchByTitleAndTheLastOneByElimination() {
        // Chrome's window titles carry a suffix its menu leaves out.
        let places = AppWindows.matchPlaces(
            menuTitles: ["Mail", "News", "Docs"],
            visible: [("Docs - Google Chrome", 11), ("Mail - Google Chrome", 10)],
            known: known((10, one), (11, one), (12, two)))
        XCTAssertEqual(places, [.desktop(one), .desktop(two), .desktop(one)])
    }

    func testTwoHiddenWindowsOnDifferentDesktopsAreNotGuessed() {
        let places = AppWindows.matchPlaces(menuTitles: ["A", "B", "C"], visible: [("A", 1)], known: known((1, one), (2, two), (3, three)))
        XCTAssertEqual(places, [.desktop(one), .elsewhere, .elsewhere])
    }

    func testChromeTitlesWhileATabPlaysSound() {
        let places = AppWindows.matchPlaces(
            menuTitles: ["“Home / X”🔊", "Pricing · Docs", "Inbox (3)"],
            visible: [("Home / X - Google Chrome", 1), ("Inbox (3) - Google Chrome", 2)],
            known: known((1, one), (2, one), (3, three)))
        XCTAssertEqual(places, [.desktop(one), .desktop(three), .desktop(one)])
    }

    func testSameTitlesAreNotGuessed() {
        // One "Downloads" is visible, but either entry could be the visible one.
        let places = AppWindows.matchPlaces(menuTitles: ["Downloads", "Downloads"], visible: [("Downloads", 1)], known: known((1, one), (2, two)))
        XCTAssertEqual(places, [.unknown, .unknown])
    }

    func testAMinimizedWindowIsNotGivenAnotherWindowsDesktop() {
        // The menu also lists minimized windows, which the window server's list leaves out.
        let places = AppWindows.matchPlaces(menuTitles: ["A", "B", "Minimized"], visible: [("A", 1)], known: known((1, one), (2, two)))
        XCTAssertEqual(places, [.desktop(one), .unknown, .unknown])
    }

    /// "Notes 2" being visible says nothing about where "Notes" is.
    func testATitleThatStartsLikeAnother() {
        for _ in 0..<20 {
            let places = AppWindows.matchPlaces(
                menuTitles: ["Notes", "Notes 2"], visible: [("Notes 2 - App", 1)], known: known((1, one), (2, two)))
            XCTAssertEqual(places, [.desktop(two), .desktop(one)])
            let unclear = AppWindows.matchPlaces(
                menuTitles: ["A", "A - B"], visible: [("A - B - App", 1)], known: known((1, one), (2, two)))
            XCTAssertEqual(unclear, [.unknown, .unknown])
        }
    }

    func testNothingVisible() {
        XCTAssertEqual(AppWindows.matchPlaces(menuTitles: ["A", "B"], visible: [], known: known((1, two), (2, two))), [.desktop(two), .desktop(two)])
        XCTAssertEqual(AppWindows.matchPlaces(menuTitles: [], visible: [], known: known((1, two))), [])
    }
}

final class WindowCardLayoutTests: XCTestCase {
    /// For every icon of every ring size, anywhere on screen: the list finds a spot, stays on screen, and
    /// covers no icon, neither its own nor a neighbour's.
    func testStaysOnScreenAndCoversNoIcon() {
        for bounds in [CGRect(x: 8, y: 41, width: 1496, height: 860), CGRect(x: 8, y: 33, width: 1264, height: 700)] {
            for count in 1...AppProvider.maxItems {
                let ring = RingLayout(count: count), margin = ring.discDiameter / 2 + 8
                for cx in [bounds.minX + margin, bounds.midX, bounds.maxX - margin] {
                    for cy in [bounds.minY + margin, bounds.midY, bounds.maxY - margin] {
                        let icons = ring.positions.map { CGPoint(x: cx + $0.x, y: cy + $0.y) }
                        for i in icons.indices {
                            for windows in [2, 5, 30] {
                                guard let card = WindowCardLayout(windowCount: windows, hasNote: true, index: i, icons: icons, bounds: bounds)
                                else { XCTFail("no spot: \(count) apps, icon \(i), \(windows) windows"); continue }
                                XCTAssertTrue(bounds.contains(card.frame))
                                XCTAssertTrue(icons.allSatisfy { card.distance(from: $0) > RingLayout.hitRadius }, "covers an icon")
                            }
                        }
                    }
                }
            }
        }
    }

    func testRows() throws {
        let card = try XCTUnwrap(WindowCardLayout(windowCount: 3, hasNote: true, index: 0, icons: [CGPoint(x: 500, y: 300)], bounds: CGRect(x: 0, y: 0, width: 1500, height: 900)))
        let x = card.frame.midX, top = card.frame.minY + WindowCardLayout.padding
        XCTAssertNil(card.row(at: CGPoint(x: x, y: top - 1)))
        XCTAssertEqual(card.row(at: CGPoint(x: x, y: top + 1)), 0)
        XCTAssertEqual(card.row(at: CGPoint(x: x, y: top + 2.5 * WindowCardLayout.rowHeight)), 2)
        XCTAssertNil(card.row(at: CGPoint(x: x, y: top + 3.2 * WindowCardLayout.rowHeight))) // the note
        XCTAssertNil(card.row(at: CGPoint(x: card.frame.minX - 1, y: top + 1)))
    }
}

/// Hovering, choosing and leaving, with a fake mouse, clock and window list.
final class WindowListFlowTests: XCTestCase {
    private var ring: RingController!
    private var pointer = NSPoint.zero
    private var time: TimeInterval = 100
    private var opened: [String] = [], jumped: [Int] = [], permissionRequests = 0
    private var report: ((AppWindows.Update) -> Void)?
    private var lookups: [String] = []
    private var taps = 0
    private var center = NSPoint.zero

    override func setUpWithError() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main, "needs a display")
        center = NSPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY)
        pointer = center
        ring = RingController()
        ring.pointerLocation = { [unowned self] in self.pointer }
        ring.movePointer = { [unowned self] in self.pointer = $0 }
        ring.mouseIsDown = { false }
        ring.now = { [unowned self] in self.time }
        ring.openApp = { [unowned self] in self.opened.append($0.id) }
        ring.jump = { [unowned self] in self.jumped.append($0.id) }
        ring.requestPermission = { [unowned self] in self.permissionRequests += 1 }
        ring.tap = { [unowned self] in self.taps += 1 }
        ring.loadWindows = { [unowned self] item, report in
            self.lookups.append(item.id)
            self.report = report
            return AppWindows.Lookup()
        }
        let url = URL(fileURLWithPath: AppProvider.finderPath)
        ring.loadApps = { (0..<8).map { AppItem(id: "app\($0)", name: "App \($0)", url: url, icon: NSImage(), isRunning: $0 != 5, isPinned: true) } }
        ring.show(at: center)
    }

    override func tearDown() {
        ring?.hide(immediately: true)
        ring = nil
    }

    private func poll() { RunLoop.main.run(until: Date().addingTimeInterval(0.06)) }
    private func moveTo(panel p: CGPoint) {
        let c = ring.model.center
        pointer = NSPoint(x: center.x + p.x - c.x, y: center.y - (p.y - c.y))
    }
    private func hover(_ i: Int) {
        let p = ring.model.layout.positions[i], c = ring.model.center
        moveTo(panel: CGPoint(x: c.x + p.x, y: c.y + p.y))
        poll()
    }
    private func entries(_ n: Int, jumpable: Bool = true) -> [WindowEntry] {
        (0..<n).map { WindowEntry(id: $0, title: "W\($0)", place: .unknown, menuItem: jumpable ? AXUIElementCreateSystemWide() : nil) }
    }
    private func openCard(_ i: Int, windows: Int, jumpable: Bool = true) {
        hover(i)
        report?(.count(windows))
        report?(.entries(entries(windows, jumpable: jumpable), canJump: jumpable))
        time += 0.3
        poll()
    }
    private func moveToRow(_ row: Int) throws {
        let card = try XCTUnwrap(ring.model.card)
        moveTo(panel: CGPoint(x: card.frame.midX, y: card.frame.minY + WindowCardLayout.padding + (CGFloat(row) + 0.5) * WindowCardLayout.rowHeight))
        poll()
    }

    func testHoverShowsTheCountThenTheListOnceSettled() {
        hover(1)
        report?(.count(3))
        XCTAssertEqual(ring.model.windowCount, 3)
        report?(.entries(entries(3), canJump: true))
        XCTAssertNil(ring.model.card, "must not pop up while the pointer is only passing by")
        time += 0.3
        poll()
        XCTAssertEqual(ring.model.card?.rowCount, 3)
    }

    func testClickingARowJumpsToThatWindow() throws {
        openCard(1, windows: 3)
        try moveToRow(2)
        XCTAssertEqual(ring.model.hoveredRow, 2)
        XCTAssertEqual(ring.model.hoveredIndex, 1, "the app stays selected while its list is in use")
        ring.model.onTap?()
        XCTAssertEqual(jumped, [2])
        XCTAssertEqual(opened, [])
        XCTAssertFalse(ring.isVisible)
    }

    func testClickingTheIconStillOpensTheApp() {
        openCard(1, windows: 3)
        ring.model.onTap?()
        XCTAssertEqual(opened, ["app1"])
        XCTAssertEqual(jumped, [])
    }

    func testOneWindowShowsNoList() {
        openCard(1, windows: 1)
        XCTAssertEqual(ring.model.windowCount, 1)
        XCTAssertNil(ring.model.card)
    }

    func testWithoutPermissionARowAsksForIt() throws {
        openCard(1, windows: 2, jumpable: false)
        XCTAssertNotNil(ring.model.windowNote)
        try moveToRow(0)
        ring.model.onTap?()
        XCTAssertEqual(permissionRequests, 1)
        XCTAssertEqual(jumped, [])
    }

    func testALateAnswerForAnotherAppIsDropped() {
        hover(1)
        let late = report
        hover(2)
        late?(.count(9))
        late?(.entries(entries(9), canJump: true))
        time += 0.3
        poll()
        XCTAssertEqual(ring.model.windowCount, 0)
        XCTAssertNil(ring.model.card)
    }

    /// Points on the straight line from an app's icon to its list.
    private func towardCard(_ i: Int, _ t: CGFloat) throws -> CGPoint {
        let f = try XCTUnwrap(ring.model.card).frame
        let p = ring.model.layout.positions[i], c = ring.model.center
        return CGPoint(x: c.x + p.x + (f.midX - c.x - p.x) * t, y: c.y + p.y + (f.midY - c.y - p.y) * t)
    }

    func testCrossingOtherAppsOnTheWayToTheListKeepsIt() throws {
        for i in [0, 1, 2, 3, 4, 6, 7] {
            openCard(i, windows: 3)
            let end = try towardCard(i, 1)
            for step in 1...6 {
                moveTo(panel: try towardCard(i, CGFloat(step) / 6))
                time += 0.05
                poll()
                XCTAssertEqual(ring.model.hoveredIndex, i, "app \(i), step \(step)")
            }
            XCTAssertTrue(try XCTUnwrap(ring.model.card).contains(end))
            pointer = center; time += 1; poll(); poll()
            time += 1; poll()
        }
    }

    func testRestingOnAnotherAppSwitchesToIt() {
        openCard(1, windows: 3)
        hover(5)
        time += 0.3
        poll()
        XCTAssertEqual(ring.model.hoveredIndex, 5)
        XCTAssertNil(ring.model.card)
    }

    func testClickingEmptySpaceNeverOpensTheAppJustLeft() {
        openCard(1, windows: 3)
        pointer = center
        poll()
        ring.model.onTap?()
        XCTAssertEqual(opened, [])
        XCTAssertEqual(jumped, [])
        XCTAssertFalse(ring.isVisible)
    }

    func testClickingTheNoteAsksForPermission() throws {
        openCard(1, windows: 2, jumpable: false)
        let card = try XCTUnwrap(ring.model.card)
        moveTo(panel: CGPoint(x: card.frame.midX, y: card.frame.maxY - 15))
        poll()
        ring.model.onTap?()
        XCTAssertEqual(permissionRequests, 1)
        XCTAssertFalse(ring.isVisible)
    }

    func testLeavingClosesTheListAfterAMoment() {
        openCard(1, windows: 3)
        pointer = center
        poll()
        time += 0.4
        poll()
        XCTAssertNil(ring.model.card)
        XCTAssertNil(ring.model.hoveredIndex)
    }

    func testTapsOncePerAppAndPerRow() throws {
        XCTAssertEqual(taps, 1, "the ring opening")
        openCard(1, windows: 3)
        XCTAssertEqual(taps, 2)
        poll()
        XCTAssertEqual(taps, 2, "none while the pointer rests")
        try moveToRow(0)
        try moveToRow(1)
        XCTAssertEqual(taps, 4)
    }

    func testAppsThatAreNotRunningAreNotLookedUp() {
        hover(5)
        XCTAssertEqual(lookups, [])
    }

    func testClosingTheRingForgetsTheList() {
        openCard(1, windows: 3)
        ring.hide(immediately: true)
        XCTAssertNil(ring.model.card)
        report?(.entries(entries(4), canJump: true))
        XCTAssertNil(ring.model.card)
    }
}

/// Reads the real windows on this Mac. Prints only numbers, never titles.
final class LiveWindowTests: XCTestCase {
    func testCountsAgreeWithTheWindowMenus() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RONDELLE_LIVE"] != nil, "set RONDELLE_LIVE=1 to run")
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            let start = ProcessInfo.processInfo.systemUptime
            let done = expectation(description: "loaded")
            var count = 0, countTime = 0.0, rows: [WindowEntry] = []
            let lookup = AppWindows.load(pids: [app.processIdentifier]) { update in
                switch update {
                case .count(let n): count = n; countTime = ProcessInfo.processInfo.systemUptime - start
                case .entries(let e, _), .noAnswer(let e): rows = e; done.fulfill()
                }
            }
            wait(for: [done], timeout: 5)
            XCTAssertFalse(lookup.isCancelled)
            // The menu may list more (minimized windows) or nothing at all (a few apps), but never fewer.
            if AppWindows.canJump, !rows.isEmpty { XCTAssertGreaterThanOrEqual(rows.count, count, app.localizedName ?? "?") }
            let total = ProcessInfo.processInfo.systemUptime - start
            print("LIVE \(app.localizedName ?? "?"): \(count) 个, 菜单 \(rows.count) 个, 有标题 \(rows.filter { !$0.title.isEmpty }.count), 位置 \(rows.map { WindowCard.label(for: $0.place) ?? "?" }), 计数 \(Int(countTime * 1000))ms 全部 \(Int(total * 1000))ms")
        }
    }
}

/// Taps the real trackpad at each level. With RONDELLE_DEBUG=1 the driver's answers are logged; 0 means accepted.
final class LiveHapticTests: XCTestCase {
    func testEachLevel() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RONDELLE_LIVE"] != nil, "set RONDELLE_LIVE=1 to run")
        for level in Haptics.Level.allCases {
            Haptics.tap(level)
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        }
    }
}
