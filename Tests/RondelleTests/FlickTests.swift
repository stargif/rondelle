import AppKit
import XCTest
@testable import Rondelle

final class RingAimTests: XCTestCase {
    /// Aiming exactly at an icon picks that icon, for every ring size.
    func testAimingAtEachIconPicksIt() {
        for count in 1...AppProvider.maxItems {
            let layout = RingLayout(count: count)
            for (i, p) in layout.positions.enumerated() {
                XCTAssertEqual(layout.index(toward: p), i, "count \(count), icon \(i)")
            }
        }
    }

    /// A flick must never open an app on some other side, however far it overshoots.
    /// (With 11 apps, a long flick straight up used to open the lone outer app straight below.)
    func testAFlickNeverOpensAnAppInAnotherDirection() {
        for count in 1...AppProvider.maxItems {
            let layout = RingLayout(count: count)
            let tolerance = .pi / CGFloat(min(count, RingLayout.innerCapacity)) + 0.001
            for degree in stride(from: -180.0, through: 180.0, by: 0.5) {
                for radius in [RingLayout.deadZone + 1, 90, 150, 170, 230, 900] {
                    let a = CGFloat(degree * .pi / 180)
                    guard let index = layout.index(toward: CGPoint(x: radius * cos(a), y: radius * sin(a))),
                          layout.positions.indices.contains(index)
                    else { return XCTFail("nothing picked: count \(count), \(degree)°, r \(radius)") }
                    let p = layout.positions[index]
                    let miss = abs(remainder(a - atan2(p.y, p.x), 2 * .pi))
                    XCTAssertLessThanOrEqual(miss, tolerance, "count \(count), \(degree)°, r \(radius)")
                }
            }
        }
    }

    func testLongFlickUpWithElevenAppsPicksTheTopOne() {
        XCTAssertEqual(RingLayout(count: 11).index(toward: CGPoint(x: 0, y: -600)), 0)
        XCTAssertEqual(RingLayout(count: 11).index(toward: CGPoint(x: 0, y: 600)), 10)
    }

    /// The highlighted slice and the app that opens must agree.
    func testHighlightMatchesWhatOpens() {
        for count in 1...AppProvider.maxItems {
            let layout = RingLayout(count: count)
            for i in layout.positions.indices {
                guard let sector = layout.sector(for: i) else { return XCTFail("no sector for \(i)") }
                let r = (sector.inner + sector.outer) / 2
                for edge in [-0.98, 0, 0.98] as [CGFloat] {
                    let a = sector.angle + edge * sector.halfWidth
                    XCTAssertEqual(layout.index(toward: CGPoint(x: r * cos(a), y: r * sin(a))), i, "count \(count), icon \(i), edge \(edge)")
                }
            }
        }
    }

    func testCenterPointsAtNothing() {
        let layout = RingLayout(count: 12)
        XCTAssertNil(layout.index(toward: .zero))
        XCTAssertNil(layout.index(toward: CGPoint(x: RingLayout.deadZone - 1, y: 0)))
        XCTAssertNil(RingLayout(count: 0).index(toward: CGPoint(x: 200, y: 0)))
    }
}

final class FlickTrackerTests: XCTestCase {
    private func tracker(movedBy travel: CGFloat) -> FlickTracker {
        var t = FlickTracker(start: .zero, startedAt: 10)
        t.update(pointer: CGPoint(x: travel, y: 0))
        return t
    }

    func testTapKeepsTheRingOpen() {
        XCTAssertEqual(tracker(movedBy: 0).outcome(selection: nil, at: 10.1), .keepOpen)
    }

    func testQuickTapWhileTheMouseIsMovingIsStillATap() {
        XCTAssertEqual(tracker(movedBy: 200).outcome(selection: 3, at: 10.1), .keepOpen)
    }

    func testLongHoldWithoutMovingKeepsTheRingOpen() {
        XCTAssertEqual(tracker(movedBy: 3).outcome(selection: nil, at: 15), .keepOpen)
        // Drifting a little, still inside the ring's middle, is not a flick either.
        XCTAssertEqual(tracker(movedBy: 30).outcome(selection: nil, at: 15), .keepOpen)
    }

    func testHoldAndFlickOpens() {
        XCTAssertEqual(tracker(movedBy: 120).outcome(selection: 3, at: 10.4), .open(3))
    }

    func testMovingBackToTheMiddleCancels() {
        var t = tracker(movedBy: 120)
        t.update(pointer: .zero)
        XCTAssertEqual(t.outcome(selection: nil, at: 11), .cancel)
    }
}

/// Drives the real controller with a fake mouse, clock and apps.
final class ShortcutFlowTests: XCTestCase {
    private var ring: RingController!
    private var pointer = NSPoint.zero
    private var time: TimeInterval = 100
    private var held = true
    private var mouseDown = false
    private var opened: [String] = []

