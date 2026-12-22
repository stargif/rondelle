import GameController
import XCTest
@testable import Rondelle

final class StickDirectionTests: XCTestCase {
    private var stick = StickDirection()

    func testUpOnTheStickIsUpOnTheScreen() {
        XCTAssertEqual(stick.update(left: CGVector(dx: 0, dy: 1), right: .zero), CGVector(dx: 0, dy: -1))
        XCTAssertEqual(stick.update(left: CGVector(dx: -0.8, dy: 0), right: .zero), CGVector(dx: -0.8, dy: 0))
    }

    func testDriftIsIgnored() {
        XCTAssertNil(stick.update(left: CGVector(dx: 0.1, dy: 0.05), right: CGVector(dx: -0.2, dy: 0.3)))
        XCTAssertNil(stick.update(left: CGVector(dx: 0.39, dy: 0), right: .zero))
        XCTAssertNotNil(stick.update(left: CGVector(dx: 0.41, dy: 0), right: .zero))
    }

    func testTheDeadZoneIsRound() {
        XCTAssertNotNil(stick.update(left: CGVector(dx: 0.3, dy: 0.3), right: .zero))
    }

    func testLettingGoIsReportedOnce() {
        _ = stick.update(left: CGVector(dx: 1, dy: 0), right: .zero)
        XCTAssertEqual(stick.update(left: CGVector(dx: 0.35, dy: 0), right: .zero), CGVector(dx: 0.35, dy: 0))
        XCTAssertEqual(stick.update(left: CGVector(dx: 0.2, dy: 0), right: .zero), .zero)
        XCTAssertNil(stick.update(left: .zero, right: .zero))
        // Swinging back past the middle is not a push the other way.
        XCTAssertNil(stick.update(left: CGVector(dx: -0.35, dy: 0), right: .zero))
    }

    func testTheStickPushedFurtherCounts() {
        XCTAssertEqual(stick.update(left: CGVector(dx: 0.2, dy: 0), right: CGVector(dx: 0, dy: -0.9)), CGVector(dx: 0, dy: 0.9))
        XCTAssertEqual(stick.update(left: CGVector(dx: 1, dy: 0), right: CGVector(dx: 0, dy: -0.9)), CGVector(dx: 1, dy: 0))
    }

    func testNeverLongerThanOne() throws {
        let direction = try XCTUnwrap(stick.update(left: CGVector(dx: 1, dy: 1), right: .zero))
        XCTAssertEqual(hypot(direction.dx, direction.dy), 1, accuracy: 0.0001)
        XCTAssertEqual(direction.dx, -direction.dy, accuracy: 0.0001)
    }
}

/// Uses the simulated controller GameController itself offers.
final class ControllerInputTests: XCTestCase {
    private var log: [String] = []

    private func input() -> ControllerInput {
        let input = ControllerInput()
        input.onOpen = { [unowned self] in self.log.append("open") }
        input.onMove = { [unowned self] in self.log.append("move \($0.dx) \($0.dy)") }
        input.onConfirm = { [unowned self] in self.log.append("confirm") }
        input.onBack = { [unowned self] in self.log.append("back") }
        input.onPage = { [unowned self] in self.log.append("page \($0)") }
        input.onStateChange = { [unowned self] in self.log.append("state") }
        return input
    }

    private func press(_ button: GCControllerButtonInput?) {
        for value: Float in [1, 0] {
            button?.setValue(value)
            settle()
        }
    }

    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }

    func testButtonsAndSticks() throws {
        let input = input(), controller = GCController.withExtendedGamepad()
        let pad = try XCTUnwrap(controller.extendedGamepad)
        input.connect(controller)
        input.connect(controller)
        XCTAssertEqual(input.controllerNames.count, 1)
        [pad.buttonMenu, pad.buttonOptions, pad.buttonA, pad.buttonB, pad.leftShoulder, pad.rightShoulder, pad.buttonX].forEach(press)
        XCTAssertEqual(log, ["state", "open", "open", "confirm", "back", "page -1", "page 1"])

        log = []
        pad.rightThumbstick.setValueForXAxis(0, yAxis: 1)
        settle()
        XCTAssertEqual(log.last, "move 0.0 -1.0")
        input.disconnect(controller)
        XCTAssertEqual(log.suffix(2), ["move 0.0 0.0", "state"])
        XCTAssertEqual(input.controllerNames, [])

        log = []
        press(pad.buttonA)
        XCTAssertEqual(log, [])
    }

    func testWhereNotAllowedOnlyOpeningIsIgnored() throws {
        let input = input(), controller = GCController.withExtendedGamepad()
        let pad = try XCTUnwrap(controller.extendedGamepad)
        input.isAllowed = { false }
        input.connect(controller)
        press(pad.buttonMenu)
        press(pad.buttonA)
        XCTAssertEqual(log, ["state", "confirm"])
    }

    func testListensInTheBackgroundOnlyWhileStarted() {
        let input = ControllerInput()
        input.start()
        input.start()
        XCTAssertTrue(GCController.shouldMonitorBackgroundEvents)
        input.stop()
        XCTAssertFalse(GCController.shouldMonitorBackgroundEvents)
        XCTAssertEqual(input.controllerNames, [])
    }
}
