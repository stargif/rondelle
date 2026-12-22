import AppKit
import XCTest
@testable import Rondelle

final class SlotDescriptionTests: XCTestCase {
    private var everyAction: [SlotAction] {
        [.app(path: AppProvider.finderPath), .file(path: "/etc/hosts"), .website(address: "example.com"), .text("Hi"),
         .keys(KeyCombo(keyCode: 1, modifiers: 0, key: "S")), .shell("ls"), .appleScript("beep"), .shortcut(name: "Go"), .layout(id: UUID()),
         .ring(id: UUID()), .files(command: "zip"), .ai(prompt: "Fix"), .emoji, .shelf, .switcher, .wait(seconds: 1), .steps([.emoji])]
            + SystemAction.allCases.map(SlotAction.system) + SnapPosition.allCases.map(SlotAction.snap)
    }

    func testEveryActionHasATitleAndASymbolThatExists() {
        for action in everyAction {
            XCTAssertFalse(action.title.isEmpty, "\(action)")
            XCTAssertNotNil(NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil), "\(action.symbol) for \(action)")
        }
    }

    func testTheUsersOwnNameComesFirst() {
        XCTAssertEqual(Slot(name: " Mine ", action: .emoji).title, "Mine")
        XCTAssertEqual(Slot(name: "  ", action: .shortcut(name: "Go")).title, "Go")
    }

    func testTitles() {
        XCTAssertEqual(SlotAction.website(address: "https://www.example.com/a?q={query}").title, "example.com")
        XCTAssertEqual(SlotAction.website(address: "example.com/{query}").title, "example.com")
        XCTAssertEqual(SlotAction.website(address: "mailto:me@example.com").title, "mailto:me@example.com")
        XCTAssertEqual(SlotAction.text("\n  Dear all,\nmore").title, "Dear all,")
        XCTAssertEqual(SlotAction.text(String(repeating: "a", count: 99)).title.count, 28)
        XCTAssertFalse(SlotAction.text(" \n ").title.isEmpty)
        XCTAssertFalse(SlotAction.website(address: "").title.isEmpty)
        XCTAssertTrue(SlotAction.wait(seconds: 2).title.contains("2"))
    }

    func testNamesKeptElsewhere() {
        let before = SlotNames.fileCommand
        defer { SlotNames.fileCommand = before }
        SlotNames.fileCommand = { $0 == "zip" ? ("Compress", "archivebox.fill") : nil }
        XCTAssertEqual(SlotAction.files(command: "zip").title, "Compress")
        XCTAssertEqual(SlotAction.files(command: "zip").symbol, "archivebox.fill")
        XCTAssertFalse(SlotAction.files(command: "other").title.isEmpty)
    }

    func testPicturesAreDrawnAndRemembered() {
        for action in everyAction {
            let image = Slot(action: action).image
            XCTAssertEqual(image.size, NSSize(width: 128, height: 128))
            XCTAssertTrue(Slot(name: "Other", action: action).image === image)
        }
        XCTAssertFalse(Slot(symbol: "🎉", action: .emoji).image === Slot(action: .emoji).image)
        XCTAssertTrue(Slot(symbol: "no.such.symbol", action: .emoji).image === Slot(action: .emoji).image)
        XCTAssertFalse(Slot(symbol: "star.fill", action: .app(path: AppProvider.finderPath)).image === SlotImages.icon(of: AppProvider.finderPath))
    }
}
