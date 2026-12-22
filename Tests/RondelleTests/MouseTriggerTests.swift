import AppKit
import XCTest
@testable import Rondelle

final class MouseButtonTriggerTests: XCTestCase {
    private var log: [String] = []
    private func trigger() -> MouseButtonTrigger {
        let trigger = MouseButtonTrigger()
        trigger.watch(button: 2)
        trigger.onPress = { [unowned self] _ in self.log.append("press") }
        trigger.onRelease = { [unowned self] _ in self.log.append("release") }
        return trigger
    }
    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }

    func testTheChosenButtonOpensAndIsKeptFromTheApp() {
        let trigger = trigger()
        XCTAssertTrue(trigger.handle(.otherMouseDown, button: 2))
        XCTAssertTrue(trigger.isDown)
        XCTAssertTrue(trigger.handle(.otherMouseUp, button: 2))
        XCTAssertFalse(trigger.isDown)
        settle()
        XCTAssertEqual(log, ["press", "release"])
    }

    func testOtherButtonsPassThrough() {
        let trigger = trigger()
        XCTAssertFalse(trigger.handle(.otherMouseDown, button: 3))
        XCTAssertFalse(trigger.handle(.otherMouseUp, button: 3))
        settle()
        XCTAssertEqual(log, [])
    }

    func testInAnExcludedAppTheWholeClickPassesThrough() {
        let trigger = trigger()
        var allowed = false
        trigger.isAllowed = { allowed }
        XCTAssertFalse(trigger.handle(.otherMouseDown, button: 2))
        allowed = true // the app in front changed while the button was down
        XCTAssertFalse(trigger.handle(.otherMouseUp, button: 2))
        settle()
        XCTAssertEqual(log, [])
    }

    func testAPressThatWasKeptIsReleasedEvenIfTheAppInFrontIsNowExcluded() {
        let trigger = trigger()
        XCTAssertTrue(trigger.handle(.otherMouseDown, button: 2))
        trigger.isAllowed = { false }
        XCTAssertTrue(trigger.handle(.otherMouseUp, button: 2))
        settle()
        XCTAssertEqual(log, ["press", "release"])
    }
}

final class ShakeDetectorTests: XCTestCase {
    /// Moves back and forth, `stroke` points each way; returns after how many strokes it counted as a shake.
    private func strokes(_ stroke: CGFloat, _ sensitivity: ShakeDetector.Sensitivity, seconds: TimeInterval = 0.08) -> Int? {
        let detector = ShakeDetector()
        detector.sensitivity = sensitivity
        var shaken = false
        detector.onShake = { shaken = true }
        var x: CGFloat = 0, time: TimeInterval = 100
        detector.handle(NSPoint(x: x, y: 0), at: time)
        for n in 1...12 {
            for _ in 0..<8 {
                x += (n % 2 == 1 ? 1 : -1) * stroke / 8
                time += seconds / 8
                detector.handle(NSPoint(x: x, y: 0), at: time)
                if shaken { return n }
            }
        }
        return nil
    }

    func testSensitivityChangesHowMuchShakingItTakes() throws {
        XCTAssertNil(strokes(80, .low))
        XCTAssertNotNil(strokes(80, .medium))
        XCTAssertNil(strokes(50, .medium))
        XCTAssertNotNil(strokes(50, .high))
        XCTAssertNil(strokes(30, .high))
        let low = try XCTUnwrap(strokes(200, .low)), medium = try XCTUnwrap(strokes(200, .medium)), high = try XCTUnwrap(strokes(200, .high))
        XCTAssertGreaterThan(low, medium)
        XCTAssertGreaterThan(medium, high)
    }

    func testSlowMovementIsNeverAShake() {
        for sensitivity in ShakeDetector.Sensitivity.allCases { XCTAssertNil(strokes(300, sensitivity, seconds: 0.5)) }
    }

    func testIgnoredWhereNotAllowed() {
        let detector = ShakeDetector()
        var shakes = 0
        detector.onShake = { shakes += 1 }
        detector.isAllowed = { false }
        for n in 0..<200 { detector.handle(NSPoint(x: (n / 4) % 2 == 0 ? CGFloat(n % 4) * 50 : 200 - CGFloat(n % 4) * 50, y: 0), at: 100 + Double(n) * 0.01) }
        XCTAssertEqual(shakes, 0)
    }
}

final class MouseSettingsTests: XCTestCase {
    private let keys = ["shakeSensitivity", "mouseButton", "mouseExcludedApps"]
    override func setUp() { keys.forEach(UserDefaults.standard.removeObject) }
    override func tearDown() { keys.forEach(UserDefaults.standard.removeObject) }

    func testDefaultsChangeNothingForExistingUsers() {
        XCTAssertEqual(Settings.shared.shakeSensitivity, .medium)
        XCTAssertEqual(Settings.shared.mouseButton, .off)
        XCTAssertEqual(Settings.shared.mouseExcludedApps, [])
    }

    func testExcludingAnAppTwiceListsItOnce() {
        Settings.shared.setMouseExcluded(true, app: "a")
        Settings.shared.setMouseExcluded(true, app: "b")
        Settings.shared.setMouseExcluded(true, app: "a")
        XCTAssertEqual(Set(Settings.shared.mouseExcludedApps), ["a", "b"])
        XCTAssertEqual(Settings.shared.mouseExcludedApps.count, 2)
        Settings.shared.setMouseExcluded(false, app: "a")
        XCTAssertEqual(Settings.shared.mouseExcludedApps, ["b"])
    }
}
