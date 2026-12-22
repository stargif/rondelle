import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Rondelle

final class ArrowKeyTests: XCTestCase {
    private let left = CGVector(dx: -1, dy: 0), right = CGVector(dx: 1, dy: 0)
    private let up = CGVector(dx: 0, dy: -1), down = CGVector(dx: 0, dy: 1)

    func testEveryAppCanBeReached() {
        for count in 1...AppProvider.maxItems {
            let layout = RingLayout(count: count)
            var reached = Set<Int>(), queue = [left, right, up, down].compactMap { layout.index(from: nil, direction: $0) }
            while let next = queue.popLast() {
                guard reached.insert(next).inserted else { continue }
                queue += [left, right, up, down].compactMap { layout.index(from: next, direction: $0) }
            }
            XCTAssertEqual(reached, Set(0..<count), "count \(count)")
        }
    }

    func testAnArrowNeverMovesTheOtherWay() {
        for count in 1...AppProvider.maxItems {
            let layout = RingLayout(count: count)
            for from in 0..<count {
                for d in [left, right, up, down] {
                    guard let to = layout.index(from: from, direction: d), to != from else { continue }
                    let a = layout.positions[from], b = layout.positions[to]
                    XCTAssertGreaterThan((b.x - a.x) * d.dx + (b.y - a.y) * d.dy, 0, "count \(count), \(from) to \(to)")
                }
            }
        }
    }

    func testFromTheMiddle() {
        let layout = RingLayout(count: 4) // top, right, bottom, left
        XCTAssertEqual([up, right, down, left].map { layout.index(from: nil, direction: $0) }, [0, 1, 2, 3])
        XCTAssertEqual(layout.index(from: 0, direction: up), 0, "nothing further up")
        XCTAssertNil(RingLayout(count: 0).index(from: nil, direction: up))
    }
}

final class LabelWidthTests: XCTestCase {
    func testTheNameStaysClearOfTheIconsBesideIt() {
        for count in 1...AppProvider.maxItems {
            let layout = RingLayout(count: count)
            XCTAssertGreaterThanOrEqual(layout.labelWidth, 90, "count \(count)")
            for p in layout.positions where abs(p.y) < RingLayout.iconSize / 2 {
                XCTAssertLessThanOrEqual(layout.labelWidth / 2, abs(p.x) - RingLayout.iconSize / 2 + 0.001, "count \(count)")
            }
        }
    }
}

/// Keys, scrolling and quitting, with a fake mouse, clock, apps and window list.
final class KeyboardFlowTests: XCTestCase {
    private var ring: RingController!
    private var pointer = NSPoint.zero
    private var center = NSPoint.zero
    private var time: TimeInterval = 100
    private var mouseDown = false
    private var running = true
    private var opened: [String] = [], jumped: [Int] = [], terminated: [pid_t] = [], taps = 0
    private var report: ((AppWindows.Update) -> Void)?

