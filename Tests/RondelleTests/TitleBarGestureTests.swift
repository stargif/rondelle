import AppKit
import ApplicationServices
import XCTest
@testable import Rondelle

/// Right and down are positive.
final class TitleBarSwipeTests: XCTestCase {
    /// Each stroke in small steps, 10 ms apart; returns what letting go does.
    private func swipe(_ strokes: (CGFloat, CGFloat)..., step: TimeInterval = 0.01, then last: TitleBarSwipe.Phase = .ended) -> TitleBarSwipe.Action? {
        var swipe = TitleBarSwipe(), time: TimeInterval = 100
        XCTAssertNil(swipe.feed(dx: 0, dy: 0, phase: .began, time: time))
        for (dx, dy) in strokes {
            for _ in 0..<20 {
                time += step
                XCTAssertNil(swipe.feed(dx: dx / 20, dy: dy / 20, phase: .changed, time: time), "only once the fingers lift")
            }
        }
        return swipe.feed(dx: 0, dy: 0, phase: last, time: time)
    }

    func testTheFourDirections() {
        XCTAssertEqual(swipe((-100, 0)), .snap(.left))
        XCTAssertEqual(swipe((100, 0)), .snap(.right))
        XCTAssertEqual(swipe((0, -100)), .snap(.fill))
        XCTAssertEqual(swipe((0, 100)), .minimize)
    }

    func testNotQuiteStraightIsStillOneDirection() {
        for slant in [-40, -20, 20, 40] as [CGFloat] {
            XCTAssertEqual(swipe((-200, slant)), .snap(.left))
            XCTAssertEqual(swipe((slant, -200)), .snap(.fill))
        }
    }

    func testASecondDirectionMakesACorner() {
        XCTAssertEqual(swipe((-100, 0), (0, -100)), .snap(.topLeft))
        XCTAssertEqual(swipe((100, 0), (0, -100)), .snap(.topRight))
        XCTAssertEqual(swipe((-100, 0), (0, 100)), .snap(.bottomLeft))
        XCTAssertEqual(swipe((0, 100), (100, 0)), .snap(.bottomRight))
        XCTAssertEqual(swipe((0, -100), (-300, 0)), .snap(.topLeft), "in either order, however long")
    }

    func testDiagonalsAreCorners() {
        XCTAssertEqual(swipe((-120, -120)), .snap(.topLeft))
        XCTAssertEqual(swipe((130, 110)), .snap(.bottomRight))
    }

    func testTooShort() {
        XCTAssertNil(swipe((-30, 0)))
        XCTAssertNil(swipe((0, 35)))
        XCTAssertNil(swipe((-30, 0), (30, 0), (-30, 0)))
        XCTAssertNil(swipe())
        XCTAssertEqual(swipe((-100, 0), (0, 30)), .snap(.left))
    }

    func testGoingBackTakesItBack() {
        XCTAssertNil(swipe((-300, 0), (50, 0)), "as easily after a long swipe")
        XCTAssertEqual(swipe((-100, 0), (100, 0)), .snap(.right))
        XCTAssertEqual(swipe((-100, 0), (0, -100), (0, 50)), .snap(.left), "only the second direction")
        XCTAssertEqual(swipe((-100, 0), (15, 0)), .snap(.left), "a twitch while lifting")
    }

    func testCancelledDoesNothing() {
        XCTAssertNil(swipe((-100, 0), then: .cancelled))
    }

    func testSlowScrollingIsNoSwipe() {
        XCTAssertNil(swipe((-30, 0), (-100, 0), step: 0.06))
        XCTAssertEqual(swipe((-100, 0), (0, -100), step: 0.04), .snap(.topLeft), "but there is time for a corner")
    }

