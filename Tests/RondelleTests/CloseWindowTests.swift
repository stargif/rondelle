import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Rondelle

/// Which window a list entry stands for. Closing the wrong one can lose work, so anything unclear is nil.
final class MatchWindowsTests: XCTestCase {
    private func match(_ menu: [String], _ windows: [(String, CGWindowID)]) -> [CGWindowID?] {
        AppWindows.matchWindows(menuTitles: menu, windows: windows.map { (title: $0.0, id: $0.1) })
    }

    func testUniqueTitles() {
        XCTAssertEqual(match(["A", "B", "C"], [("C", 3), ("A", 1)]), [1, nil, 3])
        XCTAssertEqual(match(["Mail", "News"], [("News - Google Chrome", 2), ("Mail - Google Chrome", 1)]), [1, 2])
    }

    func testSameTitlesAreNeverGuessed() {
        XCTAssertEqual(match(["Downloads", "Downloads"], [("Downloads", 1)]), [nil, nil])
        XCTAssertEqual(match(["Downloads"], [("Downloads", 1), ("Downloads", 2)]), [nil])
        XCTAssertEqual(match(["Mail"], [("Mail - Google Chrome", 1), ("Mail - Google Chrome", 2)]), [nil])
    }

    func testLongTitlesWithTheMiddleLeftOut() {
        let long = "How to move a window to another desktop - Questions and answers about the Mac"
        let menu = "How to move a window to an…nd answers about the Mac"
        XCTAssertEqual(match([menu, "News"], [("News - Google Chrome", 2), (long + " - Google Chrome - Work", 1)]), [1, 2])
        XCTAssertEqual(match([menu], [(long, 1)]), [1])
        // The end comes up earlier as well.
        XCTAssertEqual(match([menu], [("How to move a window to another list and answers about the Mac and answers about the Mac - Google Chrome", 1)]), [1])
        // Something else follows, so it is another title.
        XCTAssertEqual(match([menu], [(long + "book - Google Chrome", 1)]), [nil])
        // Differ only in what was left out.
        let other = long.replacingOccurrences(of: "Questions", with: "Tips")
        XCTAssertEqual(match([menu], [(long + " - Google Chrome", 1), (other + " - Google Chrome", 2)]), [nil])
        XCTAssertEqual(match([menu, menu], [(long + " - Google Chrome", 1)]), [nil, nil])
        // Too little to go by.
        XCTAssertEqual(match(["A…c"], [("Abc", 1)]), [nil])
    }

    func testWindowsKnownOnlyByTitle() {
        func others(_ titles: [String], _ windows: [(String, CGWindowID)], _ others: [(String, CGWindowID)]) -> [Int: CGWindowID] {
            AppWindows.matchOthers(menuTitles: titles, windows: windows.map { (title: $0.0, id: $0.1) }, others: others.map { (title: $0.0, id: $0.1) })
        }
        // On other desktops, where the app has no element for them; the first is here and already known.
        XCTAssertEqual(others(["Trip", "Numbers", "Reading"], [("Trip", 1)], [("Reading", 3), ("Numbers", 2)]), [1: 2, 2: 3])
        XCTAssertEqual(others(["Trip", "Numbers"], [("Trip", 1)], []), [:])
        // The same title twice: a wrong picture is worse than none.
        XCTAssertEqual(others(["Trip", "Trip"], [("Trip", 1)], [("Trip", 2)]), [:])
        XCTAssertEqual(others(["Trip"], [], [("Trip", 1), ("Trip", 2)]), [:])
    }

    func testAnotherEntrysWindowIsNotTaken() {
        // "Doc" is on another desktop and wasn't found; the window that is there belongs to the other entry.
        XCTAssertEqual(match(["Doc", "Doc - Draft"], [("Doc - Draft", 1)]), [nil, 1])
    }
}

/// The × in the window list. Fake mouse, clock and windows.
final class CloseWindowFlowTests: XCTestCase {
    private var ring: RingController!
    private var pointer = NSPoint.zero, center = NSPoint.zero
    private var time: TimeInterval = 100
    private var opened: [String] = [], jumped: [Int] = []
    private var closing: [(id: Int, report: (AppWindows.CloseResult) -> Void)] = []
    private var windows = 3, known = true

