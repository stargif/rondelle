import Carbon.HIToolbox
import XCTest
@testable import Rondelle

final class SwitcherKeyTests: XCTestCase {
    private typealias Decision = SwitcherKeyLogic.Decision
    private let option = CGEventFlags.maskAlternate, command = CGEventFlags.maskCommand, shift = CGEventFlags.maskShift

    private func press(_ logic: inout SwitcherKeyLogic, _ key: Int, _ flags: CGEventFlags, isRepeat: Bool = false, isOpen: Bool = false, isSecure: Bool = false) -> SwitcherKeyLogic.Decision {
        logic.keyDown(key, flags: flags, isRepeat: isRepeat, isOpen: isOpen, isSecure: isSecure)
    }

    func testWhatOpens() {
        var logic = SwitcherKeyLogic()
        XCTAssertEqual(press(&logic, kVK_Tab, option), Decision(action: .open(onlyFrontApp: false, backwards: false), consumes: true))
        XCTAssertEqual(press(&logic, kVK_Tab, [option, shift]), Decision(action: .open(onlyFrontApp: false, backwards: true), consumes: true))
        XCTAssertEqual(press(&logic, kVK_ANSI_Grave, option), Decision(action: .open(onlyFrontApp: true, backwards: false), consumes: true))
        // Caps Lock and the flag for "not a modifier" change nothing.
        XCTAssertTrue(press(&logic, kVK_Tab, [option, .maskAlphaShift, .maskNonCoalesced]).consumes)
    }

    func testEverythingElsePasses() {
        var logic = SwitcherKeyLogic()
        logic.replacesCommandTab = true
        let others: [(Int, CGEventFlags)] = [
            (kVK_Tab, []), (kVK_Tab, shift), (kVK_ANSI_Grave, []), (kVK_ANSI_Grave, command), (kVK_ANSI_A, option), (kVK_Space, command),
            (kVK_Tab, [option, command]), (kVK_Tab, [option, .maskControl]), (kVK_Tab, .maskControl),
        ]
        for (key, flags) in others {
            for isOpen in [false, true] { XCTAssertEqual(press(&logic, key, flags, isOpen: isOpen), .pass, "\(key) \(flags)") }
        }
    }

    func testCommandTabOnlyWhenWanted() {
        var logic = SwitcherKeyLogic()
        XCTAssertEqual(press(&logic, kVK_Tab, command), .pass)
        logic.replacesCommandTab = true
        XCTAssertEqual(press(&logic, kVK_Tab, command), Decision(action: .open(onlyFrontApp: false, backwards: false), consumes: true))
        XCTAssertEqual(logic.flagsChanged([option], isOpen: true), .commit)
    }

    func testSteppingAndLettingGo() {
        var logic = SwitcherKeyLogic()
        _ = press(&logic, kVK_Tab, option)
        XCTAssertEqual(press(&logic, kVK_Tab, option, isRepeat: true, isOpen: true), Decision(action: .advance(1), consumes: true))
        XCTAssertEqual(logic.flagsChanged([option, shift], isOpen: true), .none, "⇧ is not the shortcut's own modifier")
        XCTAssertEqual(press(&logic, kVK_Tab, [option, shift], isOpen: true), Decision(action: .advance(-1), consumes: true))
        XCTAssertEqual(logic.flagsChanged([shift], isOpen: true), .commit)
        XCTAssertEqual(logic.flagsChanged([], isOpen: true), .none, "only once")
    }

    func testLettingGoAfterEscapeDoesNothing() {
        var logic = SwitcherKeyLogic()
        _ = press(&logic, kVK_Tab, option)
        XCTAssertEqual(press(&logic, kVK_Tab, option, isRepeat: true), Decision(consumes: true), "must not open again by itself")
        XCTAssertEqual(logic.flagsChanged([], isOpen: false), .none)
        XCTAssertNil(logic.held)
        XCTAssertEqual(press(&logic, kVK_Tab, option, isRepeat: true), .pass, "a repeat of a press that wasn't kept")
    }

    /// Opened to stay by something else: the keys step through it, and letting go doesn't choose.
    func testASwitcherThatStaysOpen() {
        var logic = SwitcherKeyLogic()
        XCTAssertEqual(press(&logic, kVK_Tab, option, isOpen: true), Decision(action: .advance(1), consumes: true))
        XCTAssertEqual(logic.flagsChanged([], isOpen: true), .none)
    }

    func testNoKeyIsKeptWhileAPasswordIsTyped() {
        var logic = SwitcherKeyLogic()
        logic.replacesCommandTab = true
        for isOpen in [false, true] {
            XCTAssertEqual(press(&logic, kVK_Tab, option, isOpen: isOpen, isSecure: true), .pass)
            XCTAssertEqual(press(&logic, kVK_Tab, command, isOpen: isOpen, isSecure: true), .pass)
        }
        XCTAssertNil(logic.held)
        // It began while the switcher was up: letting go still counts.
        _ = press(&logic, kVK_Tab, option)
        _ = press(&logic, kVK_Tab, option, isOpen: true, isSecure: true)
        XCTAssertEqual(logic.flagsChanged([], isOpen: true), .commit)
    }

    // MARK: - With a fake switcher; no tap is made

    private var log: [String] = [], isUp = false, canOpen = true, isSecure = false

    private func keys() -> SwitcherKeys {
        let keys = SwitcherKeys()
        keys.isSecure = { [unowned self] in self.isSecure }
        keys.isOpen = { [unowned self] in self.isUp }
        keys.open = { [unowned self] onlyFrontApp, backwards in
            self.log.append("open \(onlyFrontApp) \(backwards)")
            self.isUp = self.canOpen
            return self.canOpen
        }
        keys.advance = { [unowned self] in self.log.append("advance \($0)") }
        keys.commit = { [unowned self] in self.log.append("commit"); self.isUp = false }
        return keys
    }

    func testAWholeSwitch() {
        let keys = keys()
        XCTAssertTrue(keys.keyDown(kVK_Tab, flags: option))
        XCTAssertTrue(keys.keyDown(kVK_Tab, flags: option))
        XCTAssertTrue(keys.keyDown(kVK_Tab, flags: [option, shift]))
        keys.flagsChanged([])
        keys.flagsChanged([])
        XCTAssertEqual(log, ["open false false", "advance 1", "advance -1", "commit"])
        XCTAssertFalse(keys.keyDown(kVK_Tab, flags: []))
    }

    func testTheKeyGoesToTheAppWhenTheSwitcherDoesNotOpen() {
        let keys = keys()
        canOpen = false
        XCTAssertFalse(keys.keyDown(kVK_Tab, flags: option))
        XCTAssertFalse(keys.keyDown(kVK_Tab, flags: option, isRepeat: true))
        keys.flagsChanged([])
        XCTAssertEqual(log, ["open false false"])
    }

    func testSecureInputWithTheSwitcherUp() {
        let keys = keys()
        XCTAssertTrue(keys.keyDown(kVK_Tab, flags: option))
        isSecure = true
        XCTAssertFalse(keys.keyDown(kVK_Tab, flags: option))
        keys.flagsChanged([])
        XCTAssertEqual(log, ["open false false", "commit"])
    }

    func testAfterStoppingLettingGoDoesNothing() {
        let keys = keys()
        XCTAssertTrue(keys.keyDown(kVK_Tab, flags: option))
        keys.stop()
        keys.flagsChanged([])
        XCTAssertEqual(log, ["open false false"])
    }
}
