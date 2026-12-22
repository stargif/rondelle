import AppKit
import AVFoundation
import CryptoKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import XCTest
@testable import Rondelle

/// A folder of made-up files. The clipboard, Downloads and the Trash are stand-ins, so nothing of the user's is touched.
class FileTestCase: XCTestCase {
    private(set) var root = URL(fileURLWithPath: "/dev/null")
    var folder: URL { root.appendingPathComponent("files") }
    var downloads: URL { root.appendingPathComponent("downloads") }
    var trash: URL { root.appendingPathComponent("trash") }
    var work: URL { root.appendingPathComponent("work") }
    private(set) var pasteboard = NSPasteboard(name: NSPasteboard.Name("RondelleTests"))
    private var restore: () -> Void = {}

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("RondelleTests-\(UUID().uuidString)")
        for folder in [folder, downloads, trash, work] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        pasteboard = NSPasteboard.withUniqueName()
        let old = (FileCommands.pasteboard, FileCommands.temporaryFolder, FileCommands.downloads, FileCommands.moveToTrash)
        restore = { (FileCommands.pasteboard, FileCommands.temporaryFolder, FileCommands.downloads, FileCommands.moveToTrash) = old }
        FileCommands.pasteboard = { [pasteboard] in pasteboard }
        FileCommands.temporaryFolder = work
        FileCommands.downloads = downloads
        FileCommands.moveToTrash = { [trash] in
            try FileManager.default.moveItem(at: $0, to: trash.appendingPathComponent($0.lastPathComponent))
        }
    }

    override func tearDownWithError() throws {
        restore()
        pasteboard.releaseGlobally()
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        try FileManager.default.removeItem(at: root)
    }

    func names(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    @discardableResult
    func text(_ name: String, _ content: String = "hello") throws -> URL {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
        return url
    }

    /// Red on the left, blue on the right, as stored.
    static func picture(width: Int, height: Int, opaque: Bool = true, rightAlpha: CGFloat = 1) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
            bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: rightAlpha)
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    static func encode(_ images: [CGImage], as type: UTType, info: [CFString: Any] = [:]) throws -> Data {
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type.identifier as CFString, images.count, nil))
        for image in images { CGImageDestinationAddImage(destination, image, info as CFDictionary) }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    func image(_ name: String, width: Int = 400, height: Int = 200, as type: UTType = .png, opaque: Bool = true, rightAlpha: CGFloat = 1,
               info: [CFString: Any] = [:]) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Self.encode([Self.picture(width: width, height: height, opaque: opaque, rightAlpha: rightAlpha)], as: type, info: info).write(to: url)
        return url
    }

    func pdf(_ name: String, pages: [String]) throws -> URL {
        let url = folder.appendingPathComponent(name)
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        for text in pages {
            context.beginPage(mediaBox: &box)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            (text as NSString).draw(at: NSPoint(x: 40, y: 200), withAttributes: [.font: NSFont.systemFont(ofSize: 24)])
            NSGraphicsContext.restoreGraphicsState()
            context.endPage()
        }
        context.closePDF()
        return url
    }

    func waitForResult(_ id: String, _ files: [URL]) throws -> Result<FileCommands.Output, Error> {
        let command = try XCTUnwrap(FileCommands.command(id), "no command “\(id)”")
        var result: Result<FileCommands.Output, Error>?
        let done = expectation(description: id)
        FileCommands.run(command, on: files) {
            XCTAssertTrue(Thread.isMainThread)
            result = $0
            done.fulfill()
        }
        wait(for: [done], timeout: 120)
        return try XCTUnwrap(result)
    }

    /// Runs a command, and checks what holds for every one of them: the originals stay as they were, and no temporary
    /// files are left behind.
    @discardableResult
    func run(_ id: String, _ files: [URL], file: StaticString = #filePath, line: UInt = #line) throws -> FileCommands.Output {
        let before = files.map { try? Data(contentsOf: $0) }
        let output = try waitForResult(id, files).get()
        XCTAssertEqual(files.map { try? Data(contentsOf: $0) }, before, "originals changed", file: file, line: line)
        XCTAssertEqual(try names(in: work), [], file: file, line: line)
        return output
    }

    func failure(_ id: String, _ files: [URL], file: StaticString = #filePath, line: UInt = #line) throws -> FileCommandError? {
        let before = try names(in: folder)
        guard case .failure(let error) = try waitForResult(id, files) else {
            XCTFail("“\(id)” should have failed", file: file, line: line)
            return nil
        }
        XCTAssertEqual(try names(in: folder), before, "left something behind", file: file, line: line)
        XCTAssertEqual(try names(in: downloads), [], file: file, line: line)
        XCTAssertEqual(try names(in: work), [], file: file, line: line)
        return error as? FileCommandError
    }
}

