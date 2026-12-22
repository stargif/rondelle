import AppKit
import UniformTypeIdentifiers
import XCTest
@testable import Rondelle

/// Never shows the shelf: only what is on it, and where it would go.
final class ShelfTests: FileTestCase {
    private var temporary: URL { root.appendingPathComponent("shelf") }
    private lazy var store = ShelfStore(folder: temporary)

    private func command(_ id: String) throws -> FileCommand { try XCTUnwrap(FileCommands.command(id)) }

    private func waitUntilDone() {
        let deadline = Date().addingTimeInterval(30)
        while store.activity != nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertNil(store.activity)
    }

    private func files(in store: ShelfStore) -> [String] {
        store.items.compactMap { if case .file(let url) = $0.content { return url.lastPathComponent } else { return nil } }
    }

    private var failureText: String? {
        if case .failed(let text) = store.notice { return text }
        return nil
    }

    // MARK: - Adding and removing

    func testAddingTheSameThingTwice() throws {
        let a = try text("a.txt"), b = try text("b.txt")
        store.add(urls: [a, b, a, folder.appendingPathComponent("../files/a.txt")])
        store.add(text: "hello")
        store.add(text: "hello")
        store.add(text: " https://example.com/x ")
        store.add(urls: [try XCTUnwrap(URL(string: "https://example.com/x"))])
        XCTAssertEqual(store.items.count, 4)
        XCTAssertEqual(store.items.map(\.content), [.file(a), .file(b), .text("hello"), .link(try XCTUnwrap(URL(string: "https://example.com/x")))])
    }

    func testWhatIsNotThereIsNotAdded() {
        store.add(urls: [folder.appendingPathComponent("gone.txt")])
        store.add(text: " \n")
        XCTAssertTrue(store.items.isEmpty)
    }

    func testRemovingAndClearingLeaveTheFilesAlone() throws {
        store.add(urls: [try text("a.txt"), try text("b.txt"), try text("c.txt")])
        store.remove(store.items[1])
        XCTAssertEqual(files(in: store), ["a.txt", "c.txt"])
        store.clear()
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertEqual(try names(in: folder), ["a.txt", "b.txt", "c.txt"])
    }

    func testAMovedFileIsFoundAgain() throws {
        store.add(urls: [try text("a.txt")])
        try FileManager.default.moveItem(at: folder.appendingPathComponent("a.txt"), to: trash.appendingPathComponent("renamed.txt"))
        store.refresh()
        XCTAssertEqual(files(in: store), ["renamed.txt"])
        XCTAssertEqual(try store.file(for: store.items[0])?.lastPathComponent, "renamed.txt")
    }

    // MARK: - Pasteboard

    func testFilesFromAPasteboard() throws {
        let a = try text("a.txt"), b = try text("ü 圆环.txt")
        pasteboard.clearContents()
        pasteboard.writeObjects([a as NSURL, b as NSURL])
        XCTAssertTrue(store.add(from: pasteboard))
        XCTAssertEqual(files(in: store), ["a.txt", "ü 圆环.txt"])
    }

    func testLinksTextAndPicturesFromAPasteboard() throws {
        let link = NSPasteboardItem(), note = NSPasteboardItem(), picture = NSPasteboardItem(), cells = NSPasteboardItem()
        link.setString("https://example.com/a", forType: .URL)
        link.setString("https://example.com/a", forType: .string)
        note.setString("some words", forType: .string)
        // A picture dragged from a web page brings its address along.
        let png = try Self.encode([Self.picture(width: 20, height: 10)], as: .png)
        picture.setData(png, forType: .png)
        picture.setString("https://example.com/a.png", forType: .URL)
        // Cells copied from a spreadsheet bring a picture of themselves along.
        cells.setString("1\t2", forType: .string)
        cells.setData(png, forType: .png)
        pasteboard.clearContents()
        pasteboard.writeObjects([link, note, picture, cells])
        XCTAssertTrue(store.add(from: pasteboard))
        XCTAssertEqual(store.items.map(\.content), [.link(try XCTUnwrap(URL(string: "https://example.com/a"))), .text("some words"), .image(png, .png), .text("1\t2")])
    }

