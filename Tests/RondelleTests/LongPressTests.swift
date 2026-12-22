import AppKit
import XCTest
@testable import Rondelle

final class LongPressTests: XCTestCase {
    private let start = CGPoint(x: 100, y: 100)
    private var press = LongPress()

    func testHoldingStillOverSomethingInertIsDue() {
        let number = press.begin(at: start, time: 10)
        press.judge(number, isInert: true)
        XCTAssertFalse(press.isDue(number, at: 10.79, delay: 0.8))
        XCTAssertTrue(press.isDue(number, at: 10.81, delay: 0.8))
        XCTAssertFalse(press.isDue(number, at: 10.81, delay: 1.2))
    }

    func testNothingHappensUntilTheTargetIsKnown() {
        let number = press.begin(at: start, time: 10)
        XCTAssertFalse(press.isDue(number, at: 11, delay: 0.8))
        press.judge(number, isInert: true)
        XCTAssertTrue(press.isDue(number, at: 11, delay: 0.8))
    }

    func testOverAControlThePressIsOver() {
        let number = press.begin(at: start, time: 10)
        press.judge(number, isInert: false)
        press.judge(number, isInert: true)
        XCTAssertFalse(press.isDue(number, at: 11, delay: 0.8))
    }

    func testASmallTrembleIsStillHolding() {
        let number = press.begin(at: start, time: 10)
        press.judge(number, isInert: true)
        press.move(to: CGPoint(x: 104, y: 104))
        press.move(to: CGPoint(x: 100, y: 94))
        XCTAssertTrue(press.isDue(number, at: 11, delay: 0.8))
    }

    func testADragNeverFiresEvenIfItComesBack() {
        let number = press.begin(at: start, time: 10)
        press.judge(number, isInert: true)
        press.move(to: CGPoint(x: 105, y: 104))
        press.move(to: start)
        XCTAssertFalse(press.isDue(number, at: 11, delay: 0.8))
    }

    func testLettingGoEarlyIsAClick() {
        let number = press.begin(at: start, time: 10)
        press.judge(number, isInert: true)
        press.end()
        XCTAssertFalse(press.isDue(number, at: 11, delay: 0.8))
    }

    func testALateAnswerDoesNotCountForTheNextPress() {
        let first = press.begin(at: start, time: 10)
        press.end()
        let second = press.begin(at: start, time: 10.2)
        press.judge(first, isInert: true)
        XCTAssertFalse(press.isDue(second, at: 11.2, delay: 0.8))
        XCTAssertFalse(press.isDue(first, at: 11.2, delay: 0.8))
        press.judge(second, isInert: true)
        XCTAssertTrue(press.isDue(second, at: 11.2, delay: 0.8))
    }

    func testOnceFiredItCanMoveAndDoesNotFireAgain() {
        let number = press.begin(at: start, time: 10)
        press.judge(number, isInert: true)
        press.fire()
        press.move(to: CGPoint(x: 300, y: 300))
        XCTAssertTrue(press.hasFired)
        XCTAssertFalse(press.isDue(number, at: 12, delay: 0.8))
        press.end()
        XCTAssertFalse(press.hasFired)
    }
}

final class LongPressTriggerTests: XCTestCase {
    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }

    func testOnlyTheRestOfAPressThatOpenedTheRingIsKeptFromTheApp() {
        let trigger = LongPressTrigger()
        var releases = 0
        trigger.onRelease = { _ in releases += 1 }
        _ = trigger.press.begin(at: .zero, time: 10)
        XCTAssertFalse(trigger.handle(.leftMouseDragged))
        XCTAssertFalse(trigger.handle(.leftMouseUp))
        trigger.press.fire()
        XCTAssertTrue(trigger.isDown)
        XCTAssertTrue(trigger.handle(.leftMouseDragged))
        XCTAssertTrue(trigger.handle(.leftMouseUp))
        XCTAssertFalse(trigger.isDown)
        XCTAssertFalse(trigger.handle(.leftMouseUp))
        settle()
        XCTAssertEqual(releases, 1)
    }

    func testLosingTheTapLetsGo() {
        let trigger = LongPressTrigger()
        var releases = 0
        trigger.onRelease = { _ in releases += 1 }
        trigger.press.fire()
        XCTAssertFalse(trigger.handle(.tapDisabledByTimeout))
        XCTAssertFalse(trigger.isDown)
        settle()
        XCTAssertEqual(releases, 1)
    }
}

final class PressTargetTests: XCTestCase {
    func testBackgroundsAndPlainTextAreInert() {
        // The desktop, as Finder describes it, then the empty part of a web page.
        XCTAssertTrue(PressTarget.isInert(roles: ["AXGroup", "AXScrollArea", "AXApplication"]))
        XCTAssertTrue(PressTarget.isInert(roles: ["AXWebArea", "AXScrollArea", "AXGroup", "AXGroup", "AXWindow"]))
        XCTAssertTrue(PressTarget.isInert(roles: ["AXStaticText", "AXGroup", "AXWebArea"]))
    }

    func testControlsAreNot() {
        for role in ["AXTextField", "AXTextArea", "AXComboBox", "AXScrollBar", "AXValueIndicator", "AXSlider", "AXSplitter", "AXButton", "AXMenuBarItem", "AXDockItem", "AXToolbar"] {
            XCTAssertFalse(PressTarget.isInert(roles: [role, "AXWindow", "AXApplication"]), role)
        }
    }

    func testPartsOfControlsAreNot() {
        XCTAssertFalse(PressTarget.isInert(roles: ["AXStaticText", "AXTextField", "AXGroup"]))
        XCTAssertFalse(PressTarget.isInert(roles: ["AXStaticText", "AXLink", "AXGroup"]))
        XCTAssertFalse(PressTarget.isInert(roles: ["AXStaticText", "AXGroup", "AXButton"]))
        XCTAssertFalse(PressTarget.isInert(roles: ["AXStaticText", "AXCell", "AXRow", "AXTable"]))
        XCTAssertFalse(PressTarget.isInert(roles: ["AXGroup", "AXSlider"]))
    }

    func testWhenInDoubtNot() {
        XCTAssertFalse(PressTarget.isInert(roles: []))
        XCTAssertFalse(PressTarget.isInert(roles: ["AXUnknown", "AXGroup"]))
        // A file on the desktop, about to be dragged.
        XCTAssertFalse(PressTarget.isInert(roles: ["AXImage", "AXGroup", "AXScrollArea"]))
        // All that some apps say, wherever the pointer is.
        XCTAssertFalse(PressTarget.isInert(roles: ["AXWindow", "AXApplication"]))
    }
}