final class FileCommandTests: FileTestCase {
    private struct Decoded { let type: String?, width: Int, height: Int, info: [CFString: Any], bitmap: NSBitmapImageRep, count: Int }

    private func decode(_ url: URL) throws -> Decoded {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return Decoded(type: CGImageSourceGetType(source) as String?, width: image.width, height: image.height,
                       info: try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]),
                       bitmap: NSBitmapImageRep(cgImage: image), count: CGImageSourceGetCount(source))
    }

    /// "R", "B", "W" (white), "-" (transparent) or "?", at a point given in fractions from the top left.
    private func color(_ image: Decoded, _ x: Double, _ y: Double) -> String {
        guard let color = image.bitmap.colorAt(x: Int(Double(image.width) * x), y: Int(Double(image.height) * y))?.usingColorSpace(.sRGB) else { return "?" }
        let (r, g, b) = (color.redComponent, color.greenComponent, color.blueComponent)
        if color.alphaComponent < 0.1 { return "-" }
        if r > 0.9, g > 0.9, b > 0.9 { return "W" }
        if r > 0.8, b < 0.3 { return "R" }
        return b > 0.8 && r < 0.3 ? "B" : "?"
    }

    // MARK: - Images

    func testConversions() throws {
        let original = try image("a.bmp", as: .bmp)
        for (id, ext, type) in [("to-jpg", "jpg", UTType.jpeg), ("to-png", "png", .png), ("to-heic", "heic", .heic), ("to-tiff", "tiff", .tiff)] {
            let output = try run(id, [original])
            XCTAssertEqual(output.files, [folder.appendingPathComponent("a.\(ext)")])
            let result = try decode(output.files[0])
            XCTAssertEqual(result.type, type.identifier)
            XCTAssertEqual([result.width, result.height], [400, 200])
            XCTAssertEqual(color(result, 0.25, 0.5) + color(result, 0.75, 0.5), "RB")
        }
    }

    func testFormatsMacOSCannotWriteAreNotOffered() throws {
        let writable = try XCTUnwrap(CGImageDestinationCopyTypeIdentifiers() as? [String])
        XCTAssertEqual(FileCommands.command("to-webp") != nil, writable.contains(UTType.webP.identifier))
        XCTAssertEqual(FileCommands.command("to-avif") != nil, writable.contains("public.avif"))
        if FileCommands.command("to-avif") != nil {
            let output = try run("to-avif", [try image("a.png")])
            XCTAssertEqual(try decode(output.files[0]).width, 400)
        }
    }

    func testTransparencyBecomesWhiteInAJPG() throws {
        let result = try decode(try run("to-jpg", [try image("a.png", opaque: false, rightAlpha: 0)]).files[0])
        XCTAssertEqual(color(result, 0.25, 0.5) + color(result, 0.75, 0.5), "RW")
    }

    func testAPhotoStoredSidewaysComesOutUpright() throws {
        // 6: to be turned a quarter clockwise, so the left side is the top.
        let photo = try image("a.jpg", as: .jpeg, info: [kCGImagePropertyOrientation: 6])
        let result = try decode(try run("to-png", [photo]).files[0])
        XCTAssertEqual([result.width, result.height], [200, 400])
        XCTAssertEqual(color(result, 0.5, 0.25) + color(result, 0.5, 0.75), "RB")
        XCTAssertEqual(result.info[kCGImagePropertyOrientation] as? Int ?? 1, 1)

        // One more quarter turn puts the top on the right.
        let turned = try decode(try run("rotate-right", [photo]).files[0])
        XCTAssertEqual([turned.width, turned.height], [400, 200])
        XCTAssertEqual(color(turned, 0.25, 0.5) + color(turned, 0.75, 0.5), "BR")
        XCTAssertEqual(turned.info[kCGImagePropertyOrientation] as? Int ?? 1, 1)
    }

    func testShrinking() throws {
        let big = try image("big.jpg", width: 3000, height: 1000, as: .jpeg), tall = try image("tall.png", width: 500, height: 2500)
        let output = try run("shrink-1920", [big, tall])
        XCTAssertEqual(output.files.map(\.lastPathComponent), ["big 2.jpg", "tall 2.png"])
        let sizes = try output.files.map { try decode($0) }.map { [$0.width, $0.height] }
        XCTAssertEqual(sizes, [[1920, 640], [384, 1920]])

        let half = try decode(try run("shrink-half", [big]).files[0])
        XCTAssertEqual([half.width, half.height], [1500, 500])
    }

    func testSmallImagesAreLeftOutAndNeverEnlarged() throws {
        let small = try image("small.png"), big = try image("big.png", width: 2000, height: 100)
        XCTAssertEqual(try run("shrink-1920", [small, big]).files.map(\.lastPathComponent), ["big 2.png"])
        XCTAssertEqual(try failure("shrink-1920", [small]), .nothingToDo)
    }

    func testMetadataIsKeptByDefaultAndRemovedOnRequest() throws {
        let info: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 31.2, kCGImagePropertyGPSLatitudeRef: "N"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2024:05:06 07:08:09"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Test Camera"],
        ]
        let photo = try image("a.jpg", as: .jpeg, info: info)
        XCTAssertNotNil(try decode(photo).info[kCGImagePropertyGPSDictionary])

        let kept = try decode(try run("shrink-half", [photo]).files[0]).info
        XCTAssertNotNil(kept[kCGImagePropertyGPSDictionary])
        XCTAssertEqual((kept[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String, "2024:05:06 07:08:09")

        let output = try run("remove-metadata", [photo]).files[0]
        let clean = try decode(output)
        XCTAssertNil(clean.info[kCGImagePropertyGPSDictionary])
        XCTAssertNil((clean.info[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal])
        XCTAssertNil((clean.info[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel])
        XCTAssertNil(try Data(contentsOf: output).range(of: Data("Test Camera".utf8)))
        // The note about its orientation is gone too, so the picture itself has to be upright.
        XCTAssertEqual([clean.width, clean.height], [200, 400])
    }

    func testAnAnimationStaysOne() throws {
        let frames = [try Self.picture(width: 100, height: 50), try Self.picture(width: 100, height: 50, rightAlpha: 0.2), try Self.picture(width: 100, height: 50)]
        let url = folder.appendingPathComponent("a.gif")
        try Self.encode(frames, as: .gif, info: [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.5]]).write(to: url)
        for id in ["shrink-half", "remove-metadata"] {
            let result = try decode(try run(id, [url]).files[0])
            XCTAssertEqual(result.count, 3)
            XCTAssertEqual(result.width, id == "shrink-half" ? 50 : 100)
            XCTAssertEqual((result.info[kCGImagePropertyGIFDictionary] as? [CFString: Any])?[kCGImagePropertyGIFDelayTime] as? Double, 0.5)
        }
    }

    func testImagesOfAnyColorKindConvert() throws {
        let cmyk = try XCTUnwrap(CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceCMYK(), bitmapInfo: 0))
        cmyk.setFillColor(cyan: 0, magenta: 1, yellow: 1, black: 0, alpha: 1)
        cmyk.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        let gray = try XCTUnwrap(CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        for (name, context) in [("cmyk.jpg", cmyk), ("gray.jpg", gray)] {
            let url = folder.appendingPathComponent(name)
            try Self.encode([try XCTUnwrap(context.makeImage())], as: .jpeg).write(to: url)
            XCTAssertEqual(try decode(try run("to-png", [url]).files[0]).width, 40)
            XCTAssertEqual(try decode(try run("rotate-right", [url]).files[0]).width, 40)
        }
    }

    func testRecognizedTextGoesToTheClipboard() throws {
        let document = try XCTUnwrap(PDFDocument(url: try pdf("text.pdf", pages: ["Hello Rondelle", "你好，圆环"])))
        let picture = try XCTUnwrap(document.page(at: 0)).thumbnail(of: NSSize(width: 1200, height: 1600), for: .mediaBox)
        let url = folder.appendingPathComponent("text.tiff")
        try XCTUnwrap(picture.tiffRepresentation).write(to: url)

        let output = try run("extract-text", [url])
        XCTAssertEqual(pasteboard.string(forType: .string), "Hello Rondelle")
        XCTAssertNotNil(output.message)
        XCTAssertFalse(output.canUndo)

        try XCTUnwrap(document.page(at: 1)?.thumbnail(of: NSSize(width: 1200, height: 1600), for: .mediaBox).tiffRepresentation).write(to: url)
        try run("extract-text", [url])
        XCTAssertTrue(try XCTUnwrap(pasteboard.string(forType: .string)).contains("圆环"))
    }

    func testAnImageWithoutTextLeavesTheClipboardAlone() throws {
        pasteboard.clearContents()
        pasteboard.setString("before", forType: .string)
        XCTAssertEqual(try failure("extract-text", [try image("a.png")]), .noText)
        XCTAssertEqual(pasteboard.string(forType: .string), "before")
    }

    func testImagesToPDF() throws {
        let output = try run("images-to-pdf", [
            try image("wide.jpg", width: 2000, height: 1000, as: .jpeg), try image("small.png", width: 100, height: 100, opaque: false, rightAlpha: 0.5),
            try image("sideways.jpg", as: .jpeg, info: [kCGImagePropertyOrientation: 6]),
        ])
        XCTAssertEqual(output.files.map(\.lastPathComponent), ["wide.pdf"])
        let document = try XCTUnwrap(PDFDocument(url: output.files[0]))
        let sizes = (0..<document.pageCount).compactMap { document.page(at: $0)?.bounds(for: .mediaBox).size }
        XCTAssertEqual(sizes, [CGSize(width: 842, height: 421), CGSize(width: 100, height: 100), CGSize(width: 200, height: 400)])
    }

    func testRemovingTheBackground() throws {
        guard #available(macOS 14, *) else { return XCTAssertNil(FileCommands.command("remove-background")) }
        // A plain field has no subject, and that must be said rather than returning an empty picture.
        let context = try XCTUnwrap(CGContext(data: nil, width: 300, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 0.6, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
        let plain = folder.appendingPathComponent("plain.png")
        try Self.encode([try XCTUnwrap(context.makeImage())], as: .png).write(to: plain)
        XCTAssertEqual(try failure("remove-background", [plain]), .noSubject)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        ("🐶" as NSString).draw(at: NSPoint(x: 60, y: 60), withAttributes: [.font: NSFont.systemFont(ofSize: 150)])
        NSGraphicsContext.restoreGraphicsState()
        let dog = folder.appendingPathComponent("dog.png")
        try Self.encode([try XCTUnwrap(context.makeImage())], as: .png).write(to: dog)
        let result = try decode(try run("remove-background", [dog]).files[0])
        XCTAssertEqual(result.width, 300)
        XCTAssertEqual(color(result, 0.02, 0.02), "-")
        XCTAssertNotEqual(color(result, 0.5, 0.5), "-")
    }

    // MARK: - PDFs

    func testSplittingAndMerging() throws {
        let a = try pdf("a.pdf", pages: (1...11).map { "Page \($0)" }), b = try pdf("b.pdf", pages: ["Last"])
        let split = try run("split-pdf", [a])
        XCTAssertEqual(split.files.count, 1)
        let pages = try names(in: split.files[0])
        XCTAssertEqual(pages.count, 11)
        XCTAssertEqual(pages.first, "a 01.pdf")
        let second = try XCTUnwrap(PDFDocument(url: split.files[0].appendingPathComponent("a 02.pdf")))
        XCTAssertEqual(second.pageCount, 1)
        XCTAssertEqual(second.string?.trimmingCharacters(in: .whitespacesAndNewlines), "Page 2")

        let merged = try XCTUnwrap(PDFDocument(url: try run("merge-pdfs", [b, a]).files[0]))
        XCTAssertEqual(merged.pageCount, 12)
        XCTAssertEqual(merged.page(at: 0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), "Last")
        XCTAssertEqual(merged.page(at: 11)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), "Page 11")

        XCTAssertEqual(try failure("split-pdf", [b]), .onePage)
        XCTAssertFalse(FileCommands.suggestions(for: [a]).contains { $0.id == "merge-pdfs" })
    }

    func testALockedPDFIsRefused() throws {
        let open = try pdf("a.pdf", pages: ["Secret", "Two"]), locked = folder.appendingPathComponent("locked.pdf")
        XCTAssertTrue(try XCTUnwrap(PDFDocument(url: open)).write(to: locked, withOptions: [.userPasswordOption: "x", .ownerPasswordOption: "y"]))
        XCTAssertEqual(try failure("split-pdf", [locked]), .locked("locked.pdf"))
        XCTAssertEqual(try failure("merge-pdfs", [open, locked]), .locked("locked.pdf"))
    }

    func testCompressingAPDF() throws {
        try XCTSkipIf(FileCommands.command("compress-pdf") == nil, "needs macOS 13.4")
        // Noise, stored without loss: as heavy as a scan.
        let url = folder.appendingPathComponent("scan.pdf")
        var box = CGRect(x: 0, y: 0, width: 600, height: 600)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        context.beginPage(mediaBox: &box)
        context.draw(try Self.noise(width: 1500, height: 1500, seed: 1), in: box)
        context.endPage()
        context.closePDF()

        let output = try run("compress-pdf", [url]).files
        XCTAssertEqual(output.map(\.lastPathComponent), ["scan 2.pdf"])
        XCTAssertEqual(PDFDocument(url: output[0])?.pageCount, 1)
        XCTAssertLessThan(try Data(contentsOf: output[0]).count, try Data(contentsOf: url).count / 2)
    }

    // MARK: - Videos

    private static func noise(width: Int, height: Int, seed: UInt64) throws -> CGImage {
        var state = seed &* 0x9E3779B97F4A7C15 | 1
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt64.self)
        for i in 0..<(width * height / 2) {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            bytes[i] = state
        }
        return try XCTUnwrap(context.makeImage())
    }

    /// One second of noise in 1080p, with or without a hum.
    private func video(_ name: String, sound: Bool) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let writer = try AVAssetWriter(url: url, fileType: .mov)
        let pictures = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 1920, AVVideoHeightKey: 1080,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 80_000_000],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: pictures, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB, kCVPixelBufferWidthKey as String: 1920, kCVPixelBufferHeightKey as String: 1080,
        ])
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        let hum = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1])
        writer.add(pictures)
        if sound { writer.add(hum) }
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        func waitUntilReady(_ input: AVAssetWriterInput) { while !input.isReadyForMoreMediaData, writer.status == .writing { usleep(1000) } }

        if sound {
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100))
            buffer.frameLength = 44100
            let samples = try XCTUnwrap(buffer.floatChannelData)[0]
            for i in 0..<44100 { samples[i] = sinf(Float(i) * 440 * 2 * .pi / 44100) * 0.5 }
            var sample: CMSampleBuffer?
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 44100), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
            CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
                                 formatDescription: format.formatDescription, sampleCount: 44100, sampleTimingEntryCount: 1,
                                 sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample)
            let filled = try XCTUnwrap(sample)
            CMSampleBufferSetDataBufferFromAudioBufferList(filled, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: buffer.audioBufferList)
            waitUntilReady(hum)
            XCTAssertTrue(hum.append(filled))
            hum.markAsFinished()
        }
        for frame in 0..<10 {
            var pixels: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &pixels)
            let buffer = try XCTUnwrap(pixels)
            CVPixelBufferLockBaseAddress(buffer, [])
            let context = try XCTUnwrap(CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: 1920, height: 1080, bitsPerComponent: 8,
                                                  bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue))
            context.draw(try Self.noise(width: 1920, height: 1080, seed: UInt64(frame + 1)), in: CGRect(x: 0, y: 0, width: 1920, height: 1080))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            waitUntilReady(pictures)
            XCTAssertTrue(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10)))
        }
        pictures.markAsFinished()
        let done = expectation(description: "video written")
        writer.finishWriting { done.fulfill() }
        wait(for: [done], timeout: 60)
        XCTAssertEqual(writer.status, .completed)
        return url
    }

    private func tracks(_ url: URL, _ type: AVMediaType) throws -> [CGSize] {
        var sizes: [CGSize] = []
        let done = expectation(description: "tracks")
        Task {
            defer { done.fulfill() }
            guard let tracks = try? await AVURLAsset(url: url).loadTracks(withMediaType: type) else { return }
            for track in tracks { sizes.append((try? await track.load(.naturalSize)) ?? .zero) }
        }
        wait(for: [done], timeout: 30)
        return sizes
    }

    func testVideos() throws {
        let film = try video("film.mov", sound: true), silent = try video("silent.mov", sound: false)
        let small = try run("compress-video", [film]).files
        XCTAssertEqual(small.map(\.lastPathComponent), ["film.mp4"])
        XCTAssertEqual(try tracks(small[0], .video), [CGSize(width: 1280, height: 720)])
        XCTAssertEqual(try tracks(small[0], .audio).count, 1)

        let sound = try run("extract-audio", [film]).files
        XCTAssertEqual(sound.map(\.lastPathComponent), ["film.m4a"])
        XCTAssertEqual(try tracks(sound[0], .audio).count, 1)
        XCTAssertEqual(try tracks(sound[0], .video).count, 0)

        XCTAssertEqual(try failure("extract-audio", [silent]), .noSound)
        XCTAssertEqual(try failure("extract-audio", [film, try text("broken.mov")]), .video("broken.mov"))
    }

    // MARK: - Any file

    private func unzip(_ archive: URL) throws -> URL {
        let target = root.appendingPathComponent("unzipped-\(UUID().uuidString)")
        let process = try Process.run(URL(fileURLWithPath: "/usr/bin/ditto"), arguments: ["-x", "-k", archive.path, target.path])
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return target
    }

    func testZip() throws {
        let a = try text("a.txt", "one"), other = try text("other/a.txt", "two"), odd = try text("-x; $(rm) “ü”.txt", "three")
        let link = self.folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: a)
        XCTAssertEqual(try names(in: try unzip(try run("zip", [link]).files[0])), ["link"])

        let single = try run("zip", [a])
        XCTAssertEqual(single.files.map(\.lastPathComponent), ["a.txt.zip"])
        XCTAssertEqual(try names(in: try unzip(single.files[0])), ["a.txt"])

        let folder = try run("zip", [other.deletingLastPathComponent()])
        XCTAssertEqual(try String(contentsOf: try unzip(folder.files[0]).appendingPathComponent("other/a.txt"), encoding: .utf8), "two")

        // Two files of the same name both get in.
        let contents = try unzip(try run("zip", [a, other, odd]).files[0])
        XCTAssertEqual(try names(in: contents).count, 3)
        XCTAssertEqual(try String(contentsOf: contents.appendingPathComponent("a.txt"), encoding: .utf8), "one")
        XCTAssertEqual(try String(contentsOf: contents.appendingPathComponent("a 2.txt"), encoding: .utf8), "two")
    }

    func testClipboardCommands() throws {
        let a = try text("a.txt", "abc"), b = try text("b.txt", "")
        try run("copy-path", [a, b])
        XCTAssertEqual(pasteboard.string(forType: .string), "\(a.path)\n\(b.path)")
        let output = try run("copy-sha256", [a])
        XCTAssertEqual(pasteboard.string(forType: .string), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertNotNil(output.message)
        try run("copy-sha256", [a, b])
        XCTAssertEqual(pasteboard.string(forType: .string)?.components(separatedBy: "\n").last,
                       "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855  b.txt")
        XCTAssertFalse(FileCommands.suggestions(for: [folder]).contains { $0.id == "copy-sha256" })
    }

    func testQRCode() throws {
        let link = "https://example.com/?q=圆环"
        let first = try FileCommands.qrCode(for: link, in: folder), second = try FileCommands.qrCode(for: link, in: folder)
        XCTAssertNotEqual(first, second)
        let image = try XCTUnwrap(CIImage(contentsOf: first))
        XCTAssertGreaterThanOrEqual(image.extent.width, 1024)
        let found = CIDetector(ofType: CIDetectorTypeQRCode, context: nil)?.features(in: image).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        XCTAssertEqual(found, [link])
        XCTAssertThrowsError(try FileCommands.qrCode(for: String(repeating: "x", count: 5000), in: folder))
        XCTAssertEqual(try names(in: folder).count, 2)
        XCTAssertEqual(try names(in: work), [])
    }

    // MARK: - Where results go

    func testNamesThatAreTaken() throws {
        let photo = try image("a.png")
        try text("a.jpg", "not to be overwritten")
        try text("a 2.JPG", "neither")
        XCTAssertEqual(try run("to-jpg", [photo]).files.map(\.lastPathComponent), ["a 3.jpg"])
        XCTAssertEqual(try run("to-jpg", [photo]).files.map(\.lastPathComponent), ["a 4.jpg"])
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("a.jpg"), encoding: .utf8), "not to be overwritten")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("a 2.JPG"), encoding: .utf8), "neither")
    }

    func testEachResultGoesNextToItsOwnOriginal() throws {
        let other = folder.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let output = try run("to-jpg", [try image("a.png"), try image("other/a.png")])
        XCTAssertEqual(output.files, [folder.appendingPathComponent("a.jpg"), other.appendingPathComponent("a.jpg")])
    }

    func testAFolderThatCannotBeWrittenTo() throws {
        let photo = try image("a.png")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        let output = try run("to-jpg", [photo])
        XCTAssertEqual(output.files, [downloads.appendingPathComponent("a.jpg")])
        XCTAssertNotNil(output.message)
    }

    func testOneBadFileMeansNoResultsAtAll() throws {
        let good = try image("good.png"), bad = try text("bad.png")
        XCTAssertEqual(try failure("to-jpg", [good, bad]), .unreadable("bad.png"))
    }

    func testAFailedMoveTakesTheOthersBack() throws {
        let closed = folder.appendingPathComponent("closed")
        try FileManager.default.createDirectory(at: closed, withIntermediateDirectories: true)
        let good = try image("good.png"), other = try image("closed/other.png")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: closed.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: closed.path) }
        FileCommands.downloads = root.appendingPathComponent("nowhere")
        let before = try names(in: folder)
        guard case .failure = try waitForResult("to-jpg", [good, other]) else { return XCTFail("should have failed") }
        XCTAssertEqual(try names(in: folder), before)
        XCTAssertEqual(try names(in: work), [])
    }

    func testMissingAndUnsuitableFiles() throws {
        let note = try text("note.txt"), gone = folder.appendingPathComponent("gone.png")
        XCTAssertEqual(try failure("to-jpg", [gone]), .missing("gone.png"))
        XCTAssertEqual(try failure("to-jpg", [note]), .notAccepted(try XCTUnwrap(FileCommands.command("to-jpg")).title))
    }

    func testSuggestions() throws {
        func ids(_ files: [URL]) -> Set<String> { Set(FileCommands.suggestions(for: files).map(\.id)) }
        let png = try image("a.png"), note = try text("note.txt")
        XCTAssertEqual(ids([]), [])
        XCTAssertEqual(ids([note]), ["zip", "copy-path", "copy-sha256"])
        XCTAssertTrue(ids([png]).isSuperset(of: ["to-jpg", "to-heic", "shrink-half", "images-to-pdf", "zip"]))
        XCTAssertFalse(ids([png]).contains("to-png"))
        XCTAssertEqual(ids([png, note]), ["zip", "copy-path", "copy-sha256"])
        XCTAssertEqual(Set(FileCommands.all.map(\.id)).count, FileCommands.all.count)
    }

    func testEveryCommandHasAnIcon() {
        for command in FileCommands.all {
            XCTAssertNotNil(NSImage(systemSymbolName: command.symbol, accessibilityDescription: nil), "\(command.id): \(command.symbol)")
        }
    }

    // MARK: - Undo

    func testUndoMovesOnlyTheNewFilesToTheTrash() throws {
        let photo = try image("a.png"), note = try text("note.txt")
        let output = try run("to-jpg", [photo])
        try FileCommands.undo(output)
        XCTAssertEqual(try names(in: folder), [photo, note].map(\.lastPathComponent))
        XCTAssertEqual(try names(in: trash), ["a.jpg"])
        XCTAssertNoThrow(try FileCommands.undo(output)) // already gone
    }

    func testUndoLeavesAFileThatTookThePlaceOfTheNewOne() throws {
        let output = try run("to-jpg", [try image("a.png")])
        try FileManager.default.moveItem(at: output.files[0], to: folder.appendingPathComponent("kept.jpg"))
        try text("a.jpg", "the user's own")
        XCTAssertThrowsError(try FileCommands.undo(output)) { XCTAssertEqual($0 as? FileCommandError, .changed("a.jpg")) }
        XCTAssertEqual(try names(in: folder), ["a.jpg", "a.png", "kept.jpg"])
        XCTAssertEqual(try names(in: trash), [])
    }

    // MARK: - Renaming

    private func newNames(_ files: [URL], _ pattern: String) -> [String] {
        FileCommands.renamed(files, pattern: pattern).map(\.to.lastPathComponent)
    }

    func testRenamePatterns() throws {
        let a = try text("a.txt"), b = try text("b.tar"), plain = try text("plain"), braces = try text("{n}.md")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 3, day: 9, hour: 12)))
        try FileManager.default.setAttributes([.creationDate: day], ofItemAtPath: a.path)

        XCTAssertEqual(newNames([a, b, plain], "Trip {n}"), ["Trip 1.txt", "Trip 2.tar", "Trip 3"])
        XCTAssertEqual(newNames([a], "{date} {name}.{ext}"), ["2024-03-09 a.txt"])
        XCTAssertEqual(newNames([a], "{name}.{ext}.bak"), ["a.txt.bak"])
        XCTAssertEqual(newNames([plain], "{name} new.{ext}"), ["plain new"])
        XCTAssertEqual(newNames([braces], "{name} {n}"), ["{n} 1.md"])
        XCTAssertEqual(newNames([a], "x/../y"), ["x-..-y.txt"])
        XCTAssertEqual(newNames([a], "  "), ["a.txt"])
        XCTAssertEqual(newNames(Array(repeating: a, count: 10), "{n}").first, "01.txt")
    }

    func testRenamingAvoidsNamesThatAreTaken() throws {
        let a = try text("a.txt"), b = try text("b.txt")
        try text("Same.txt")
        XCTAssertEqual(newNames([a, b], "same"), ["same 2.txt", "same 3.txt"])
        XCTAssertEqual(newNames([a, b], "b"), ["b.txt", "b 2.txt"])
    }

    func testRenamingAndUndo() throws {
        let files = [try text("1.txt", "one"), try text("2.txt", "two"), try text("3.txt", "three")]
        // 3 → 1, 1 → 2, 2 → 3: each new name is still in use by another.
        let output = try FileCommands.rename([files[2], files[0], files[1]], pattern: "{n}")
        XCTAssertEqual(try files.map { try String(contentsOf: $0, encoding: .utf8) }, ["three", "one", "two"])
        XCTAssertEqual(try names(in: folder), ["1.txt", "2.txt", "3.txt"])
        XCTAssertTrue(output.canUndo)
        try FileCommands.undo(output)
        XCTAssertEqual(try files.map { try String(contentsOf: $0, encoding: .utf8) }, ["one", "two", "three"])
        XCTAssertEqual(try names(in: trash), [])
    }

    func testRenamingOnlyUpperAndLowerCase() throws {
        try FileCommands.undo(try FileCommands.rename([try text("photo.txt")], pattern: "PHOTO"))
        XCTAssertEqual(try names(in: folder), ["photo.txt"])
        _ = try FileCommands.rename([folder.appendingPathComponent("photo.txt")], pattern: "PHOTO")
        XCTAssertEqual(try names(in: folder), ["PHOTO.txt"])
    }

    func testUndoingARenameNeverOverwrites() throws {
        let output = try FileCommands.rename([try text("a.txt", "old"), try text("b.txt")], pattern: "x {n}")
        try text("a.txt", "new")
        XCTAssertThrowsError(try FileCommands.undo(output))
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("a.txt"), encoding: .utf8), "new")
        XCTAssertEqual(try names(in: folder), ["a.txt", "x 1.txt", "x 2.txt"])
    }

    func testRenamingAFolderTogetherWithItsContentsIsRefused() throws {
        let inside = try text("sub/a.txt")
        XCTAssertThrowsError(try FileCommands.rename([inside.deletingLastPathComponent(), inside], pattern: "x")) {
            XCTAssertEqual($0 as? FileCommandError, .folderAndContents)
        }
        XCTAssertEqual(try names(in: folder), ["sub"])
    }
}
