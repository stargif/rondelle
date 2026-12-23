import AppKit
import XCTest
@testable import Rondelle

/// Hold the shortcut, flick to an app, pause, move onto one of its windows, let go. Fake mouse, clock and windows.
final class FlickToWindowTests: XCTestCase {
    private var ring: RingController!
    private var pointer = NSPoint.zero
    private var time: TimeInterval = 100
    private var opened: [String] = [], jumped: [Int] = [], permissionRequests = 0, taps = 0
    private var windows = 3, canJump = true, held = true

    override func setUpWithError() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first, "needs a display")
        pointer = NSPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY)
        ring = RingController()
        ring.pointerLocation = { [unowned self] in self.pointer }
        ring.movePointer = { [unowned self] in self.pointer = $0 }
        ring.mouseIsDown = { false }
        ring.shortcutIsHeld = { [unowned self] in self.held }
        ring.now = { [unowned self] in self.time }
        ring.openApp = { [unowned self] in self.opened.append($0.id) }
        ring.jump = { [unowned self] in self.jumped.append($0.id) }
        ring.requestPermission = { [unowned self] in self.permissionRequests += 1 }
        ring.tap = { [unowned self] in self.taps += 1 }
        ring.loadWindows = { [unowned self] _, report in
            let entries = (0..<self.windows).map {
                WindowEntry(id: $0, title: "W\($0)", place: .unknown, menuItem: self.canJump ? AXUIElementCreateSystemWide() : nil)
            }
            let canJump = self.canJump
            DispatchQueue.main.async { report(.entries(entries, canJump: canJump)) }
            return AppWindows.Lookup()
        }
        let url = URL(fileURLWithPath: AppProvider.finderPath)
        ring.loadApps = { (0..<8).map { AppItem(id: "app\($0)", name: "App \($0)", url: url, icon: NSImage(), isRunning: true, isPinned: true) } }
    }

    override func tearDown() {
        ring?.hide(immediately: true)
        ring = nil
    }

    private func poll() { RunLoop.main.run(until: Date().addingTimeInterval(0.035)) } // two ticks of the ring

    /// Moves to a point relative to the ring's middle (y downward), and lets a moment pass.
    private func move(to p: CGPoint, taking seconds: TimeInterval = 0.05) throws {
        try place(at: p)
        time += seconds
        poll()
    }

    /// Moves so quickly that the ring hasn't noticed yet.
    private func place(at p: CGPoint) throws {
        let screen = try XCTUnwrap(NSScreen.screens.first).frame, c = ring.model.center
        pointer = NSPoint(x: screen.minX + c.x + p.x, y: screen.maxY - c.y - p.y)
    }

    private func pause() { for _ in 0..<3 { time += 0.11; poll() } }

    /// The middle of a row, relative to the ring's middle.
    private func row(_ row: Int) throws -> CGPoint {
        let card = try XCTUnwrap(ring.model.card), c = ring.model.center
        return CGPoint(x: card.frame.midX - c.x, y: card.frame.minY + WindowCardLayout.padding + (CGFloat(row) + 0.5) * WindowCardLayout.rowHeight - c.y)
    }

    private func flick(to index: Int, reach: CGFloat = 1) throws {
        ring.shortcutPressed(at: time)
        time += 0.2
        let p = ring.model.layout.positions[index]
        try move(to: CGPoint(x: p.x * reach, y: p.y * reach), taking: 0.1)
        // The clock is fake but the ring's ticks are not: on a slow frame the first one comes late.
        for _ in 0..<20 where ring.model.hoveredIndex != index { poll() }
        XCTAssertTrue(ring.model.isFlicking)
        XCTAssertEqual(ring.model.hoveredIndex, index)
    }

    func testPauseThenLetGoOnAWindow() throws {
        for target in 0..<8 {
            jumped = []
            try flick(to: target)
            XCTAssertNil(ring.model.card, "no list before the pause")
            pause()
            try move(to: row(1))
            XCTAssertEqual(ring.model.hoveredIndex, target)
            XCTAssertEqual(ring.model.hoveredRow, 1)
            ring.shortcutReleased(at: time)
            XCTAssertEqual(jumped, [1], "app \(target)")
            XCTAssertFalse(ring.isVisible)
        }
        XCTAssertEqual(opened, [])
    }

    func testNoListWhileThePointerKeepsMoving() throws {
        try flick(to: 2)
        for step in 0..<10 { try move(to: CGPoint(x: 100 + CGFloat(step) * 15, y: 0), taking: 0.1) }
        XCTAssertNil(ring.model.card)
        ring.shortcutReleased(at: time)
        XCTAssertEqual(opened, ["app2"])
    }

    /// Overshooting puts the pointer where the list then opens. Nobody chose a window by standing still.
    func testAListOpeningUnderThePointerChoosesNothing() throws {
        try flick(to: 2, reach: 2.2)
        pause()
        let card = try XCTUnwrap(ring.model.card)
        let p = CGPoint(x: ring.model.center.x + ring.model.layout.positions[2].x * 2.2, y: ring.model.center.y)
        XCTAssertTrue(card.contains(p), "the test needs the list to be under the pointer")
        XCTAssertNil(ring.model.hoveredRow)
        pointer.x += 3 // a trembling hand
        poll()
        ring.shortcutReleased(at: time)
        XCTAssertEqual(opened, ["app2"])
        XCTAssertEqual(jumped, [])
    }

    /// Just as easy to do by accident when the pointer stopped right beside the list.
    func testTremblingIntoTheListChoosesNothing() throws {
        try flick(to: 2)
        pause()
        let edge = try XCTUnwrap(ring.model.card).frame.minX - ring.model.center.x
        ring.hide(immediately: true)

        try flick(to: 2, reach: (edge - 3) / ring.model.layout.positions[2].x)
        pause()
        XCTAssertNotNil(ring.model.card)
        pointer.x += 6
        poll()
        XCTAssertNil(ring.model.hoveredRow)
        ring.shortcutReleased(at: time)
        XCTAssertEqual(opened, ["app2"])
        XCTAssertEqual(jumped, [])
    }

    /// Lifting Control and Option before H counts as letting go, on a window too, and only once.
    func testReleasingTheModifiersFirstJumpsOnce() throws {
        try flick(to: 2)
        pause()
        try move(to: row(1))
        held = false
        poll()
        XCTAssertEqual(jumped, [1])
        ring.shortcutReleased(at: time + 0.1)
        XCTAssertEqual(jumped, [1])
        XCTAssertEqual(opened, [])
    }

    func testAListUnderThePointerCanStillBeUsed() throws {
        try flick(to: 2, reach: 2.2)
        pause()
        try move(to: row(2))
        ring.shortcutReleased(at: time)
        XCTAssertEqual(jumped, [2])
    }

    func testLettingGoOnTheAppStillOpensIt() throws {
        try flick(to: 2)
        pause()
        XCTAssertNotNil(ring.model.card)
        ring.shortcutReleased(at: time)
        XCTAssertEqual(opened, ["app2"])
        XCTAssertEqual(jumped, [])
    }

    func testBackToTheMiddleStillCancels() throws {
        for noticed in [true, false] {
            for viaList in [false, true] {
                try flick(to: 2)
                pause()
                XCTAssertNotNil(ring.model.card)
                if viaList { try move(to: row(1)) }
                if noticed { try move(to: .zero) } else { try place(at: .zero) }
                ring.shortcutReleased(at: time)
                XCTAssertEqual(opened, [])
                XCTAssertEqual(jumped, [])
                XCTAssertFalse(ring.isVisible)
            }
        }
    }

    func testAimingElsewhereSwitchesApps() throws {
        for from in [0, 3] { // a list above the ring, and one beside it
            for to in 0..<8 where to != from {
                for noticed in [true, false] {
                    opened = []
                    try flick(to: from)
                    pause()
                    let p = ring.model.layout.positions[to]
                    if noticed { try move(to: p) } else { try place(at: p) }
                    ring.shortcutReleased(at: time)
                    XCTAssertEqual(opened, ["app\(to)"], "from \(from), noticed \(noticed)")
                }
            }
        }
    }

    func testOneWindowShowsNoList() throws {
        windows = 1
        try flick(to: 2)
        pause()
        XCTAssertNil(ring.model.card)
        ring.shortcutReleased(at: time)
        XCTAssertEqual(opened, ["app2"])
    }

    func testWithoutPermissionLettingGoOnAWindowAsksForIt() throws {
        canJump = false
        try flick(to: 2)
        pause()
        try move(to: row(1))
        ring.shortcutReleased(at: time)
        XCTAssertEqual(permissionRequests, 1)
        XCTAssertEqual(opened, [])

        // Below the rows only the app is highlighted, so the app it is.
        try flick(to: 2)
        pause()
        try move(to: row(3))
        XCTAssertNil(ring.model.hoveredRow)
        ring.shortcutReleased(at: time)
        XCTAssertEqual(permissionRequests, 1)
        XCTAssertEqual(opened, ["app2"])
        XCTAssertEqual(jumped, [])
    }

    /// Whatever is highlighted when the shortcut is released is what opens, also between an app and its list.
    func testLettingGoOnTheWayToTheListOpensWhatIsHighlighted() throws {
        for target in 0..<8 {
            opened = []; jumped = []
            try flick(to: target)
            pause()
            let from = ring.model.layout.positions[target], to = try row(2)
            try move(to: CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2))
            let highlighted = try XCTUnwrap(ring.model.hoveredIndex), row = ring.model.hoveredRow
            ring.shortcutReleased(at: time)
            if let row { XCTAssertEqual(jumped, [row]) } else { XCTAssertEqual(opened, ["app\(highlighted)"]) }
        }
    }
}
