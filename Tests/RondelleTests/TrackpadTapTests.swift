import XCTest
@testable import Rondelle

final class TrackpadTapTests: XCTestCase {
    private var tap = FingerTap(fingers: 3)

    private func frame(_ count: Int, at time: TimeInterval, ids: [Int32]? = nil, movedBy distance: CGFloat = 0) -> Bool {
        tap.frame(touching: count, at: time) {
            (ids ?? Array(0..<Int32(count))).map { .init(id: $0, position: CGPoint(x: 30 + 20 * CGFloat($0) + distance, y: 40)) }
        }
    }

    /// Plays frames of (seconds, fingers touching); returns whether any of them completed a tap.
    private func play(_ frames: [(TimeInterval, Int)]) -> Bool {
        frames.map { frame($0.1, at: 100 + $0.0) }.contains(true)
    }

    func testThreeFingersDownAndUp() {
        XCTAssertTrue(play([(0, 3), (0.05, 3), (0.1, 0)]))
    }

    func testFingersNeedNotLandOrLeaveTogether() {
        XCTAssertTrue(play([(0, 1), (0.03, 2), (0.06, 3), (0.15, 3), (0.17, 2), (0.18, 1), (0.2, 0)]))
    }

    func testFiresOncePerTapAndAgainForTheNext() {
        XCTAssertTrue(play([(0, 3), (0.1, 0)]))
        XCTAssertFalse(play([(0.11, 0), (0.12, 0)]))
        XCTAssertTrue(play([(0.3, 3), (0.4, 0)]))
    }

    func testFewerOrMoreFingersDoNothing() {
        XCTAssertFalse(play([(0, 1), (0.1, 0)]))
        XCTAssertFalse(play([(1, 2), (1.1, 0)]))
        XCTAssertFalse(play([(2, 3), (2.05, 4), (2.08, 3), (2.1, 0)]))
        XCTAssertFalse(play([(3, 5), (3.1, 0)]))
    }

    func testFourFingersWhenAskedFor() {
        tap = FingerTap(fingers: 4)
        XCTAssertFalse(play([(0, 3), (0.1, 0)]))
        XCTAssertTrue(play([(1, 2), (1.04, 4), (1.1, 1), (1.12, 0)]))
    }

    func testRestingIsNotATap() {
        XCTAssertTrue(play([(0, 3), (0.24, 0)]))
        XCTAssertFalse(play([(1, 3), (1.26, 0)]))
        XCTAssertFalse(play([(2, 3), (2.3, 3), (2.31, 0)]))
    }

    func testFingersAddedLateDoNotCount() {
        XCTAssertTrue(play([(0, 1), (0.11, 3), (0.2, 0)]))
        XCTAssertFalse(play([(1, 1), (1.13, 3), (1.2, 0)]))
        // Two fingers tapping beside one that rests.
        XCTAssertFalse(play([(2, 1), (3, 1), (3.1, 3), (3.15, 1), (4, 0)]))
    }

    func testSlidingIsASwipe() {
        XCTAssertFalse(frame(3, at: 100))
        XCTAssertFalse(frame(3, at: 100.05, movedBy: 3))
        XCTAssertTrue(frame(0, at: 100.1))
        XCTAssertFalse(frame(3, at: 101))
        XCTAssertFalse(frame(3, at: 101.05, movedBy: 5))
        XCTAssertFalse(frame(3, at: 101.07))
        XCTAssertFalse(frame(0, at: 101.1))
    }

    func testAFingerComingBackSpoilsIt() {
        XCTAssertFalse(play([(0, 3), (0.05, 2), (0.08, 3), (0.12, 0)]))
        XCTAssertFalse(frame(3, at: 101))
        XCTAssertFalse(frame(3, at: 101.05, ids: [0, 1, 7]))
        XCTAssertFalse(frame(0, at: 101.1))
    }

    func testAfterSomethingElseTheNextTapCounts() {
        XCTAssertFalse(play([(0, 3), (0.05, 4), (1, 2), (1.1, 0)]))
        XCTAssertTrue(play([(1.5, 3), (1.6, 0)]))
    }

    func testContactsAreNotReadWithFewerFingers() {
        for count in [1, 2, 2, 1, 0] {
            XCTAssertFalse(tap.frame(touching: count, at: 100) { XCTFail("read"); return [] })
        }
    }

    // MARK: - MultitouchSupport

    private func record(state: Int32) -> [UInt8] {
        var record = [UInt8](repeating: 0, count: ContactRecord.size)
        record.withUnsafeMutableBytes {
            $0.storeBytes(of: 5, toByteOffset: 16, as: Int32.self)
            $0.storeBytes(of: state, toByteOffset: 20, as: Int32.self)
            $0.storeBytes(of: 0.5, toByteOffset: 32, as: Float.self)
            $0.storeBytes(of: 0.25, toByteOffset: 36, as: Float.self)
        }
        return record
    }

    func testReadingAContact() throws {
        try record(state: 4).withUnsafeBytes {
            let contact = ContactRecord.contact(try XCTUnwrap($0.baseAddress), surface: CGSize(width: 120, height: 80))
            XCTAssertEqual(contact.id, 5)
            XCTAssertEqual(contact.position, CGPoint(x: 60, y: 20))
        }
    }

    func testOnlyFingersOnTheSurfaceTouch() throws {
        let expected: [Int32: Bool?] = [0: false, 1: false, 2: false, 3: true, 4: true, 5: false, 6: false, 7: false, 8: nil, -1: nil, 1_000_000: nil]
        for (state, touches) in expected {
            try record(state: state).withUnsafeBytes { XCTAssertEqual(ContactRecord.isTouching(try XCTUnwrap($0.baseAddress)), touches, "\(state)") }
        }
    }

    /// Talks to the real trackpad, if there is one, but only listens.
    func testStartingAndStoppingOverAndOver() throws {
        try XCTSkipUnless(TrackpadTapTrigger.isAvailable)
        for _ in 0..<5 {
            let trigger = TrackpadTapTrigger()
            XCTAssertTrue(trigger.start(fingers: 3))
            XCTAssertTrue(trigger.start(fingers: 4))
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            trigger.stop()
            trigger.stop()
            XCTAssertTrue(trigger.start())
        }
        // The last ones went away without being stopped. Wait until their devices are let go of too.
        RunLoop.main.run(until: Date().addingTimeInterval(2.5))
        XCTAssertTrue(TrackpadTapTrigger.isAvailable)
    }
}
