import AppKit
import XCTest
@testable import Rondelle

final class HotCornerTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1500, height: 1000)

    private func corners(_ screens: [CGRect], of index: Int) -> Set<HotCorners.Corner> {
        let screen = screens[index]
        return Set(CornerVisit.spots(on: screens).filter { [screen.minX, screen.maxX].contains($0.point.x) && [screen.minY, screen.maxY].contains($0.point.y) }.map(\.corner))
    }

    // MARK: - Which corners count

    func testAllCornersOfASingleDisplay() {
        let spots = CornerVisit.spots(on: [screen])
        XCTAssertEqual(spots.count, 4)
        XCTAssertTrue(spots.contains(.init(corner: .topLeft, point: CGPoint(x: 0, y: 1000))))
        XCTAssertTrue(spots.contains(.init(corner: .bottomRight, point: CGPoint(x: 1500, y: 0))))
    }

    func testCornersBetweenTwoDisplaysOfTheSameHeightDoNotCount() {
        let screens = [screen, screen.offsetBy(dx: 1500, dy: 0)]
        XCTAssertEqual(corners(screens, of: 0), [.topLeft, .bottomLeft])
        XCTAssertEqual(corners(screens, of: 1), [.topRight, .bottomRight])
    }

    func testBesideASmallerDisplayTheTallerOneKeepsItsFreeCorner() {
        let screens = [screen, CGRect(x: 1500, y: 0, width: 800, height: 600)]
        XCTAssertEqual(corners(screens, of: 0), [.topLeft, .topRight, .bottomLeft])
        XCTAssertEqual(corners(screens, of: 1), [.topRight, .bottomRight])
    }

    func testAWiderDisplayAbove() {
        let screens = [screen, CGRect(x: -200, y: 1000, width: 1900, height: 1080)]
        XCTAssertEqual(corners(screens, of: 0), [.bottomLeft, .bottomRight])
        XCTAssertEqual(corners(screens, of: 1), Set(HotCorners.Corner.allCases))
    }

    func testDisplaysThatOnlyTouchAtACorner() {
        let screens = [screen, screen.offsetBy(dx: 1500, dy: 1000)]
        XCTAssertEqual(corners(screens, of: 0), [.topLeft, .bottomLeft, .bottomRight])
        XCTAssertEqual(corners(screens, of: 1), [.topLeft, .topRight, .bottomRight])
    }

    // MARK: - Resting

    private var visit = CornerVisit()
    private func move(_ x: CGFloat, _ y: CGFloat, at time: TimeInterval, busy: Bool = false) -> HotCorners.Corner? {
        visit.update(pointer: CGPoint(x: x, y: y), at: time, spots: CornerVisit.spots(on: [screen]), isBusy: { busy })
    }

    func testFiresOnceAfterResting() {
        XCTAssertNil(move(0, 1000, at: 10))
        XCTAssertTrue(visit.isResting)
        XCTAssertNil(move(0.5, 999, at: 10.14))
        XCTAssertEqual(move(0, 1000, at: 10.16), .topLeft)
        XCTAssertFalse(visit.isResting)
        XCTAssertNil(move(0, 1000, at: 12))
    }

    func testFarEdgesAreReachedAlthoughThePointerStopsJustShort() {
        XCTAssertNil(move(1499.98, 0.02, at: 10))
        XCTAssertEqual(move(1499.98, 0.02, at: 10.2), .bottomRight)
    }

    func testPassingThroughOrAlongAnEdgeDoesNothing() {
        XCTAssertNil(move(0, 1000, at: 10))
        XCTAssertNil(move(0, 900, at: 10.1))
        XCTAssertNil(move(0, 900, at: 11))
        XCTAssertNil(move(3, 1000, at: 12))
        XCTAssertNil(move(3, 1000, at: 13))
    }

    func testTheTimeStartsOverAfterWanderingOff() {
        XCTAssertNil(move(0, 1000, at: 10))
        XCTAssertNil(move(6, 1000, at: 10.1))
        XCTAssertFalse(visit.isResting)
        XCTAssertNil(move(0, 1000, at: 10.2))
        XCTAssertNil(move(0, 1000, at: 10.3))
        XCTAssertEqual(move(0, 1000, at: 10.36), .topLeft)
    }

    func testHasToLeaveBeforeFiringAgain() {
        _ = move(0, 1000, at: 10)
        XCTAssertEqual(move(0, 1000, at: 10.2), .topLeft)
        XCTAssertNil(move(8, 1000, at: 10.3)) // trembling is not leaving
        XCTAssertNil(move(0, 1000, at: 10.4))
        XCTAssertNil(move(0, 1000, at: 11))
        XCTAssertNil(move(30, 1000, at: 11.1))
        XCTAssertNil(move(0, 1000, at: 11.2))
        XCTAssertEqual(move(0, 1000, at: 11.4), .topLeft)
    }

    func testAnotherCornerWorksRightAway() {
        _ = move(0, 1000, at: 10)
        XCTAssertEqual(move(0, 1000, at: 10.2), .topLeft)
        XCTAssertNil(move(1500, 1000, at: 10.3))
        XCTAssertEqual(move(1500, 1000, at: 10.5), .topRight)
    }

    func testAHeldButtonSpoilsTheWholeVisit() {
        XCTAssertNil(move(0, 1000, at: 10, busy: true))
        XCTAssertNil(move(0, 1000, at: 10.2)) // let go in the corner, after moving a window there
        XCTAssertNil(move(0, 1000, at: 11))
        _ = move(100, 900, at: 12)
        _ = move(0, 1000, at: 12.1)
        XCTAssertEqual(move(0, 1000, at: 12.3), .topLeft)
    }

    func testAClickInTheCornerSpoilsTheVisit() {
        XCTAssertNil(move(0, 1000, at: 10))
        XCTAssertNil(move(0, 1000, at: 10.1, busy: true))
        XCTAssertNil(move(0, 1000, at: 10.3))
    }

    func testTheButtonIsOnlyAskedAboutInACorner() {
        _ = visit.update(pointer: CGPoint(x: 700, y: 500), at: 10, spots: CornerVisit.spots(on: [screen]), isBusy: { XCTFail("asked"); return false })
    }

    func testACornerSwitchedOffMeanwhileDoesNothing() {
        XCTAssertNil(move(0, 1000, at: 10))
        XCTAssertNil(visit.update(pointer: CGPoint(x: 0, y: 1000), at: 10.3, spots: [], isBusy: { false }))
        XCTAssertFalse(visit.isResting)
    }
}
