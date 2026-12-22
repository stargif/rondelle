import AppKit
import XCTest
@testable import Rondelle

final class ModifierTapTests: XCTestCase {
    private var taps = ModifierTaps(key: .command)
    private var lastInput: TimeInterval = 0
    private let left: UInt16 = 55, right: UInt16 = 54, shift: UInt16 = 56

    private func change(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags, at time: TimeInterval) -> Bool {
        taps.change(keyCode: keyCode, flags: flags, at: time, lastInput: { lastInput })
    }

    /// Taps at the given times, each held for `hold`; returns the taps that completed a double tap.
    private func tap(_ keyCode: UInt16, _ flag: NSEvent.ModifierFlags = .command, at times: [TimeInterval], hold: TimeInterval = 0.06) -> [Int] {
        times.enumerated().compactMap { index, time in
            XCTAssertFalse(change(keyCode, flag, at: time))
            return change(keyCode, [], at: time + hold) ? index : nil
        }
    }

    func testTwoQuickTaps() {
        XCTAssertEqual(tap(left, at: [10, 10.2]), [1])
    }

    func testOneTapOrTwoSlowOnesDoNothing() {
        XCTAssertEqual(tap(left, at: [10]), [])
        XCTAssertEqual(tap(left, at: [20, 20.36]), [])
    }

    func testAfterASlowTapTheNextQuickOneCounts() {
        XCTAssertEqual(tap(left, at: [10, 10.5, 10.7]), [2])
    }

    func testAThirdTapDoesNotFireAgain() {
        XCTAssertEqual(tap(left, at: [10, 10.15, 10.3]), [1])
    }

    func testAKeyHeldIsNotTapped() {
        XCTAssertEqual(tap(left, at: [10, 10.3], hold: 0.27), [])
        XCTAssertFalse(change(left, .command, at: 20))
        XCTAssertFalse(change(left, [], at: 20.06))
        XCTAssertFalse(change(left, .command, at: 20.2))
        XCTAssertFalse(change(left, [], at: 21))
    }

    func testEitherSideCountsUnlessTheNameSaysWhich() {
        XCTAssertFalse(change(left, .command, at: 10))
        XCTAssertFalse(change(left, [], at: 10.05))
        XCTAssertFalse(change(right, .command, at: 10.2))
        XCTAssertTrue(change(right, [], at: 10.25))

        taps = ModifierTaps(key: .rightCommand)
        XCTAssertEqual(tap(left, at: [20, 20.2]), [])
        XCTAssertEqual(tap(right, at: [30, 30.2]), [1])
        taps = ModifierTaps(key: .rightOption)
        XCTAssertEqual(tap(58, .option, at: [40, 40.2]), [])
        XCTAssertEqual(tap(61, .option, at: [50, 50.2]), [1])
    }

    func testShortcutsAreNotTaps() {
        // ⌘C, ⌘V in a hurry.
        XCTAssertFalse(change(left, .command, at: 10))
        lastInput = 10.05
        XCTAssertFalse(change(left, [], at: 10.1))
        XCTAssertFalse(change(left, .command, at: 10.2))
        lastInput = 10.25
        XCTAssertFalse(change(left, [], at: 10.3))
    }

    func testTheSecondPressCanStillBecomeAShortcut() {
        XCTAssertFalse(change(left, .command, at: 10))
        XCTAssertFalse(change(left, [], at: 10.05))
        XCTAssertFalse(change(left, .command, at: 10.2))
        lastInput = 10.22
        XCTAssertFalse(change(left, [], at: 10.25))
    }

    func testAKeyOrClickBetweenTheTapsStartsOver() {
        XCTAssertEqual(tap(left, at: [10]), [])
        lastInput = 10.1
        XCTAssertEqual(tap(left, at: [10.2]), [])
        XCTAssertEqual(tap(left, at: [10.4]), [0])
    }

    func testInputBeforeTheTapsDoesNotMatter() {
        lastInput = 9.99
        XCTAssertEqual(tap(left, at: [10, 10.2]), [1])
    }

    func testAnotherModifierInBetweenStartsOver() {
        XCTAssertEqual(tap(left, at: [10]), [])
        XCTAssertEqual(tap(shift, .shift, at: [10.1], hold: 0.03), [])
        XCTAssertEqual(tap(left, at: [10.2]), [])
    }

    func testTogetherWithAnotherModifierItIsNotAlone() {
        for start in [10, 10.2] {
            XCTAssertFalse(change(shift, .shift, at: start))
            XCTAssertFalse(change(left, [.shift, .command], at: start + 0.02))
            XCTAssertFalse(change(left, .shift, at: start + 0.06))
            XCTAssertFalse(change(shift, [], at: start + 0.08))
        }
    }

    func testBothSidesAtOnceIsNotATap() {
        for start in [10, 10.2] {
            XCTAssertFalse(change(left, .command, at: start))
            XCTAssertFalse(change(right, .command, at: start + 0.02))
            XCTAssertFalse(change(right, .command, at: start + 0.04))
            XCTAssertFalse(change(left, [], at: start + 0.06))
        }
    }

    func testCapsLockBeingOnDoesNotMatter() {
        for (start, fires) in [(10, false), (10.2, true)] {
            XCTAssertFalse(change(left, [.command, .capsLock], at: start))
            XCTAssertEqual(change(left, .capsLock, at: start + 0.05), fires)
        }
    }

    func testTheGlobeKeyMacOSPressesAfterFnDoesNotMatter() {
        taps = ModifierTaps(key: .fn)
        XCTAssertEqual(tap(63, .function, at: [10]), [])
        lastInput = 10.07
        XCTAssertEqual(tap(63, .function, at: [10.2]), [0])
        // But fn with a key is a shortcut.
        XCTAssertFalse(change(63, .function, at: 20))
        lastInput = 20.03
        XCTAssertFalse(change(63, [], at: 20.05))
        XCTAssertEqual(tap(63, .function, at: [20.2]), [])
    }

    func testEveryKeyWorksAndHasItsOwnName() {
        for key in ModifierKey.allCases {
            taps = ModifierTaps(key: key)
            for keyCode in key.keyCodes { XCTAssertEqual(tap(keyCode, key.flag, at: [10, 10.2]), [1], key.rawValue) }
        }
        XCTAssertEqual(Set(ModifierKey.allCases.map(\.title)).count, ModifierKey.allCases.count)
    }
}