    func testMomentumIsIgnored() {
        var swipe = TitleBarSwipe()
        _ = swipe.feed(dx: -100, dy: 0, phase: .began, time: 1)
        _ = swipe.feed(dx: 0, dy: -500, phase: .momentum, time: 1.1)
        XCTAssertEqual(swipe.action, .snap(.left))
        XCTAssertEqual(swipe.feed(dx: 0, dy: 0, phase: .ended, time: 1.2), .snap(.left))
        XCTAssertNil(swipe.feed(dx: -500, dy: 0, phase: .momentum, time: 1.3))
        XCTAssertNil(swipe.action)
    }

    func testMovementWithoutABeginningIsIgnored() {
        var swipe = TitleBarSwipe()
        XCTAssertNil(swipe.feed(dx: -500, dy: 0, phase: .changed, time: 1))
        XCTAssertNil(swipe.feed(dx: 0, dy: 0, phase: .ended, time: 1.1))
    }
}

final class TitleBarGesturesTests: XCTestCase {
    private var done: [TitleBarSwipe.Action] = []
    private var asked = 0
    private var isOnTitleBar = true

    /// Never started: events are handed to it, and nothing real is moved.
    private func gestures() -> TitleBarGestures {
        let gestures = TitleBarGestures()
        gestures.isNaturalScrolling = { true }
        gestures.windowAt = { [unowned self] _ in
            self.asked += 1
            return self.isOnTitleBar ? AXUIElementCreateSystemWide() : nil
        }
        gestures.perform = { [unowned self] action, _ in self.done.append(action) }
        return gestures
    }
    private func send(_ gestures: TitleBarGestures, _ phase: TitleBarSwipe.Phase?, _ dx: CGFloat = 0, _ dy: CGFloat = 0) -> Bool {
        gestures.handle(.scrollWheel, .init(dx: dx, dy: dy, phase: phase, location: .zero))
    }
    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }

    func testASwipeIsKeptFromTheAppWithItsMomentum() {
        let gestures = gestures()
        XCTAssertTrue(send(gestures, .began))
        XCTAssertTrue(send(gestures, .changed, -100))
        XCTAssertTrue(send(gestures, .ended))
        XCTAssertTrue(send(gestures, .momentum, -50))
        settle()
        XCTAssertEqual(done, [.snap(.left)])
        isOnTitleBar = false
        XCTAssertFalse(send(gestures, .began))
        XCTAssertFalse(send(gestures, .momentum, -50), "of the next scroll")
    }

    func testScrollingElsewherePassesAndIsLookedAtOnce() {
        let gestures = gestures()
        isOnTitleBar = false
        XCTAssertFalse(send(gestures, .began))
        isOnTitleBar = true // the pointer drifted there while scrolling
        for _ in 0..<50 { XCTAssertFalse(send(gestures, .changed, 0, 10)) }
        XCTAssertFalse(send(gestures, .ended))
        XCTAssertFalse(send(gestures, .momentum, 0, 10))
        settle()
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(done, [])
    }

    func testAMouseWheelAlwaysPasses() {
        let gestures = gestures()
        for _ in 0..<10 { XCTAssertFalse(send(gestures, nil, 0, 100)) }
        XCTAssertEqual(asked, 0)
    }

    func testNotWhereItIsNotAllowed() {
        let gestures = gestures()
        gestures.isAllowed = { false }
        XCTAssertFalse(send(gestures, .began))
        XCTAssertFalse(send(gestures, .changed, -100))
        XCTAssertFalse(send(gestures, .ended))
        settle()
        XCTAssertEqual(done, [])
    }

    func testTheFingersCountNotTheContent() {
        let gestures = gestures()
        gestures.isNaturalScrolling = { false }
        _ = send(gestures, .began)
        _ = send(gestures, .changed, 0, -100)
        _ = send(gestures, .ended)
        settle()
        XCTAssertEqual(done, [.minimize])
    }

    func testAnInterruptedTapForgetsTheSwipe() {
        let gestures = gestures()
        _ = send(gestures, .began)
        _ = send(gestures, .changed, -100)
        XCTAssertFalse(gestures.handle(.tapDisabledByTimeout, .init(dx: 0, dy: 0, phase: nil, location: .zero)))
        XCTAssertFalse(send(gestures, .ended))
        settle()
        XCTAssertEqual(done, [])
    }

    func testReadingScrollEvents() throws {
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 7, wheel2: -9, wheel3: 0))
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        XCTAssertNil(TitleBarGestures.Scroll(event).phase)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(CGScrollPhase.changed.rawValue))
        XCTAssertEqual(TitleBarGestures.Scroll(event).phase, .changed)
        XCTAssertEqual(TitleBarGestures.Scroll(event).dx, -9)
        XCTAssertEqual(TitleBarGestures.Scroll(event).dy, 7)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 1)
        XCTAssertEqual(TitleBarGestures.Scroll(event).phase, .momentum)
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 0)
        XCTAssertNil(TitleBarGestures.Scroll(event).phase, "a wheel")
    }

    func testWhereTheTitleBarEnds() {
        let window = CGRect(x: -300, y: -500, width: 800, height: 600)
        let plain = CGRect(x: -293, y: -493, width: 14, height: 14), toolbar = CGRect(x: -281, y: -481, width: 14, height: 14)
        func isBar(_ y: CGFloat, _ button: CGRect) -> Bool { TitleBarGestures.isTitleBar(CGPoint(x: 100, y: y), window: window, closeButton: button) }
        XCTAssertTrue(isBar(-490, plain))
        XCTAssertFalse(isBar(-460, plain))
        XCTAssertTrue(isBar(-460, toolbar))
        XCTAssertFalse(isBar(-440, toolbar))
        XCTAssertFalse(isBar(-501, plain))
        XCTAssertFalse(isBar(-490, CGRect(x: 0, y: 900, width: 14, height: 14)), "nonsense from the app")
    }
}