    override func setUpWithError() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first, "needs a display")
        center = NSPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY)
        pointer = center
        ring = RingController()
        ring.pointerLocation = { [unowned self] in self.pointer }
        ring.movePointer = { [unowned self] in self.pointer = $0 }
        ring.mouseIsDown = { false }
        ring.now = { [unowned self] in self.time }
        ring.hoverOpenDelay = { 0.5 }
        ring.openApp = { [unowned self] in self.opened.append($0.id) }
        ring.jump = { [unowned self] in self.jumped.append($0.id) }
        ring.closeWindow = { [unowned self] in self.closing.append(($0.id, $1)) }
        ring.tap = {}
        ring.isStillRunning = { _ in true }
        ring.loadWindows = { [unowned self] _, report in
            let element = AXUIElementCreateSystemWide()
            let entries = (0..<self.windows).map {
                WindowEntry(id: $0, title: "W\($0)", place: .unknown, menuItem: element,
                            window: self.known ? .init(id: CGWindowID($0 + 1), pid: 1, element: element) : nil)
            }
            DispatchQueue.main.async { report(.entries(entries, canJump: true)) }
            return AppWindows.Lookup()
        }
        let url = URL(fileURLWithPath: AppProvider.finderPath)
        ring.loadApps = { (0..<8).map { AppItem(id: "app\($0)", name: "App \($0)", url: url, icon: NSImage(), isRunning: true, isPinned: true) } }
    }

    override func tearDown() {
        ring?.hide(immediately: true)
        ring = nil
    }

    private func poll() { RunLoop.main.run(until: Date().addingTimeInterval(0.035)) }
    private func wait(_ seconds: TimeInterval) { time += seconds; poll() }
    private func titles() -> [String] { ring.model.windows.map(\.title) }

    private func move(to p: CGPoint) throws {
        let screen = try XCTUnwrap(NSScreen.screens.first).frame, c = ring.model.center
        pointer = NSPoint(x: screen.minX + c.x + p.x, y: screen.maxY - c.y - p.y)
        poll()
        poll()
    }
    private func move(toRow row: Int, onClose: Bool = true) throws {
        let card = try XCTUnwrap(ring.model.card), c = ring.model.center
        let x = onClose ? card.frame.maxX - WindowCardLayout.padding - 14 : card.frame.minX + 40
        try move(to: CGPoint(x: x - c.x, y: card.frame.minY + WindowCardLayout.padding + (CGFloat(row) + 0.5) * WindowCardLayout.rowHeight - c.y))
    }
    private func openList() throws {
        ring.show(at: center)
        try move(to: ring.model.layout.positions[2])
        wait(0.3)
        XCTAssertNotNil(ring.model.card)
    }
    private func click() { ring.model.onTap?() }

    func testClosingKeepsTheListOpenAndMovesTheRestUp() throws {
        try openList()
        let top = try XCTUnwrap(ring.model.card).frame.minY
        try move(toRow: 0)
        XCTAssertTrue(ring.model.isOnCloseButton)
        click()
        XCTAssertEqual(closing.map(\.id), [0])
        XCTAssertEqual(titles(), ["W0", "W1", "W2"], "stays until it has really closed")
        click()
        XCTAssertEqual(closing.count, 1, "already closing")
        XCTAssertEqual(jumped, [])
        closing[0].report(.closed)
        XCTAssertEqual(titles(), ["W1", "W2"])
        XCTAssertEqual(ring.model.card?.frame.minY, top)
        XCTAssertEqual(ring.model.hoveredRow, 0)
        click()
        XCTAssertEqual(closing.count, 1, "the second half of a double-click doesn't close the next window")
        wait(0.4)
        click()
        XCTAssertEqual(closing.map(\.id), [0, 1])
        closing[1].report(.closed)
        wait(0.4)
        click()
        closing[2].report(.closed)
        XCTAssertNil(ring.model.card)
        XCTAssertTrue(ring.isVisible)
        wait(5)
        XCTAssertEqual(opened + jumped.map(String.init), [], "nothing opens by itself afterwards")
    }

    func testAWindowThatAsksSomethingIsShown() throws {
        try openList()
        try move(toRow: 1)
        click()
        closing[0].report(.asking)
        XCTAssertEqual(jumped, [1])
        XCTAssertFalse(ring.isVisible)
    }

    func testAWindowThatSimplyStaysIsLeftAlone() throws {
        try openList()
        try move(toRow: 1)
        click()
        closing[0].report(.stillOpen)
        XCTAssertEqual(jumped, [])
        XCTAssertEqual(titles(), ["W0", "W1", "W2"])
        wait(0.1)
        XCTAssertTrue(ring.model.isOnCloseButton, "and can be tried again")
    }

    func testAPressMeantForTheWindowThatWasThereDoesNotCloseTheNext() throws {
        try openList()
        try move(toRow: 0)
        click()
        wait(0.4)
        try move(toRow: 1)
        ring.mouseWentDown()
        closing[0].report(.closed) // the list moves up under the held button
        wait(1)
        click()
        XCTAssertEqual(closing.count, 1)
        ring.mouseWentDown()
        click()
        XCTAssertEqual(closing.map(\.id), [0, 2])
    }

    func testALateAnswerChangesNothing() throws {
        for result in [AppWindows.CloseResult.closed, .asking, .stillOpen] {
            closing = []
            pointer = center
            try openList()
            try move(toRow: 1)
            click()
            ring.hide(immediately: true)
            pointer = center
            try openList()
            closing[0].report(result)
            XCTAssertEqual(titles(), ["W0", "W1", "W2"])
            XCTAssertEqual(jumped, [])
            XCTAssertTrue(ring.isVisible)
            ring.hide(immediately: true)
        }
    }

    func testClickingTheTitleStillGoesToTheWindow() throws {
        try openList()
        try move(toRow: 1, onClose: false)
        XCTAssertFalse(ring.model.isOnCloseButton)
        click()
        XCTAssertEqual(jumped, [1])
        XCTAssertTrue(closing.isEmpty)
    }

    func testWithoutKnowingTheWindowThereIsNoButton() throws {
        known = false
        try openList()
        try move(toRow: 1)
        XCTAssertFalse(ring.model.showsCloseButton(1))
        XCTAssertFalse(ring.model.isOnCloseButton)
        click()
        XCTAssertEqual(jumped, [1])
        XCTAssertTrue(closing.isEmpty)
    }

    func testRestingOnTheButtonOpensNothing() throws {
        try openList()
        try move(toRow: 1)
        wait(5)
        XCTAssertEqual(jumped, [])
        XCTAssertTrue(ring.isVisible)
    }

    func testAScrolledListStaysWithinBounds() throws {
        windows = 14
        try openList()
        try move(toRow: 0)
        ring.scrollWindows(by: -10_000)
        let rows = try XCTUnwrap(ring.model.card).rowCount
        XCTAssertEqual(ring.model.firstRow, 14 - rows)
        for n in 0..<14 {
            wait(0.4)
            let expected = ring.model.windows[ring.model.firstRow].id
            click()
            XCTAssertEqual(closing.last?.id, expected)
            closing[n].report(.closed)
            XCTAssertLessThanOrEqual(ring.model.firstRow + (ring.model.card?.rowCount ?? 0), ring.model.windows.count)
        }
        XCTAssertNil(ring.model.card)
    }

    func testLettingGoOfTheShortcutNeverCloses() throws {
        ring.shortcutIsHeld = { true }
        ring.shortcutPressed(at: time)
        wait(0.3)
        try move(to: ring.model.layout.positions[2])
        wait(0.3)
        wait(0.3)
        XCTAssertNotNil(ring.model.card)
        try move(toRow: 1)
        XCTAssertFalse(ring.model.isOnCloseButton)
        ring.shortcutReleased(at: time)
        XCTAssertEqual(jumped, [1])
        XCTAssertTrue(closing.isEmpty)
    }
}