    func testATIFFBecomesAPNG() throws {
        pasteboard.clearContents()
        pasteboard.setData(try Self.encode([Self.picture(width: 20, height: 10)], as: .tiff), forType: .tiff)
        XCTAssertTrue(store.add(from: pasteboard))
        guard case .image(let data, .png) = store.items.first?.content else { return XCTFail("not a PNG") }
        XCTAssertEqual(NSBitmapImageRep(data: data)?.pixelsWide, 20)
    }

    func testAnEmptyPasteboard() {
        pasteboard.clearContents()
        XCTAssertFalse(store.add(from: pasteboard))
    }

    func testNothingIsWrittenUntilItIsDraggedOut() throws {
        let png = try Self.encode([Self.picture(width: 20, height: 10)], as: .png)
        let picture = NSPasteboardItem()
        picture.setData(png, forType: .png)
        pasteboard.clearContents()
        pasteboard.writeObjects([picture])
        store.add(from: pasteboard)
        store.add(text: "some words")
        _ = store.commands(for: store.items)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))

        pasteboard.clearContents()
        pasteboard.writeObjects(try store.items.map(store.pasteboardWriter))
        let dropped = try XCTUnwrap(pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])
        XCTAssertEqual(dropped.map(\.pathExtension), ["png", "txt"])
        XCTAssertEqual(try Data(contentsOf: dropped[0]), png)
        XCTAssertEqual(try String(contentsOf: dropped[1], encoding: .utf8), "some words")
        // Where text is wanted rather than a file, that is there too.
        XCTAssertEqual(pasteboard.pasteboardItems?.last?.string(forType: .string), "some words")
    }

    func testDraggingOutFilesAndLinks() throws {
        let a = try text("a.txt"), b = try text("b.txt")
        store.add(urls: [a, b, try XCTUnwrap(URL(string: "https://example.com/x"))])
        pasteboard.clearContents()
        pasteboard.writeObjects(try store.items.map(store.pasteboardWriter))
        XCTAssertEqual(pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], [a, b])
        XCTAssertEqual(pasteboard.pasteboardItems?.last?.string(forType: .URL), "https://example.com/x")
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
    }

    func testAMissingFileCannotBeDragged() throws {
        store.add(urls: [try text("a.txt")])
        try FileManager.default.removeItem(at: folder.appendingPathComponent("a.txt"))
        XCTAssertThrowsError(try store.pasteboardWriter(for: store.items[0])) { XCTAssertEqual($0 as? FileCommandError, .missing("a.txt")) }
    }

    func testCopying() throws {
        store.add(text: "some words")
        store.copy(store.items)
        XCTAssertEqual(pasteboard.string(forType: .string), "some words")
    }

    // MARK: - Commands

    func testResultsGoOnTheShelfAndUndoTakesThemOffAgain() throws {
        store.add(urls: [try image("a.png"), try image("b.png")])
        store.perform(try command("to-jpg"), on: store.items)
        XCTAssertNotNil(store.activity)
        waitUntilDone()
        XCTAssertEqual(files(in: store), ["a.png", "b.png", "a.jpg", "b.jpg"])

        store.undo()
        XCTAssertNil(store.notice.map { "\($0)" })
        XCTAssertEqual(files(in: store), ["a.png", "b.png"])
        XCTAssertEqual(try names(in: folder), ["a.png", "b.png"])
        XCTAssertEqual(try names(in: trash), ["a.jpg", "b.jpg"])
    }

    func testOneItemCanBeWorkedOnAlone() throws {
        store.add(urls: [try image("a.png"), try image("b.png")])
        store.perform(try command("to-jpg"), on: [store.items[1]])
        waitUntilDone()
        XCTAssertEqual(try names(in: folder), ["a.png", "b.jpg", "b.png"])
    }

    func testAFailureIsExplainedAndChangesNothing() throws {
        store.add(urls: [try text("bad.png")])
        store.perform(try command("to-jpg"), on: store.items)
        waitUntilDone()
        XCTAssertEqual(failureText, FileCommandError.unreadable("bad.png").errorDescription)
        XCTAssertEqual(files(in: store), ["bad.png"])

        try FileManager.default.removeItem(at: folder.appendingPathComponent("bad.png"))
        store.perform(try command("zip"), on: store.items)
        XCTAssertNil(store.activity)
        XCTAssertEqual(failureText, FileCommandError.missing("bad.png").errorDescription)
    }

    func testAPictureWithoutAFileIsConvertedIntoDownloads() throws {
        pasteboard.clearContents()
        pasteboard.setData(try Self.encode([Self.picture(width: 20, height: 10)], as: .png), forType: .png)
        store.add(from: pasteboard)
        let commands = store.commands(for: store.items).map(\.id)
        XCTAssertTrue(commands.contains("to-jpg"))
        XCTAssertFalse(commands.contains("copy-path"))
        store.perform(try command("to-jpg"), on: store.items)
        waitUntilDone()
        XCTAssertEqual(try names(in: downloads).map { ($0 as NSString).pathExtension }, ["jpg"])
        XCTAssertEqual(files(in: store), try names(in: downloads))
    }

    func testALinkOffersOnlyAQRCode() throws {
        store.add(text: "https://example.com")
        XCTAssertTrue(store.commands(for: store.items).isEmpty)
        store.makeQRCode(for: store.items[0])
        guard case .image(let data, .png) = store.items.last?.content else { return XCTFail("no picture") }
        let features = CIDetector(ofType: CIDetectorTypeQRCode, context: nil)?.features(in: try XCTUnwrap(CIImage(data: data)))
        XCTAssertEqual(features?.compactMap { ($0 as? CIQRCodeFeature)?.messageString }, ["https://example.com"])
        XCTAssertEqual(try names(in: temporary), [])
    }

    func testTheMenu() throws {
        store.add(urls: [try image("a.png"), try text("b.txt")])
        let controller = ShelfController(store: store)
        let one = controller.menu(for: [store.items[0]]).items.map(\.title), all = controller.menu(for: store.items).items.map(\.title)
        XCTAssertTrue(one.contains(try command("to-jpg").title))
        XCTAssertFalse(all.contains(try command("to-jpg").title))
        XCTAssertTrue(all.contains(try command("zip").title))
        XCTAssertFalse(controller.isVisible)
    }

    // MARK: - Place on the screen

    func testTheShelfStaysOnTheScreenAndOffThePointer() {
        let screen = NSRect(x: -500, y: 100, width: 1000, height: 700)
        for count in [0, 1, 4, 100] {
            let size = ShelfLayout.size(itemCount: count)
            for point in [NSPoint(x: 0, y: 500), NSPoint(x: -500, y: 100), NSPoint(x: 499, y: 799), NSPoint(x: -499, y: 790), NSPoint(x: 480, y: 110)] {
                let frame = NSRect(origin: ShelfLayout.origin(size: size, near: point, in: screen), size: size)
                XCTAssertTrue(screen.contains(frame), "\(count) items at \(point): \(frame)")
                XCTAssertFalse(frame.contains(point), "\(count) items at \(point): \(frame)")
            }
        }
        XCTAssertEqual(ShelfLayout.size(itemCount: 0), ShelfLayout.size(itemCount: 3))
        XCTAssertGreaterThan(ShelfLayout.size(itemCount: 4).height, ShelfLayout.size(itemCount: 3).height)
        XCTAssertEqual(ShelfLayout.size(itemCount: 10), ShelfLayout.size(itemCount: 1000))
    }
}
