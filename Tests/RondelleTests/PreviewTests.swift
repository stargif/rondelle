import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Rondelle

/// Pictures of windows: the grid's geometry, choosing in it, and windows that share a title.
final class PreviewTests: XCTestCase {
    private let icons = RingLayout(count: 8).positions.map { CGPoint(x: 900 + $0.x, y: 600 + $0.y) }
    private let bounds = CGRect(x: 0, y: 0, width: 1800, height: 1200)

    private func card(_ count: Int, bounds: CGRect? = nil) throws -> WindowCardLayout {
        try XCTUnwrap(WindowCardLayout(windowCount: count, hasNote: false, index: 2, icons: icons, bounds: bounds ?? self.bounds, previews: true))
    }

    func testEveryCellIsHitWhereItIsDrawn() throws {
        for count in 1...12 {
            let card = try card(count)
            XCTAssertTrue(card.showsPreviews)
            for row in 0..<min(count, card.rowCount) {
                let middle = CGPoint(x: card.frame.minX + WindowCardLayout.padding + (CGFloat(row % card.columns) + 0.5) * card.cell.width,
                                     y: card.frame.minY + WindowCardLayout.padding + (CGFloat(row / card.columns) + 0.5) * card.cell.height)
                XCTAssertEqual(card.row(at: middle), row)
                XCTAssertFalse(card.isOnCloseButton(middle))
                XCTAssertTrue(card.isOnCloseButton(CGPoint(x: middle.x - card.cell.width / 2 + 14, y: middle.y - card.cell.height / 2 + 14)))
            }
            for icon in icons { XCTAssertGreaterThanOrEqual(card.distance(from: icon), RingLayout.hitRadius, "never over an icon") }
        }
    }

    func testAListWhereThereIsNoRoomForPictures() throws {
        // A strip to the right that fits the list but no picture grid, and nothing above, below or to the left.
        let right = icons.map(\.x).max()! + RingLayout.hitRadius
        let narrow = CGRect(x: icons.map(\.x).min()! - 40, y: 440, width: right - icons.map(\.x).min()! + 40 + 196, height: 320)
        let layout = WindowCardLayout(windowCount: 3, hasNote: false, index: 2, icons: icons, bounds: narrow, previews: true)
        if let layout { XCTAssertTrue(narrow.contains(layout.frame)) }
    }

    func testScrollingEndsOnAFullLastLine() throws {
        let card = try card(20)
        let first = card.lastFirstRow(of: 20)
        XCTAssertEqual(first % card.columns, 0)
        XCTAssertGreaterThanOrEqual(first + card.rowCount, 20)
        XCTAssertLessThan(first + card.rowCount - 20, card.columns)
        XCTAssertEqual(card.lastFirstRow(of: 2), 0)
    }

    func testShorteningKeepsWindowsInPlace() throws {
        let card = try card(7), shorter = card.shortened(to: 6, hasNote: false)
        XCTAssertEqual(shorter.frame.origin, card.frame.origin)
        XCTAssertEqual(shorter.columns, card.columns)
        XCTAssertEqual(shorter.rowCount, 6)
        XCTAssertTrue(shorter.showsPreviews)
    }

    func testSameTitlesArePairedOnlyWhenTheNumbersMatch() {
        let windows: [(title: String, id: CGWindowID)] = [("A", 1), ("Untitled", 2), ("Untitled", 3)]
        let titles = ["Untitled", "A", "Untitled"]
        let matched = AppWindows.matchWindows(menuTitles: titles, windows: windows)
        XCTAssertEqual(AppWindows.pairSameTitles(menuTitles: titles, windows: windows, matched: matched), [0: 2, 2: 3])
        let missing = Array(windows.dropLast())
        XCTAssertEqual(AppWindows.pairSameTitles(menuTitles: titles, windows: missing, matched: AppWindows.matchWindows(menuTitles: titles, windows: missing)), [:],
                       "with one unaccounted for there is no telling which is which")
    }

    func testScalingDownOnly() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let small = try XCTUnwrap(WindowPreviews.scaled(image, maxPixels: 100))
        XCTAssertEqual([small.width, small.height], [100, 50])
        XCTAssertEqual(WindowPreviews.scaled(image, maxPixels: 900)?.width, 400)
    }

    // MARK: - In the ring

    func testPicturesArriveInTheCardAndKeysMoveInTheGrid() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first).visibleFrame
        let center = NSPoint(x: screen.midX, y: screen.midY)
        var pointer = center, time: TimeInterval = 10, jumped: [Int] = [], minimized = 0
        var report: ((AppWindows.Update) -> Void)?, asked: [CGWindowID] = [], deliver: ((CGWindowID, CGImage) -> Void)?
        let ring = RingController()
        defer { ring.hide(immediately: true) }
        ring.pointerLocation = { pointer }
        ring.movePointer = { pointer = $0 }
        ring.mouseIsDown = { false }
        ring.now = { time }
        ring.tap = {}
        ring.jump = { jumped.append($0.id) }
        ring.previewsEnabled = { true }
        ring.hoverOpenDelay = { nil }
        ring.performOnWindow = { _, _ in minimized += 1 }
        ring.loadPreviews = { ids, _, report in asked = ids; deliver = report }
        ring.loadWindows = { _, handler in report = handler; return AppWindows.Lookup() }
        let url = URL(fileURLWithPath: AppProvider.finderPath)
        ring.loadApps = { (0..<8).map { AppItem(id: "\($0)", name: "\($0)", url: url, icon: NSImage(), isRunning: true, isPinned: true) } }
        func press(_ key: Int, _ modifiers: NSEvent.ModifierFlags = []) throws {
            ring.handleKey(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
                                                          characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(key))))
        }
        ring.show(at: center)
        try press(kVK_RightArrow)
        let element = AXUIElementCreateSystemWide()
        report?(.entries((0..<6).map {
            WindowEntry(id: $0, title: "W\($0)", place: .unknown, menuItem: element, window: .init(id: CGWindowID(100 + $0), pid: 1, element: element), windowID: CGWindowID(100 + $0))
        }, canJump: true))
        time += 0.3
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        let card = try XCTUnwrap(ring.model.card)
        XCTAssertTrue(card.showsPreviews)
        XCTAssertEqual(asked, (100..<106).map { CGWindowID($0) })
        let context = try XCTUnwrap(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        deliver?(101, try XCTUnwrap(context.makeImage()))
        XCTAssertNotNil(ring.model.previews[101])

        try press(kVK_Space)
        XCTAssertEqual(ring.model.hoveredRow, 0)
        try press(kVK_DownArrow)
        XCTAssertEqual(ring.model.hoveredRow, card.columns)
        try press(kVK_RightArrow)
        try press(kVK_ANSI_M, .command)
        XCTAssertEqual(minimized, 1)
        XCTAssertTrue(ring.model.windows[card.columns + 1].isMinimized)
        try press(kVK_Return)
        XCTAssertEqual(jumped, [card.columns + 1])
    }
}