/// In AppKit's coordinates: y grows upwards.
final class DockLayoutTests: XCTestCase {
    private let main = CGRect(x: 0, y: 0, width: 1512, height: 982), above = CGRect(x: -195, y: 982, width: 1920, height: 1080)
    private let one = URL(fileURLWithPath: "/Applications/One.app"), two = URL(fileURLWithPath: "/Applications/Two.app")

    private func bottom(y: CGFloat, screens: [CGRect]? = nil) -> DockLayout {
        DockLayout(edge: .bottom, frame: CGRect(x: 500, y: y, width: 120, height: 70),
                   items: [.init(url: one, frame: CGRect(x: 510, y: y, width: 50, height: 70)), .init(url: two, frame: CGRect(x: 560, y: y, width: 50, height: 70))],
                   screens: screens ?? [main, above])
    }

    func testFindingTheIcon() {
        let dock = bottom(y: 4)
        XCTAssertEqual(dock.item(at: CGPoint(x: 520, y: 40))?.url, one)
        XCTAssertEqual(dock.item(at: CGPoint(x: 570, y: 0))?.url, two, "down to the edge of the screen")
        XCTAssertNil(dock.item(at: CGPoint(x: 505, y: 40)))
        XCTAssertNil(dock.item(at: CGPoint(x: 520, y: 90)))
    }

    func testAHiddenDock() {
        let dock = bottom(y: -70)
        XCTAssertNil(dock.screen)
        XCTAssertNil(dock.item(at: CGPoint(x: 520, y: 0)))
        XCTAssertFalse(dock.isNear(CGPoint(x: 520, y: 40)), "that is some window")
        XCTAssertTrue(dock.isNear(CGPoint(x: 520, y: 0)), "about to come out")
        XCTAssertEqual(bottom(y: -20).screen, main, "nearly out")
    }

    func testAHiddenDockIsNotOnTheDisplayBelow() {
        let below = CGRect(x: 0, y: -800, width: 1280, height: 800)
        let dock = bottom(y: -70, screens: [main, below])
        XCTAssertNil(dock.screen)
        XCTAssertNil(dock.item(at: CGPoint(x: 520, y: -30)))
    }