    override func setUpWithError() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first, "needs a display")
        center = NSPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY)
        pointer = center
        ring = RingController()
        ring.pointerLocation = { [unowned self] in self.pointer }
        ring.movePointer = { [unowned self] in self.pointer = $0 }
        ring.mouseIsDown = { [unowned self] in self.mouseDown }
        ring.now = { [unowned self] in self.time }
        ring.openApp = { [unowned self] in self.opened.append($0.id) }
        ring.jump = { [unowned self] in self.jumped.append($0.id) }
        ring.terminate = { [unowned self] in self.terminated.append($0.processIdentifier); return true }
        ring.tap = { [unowned self] in self.taps += 1 }
        ring.loadWindows = { [unowned self] _, report in
            self.report = report
            return AppWindows.Lookup()
        }
        let url = URL(fileURLWithPath: AppProvider.finderPath)
        ring.loadApps = { [unowned self] in
            (0..<8).map { AppItem(id: "app\($0)", name: "App \($0)", url: url, icon: NSImage(), isRunning: self.running, isPinned: true) }
        }
    }

    override func tearDown() {
        ring?.hide(immediately: true)
        ring = nil
    }

    private func poll() { RunLoop.main.run(until: Date().addingTimeInterval(0.06)) }

    private func press(_ key: Int, _ characters: String = "", _ modifiers: NSEvent.ModifierFlags = []) throws {
        ring.handleKey(try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(key)
        )))
    }

    private func moveTo(panel p: CGPoint) {
        let c = ring.model.center
        pointer = NSPoint(x: center.x + p.x - c.x, y: center.y - (p.y - c.y))
    }

    private func openList(windows: Int) throws {
        try press(kVK_RightArrow)
        report?(.entries((0..<windows).map {
            WindowEntry(id: $0, title: "W\($0)", place: .unknown, menuItem: AXUIElementCreateSystemWide())
        }, canJump: true))
        time += 0.3
        poll()
    }

    func testArrowThenReturnOpens() throws {
        ring.show(at: center)
        try press(kVK_RightArrow)
        XCTAssertEqual(ring.model.hoveredIndex, 2)
        poll() // the pointer rests in the middle; that must not undo the choice
        XCTAssertEqual(ring.model.hoveredIndex, 2)
        try press(kVK_Return)
        XCTAssertEqual(opened, ["app2"])
        XCTAssertFalse(ring.isVisible)
    }

    func testReturnWithNothingChosenDoesNothing() throws {
        ring.show(at: center)
        try press(kVK_Return)
        XCTAssertEqual(opened, [])
        XCTAssertTrue(ring.isVisible)
    }

    func testTabGoesAroundBothWays() throws {
        ring.show(at: center)
        try press(kVK_Tab)
        XCTAssertEqual(ring.model.hoveredIndex, 0)
        try press(kVK_Tab, "", .shift)
        XCTAssertEqual(ring.model.hoveredIndex, 7)
        try press(kVK_Tab)
        XCTAssertEqual(ring.model.hoveredIndex, 0)
    }

    func testMovingTheMouseTakesOver() throws {
        ring.show(at: center)
        try press(kVK_RightArrow)
        pointer.x += 1 // a nudge of the desk is not a move
        poll()
        XCTAssertEqual(ring.model.hoveredIndex, 2)
        let top = ring.model.layout.positions[0], c = ring.model.center
        moveTo(panel: CGPoint(x: c.x + top.x, y: c.y + top.y))
        poll()
        XCTAssertEqual(ring.model.hoveredIndex, 0)
    }

    func testNumbersAndEscapeStillWork() throws {
        ring.show(at: center)
        try press(kVK_ANSI_3, "3")
        XCTAssertEqual(opened, ["app2"])
        ring.show(at: center)
        try press(kVK_ANSI_9, "9") // only eight apps
        try press(kVK_RightArrow, "", .command)
        XCTAssertNil(ring.model.hoveredIndex)
        XCTAssertTrue(ring.isVisible)
        try press(kVK_Escape)
        XCTAssertFalse(ring.isVisible)
        XCTAssertEqual(opened, ["app2"])
    }

    func testArrowsLeaveTheHighlightAloneDuringADrag() throws {
        mouseDown = true
        ring.show(at: center)
        try press(kVK_RightArrow)
        XCTAssertNil(ring.model.hoveredIndex)
    }

    func testScrollingReachesTheLastWindow() throws {
        ring.show(at: center)
        try openList(windows: 14)
        let card = try XCTUnwrap(ring.model.card)
        XCTAssertEqual(card.rowCount, 10)
        ring.scrollWindows(by: 1000)
        XCTAssertEqual(ring.model.firstRow, 0)
        ring.scrollWindows(by: -WindowCardLayout.rowHeight / 2)
        XCTAssertEqual(ring.model.firstRow, 0)
        ring.scrollWindows(by: -WindowCardLayout.rowHeight / 2)
        XCTAssertEqual(ring.model.firstRow, 1)
        ring.scrollWindows(by: -1000)
        XCTAssertEqual(ring.model.firstRow, 4)

        moveTo(panel: CGPoint(x: card.frame.midX, y: card.frame.minY + WindowCardLayout.padding + 9.5 * WindowCardLayout.rowHeight))
        poll()
        XCTAssertEqual(ring.model.hoveredRow, 13)
        ring.model.onTap?()
        XCTAssertEqual(jumped, [13])
    }

    /// The pointer stands still: the highlight follows the rows, but the trackpad doesn't tap for each.
    func testScrollingMovesTheHighlightWithoutTapping() throws {
        ring.show(at: center)
        try openList(windows: 14)
        let card = try XCTUnwrap(ring.model.card)
        moveTo(panel: CGPoint(x: card.frame.midX, y: card.frame.minY + WindowCardLayout.padding + 1.5 * WindowCardLayout.rowHeight))
        poll()
        XCTAssertEqual(ring.model.hoveredRow, 1)
        let before = taps
        for row in 2...4 {
            ring.scrollWindows(by: -WindowCardLayout.rowHeight)
            XCTAssertEqual(ring.model.hoveredRow, row)
            poll()
        }
        XCTAssertEqual(taps, before)
    }

    func testReturnDuringADragDoesNothing() throws {
        mouseDown = true
        ring.show(at: center)
        let top = ring.model.layout.positions[0], c = ring.model.center
        moveTo(panel: CGPoint(x: c.x + top.x, y: c.y + top.y))
        poll()
        XCTAssertEqual(ring.model.hoveredIndex, 0)
        try press(kVK_Return)
        XCTAssertEqual(opened, [])
        XCTAssertTrue(ring.isVisible)
    }

    func testReturnOpensTheWindowUnderThePointer() throws {
        ring.show(at: center)
        try openList(windows: 3)
        let card = try XCTUnwrap(ring.model.card)
        moveTo(panel: CGPoint(x: card.frame.midX, y: card.frame.minY + WindowCardLayout.padding + 1.5 * WindowCardLayout.rowHeight))
        poll()
        try press(kVK_Return)
        XCTAssertEqual(jumped, [1])
        XCTAssertEqual(opened, [])
    }

    func testAShortListDoesNotScroll() throws {
        ring.show(at: center)
        try openList(windows: 3)
        ring.scrollWindows(by: -1000)
        XCTAssertEqual(ring.model.firstRow, 0)
    }

    func testTheDotGoesOnlyOnceTheAppHasQuit() {
        ring.show(at: center)
        let app = NSRunningApplication.current // a stand-in; `terminate` is faked
        func announceQuit() {
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didTerminateApplicationNotification, object: nil,
                                                       userInfo: [NSWorkspace.applicationUserInfoKey: app])
            poll()
        }
        running = false
        announceQuit()
        XCTAssertEqual(ring.model.items.first?.isRunning, true, "not quit from the ring: icons must not move about")
        ring.quit(app)
        XCTAssertEqual(terminated, [app.processIdentifier])
        XCTAssertEqual(ring.model.items.first?.isRunning, true)
        announceQuit()
        XCTAssertEqual(ring.model.items.first?.isRunning, false)

        // The user cancelled the quit; the app ends on its own much later.
        running = true
        ring.show(at: center)
        ring.quit(app)
        time += 120
        running = false
        announceQuit()
        XCTAssertEqual(ring.model.items.first?.isRunning, true)
    }
}
