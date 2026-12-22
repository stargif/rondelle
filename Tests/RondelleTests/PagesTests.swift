import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Rondelle

/// Several rings: pages, submenus, folders, search, and what is done with things that aren't apps.
final class PagesTests: XCTestCase {
    private var ring: RingController!
    private var pointer = NSPoint.zero, center = NSPoint.zero
    private var time: TimeInterval = 100
    private var mouseDown = false
    private var opened: [String] = [], ran: [SlotAction] = [], drops: [DroppedContent] = [], shelved: [DroppedContent] = []
    private var rings: [RingDefinition] = []
    private let url = URL(fileURLWithPath: AppProvider.finderPath)

    private func app(_ id: String, pinned: Bool = true) -> AppItem {
        AppItem(id: id, name: id, url: url, icon: NSImage(), isRunning: false, isPinned: pinned)
    }

    override func setUpWithError() throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.screens.first, "needs a display")
        center = NSPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY)
        pointer = center
        let sub = RingDefinition(name: "Sub", slots: [Slot(name: "One", action: .text("1")), Slot(name: "Two", action: .text("2"))], isInRotation: false)
        let tools = RingDefinition(name: "Tools", slots: [Slot(name: "Lock", action: .system(.lockScreen)), Slot(name: "More", action: .ring(id: sub.id))])
        rings = [tools, sub]
        ring = RingController()
        ring.pointerLocation = { [unowned self] in self.pointer }
        ring.movePointer = { [unowned self] in self.pointer = $0 }
        ring.mouseIsDown = { [unowned self] in self.mouseDown }
        ring.now = { [unowned self] in self.time }
        ring.tap = {}
        ring.openApp = { [unowned self] in self.opened.append($0.id) }
        ring.runSlot = { [unowned self] slot, content, _ in
            XCTAssertFalse(self.ring.isVisible, "keys and text must reach the app underneath")
            self.ran.append(slot.action)
            self.drops.append(content)
        }
        ring.putOnShelf = { [unowned self] in self.shelved.append($0) }
        ring.rings = { [unowned self] in self.rings }
        ring.loadApps = { [unowned self] in ["Safari", "Mail", "Notes", "Maps"].map { self.app($0) } }
        ring.fixedCount = { _ in nil }
    }

    override func tearDown() {
        ring?.hide(immediately: true)
        ring = nil
    }

    private func poll() { RunLoop.main.run(until: Date().addingTimeInterval(0.06)) }
    private func press(_ key: Int, _ characters: String = "", _ modifiers: NSEvent.ModifierFlags = []) throws {
        ring.handleKey(try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(key)
        )))
    }
    private func moveTo(panel p: CGPoint) {
        let c = ring.model.center
        pointer = NSPoint(x: center.x + p.x - c.x, y: center.y - (p.y - c.y))
    }
    private func moveTo(item i: Int) {
        let p = ring.model.layout.positions[i], c = ring.model.center
        moveTo(panel: CGPoint(x: c.x + p.x, y: c.y + p.y))
        poll()
    }
    private var names: [String] { ring.model.items.map(\.name) }

    func testScrollingGoesThroughTheRingsAndAround() {
        ring.show(at: center)
        XCTAssertEqual(ring.model.pages.map(\.name).last, "Tools", "a submenu has no page of its own")
        XCTAssertEqual(ring.model.pages.count, 2)
        ring.turnPage(by: -30)
        XCTAssertEqual(names.first, "Safari", "a little scrolling is no page yet")
        ring.turnPage(by: -30)
        XCTAssertEqual(names, ["Lock", "More"])
        XCTAssertEqual(ring.model.pages.map(\.isCurrent), [false, true])
        ring.turnPage(by: -100)
        XCTAssertEqual(names, ["Lock", "More"], "one swipe is one page")
        time += 0.3
        ring.turnPage(by: -100)
        XCTAssertEqual(names.first, "Safari")
    }

    func testClickingThePageBar() throws {
        ring.show(at: center)
        let bar = try XCTUnwrap(ring.model.pageBar)
        moveTo(panel: CGPoint(x: bar.maxX - 10, y: bar.midY))
        poll()
        XCTAssertEqual(ring.model.hoveredPage, 1)
        ring.model.onTap?()
        XCTAssertTrue(ring.isVisible)
        XCTAssertEqual(names, ["Lock", "More"])
    }

    func testNoBarWithOneRing() {
        rings = []
        ring.show(at: center)
        XCTAssertNil(ring.model.pageBar)
    }

    func testSubmenuOpensInPlaceAndGoesBack() throws {
        ring.show(at: center, page: .ring(rings[0].id))
        moveTo(item: 1)
        ring.model.onTap?()
        XCTAssertTrue(ring.isVisible)
        XCTAssertEqual(names, ["One", "Two"])
        XCTAssertEqual(ring.model.submenu, "Sub")
        moveTo(panel: ring.model.center)
        poll()
        ring.model.onTap?()
        XCTAssertEqual(names, ["Lock", "More"], "the middle leads back")
        moveTo(item: 1)
        ring.model.onTap?()
        try press(kVK_Escape)
        XCTAssertEqual(names, ["Lock", "More"])
        XCTAssertNil(ring.model.submenu)
        try press(kVK_Escape)
        XCTAssertFalse(ring.isVisible)
    }

    func testASubmenuLeftOpenIsForgotten() {
        ring.show(at: center, page: .ring(rings[0].id))
        moveTo(item: 1)
        ring.model.onTap?()
        moveTo(item: 0)
        ring.model.onTap?()
        XCTAssertEqual(ran, [.text("1")])
        pointer = center
        ring.show(at: center)
        XCTAssertNil(ring.model.submenu)
    }

    func testTheMiddleEndsASearch() throws {
        ring.show(at: center)
        try press(kVK_ANSI_L, "l")
        moveTo(panel: ring.model.center)
        poll()
        ring.model.onTap?()
        XCTAssertTrue(ring.isVisible)
        XCTAssertEqual(ring.model.query, "")
        XCTAssertEqual(names.first, "Safari")
    }

    /// The left button is down because it opened the ring. Nothing is being dragged.
    func testHoldingTheButtonIsNotDragging() {
        mouseDown = true
        ring.fileActions = { [self.app("Zip")] }
        ring.shortcutPressed(at: time, isMouse: true)
        XCTAssertTrue(ring.isVisible)
        XCTAssertFalse(ring.model.pages.map(\.name).contains(Loc.t("Files", "文件处理")))
    }

    func testARingLeadingToItselfCanStillBeLeft() throws {
        let id = UUID()
        rings = [RingDefinition(id: id, name: "Loop", slots: [Slot(name: "Again", action: .ring(id: id))])]
        ring.show(at: center, page: .ring(id))
        for _ in 0..<3 { try press(kVK_ANSI_1, "1") }
        for _ in 0..<3 { try press(kVK_Escape) }
        XCTAssertTrue(ring.isVisible)
        try press(kVK_Escape)
        XCTAssertFalse(ring.isVisible)
    }

    func testChoosingASlotClosesFirstThenRuns() {
        ring.show(at: center, page: .ring(rings[0].id))
        moveTo(item: 0)
        ring.model.onTap?()
        XCTAssertEqual(ran, [.system(.lockScreen)])
        XCTAssertEqual(opened, [])
    }

    func testFlickingIntoASubmenu() {
        ring.shortcutPressed(at: time, page: .ring(rings[0].id))
        moveTo(item: 1)
        time += 0.2; poll()
        XCTAssertEqual(names, ["Lock", "More"], "only passing by")
        for _ in 0..<8 { time += 0.1; poll() }
        XCTAssertEqual(names, ["One", "Two"])
        XCTAssertEqual(pointer.x, center.x, accuracy: 1, "the next flick starts from the middle")
        moveTo(item: 0)
        time += 0.3; poll()
        ring.shortcutReleased(at: time)
        XCTAssertEqual(ran, [.text("1")])
    }

    func testDraggingOpensPagesAndDropsReachTheSlot() throws {
        mouseDown = true
        ring.fileActions = { [Slot(name: "Zip", action: .files(command: "zip"))].map { AppItem(id: "zip", name: $0.name, url: self.url, icon: NSImage(), isRunning: false, isPinned: true, slot: $0) } }
        ring.show(at: center)
        let bar = try XCTUnwrap(ring.model.pageBar)
        XCTAssertEqual(ring.model.pages.count, 3)
        moveTo(panel: CGPoint(x: bar.maxX - 10, y: bar.midY))
        for _ in 0..<6 { time += 0.1; poll() }
        XCTAssertEqual(names, ["Zip"])
        let files = DroppedContent(files: [URL(fileURLWithPath: "/tmp/a.txt")])
        ring.model.onDrop?(.item(ring.model.items[0]), files)
        XCTAssertEqual(ran, [.files(command: "zip")])
        XCTAssertEqual(drops.first?.files, files.files)
    }

    func testDroppingInTheMiddleKeepsOnTheShelf() {
        mouseDown = true
        ring.show(at: center)
        poll()
        XCTAssertTrue(ring.model.isOverShelf)
        if case .shelf = ring.model.dropTarget(at: ring.model.center) {} else { XCTFail("the middle is the shelf") }
        ring.model.onDrop?(.shelf, DroppedContent(text: "hello"))
        XCTAssertEqual(shelved.map(\.text), ["hello"])
        XCTAssertFalse(ring.isVisible)
    }

    func testTypingSearchesEveryRing() throws {
        ring.show(at: center)
        try press(kVK_ANSI_L, "l")
        try press(kVK_ANSI_O, "o")
        XCTAssertEqual(ring.model.query, "lo")
        XCTAssertEqual(names.first, "Lock", "found in another ring")
        XCTAssertEqual(ring.model.hoveredIndex, 0, "Return takes the best match")
        try press(kVK_Delete)
        try press(kVK_Delete)
        XCTAssertEqual(ring.model.query, "")
        XCTAssertEqual(names.first, "Safari")
        for (key, letter) in [(kVK_ANSI_N, "n"), (kVK_ANSI_O, "o")] { try press(key, letter) }
        try press(kVK_Return)
        XCTAssertEqual(opened, ["Notes"])
    }

    func testDigitsOpenUnlessSearching() throws {
        ring.show(at: center)
        try press(kVK_ANSI_M, "m")
        try press(kVK_ANSI_2, "2")
        XCTAssertEqual(ring.model.query, "m2")
        XCTAssertEqual(opened, [])
        XCTAssertTrue(names.isEmpty)
        try press(kVK_Return)
        XCTAssertTrue(ring.isVisible, "nothing to open")
        try press(kVK_Escape)
        try press(kVK_ANSI_2, "2")
        XCTAssertEqual(opened, ["Mail"])
    }

    func testMoreAppsThanFitGoOnAnotherPage() {
        rings = []
        ring.loadApps = { [unowned self] in (0..<30).map { self.app("A\($0)", pinned: $0 < 6) } }
        ring.fixedCount = { $0.filter(\.isPinned).count }
        ring.show(at: center)
        XCTAssertEqual(ring.model.items.count, 6 + RingLayout.outerCapacity)
        ring.turnPage(by: -100)
        XCTAssertEqual(names, (20..<30).map { "A\($0)" })
    }

    func testPinnedAppsStayPutHoweverManyAreRunning() {
        let few = RingLayout(count: 7, fixed: 6), many = RingLayout(count: 15, fixed: 6)
        for i in 0..<7 { XCTAssertEqual(few.positions[i], many.positions[i], "place \(i)") }
        for (i, p) in many.positions.enumerated() { XCTAssertEqual(many.index(toward: p), i) }
    }

    func testEveryPlaceCanBeReachedAtAnySize() {
        for scale in [0.7, 1, 1.5] as [CGFloat] {
            for count in 1...24 {
                let layout = RingLayout(count: count, scale: scale, spacing: 0.4)
                for (i, p) in layout.positions.enumerated() {
                    XCTAssertEqual(layout.index(toward: p), i)
                    XCTAssertEqual(layout.index(at: p), i)
                }
            }
        }
    }

    func testAFolderOpensInTheRing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Inner"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data().write(to: folder.appendingPathComponent("a.txt"))
        let slot = Slot(action: .file(path: folder.path))
        let item = try XCTUnwrap(AppProvider.items(for: [slot], running: []).first)
        XCTAssertEqual(item.submenu, .folder(folder.path))
        XCTAssertTrue(item.takesDrops, "files can be put into a folder")
        let contents = AppProvider.load(folder: folder.path)
        XCTAssertNil(contents[0].submenu, "the first one opens the folder itself")
        XCTAssertEqual(Set(contents.dropFirst().map { $0.url.lastPathComponent }), ["Inner", "a.txt"])
        XCTAssertEqual(contents.first { $0.url.lastPathComponent == "Inner" }?.submenu, .folder(contents.first { $0.url.lastPathComponent == "Inner" }!.url.path))
        XCTAssertNil(AppProvider.items(for: [Slot(name: "x", action: .file(path: AppProvider.finderPath))], running: []).first?.submenu, "an app is no folder")
    }
}