    override func setUpWithError() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first, "needs a display")
        pointer = NSPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY)
        ring = RingController()
        ring.pointerLocation = { [unowned self] in self.pointer }
        ring.movePointer = { [unowned self] in self.pointer = $0 }
        ring.mouseIsDown = { [unowned self] in self.mouseDown }
        ring.now = { [unowned self] in self.time }
        ring.shortcutIsHeld = { [unowned self] in self.held }
        ring.openApp = { [unowned self] in self.opened.append($0.id) }
        ring.tap = {}
        useApps(16)
    }

    override func tearDown() {
        ring?.hide(immediately: true)
        ring = nil
    }

    private func useApps(_ count: Int) {
        let url = URL(fileURLWithPath: AppProvider.finderPath)
        ring.loadApps = {
            (0..<count).map { AppItem(id: "app\($0)", name: "App \($0)", url: url, icon: NSImage(), isRunning: false, isPinned: true) }
        }
    }

    /// Moves the fake mouse by an offset in ring coordinates (y downward).
    private func move(by offset: CGPoint) {
        pointer = NSPoint(x: pointer.x + offset.x, y: pointer.y - offset.y)
    }

    /// Lets the ring's own polling run.
    private func poll() { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }

    func testTapOpensAndSecondTapCloses() {
        ring.shortcutPressed(at: time)
        ring.shortcutReleased(at: time + 0.1)
        XCTAssertTrue(ring.isVisible)
        ring.shortcutPressed(at: time + 1)
        ring.shortcutReleased(at: time + 1.1)
        XCTAssertFalse(ring.isVisible)
        XCTAssertEqual(opened, [])
    }

    func testFlickOpensTheAppInThatDirection() {
        for target in [0, 7, 10, 15] { // two on the inner ring, two on the outer
            opened = []
            let before = pointer
            ring.shortcutPressed(at: time)
            move(by: ring.model.layout.positions[target])
            ring.shortcutReleased(at: time + 0.4)
            XCTAssertEqual(opened, ["app\(target)"])
            XCTAssertFalse(ring.isVisible)
            pointer = before
        }
    }

    func testReturningToTheMiddleCancels() {
        ring.shortcutPressed(at: time)
        move(by: CGPoint(x: 150, y: 0))
        time += 0.5
        poll()
        XCTAssertTrue(ring.model.isFlicking)
        XCTAssertNotNil(ring.model.hoveredIndex)
        move(by: CGPoint(x: -150, y: 0))
        ring.shortcutReleased(at: time)
        XCTAssertEqual(opened, [])
        XCTAssertFalse(ring.isVisible)
    }

    func testNothingIsHighlightedWhileItCouldStillBeATap() {
        ring.shortcutPressed(at: time)
        move(by: CGPoint(x: 150, y: 0))
        time += 0.1
        poll()
        XCTAssertFalse(ring.model.isFlicking)
    }

    /// People often lift Control and Option before H; that must count as letting go.
    func testReleasingTheModifiersFirstOpensOnce() {
        ring.shortcutPressed(at: time)
        move(by: ring.model.layout.positions[3])
        time += 0.5
        held = false
        poll()
        XCTAssertEqual(opened, ["app3"])
        ring.shortcutReleased(at: time + 0.1) // H comes up a moment later
        XCTAssertEqual(opened, ["app3"])
    }

    func testClosingWhileHoldingIgnoresTheRelease() {
        ring.shortcutPressed(at: time)
        move(by: CGPoint(x: 150, y: 0))
        ring.hide(immediately: true)
        ring.shortcutReleased(at: time + 0.4)
        XCTAssertEqual(opened, [])
    }

    /// In a corner the ring is pushed inward; the pointer must follow it to the middle so that
    /// every direction, including toward the corner, still works.
    func testInACornerEveryDirectionWorks() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let corner = NSPoint(x: screen.frame.minX + 2, y: screen.frame.minY + 2)
        for target in 0..<16 {
            opened = []
            pointer = corner
            ring.shortcutPressed(at: time)
            XCTAssertGreaterThan(hypot(pointer.x - corner.x, pointer.y - corner.y), 100, "pointer was not brought to the ring")
            move(by: ring.model.layout.positions[target])
            XCTAssertTrue(NSMouseInRect(pointer, screen.frame, false), "app \(target) is out of reach")
            ring.shortcutReleased(at: time + 0.4)
            XCTAssertEqual(opened, ["app\(target)"])
        }
    }

    /// While dragging a file the shortcut only opens the ring; the drop decides what happens.
    func testShortcutDuringADragNeverLaunches() {
        mouseDown = true
        ring.shortcutPressed(at: time)
        move(by: ring.model.layout.positions[0])
        ring.shortcutReleased(at: time + 0.6)
        XCTAssertEqual(opened, [])
        XCTAssertTrue(ring.isVisible)
    }

    func testOpeningAwayFromEdgesDoesNotMoveThePointer() {
        let before = pointer
        ring.shortcutPressed(at: time)
        XCTAssertEqual(pointer.x, before.x, accuracy: 1)
        XCTAssertEqual(pointer.y, before.y, accuracy: 1)
    }
}