    func testDocksAtTheSides() {
        let left = DockLayout(edge: .left, frame: CGRect(x: 4, y: 300, width: 70, height: 100), items: [.init(url: one, frame: CGRect(x: 4, y: 310, width: 70, height: 50))], screens: [main])
        XCTAssertEqual(left.item(at: CGPoint(x: 0, y: 320))?.url, one)
        XCTAssertTrue(left.isNear(CGPoint(x: 60, y: 350)))
        XCTAssertFalse(left.isNear(CGPoint(x: 700, y: 0)))
        let right = DockLayout(edge: .right, frame: CGRect(x: 1438, y: 300, width: 70, height: 100), items: [.init(url: two, frame: CGRect(x: 1438, y: 310, width: 70, height: 50))], screens: [main])
        XCTAssertEqual(right.item(at: CGPoint(x: 1511.5, y: 320))?.url, two)
        XCTAssertEqual(right.item(at: CGPoint(x: 1512, y: 320))?.url, two)
        XCTAssertFalse(right.isNear(CGPoint(x: 1400, y: 350)))
    }

    func testAwayFromTheDock() {
        XCTAssertFalse(bottom(y: 4).isNear(CGPoint(x: 700, y: 500)))
        XCTAssertFalse(DockLayout().isNear(.zero))
    }

    func testReadingTheRealDock() throws {
        try XCTSkipUnless(AXIsProcessTrusted(), "needs the Accessibility permission")
        let screens = NSScreen.screens.map(\.frame)
        let height = try XCTUnwrap(screens.first, "needs a display").height
        guard let dock = DockHover.current(screens: screens, primaryHeight: height) else { throw XCTSkip("no Dock running") }
        XCTAssertFalse(dock.items.isEmpty, "Finder is always there")
        XCTAssertTrue(dock.items.allSatisfy { $0.url.pathExtension == "app" && $0.frame.width > 0 && $0.frame.height > 0 })
    }
}

final class DockDwellTests: XCTestCase {
    private let one = URL(fileURLWithPath: "/One.app"), two = URL(fileURLWithPath: "/Two.app")

    func testRestingAndLeaving() {
        var dwell = DockDwell()
        XCTAssertNil(dwell.feed(one, at: 1, delay: 0.4))
        XCTAssertNil(dwell.feed(one, at: 1.3, delay: 0.4))
        XCTAssertEqual(dwell.feed(one, at: 1.41, delay: 0.4), .hover)
        XCTAssertNil(dwell.feed(one, at: 9, delay: 0.4), "once")
        XCTAssertEqual(dwell.feed(two, at: 9.1, delay: 0.4), .leave)
        XCTAssertEqual(dwell.feed(two, at: 9.51, delay: 0.4), .hover)
        XCTAssertEqual(dwell.feed(nil, at: 9.6, delay: 0.4), .leave)
        XCTAssertNil(dwell.feed(nil, at: 20, delay: 0.4))
    }

    func testPassingOverIconsReportsNothing() {
        var dwell = DockDwell()
        for n in 0..<10 { XCTAssertNil(dwell.feed(n % 2 == 0 ? one : two, at: Double(n) * 0.2, delay: 0.4)) }
        XCTAssertNil(dwell.feed(nil, at: 3, delay: 0.4))
    }

    func testAClickEndsItUntilThePointerHasBeenElsewhere() {
        var dwell = DockDwell()
        _ = dwell.feed(one, at: 1, delay: 0.4)
        _ = dwell.feed(one, at: 2, delay: 0.4)
        XCTAssertEqual(dwell.dismiss(), .leave)
        XCTAssertNil(dwell.dismiss())
        XCTAssertNil(dwell.feed(one, at: 5, delay: 0.4))
        _ = dwell.feed(nil, at: 6, delay: 0.4)
        _ = dwell.feed(one, at: 7, delay: 0.4)
        XCTAssertEqual(dwell.feed(one, at: 8, delay: 0.4), .hover)
    }
}
