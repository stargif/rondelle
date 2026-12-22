import AppKit
import XCTest
@testable import Rondelle

/// What slots become in the ring.
final class SlotItemTests: XCTestCase {
    func testSlotsWithTheSameNameStillWork() {
        let slots = [Slot(action: .appleScript("beep 1")), Slot(action: .appleScript("beep 2")),
                     Slot(action: .website(address: "https://google.com/a")), Slot(action: .website(address: "https://google.com/b"))]
        let items = AppProvider.load(RingDefinition(name: "Same", slots: slots))
        XCTAssertEqual(items.map { $0.slot?.action }, slots.map(\.action))
        XCTAssertFalse(items.contains { $0.name.contains("(/)") })
    }

    func testAnAppWithItsOwnIconAndNameIsStillThatApp() throws {
        let key = AppProvider.key(for: URL(fileURLWithPath: AppProvider.finderPath))
        let slot = Slot(name: "Files", symbol: "folder", action: .app(path: AppProvider.finderPath))
        let item = try XCTUnwrap(AppProvider.items(for: [slot], running: [key]).first)
        XCTAssertEqual(item.id, key)
        XCTAssertEqual(AppProvider.id(of: slot), key)
        XCTAssertEqual(item.name, "Files")
        XCTAssertTrue(item.isRunning)
        XCTAssertNil(item.slot)
        XCTAssertEqual(AppSearch.find("files", in: [item]).first?.id, key)
        XCTAssertEqual(AppSearch.find(AppProvider.displayName(for: URL(fileURLWithPath: AppProvider.finderPath)), in: [item]).map(\.name), ["Files"], "its own name finds it too")
        XCTAssertNotEqual(AppProvider.items(for: [Slot(name: "  ", action: slot.action)], running: []).first?.name, "  ")
        XCTAssertEqual(AppProvider.load(RingDefinition(name: "Twice", slots: [slot, Slot(action: .app(path: AppProvider.finderPath))])).count, 1)
    }
}
