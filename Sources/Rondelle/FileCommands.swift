import AppKit
import AVFoundation
import CoreImage.CIFilterBuiltins
import CryptoKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

/// Something that can be done to files, such as turning pictures into JPGs.
struct FileCommand: Identifiable {
    /// Stored in the user's rings, so it must never change.
    let id: String
    let title: String
    let symbol: String
    /// Makes one result out of all the files, such as an archive. Otherwise the files are handled one by one, and each
    /// result ends up next to the file it came from.
    var combines = false
    /// What to tell the user afterwards, for commands whose result is on the clipboard.
    var message: String?
    let accepts: ([URL]) -> Bool
    /// Writes the results into `outputFolder` and returns them. Never touches the files themselves, and leaves out those
    /// that are already as wanted. Slow: not for the main thread.
    let run: (_ files: [URL], _ outputFolder: URL) throws -> [URL]
}

/// Why a command could not do its work, in words for the user.
struct FileCommandError: LocalizedError, Equatable {
    let errorDescription: String?

    init(_ text: String) { errorDescription = text }

    static func missing(_ name: String) -> Self {
        Self(Loc.t("“\(name)” can't be found. It may have been moved or deleted.", "找不到“\(name)”，它可能已被移动或删除。"))
    }
    static func notAccepted(_ title: String) -> Self {
        Self(Loc.t("“\(title)” doesn't work with these files.", "“\(title)”不适用于这些文件。"))
    }
    static func unreadable(_ name: String) -> Self {
        Self(Loc.t("“\(name)” can't be read. It may be damaged.", "无法读取“\(name)”，文件可能已损坏。"))
    }
    static func notWritten(_ name: String) -> Self {
        Self(Loc.t("The new version of “\(name)” couldn't be saved.", "无法保存“\(name)”的新版本。"))
    }
    static func locked(_ name: String) -> Self {
        Self(Loc.t("“\(name)” is protected with a password.", "“\(name)”设有密码保护。"))
    }
    static func video(_ name: String) -> Self {
        Self(Loc.t("“\(name)” couldn't be converted. It may be damaged or copy-protected.", "无法转换“\(name)”，文件可能已损坏或受版权保护。"))
    }
    static func changed(_ name: String) -> Self {
        Self(Loc.t("“\(name)” has been changed since, so it was left where it is.", "“\(name)”之后又被改动过，已保留在原处。"))
    }
    static func nameTaken(_ name: String) -> Self {
        Self(Loc.t("There is already a file named “\(name)”.", "已经有名为“\(name)”的文件。"))
    }
    static let nothingToDo = Self(Loc.t("Nothing to do: that wouldn't change or shrink these files.", "无需处理：这些文件不会因此改变或变小。"))
    static let noText = Self(Loc.t("No text was found.", "没有找到文字。"))
    static let noSubject = Self(Loc.t("Couldn't tell the subject from the background.", "无法区分主体和背景。"))
    static let noSound = Self(Loc.t("This video has no sound.", "这个视频没有声音。"))
    static let onePage = Self(Loc.t("This PDF has only one page.", "这个 PDF 只有一页。"))
    static let notZipped = Self(Loc.t("The archive couldn't be made.", "无法创建压缩文件。"))
    static let tooLongForQRCode = Self(Loc.t("That is too long for a QR code.", "内容太长，无法生成二维码。"))
    static let folderAndContents = Self(Loc.t("A folder and something inside it can't be renamed together.", "不能同时重命名文件夹和它里面的文件。"))
}

enum FileCommands {
    /// What a command did.
    struct Output {
        /// The files it made, where they are now.
        var files: [URL] = []
        /// Something the files alone don't tell, e.g. that the result is on the clipboard.
        var message: String?
        /// Files that got another name.
        var renames: [(from: URL, to: URL)] = []
        /// What the files were when they were made, so undoing never throws away something else that took their place.
        fileprivate var identities: [URL: FileIdentity] = [:]

        var canUndo: Bool { !files.isEmpty || !renames.isEmpty }
    }

    // Replaceable so the tests leave the user's clipboard, Downloads and Trash alone.
    static var pasteboard: () -> NSPasteboard = { .general }
    static var temporaryFolder = FileManager.default.temporaryDirectory
    /// Where results go when they can't be put next to the original, e.g. on a read-only disk.
    static var downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    static var moveToTrash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    static let all: [FileCommand] = imageCommands + pdfCommands + videoCommands + anyFileCommands

    static func command(_ id: String) -> FileCommand? { all.first { $0.id == id } }

    static func suggestions(for files: [URL]) -> [FileCommand] {
        files.isEmpty ? [] : all.filter { $0.accepts(files) }
    }

    // MARK: - Running

    /// Works in a temporary folder and moves the results out only once everything succeeded. Completes on the main thread.
    /// - Parameter destination: the folder for the result made from a file; by default, the one the file is in.
    static func run(_ command: FileCommand, on files: [URL],
                    destination: @escaping (URL) -> URL = { $0.deletingLastPathComponent() },
                    completion: @escaping (Result<Output, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try perform(command, on: files, destination: destination) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    private static func perform(_ command: FileCommand, on files: [URL], destination: (URL) -> URL) throws -> Output {
        var seen = Set<String>()
        let files = files.filter { seen.insert($0.standardizedFileURL.path).inserted }
        if let missing = files.first(where: { !exists($0) }) { throw FileCommandError.missing(missing.lastPathComponent) }
        guard let first = files.first, command.accepts(files) else { throw FileCommandError.notAccepted(command.title) }

        return try withWorkFolder { work in
            var results: [(file: URL, folder: URL)] = []
            for (n, group) in (command.combines ? [files] : files.map { [$0] }).enumerated() {
                // A folder each, as files from different places may have the same name.
                let folder = work.appendingPathComponent("\(n)")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let made = try autoreleasepool { try command.run(group, folder) }
                results += made.map { ($0, destination(group.first ?? first)) }
            }
            guard !results.isEmpty || command.message != nil else { throw FileCommandError.nothingToDo }
            return try place(results, message: command.message)
        }
    }

    private static func withWorkFolder<T>(_ body: (URL) throws -> T) throws -> T {
        let work = temporaryFolder.appendingPathComponent("Rondelle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        return try body(work)
    }

    /// Moves finished files to where they belong: all of them, or none.
    private static func place(_ results: [(file: URL, folder: URL)], message: String?) throws -> Output {
        var output = Output(message: message)
        var moved: [(from: URL, to: URL)] = []
        do {
            for (file, folder) in results {
                let target = try place(file, in: folder)
                moved.append((file, target))
                output.files.append(target)
                output.identities[target] = FileIdentity(target)
                if target.deletingLastPathComponent().standardizedFileURL != folder.standardizedFileURL {
                    output.message = Loc.t("Saved in Downloads, because the original's folder can't be changed.", "原文件所在的文件夹无法写入，已存到“下载”。")
                }
            }
        } catch {
            for (from, to) in moved.reversed() { try? FileManager.default.moveItem(at: to, to: from) }
            throw error
        }
        return output
    }

    private static func place(_ file: URL, in folder: URL) throws -> URL {
        var failure: Error = FileCommandError.notWritten(file.lastPathComponent)
        for folder in [folder, downloads] where FileManager.default.isWritableFile(atPath: folder.path) {
            // Between disks a move is a copy that can fail halfway. Under a name of its own, whatever is left of it can
            // be removed without any risk of removing something else.
            let parked = folder.appendingPathComponent(".Rondelle-\(UUID().uuidString)")
            do {
                try FileManager.default.moveItem(at: file, to: parked)
            } catch {
                try? FileManager.default.removeItem(at: parked)
                failure = error
                continue
            }
            while true {
                let target = freeURL(for: folder.appendingPathComponent(file.lastPathComponent), isFolder: isPlainFolder(parked))
                do {
                    try FileManager.default.moveItem(at: parked, to: target)
                    return target
                } catch CocoaError.fileWriteFileExists {
                    continue // something else took the name just now
                } catch {
                    try? FileManager.default.removeItem(at: parked)
                    throw error
                }
            }
        }
        throw failure
    }

    // MARK: - Undo

    /// Moves the files a command made to the Trash, or gives renamed files their old names back. The originals were never
    /// touched, so there is nothing else to restore.
    static func undo(_ output: Output) throws {
        try move(output.renames.map { ($0.to, $0.from) })
        var changed: String?
        for file in output.files where exists(file) {
            if FileIdentity(file) == output.identities[file] {
                try moveToTrash(file)
            } else {
                changed = file.lastPathComponent
            }
        }
        if let changed { throw FileCommandError.changed(changed) }
    }

    /// Tells a file from another one that was later given the same name.
    fileprivate struct FileIdentity: Equatable {
        let device: dev_t
        let number: ino_t

        init?(_ url: URL) {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { return nil }
            device = info.st_dev
            number = info.st_ino
        }
    }

    // MARK: - Renaming

    /// New names for files. In the pattern, `{name}` is the old name, `{n}` counts from 1, `{date}` is the day the file was
    /// created and `{ext}` its extension, which is added at the end if the pattern leaves it out. Names that are taken get
    /// a number.
    static func renamed(_ files: [URL], pattern: String) -> [(from: URL, to: URL)] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        // 01, 02, … when there are ten or more, so they sort in order everywhere.
        let digits = String(files.count).count
        // A slash would mean another folder; Finder shows a colon as a slash.
        let pattern = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        func key(_ url: URL) -> String { url.standardizedFileURL.path.precomposedStringWithCanonicalMapping.lowercased() }
        let sources = Set(files.map(key))
        var taken = Set<String>()

        return files.enumerated().map { index, file in
            let (stem, ext) = nameParts(of: file, isFolder: isPlainFolder(file))
            let created = (try? file.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? Date()
            // The old name goes in last: it may itself contain something in braces.
            var name = pattern
                .replacingOccurrences(of: "{n}", with: String(repeating: "0", count: digits - String(index + 1).count) + "\(index + 1)")
                .replacingOccurrences(of: "{date}", with: formatter.string(from: created))
            let hasExtension = name.contains("{ext}")
            name = name.replacingOccurrences(of: "{ext}", with: ext)
            if name.isEmpty { name = "{name}" }
            name = name.replacingOccurrences(of: "{name}", with: stem)
            if !hasExtension, !ext.isEmpty { name += ".\(ext)" }
            while name.hasSuffix(".") { name.removeLast() }
            if name.isEmpty { name = file.lastPathComponent }

            let target = freeURL(for: file.deletingLastPathComponent().appendingPathComponent(name), isFolder: ext.isEmpty) {
                // The files being renamed make room for each other.
                taken.contains(key($0)) || (exists($0) && !sources.contains(key($0)))
            }
            taken.insert(key(target))
            return (file, target)
        }
    }

    /// Renames files as `renamed` says: all of them, or none.
    static func rename(_ files: [URL], pattern: String) throws -> Output {
        if let missing = files.first(where: { !exists($0) }) { throw FileCommandError.missing(missing.lastPathComponent) }
        let paths = files.map(\.standardizedFileURL.path)
        guard !paths.contains(where: { path in paths.contains { path.hasPrefix($0 + "/") } }) else {
            throw FileCommandError.folderAndContents
        }
        let renames = renamed(files, pattern: pattern).filter { $0.from.lastPathComponent != $0.to.lastPathComponent }
        guard !renames.isEmpty else { throw FileCommandError.nothingToDo }
        try move(renames)
        return Output(renames: renames)
    }

    /// Moves files whose new names may be the old names of others in the list.
    private static func move(_ moves: [(from: URL, to: URL)]) throws {
        var pending = moves
        var done: [(from: URL, to: URL)] = []
        var parked = 0
        func step(_ from: URL, _ to: URL) throws {
            try FileManager.default.moveItem(at: from, to: to)
            done.append((from, to))
        }
        do {
            while let next = pending.first {
                // The second case is a change of upper and lower case only: the file is in its own way.
                if let i = pending.firstIndex(where: { !exists($0.to) || FileIdentity($0.to) == FileIdentity($0.from) }) {
                    try step(pending[i].from, pending[i].to)
                    pending.remove(at: i)
                } else if parked < moves.count {
                    // Files trading names: move one aside, under a name the user would recognize if we never came back.
                    let aside = freeURL(for: next.from, isFolder: isPlainFolder(next.from))
                    try step(next.from, aside)
                    pending.removeFirst()
                    pending.append((aside, next.to))
                    parked += 1
                } else {
                    throw FileCommandError.nameTaken(next.to.lastPathComponent)
                }
            }
        } catch {
            for (from, to) in done.reversed() { try? FileManager.default.moveItem(at: to, to: from) }
            throw error
        }
    }

    // MARK: - Names

    /// Also true for a link that leads nowhere: its name is taken all the same.
    private static func exists(_ url: URL) -> Bool { FileIdentity(url) != nil }

    /// A folder, but not an app or another package that looks like a file.
    private static func isPlainFolder(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return values?.isDirectory == true && values?.isPackage != true
    }

    /// The dot in a folder's name, as in "v1.2", doesn't start an extension.
    private static func nameParts(of url: URL, isFolder: Bool) -> (stem: String, ext: String) {
        isFolder ? (url.lastPathComponent, "") : (url.deletingPathExtension().lastPathComponent, url.pathExtension)
    }

    /// The same URL, or with "2", "3", … after the name if that is taken.
    private static func freeURL(for url: URL, isFolder: Bool, isTaken: (URL) -> Bool = exists) -> URL {
        guard isTaken(url) else { return url }
        let (stem, ext) = nameParts(of: url, isFolder: isFolder)
        var n = 2
        while true {
            let candidate = url.deletingLastPathComponent().appendingPathComponent("\(stem) \(n)" + (ext.isEmpty ? "" : ".\(ext)"))
            if !isTaken(candidate) { return candidate }
            n += 1
        }
    }

    private static func result(of file: URL, in folder: URL, suffix: String = "", as ext: String) -> URL {
        folder.appendingPathComponent(file.deletingPathExtension().lastPathComponent + suffix).appendingPathExtension(ext)
    }

    // MARK: - Kinds of files

    /// By extension if there is no such file (yet).
    private static func type(of file: URL) -> UTType? {
        (try? file.resourceValues(forKeys: [.contentTypeKey]))?.contentType ?? UTType(filenameExtension: file.pathExtension)
    }

    private static let readableImages = Set(CGImageSourceCopyTypeIdentifiers() as? [String] ?? [])
    private static let writableImages = Set(CGImageDestinationCopyTypeIdentifiers() as? [String] ?? [])
    private static let readableVideos = Set(AVURLAsset.audiovisualTypes().map(\.rawValue))

    private static func isImage(_ file: URL) -> Bool {
        guard let type = type(of: file) else { return false }
        return type.conforms(to: .image) && readableImages.contains(type.identifier)
    }

    private static func isPDF(_ file: URL) -> Bool { type(of: file)?.conforms(to: .pdf) == true }

    private static func isVideo(_ file: URL) -> Bool {
        guard let type = type(of: file) else { return false }
        return type.conforms(to: .movie) && readableVideos.contains(type.identifier)
    }

    private static func isFolder(_ file: URL) -> Bool {
        (try? file.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    private static func all(_ test: @escaping (URL) -> Bool) -> ([URL]) -> Bool {
        { !$0.isEmpty && $0.allSatisfy(test) }
    }

    // MARK: - Images

    private static var imageCommands: [FileCommand] {
        var commands = [
            conversion("to-jpg", "JPG", .jpeg, ext: "jpg"),
            conversion("to-png", "PNG", .png, ext: "png"),
            conversion("to-heic", "HEIC", .heic, ext: "heic"),
            conversion("to-tiff", "TIFF", .tiff, ext: "tiff"),
            conversion("to-webp", "WebP", .webP, ext: "webp"),
            UTType("public.avif").flatMap { conversion("to-avif", "AVIF", $0, ext: "avif") },
        ].compactMap { $0 }
        commands += [
            FileCommand(id: "shrink-1920", title: Loc.t("Shrink to 1920 px", "缩小到 1920 像素"),
                        symbol: "arrow.down.right.and.arrow.up.left", accepts: all(isImage)) { files, folder in
                try files.compactMap { try rewrite($0, in: folder) { $0.longEdge = { min($0, 1920) } } }
            },
            FileCommand(id: "shrink-half", title: Loc.t("Half the Size", "尺寸减半"), symbol: "square.resize.down", accepts: all(isImage)) { files, folder in
                try files.compactMap { try rewrite($0, in: folder) { $0.longEdge = { max($0 / 2, 1) } } }
            },
            FileCommand(id: "rotate-right", title: Loc.t("Rotate Right", "向右旋转"), symbol: "rotate.right", accepts: all(isImage)) { files, folder in
                try files.compactMap { try rewrite($0, in: folder) { $0.rotates = true } }
            },
            FileCommand(id: "remove-metadata", title: Loc.t("Remove Location and Camera Info", "去除位置和相机信息"),
                        symbol: "location.slash", accepts: all(isImage)) { files, folder in
                try files.compactMap { try rewrite($0, in: folder) { $0.dropsMetadata = true } }
            },
        ]
        if #available(macOS 14, *) {
            commands.append(FileCommand(id: "remove-background", title: Loc.t("Remove Background", "去除背景"),
                                        symbol: "person.crop.rectangle", accepts: all(isImage)) { files, folder in
                try files.map { file in
                    let cutout = try removingBackground(from: try uprightImage(file))
                    let output = result(of: file, in: folder, as: "png")
                    try write([(cutout, [:])], as: .png, to: output, for: file)
                    return output
                }
            })
        }
        commands += [
            FileCommand(id: "extract-text", title: Loc.t("Copy Text in Image", "复制图中文字"), symbol: "text.viewfinder", combines: true,
                        message: Loc.t("Text copied", "文字已复制"), accepts: all(isImage)) { files, _ in
                let text = try files.map { try recognizedText(in: try uprightImage($0)) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
                guard !text.isEmpty else { throw FileCommandError.noText }
                copy(text)
                return []
            },
            FileCommand(id: "images-to-pdf", title: Loc.t("Make a PDF", "合成 PDF"), symbol: "doc.richtext", combines: true,
                        accepts: all(isImage), run: makePDF),
        ]
        return commands
    }

    /// nil where macOS can't write that kind of image.
    private static func conversion(_ id: String, _ name: String, _ type: UTType, ext: String) -> FileCommand? {
        guard writableImages.contains(type.identifier) else { return nil }
        return FileCommand(id: id, title: Loc.t("Convert to \(name)", "转为 \(name)"), symbol: "photo",
                           accepts: { files in all(isImage)(files) && files.contains { self.type(of: $0) != type } }) { files, folder in
            try files.filter { self.type(of: $0) != type }.compactMap { try rewrite($0, in: folder) { $0.format = (type, ext) } }
        }
    }

    /// How an image differs from its original.
    private struct ImageChange {
        /// nil: as before.
        var format: (type: UTType, ext: String)?
        /// The new length of the longer side.
        var longEdge: (Int) -> Int = { $0 }
        var rotates = false
        var dropsMetadata = false
    }

    /// Formats that can be read and written alike, and those of them that hold several pictures, such as animations.
    private static let ownFormats: [UTType] = [.jpeg, .png, .heic, .tiff, .gif, .bmp, UTType("public.avif")].compactMap { $0 }
    private static let multiImageFormats: [UTType] = [.gif, .tiff, .png]

    /// nil if the image is already small enough.
    private static func rewrite(_ file: URL, in folder: URL, _ configure: (inout ImageChange) -> Void) throws -> URL? {
        var change = ImageChange()
        configure(&change)
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), CGImageSourceGetCount(source) > 0 else {
            throw FileCommandError.unreadable(file.lastPathComponent)
        }
        let primary = CGImageSourceGetPrimaryImageIndex(source)
        let edge = try longEdge(of: source, primary, file)
        let isResized = change.longEdge(edge) < edge
        guard isResized || change.rotates || change.dropsMetadata || change.format != nil else { return nil }

        let type: UTType, ext: String
        if let format = change.format {
            (type, ext) = format
        } else if let own = self.type(of: file), ownFormats.contains(own), writableImages.contains(own.identifier) {
            (type, ext) = (own, file.pathExtension.isEmpty ? own.preferredFilenameExtension ?? "" : file.pathExtension)
        } else {
            // Camera raw files and the like can only be read.
            let info = CGImageSourceCopyPropertiesAtIndex(source, primary, nil) as? [CFString: Any]
            (type, ext) = info?[kCGImagePropertyHasAlpha] as? Bool == true ? (.png, "png") : (.jpeg, "jpg")
        }

        let keepsAll = change.format == nil && multiImageFormats.contains(type)
        let frames = try (keepsAll ? Array(0..<CGImageSourceGetCount(source)) : [primary]).map { index in
            let size = change.longEdge(try longEdge(of: source, index, file))
            var image = try uprightImage(source, index, longEdge: size, file)
            if change.rotates { image = try redrawn(image, rotated: true, file) }
            return (image, metadata(of: source, index, onlyTiming: change.dropsMetadata))
        }
        let output = result(of: file, in: folder, as: ext)
        try write(frames, as: type, to: output, container: keepsAll ? CGImageSourceCopyProperties(source, nil) : nil, for: file)
        return output
    }

    private static func longEdge(of source: CGImageSource, _ index: Int, _ file: URL) throws -> Int {
        guard let info = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int
        else { throw FileCommandError.unreadable(file.lastPathComponent) }
        return max(width, height)
    }

    private static func uprightImage(_ file: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), CGImageSourceGetCount(source) > 0 else {
            throw FileCommandError.unreadable(file.lastPathComponent)
        }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        return try uprightImage(source, index, longEdge: try longEdge(of: source, index, file), file)
    }

    /// The image turned the way it is meant to be seen: photos are often stored sideways with a note saying so.
    /// Making a "thumbnail", even one in full size, is how ImageIO applies that note. It keeps colors and depth.
    private static func uprightImage(_ source: CGImageSource, _ index: Int, longEdge: Int, _ file: URL) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longEdge,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
            throw FileCommandError.unreadable(file.lastPathComponent)
        }
        // Most formats can't hold the colors of print (CMYK).
        let model = image.colorSpace?.model
        return model == .rgb || model == .monochrome ? image : try redrawn(image, rotated: false, file)
    }

    private static func redrawn(_ image: CGImage, rotated: Bool, _ file: URL) throws -> CGImage {
        let space = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)
        let isOpaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        guard let space, let context = CGContext(
            data: nil, width: rotated ? image.height : image.width, height: rotated ? image.width : image.height,
            bitsPerComponent: image.bitsPerComponent > 8 ? 16 : 8, bytesPerRow: 0, space: space,
            bitmapInfo: (isOpaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue
        ) else { throw FileCommandError.unreadable(file.lastPathComponent) }
        if rotated {
            context.translateBy(x: 0, y: CGFloat(image.width))
            context.rotate(by: -.pi / 2)
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let result = context.makeImage() else { throw FileCommandError.unreadable(file.lastPathComponent) }
        return result
    }

    /// The date, camera, place and so on, without what no longer holds for the new picture.
    /// - Parameter onlyTiming: just what keeps an animation running.
    private static func metadata(of source: CGImageSource, _ index: Int, onlyTiming: Bool) -> [CFString: Any] {
        guard var info = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] else { return [:] }
        if onlyTiming {
            var kept: [CFString: Any] = [:]
            kept[kCGImagePropertyGIFDictionary] = info[kCGImagePropertyGIFDictionary]
            if let png = info[kCGImagePropertyPNGDictionary] as? [CFString: Any] {
                let timing: [CFString] = [kCGImagePropertyAPNGDelayTime, kCGImagePropertyAPNGUnclampedDelayTime]
                kept[kCGImagePropertyPNGDictionary] = png.filter { timing.contains($0.key) }
            }
            return kept
        }
        info[kCGImagePropertyOrientation] = 1
        for key in [kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight] { info[key] = nil }
        if var tiff = info[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            info[kCGImagePropertyTIFFDictionary] = tiff
        }
        if var exif = info[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = nil
            exif[kCGImagePropertyExifPixelYDimension] = nil
            info[kCGImagePropertyExifDictionary] = exif
        }
        return info
    }

    private static func write(_ frames: [(image: CGImage, info: [CFString: Any])], as type: UTType, to url: URL,
                              container: CFDictionary? = nil, for file: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, frames.count, nil) else {
            throw FileCommandError.notWritten(file.lastPathComponent)
        }
        if let container { CGImageDestinationSetProperties(destination, container) }
        for (image, info) in frames {
            var info = info
            info[kCGImageDestinationLossyCompressionQuality] = 0.9
            if type == .tiff {
                // 5 is LZW. Without it a photo takes up many times what it did.
                let tiff = info[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
                info[kCGImagePropertyTIFFDictionary] = tiff.merging([kCGImagePropertyTIFFCompression: 5]) { $1 }
            }
            CGImageDestinationAddImage(destination, image, info as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else { throw FileCommandError.notWritten(file.lastPathComponent) }
    }

    @available(macOS 14, *)
    private static func removingBackground(from image: CGImage) throws -> CGImage {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image)
        try handler.perform([request])
        guard let found = request.results?.first, !found.allInstances.isEmpty else { throw FileCommandError.noSubject }
        let cutout = CIImage(cvPixelBuffer: try found.generateMaskedImage(
            ofInstances: found.allInstances, from: handler, croppedToInstancesExtent: false))
        guard let result = CIContext().createCGImage(cutout, from: cutout.extent) else { throw FileCommandError.noSubject }
        return result
    }

    private static func recognizedText(in image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        // Without naming it, Chinese comes out as gibberish; the languages listed first count most.
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        request.automaticallyDetectsLanguage = true
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    // MARK: - PDFs

    private static var pdfCommands: [FileCommand] {
        var commands = [
            FileCommand(id: "split-pdf", title: Loc.t("Split into Pages", "拆分为单页"), symbol: "rectangle.split.3x1", accepts: all(isPDF)) { files, folder in
                try files.map { try splitPDF($0, in: folder) }
            },
            FileCommand(id: "merge-pdfs", title: Loc.t("Merge PDFs", "合并 PDF"), symbol: "doc.on.doc", combines: true,
                        accepts: { $0.count > 1 && all(isPDF)($0) }, run: mergePDFs),
        ]
        if #available(macOS 13.4, *) {
            commands.append(FileCommand(id: "compress-pdf", title: Loc.t("Compress PDF", "压缩 PDF"), symbol: "arrow.down.doc", accepts: all(isPDF)) { files, folder in
                try files.compactMap { file in
                    let output = result(of: file, in: folder, as: "pdf")
                    let options: [PDFDocumentWriteOption: Any] = [.saveImagesAsJPEGOption: true, .optimizeImagesForScreenOption: true]
                    guard try openPDF(file).write(to: output, withOptions: options) else { throw FileCommandError.notWritten(file.lastPathComponent) }
                    return isSmaller(output, than: file) ? output : nil
                }
            })
        }
        return commands
    }

    private static func isSmaller(_ a: URL, than b: URL) -> Bool {
        func size(_ url: URL) -> Int { (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? .max }
        return size(a) < size(b)
    }

    private static func openPDF(_ file: URL) throws -> PDFDocument {
        guard let document = PDFDocument(url: file) else { throw FileCommandError.unreadable(file.lastPathComponent) }
        guard !document.isLocked else { throw FileCommandError.locked(file.lastPathComponent) }
        guard document.pageCount > 0 else { throw FileCommandError.unreadable(file.lastPathComponent) }
        return document
    }

    /// The pages go into a folder of their own: there may be hundreds.
    private static func splitPDF(_ file: URL, in folder: URL) throws -> URL {
        let document = try openPDF(file)
        guard document.pageCount > 1 else { throw FileCommandError.onePage }
        let name = file.deletingPathExtension().lastPathComponent
        let pages = folder.appendingPathComponent(name + Loc.t(" pages", " 单页"))
        try FileManager.default.createDirectory(at: pages, withIntermediateDirectories: true)
        let digits = String(document.pageCount).count
        for index in 0..<document.pageCount {
            let number = String(repeating: "0", count: digits - String(index + 1).count) + "\(index + 1)"
            let single = PDFDocument()
            guard let page = document.page(at: index)?.copy() as? PDFPage else { throw FileCommandError.unreadable(file.lastPathComponent) }
            single.insert(page, at: 0)
            guard single.write(to: pages.appendingPathComponent("\(name) \(number).pdf")) else { throw FileCommandError.notWritten(file.lastPathComponent) }
        }
        return pages
    }

    private static func mergePDFs(_ files: [URL], in folder: URL) throws -> [URL] {
        // Pages don't keep their document alive, so all of them stay open until the end.
        let documents = try files.map(openPDF)
        let merged = PDFDocument()
        for (document, file) in zip(documents, files) {
            for index in 0..<document.pageCount {
                guard let page = document.page(at: index)?.copy() as? PDFPage else { throw FileCommandError.unreadable(file.lastPathComponent) }
                merged.insert(page, at: merged.pageCount)
            }
        }
        let output = result(of: files[0], in: folder, suffix: Loc.t(" merged", " 合并"), as: "pdf")
        guard merged.write(to: output) else { throw FileCommandError.notWritten(files[0].lastPathComponent) }
        return [output]
    }

    /// One page per image, in the image's shape and no larger than a sheet of paper.
    private static func makePDF(_ files: [URL], in folder: URL) throws -> [URL] {
        let output = result(of: files[0], in: folder, as: "pdf")
        guard let context = CGContext(output as CFURL, mediaBox: nil, nil) else { throw FileCommandError.notWritten(files[0].lastPathComponent) }
        for file in files {
            try autoreleasepool {
                let image = try uprightImage(file)
                let scale = min(1, 842 / CGFloat(max(image.width, image.height)))
                var page = CGRect(x: 0, y: 0, width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
                context.beginPage(mediaBox: &page)
                context.draw(asJPEG(image) ?? image, in: page)
                context.endPage()
            }
        }
        context.closePDF()
        return [output]
    }

    /// A PDF stores JPEGs as they are. Any other image goes in uncompressed, which makes a file of photos enormous.
    private static func asJPEG(_ image: CGImage) -> CGImage? {
        guard [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination), let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: - Videos

    private static var videoCommands: [FileCommand] {
        [
            FileCommand(id: "compress-video", title: Loc.t("Compress to 720p MP4", "压缩为 720p MP4"), symbol: "film", accepts: all(isVideo)) { files, folder in
                try files.compactMap { file in
                    let output = result(of: file, in: folder, as: "mp4")
                    try export(file, preset: AVAssetExportPreset1280x720, as: .mp4, to: output)
                    return isSmaller(output, than: file) ? output : nil
                }
            },
            FileCommand(id: "extract-audio", title: Loc.t("Save the Sound (M4A)", "提取声音（M4A）"), symbol: "waveform", accepts: all(isVideo)) { files, folder in
                try files.map { file in
                    let sound: [AVAssetTrack]
                    do {
                        sound = try waitFor { try await AVURLAsset(url: file).loadTracks(withMediaType: .audio) }
                    } catch { throw FileCommandError.video(file.lastPathComponent) }
                    guard !sound.isEmpty else { throw FileCommandError.noSound }
                    let output = result(of: file, in: folder, as: "m4a")
                    try export(file, preset: AVAssetExportPresetAppleM4A, as: .m4a, to: output)
                    return output
                }
            },
        ]
    }

    private static func export(_ file: URL, preset: String, as type: AVFileType, to output: URL) throws {
        guard let session = AVAssetExportSession(asset: AVURLAsset(url: file), presetName: preset) else {
            throw FileCommandError.video(file.lastPathComponent)
        }
        session.outputURL = output
        session.outputFileType = type
        session.shouldOptimizeForNetworkUse = true
        let done = DispatchSemaphore(value: 0)
        session.exportAsynchronously { done.signal() }
        done.wait()
        guard session.status == .completed else {
            NSLog("Rondelle: could not convert \(file.path): \(session.error?.localizedDescription ?? "unknown error")")
            throw FileCommandError.video(file.lastPathComponent)
        }
    }

    /// Commands run on a thread of their own that has nothing else to do, so they may simply wait.
    private static func waitFor<T>(_ work: @escaping () async throws -> T) throws -> T {
        let done = DispatchSemaphore(value: 0)
        let box = Box<T>()
        Task.detached {
            do { box.result = .success(try await work()) } catch { box.result = .failure(error) }
            done.signal()
        }
        done.wait()
        guard let result = box.result else { throw CancellationError() }
        return try result.get()
    }

    /// Written before the semaphore is signalled and read after it, never at the same time.
    private final class Box<T>: @unchecked Sendable { var result: Result<T, Error>? }

    // MARK: - Any file

    private static var anyFileCommands: [FileCommand] {
        [
            FileCommand(id: "zip", title: Loc.t("Compress to ZIP", "压缩为 ZIP"), symbol: "archivebox", combines: true, accepts: { !$0.isEmpty }, run: makeArchive),
            FileCommand(id: "copy-path", title: Loc.t("Copy Path", "复制路径"), symbol: "point.topleft.down.curvedto.point.bottomright.up",
                        combines: true, message: Loc.t("Path copied", "路径已复制"), accepts: { !$0.isEmpty }) { files, _ in
                copy(files.map(\.path).joined(separator: "\n"))
                return []
            },
            FileCommand(id: "copy-sha256", title: Loc.t("Copy SHA-256 Checksum", "复制 SHA-256 校验值"), symbol: "number", combines: true,
                        message: Loc.t("Checksum copied", "校验值已复制"), accepts: all { !isFolder($0) }) { files, _ in
                let sums = try files.map(sha256)
                // With several files, the same lines as `shasum` prints, so `shasum -c` understands them.
                copy(files.count == 1 ? sums[0] : zip(sums, files).map { "\($0)  \($1.lastPathComponent)" }.joined(separator: "\n"))
                return []
            },
        ]
    }

    private static func copy(_ text: String) {
        func write() {
            let pasteboard = pasteboard()
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }
        if Thread.isMainThread { write() } else { DispatchQueue.main.sync(execute: write) }
    }

    private static func sha256(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        // In pieces: the file may be larger than the memory.
        while try autoreleasepool(invoking: {
            guard let data = try handle.read(upToCount: 1 << 20), !data.isEmpty else { return false }
            hash.update(data: data)
            return true
        }) {}
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The same archive Finder makes.
    private static func makeArchive(_ files: [URL], in folder: URL) throws -> [URL] {
        let isLink = (try? files[0].resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
        if files.count == 1, !isLink {
            let output = folder.appendingPathComponent(files[0].lastPathComponent + ".zip")
            // For a single file, "parent" would be the folder it is in.
            try ditto((isFolder(files[0]) ? ["--keepParent"] : []) + [files[0].path, output.path])
            return [output]
        }
        // An archive is made from one folder, so gather everything in one. On the same disk these copies take no space.
        let contents = folder.appendingPathComponent("contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        for file in files {
            let copy = freeURL(for: contents.appendingPathComponent(file.lastPathComponent), isFolder: isPlainFolder(file))
            try FileManager.default.copyItem(at: file, to: copy)
        }
        let output = folder.appendingPathComponent(Loc.t("Archive", "归档") + ".zip")
        try ditto([contents.path, output.path])
        return [output]
    }

    private static func ditto(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--sequesterRsrc"] + arguments
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        // Read before waiting: a full pipe would stop it forever.
        let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            NSLog("Rondelle: ditto failed: \(text)")
            throw FileCommandError.notZipped
        }
    }

    // MARK: - QR codes

    /// Makes a picture of a QR code for a link or a text.
    static func qrCode(for text: String, in folder: URL) throws -> URL {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard !text.isEmpty, let code = filter.outputImage else { throw FileCommandError.tooLongForQRCode }
        // Whole pixels per square keep it sharp. Scanners need a white margin four squares wide; one is already there.
        let margin: CGFloat = 3
        let size = code.extent.width + 2 * margin
        let scale = max(1, (1024 / size).rounded(.up))
        let framed = code.transformed(by: CGAffineTransform(translationX: margin, y: margin))
            .composited(over: CIImage(color: .white)).cropped(to: CGRect(x: 0, y: 0, width: size, height: size))
            .samplingNearest().transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let image = CIContext().createCGImage(framed, from: framed.extent) else { throw FileCommandError.tooLongForQRCode }
        return try withWorkFolder { work in
            let file = work.appendingPathComponent(Loc.t("QR Code", "二维码") + ".png")
            try write([(image, [:])], as: .png, to: file, for: file)
            return try place(file, in: folder)
        }
    }
}
