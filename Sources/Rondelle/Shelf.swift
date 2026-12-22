import AppKit
import Combine
import Quartz
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// Something on the shelf.
struct ShelfItem: Identifiable {
    enum Content: Equatable {
        /// Only where the file is. The shelf never copies, moves or deletes it.
        case file(URL)
        case link(URL)
        case text(String)
        /// A picture that came without a file, e.g. from a web page.
        case image(Data, UTType)
    }

    let id = UUID()
    fileprivate(set) var content: Content
    /// Finds the file again after it was moved or renamed.
    fileprivate var bookmark: Data?

    init(_ content: Content) {
        self.content = content
        if case .file(let url) = content { bookmark = try? url.bookmarkData(options: .minimalBookmark) }
    }

    var name: String {
        switch content {
        case .file(let url): return FileManager.default.displayName(atPath: url.path)
        case .link(let url): return (url.host ?? url.absoluteString) + (url.path == "/" ? "" : url.path)
        case .text(let text): return String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        case .image: return Loc.t("Picture", "图片")
        }
    }

    /// The link or text itself, for a QR code.
    var string: String? {
        switch content {
        case .link(let url): return url.absoluteString
        case .text(let text): return text
        case .file, .image: return nil
        }
    }

    fileprivate func isSame(as other: Content) -> Bool {
        if case .file(let a) = content, case .file(let b) = other { return a.standardizedFileURL.path == b.standardizedFileURL.path }
        return content == other
    }
}

/// What is on the shelf, and what is being done with it.
final class ShelfStore: ObservableObject {
    static let shared = ShelfStore()

    enum Notice {
        /// With what can be undone, if anything.
        case done(String, undo: FileCommands.Output?)
        case failed(String)
    }

    @Published private(set) var items: [ShelfItem] = []
    /// The command under way.
    @Published private(set) var activity: String?
    /// How the last one went.
    @Published var notice: Notice?

    /// Holds what had no file of its own, once another app or a command needs one. The system clears it eventually;
    /// removing the files ourselves could take them from an app that is still reading them.
    private let folder: URL
    private let promises = OperationQueue()

    init(folder: URL = FileManager.default.temporaryDirectory.appendingPathComponent("Rondelle-Shelf-\(UUID().uuidString)")) {
        self.folder = folder
    }

    // MARK: - Adding and removing

    /// Adds files and web links. What is on the shelf already isn't added again.
    func add(urls: [URL]) {
        for url in urls {
            if url.isFileURL {
                // Finder may hand over file reference URLs (file:///.file/id=…); turn them into paths.
                let file = (url as NSURL).filePathURL ?? url
                if FileManager.default.fileExists(atPath: file.path) { add(.file(file)) }
            } else {
                add(.link(url))
            }
        }
    }

    /// Adds a text, or a link if that is all the text is.
    func add(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let link = Self.link(trimmed) { add(.link(link)) } else { add(.text(text)) }
    }

    private func add(_ content: ShelfItem.Content) {
        guard !items.contains(where: { $0.isSame(as: content) }) else { return }
        items.append(ShelfItem(content))
    }

    private static func link(_ text: String) -> URL? {
        guard text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil, let url = URL(string: text),
              ["http", "https"].contains(url.scheme?.lowercased()), url.host?.isEmpty == false else { return nil }
        return url
    }

    /// What a pasteboard can hold that the shelf takes.
    static var acceptedTypes: [NSPasteboard.PasteboardType] {
        [.fileURL, .URL, .string] + imageTypes.map { NSPasteboard.PasteboardType($0.identifier) }
            + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
    }

    /// Best first. TIFF is what macOS turns any picture into, so it says the least about what it was.
    private static let imageTypes: [UTType] = [.png, .jpeg, .heic, .gif, .webP, .tiff]

    /// Adds what was dropped or copied. False if there was nothing to add.
    @discardableResult
    func add(from pasteboard: NSPasteboard) -> Bool {
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !files.isEmpty {
            add(urls: files)
            return true
        }
        if receivePromises(from: pasteboard) { return true }

        var found = false
        for item in pasteboard.pasteboardItems ?? [] {
            let text = item.string(forType: .string) ?? ""
            let link = item.string(forType: .URL).flatMap(URL.init)
            // Pictures on web pages come with their address, and that isn't what was meant. Text copied from a
            // spreadsheet, on the other hand, comes with a picture of itself.
            if text.isEmpty || link != nil || Self.link(text) != nil, let image = Self.image(in: item) {
                add(image)
            } else if let link {
                add(.link(link))
            } else if !text.isEmpty {
                add(text: text)
            } else {
                continue
            }
            found = true
        }
        return found
    }

    private static func image(in item: NSPasteboardItem) -> ShelfItem.Content? {
        for type in imageTypes {
            guard let data = item.data(forType: NSPasteboard.PasteboardType(type.identifier)), !data.isEmpty else { continue }
            // Uncompressed TIFFs are huge, and few chat apps show them.
            if type == .tiff { return NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]).map { .image($0, .png) } }
            return .image(data, type)
        }
        return nil
    }

    /// Apps like Photos and Mail only write the file once they know where it should go.
    private func receivePromises(from pasteboard: NSPasteboard) -> Bool {
        let receivers = (pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? [])
            // Browsers offer links as files too; the link itself is better.
            .filter { !$0.fileTypes.contains("com.apple.web-internet-location") }
        guard !receivers.isEmpty else { return false }
        let target = folder.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        } catch {
            notice = .failed(error.localizedDescription)
            return true
        }
        for receiver in receivers {
            receiver.receivePromisedFiles(atDestination: target, options: [:], operationQueue: promises) { [weak self] url, error in
                DispatchQueue.main.async {
                    if let error { self?.notice = .failed(error.localizedDescription) } else { self?.add(urls: [url]) }
                }
            }
        }
        return true
    }

    /// Takes something off the shelf. The file itself stays where it is.
    func remove(_ item: ShelfItem) { items.removeAll { $0.id == item.id } }

    func clear() {
        items = []
        if activity == nil { notice = nil }
    }

    // MARK: - Files

    /// Looks for files that were moved or renamed since they were put here.
    func refresh() {
        for (i, item) in items.enumerated() {
            guard case .file(let url) = item.content, !FileManager.default.fileExists(atPath: url.path), let bookmark = item.bookmark else { continue }
            var isStale = false
            guard let found = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &isStale),
                  FileManager.default.fileExists(atPath: found.path) else { continue }
            items[i].content = .file(found)
        }
    }

    /// Where an item's file is, or will be once it is needed. nil for a link.
    private func location(of item: ShelfItem) -> URL? {
        let own = folder.appendingPathComponent(item.id.uuidString)
        switch item.content {
        case .file(let url): return url
        case .link: return nil
        case .text: return own.appendingPathComponent(Loc.t("Text", "文字") + ".txt")
        case .image(_, let type): return own.appendingPathComponent(Loc.t("Picture", "图片")).appendingPathExtension(for: type)
        }
    }

    /// The item's file, written now if it had none. nil for a link.
    func file(for item: ShelfItem) throws -> URL? {
        guard let url = location(of: item) else { return nil }
        let data: Data
        switch item.content {
        case .file:
            guard FileManager.default.fileExists(atPath: url.path) else { throw FileCommandError.missing(url.lastPathComponent) }
            return url
        case .link: return nil
        case .text(let text): data = Data(text.utf8)
        case .image(let image, _): data = image
        }
        if !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }
        return url
    }

    private func isOwn(_ file: URL) -> Bool { file.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/") }

    /// What another app gets when the item is dragged there or pasted.
    func pasteboardWriter(for item: ShelfItem) throws -> NSPasteboardWriting {
        let file = try file(for: item)
        if case .file(let url) = item.content { return url as NSURL }
        let writer = NSPasteboardItem()
        switch item.content {
        case .file: break
        case .link(let url):
            writer.setString(url.absoluteString, forType: .URL)
            writer.setString(url.absoluteString, forType: .string)
        case .text(let text):
            writer.setString(text, forType: .string)
        case .image(let data, let type):
            writer.setData(data, forType: NSPasteboard.PasteboardType(type.identifier))
        }
        if let file { writer.setString(file.absoluteString, forType: .fileURL) }
        return writer
    }

    func copy(_ items: [ShelfItem]) {
        refresh()
        do {
            let writers = try current(items).map(pasteboardWriter)
            let pasteboard = FileCommands.pasteboard()
            pasteboard.clearContents()
            pasteboard.writeObjects(writers)
        } catch {
            notice = .failed(error.localizedDescription)
        }
    }

    /// The items as they are now: their files may have been found somewhere else.
    private func current(_ items: [ShelfItem]) -> [ShelfItem] {
        items.compactMap { item in self.items.first { $0.id == item.id } }
    }

    // MARK: - Commands

    /// What can be done with these items. Links are left out: they have no file.
    func commands(for items: [ShelfItem]) -> [FileCommand] {
        let files = current(items).compactMap(location)
        // The path of a temporary file is of no use to anyone.
        return FileCommands.suggestions(for: files).filter { $0.id != "copy-path" || !files.contains(where: isOwn) }
    }

    /// Runs a command and puts what it makes on the shelf.
    func perform(_ command: FileCommand, on items: [ShelfItem]) {
        guard activity == nil else { return }
        refresh()
        let files: [URL]
        do {
            files = try current(items).compactMap(file)
        } catch {
            notice = .failed(error.localizedDescription)
            return
        }
        activity = command.title
        notice = nil
        // Results from items without a file of their own would be lost in the temporary folder.
        let isOwn = isOwn
        FileCommands.run(command, on: files, destination: { isOwn($0) ? FileCommands.downloads : $0.deletingLastPathComponent() }) { [weak self] result in
            guard let self else { return }
            self.activity = nil
            switch result {
            case .success(let output):
                self.add(urls: output.files)
                let made = output.files.count == 1 ? Loc.t("Made “\(output.files[0].lastPathComponent)”", "已生成“\(output.files[0].lastPathComponent)”")
                    : Loc.t("Made \(output.files.count) files", "已生成 \(output.files.count) 个文件")
                self.notice = .done(output.message ?? made, undo: output.canUndo ? output : nil)
            case .failure(let error):
                self.notice = .failed(error.localizedDescription)
            }
        }
    }

    /// Gives files new names; they stay on the shelf. Those without a file of their own are left out.
    func rename(_ items: [ShelfItem], pattern: String) {
        guard activity == nil else { return }
        do {
            let output = try FileCommands.rename(renamable(items), pattern: pattern)
            refresh()
            notice = .done(Loc.t("Renamed \(output.renames.count) item(s)", "已重命名 \(output.renames.count) 项"), undo: output)
        } catch {
            notice = .failed(error.localizedDescription)
        }
    }

    func renamable(_ items: [ShelfItem]) -> [URL] { current(items).compactMap(location).filter { !isOwn($0) } }

    /// Puts a QR code of a link or a text on the shelf, as a picture.
    func makeQRCode(for item: ShelfItem) {
        guard let string = item.string else { return }
        do {
            let target = folder.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: target) }
            add(.image(try Data(contentsOf: try FileCommands.qrCode(for: string, in: target)), .png))
            notice = nil
        } catch {
            notice = .failed(error.localizedDescription)
        }
    }

    /// Takes back the last command: its files go to the Trash and off the shelf.
    func undo() {
        guard case .done(_, let output?) = notice else { return }
        notice = nil
        do {
            try FileCommands.undo(output)
        } catch {
            notice = .failed(error.localizedDescription)
        }
        items.removeAll { item in
            guard case .file(let url) = item.content else { return false }
            return output.files.contains { $0.standardizedFileURL == url.standardizedFileURL } && !FileManager.default.fileExists(atPath: url.path)
        }
        // Renamed files have their old names again. Only now: a file in the Trash would still be found, and stay.
        refresh()
    }
}

/// How large the shelf is, and where it goes.
enum ShelfLayout {
    static let width: CGFloat = 300
    static let columns = 3
    static let cell = CGSize(width: 90, height: 92)
    static let spacing: CGFloat = 5
    static let padding: CGFloat = 10
    static let headerHeight: CGFloat = 38
    static let footerHeight: CGFloat = 36
    /// Beyond this, the items scroll.
    static let maxRows = 3
    /// How far the shelf stays from the pointer, so it doesn't cover what the pointer is on.
    static let gap: CGFloat = 24

    static func size(itemCount: Int) -> CGSize {
        let rows = CGFloat(min(max((itemCount + columns - 1) / columns, 1), maxRows))
        return CGSize(width: width, height: headerHeight + rows * cell.height + (rows - 1) * spacing + footerHeight)
    }

    /// The bottom left corner: just below `point`, or above it where there is no room, and all on the screen.
    static func origin(size: CGSize, near point: NSPoint, in visible: NSRect) -> NSPoint {
        let below = point.y - gap - size.height
        return clamped(NSPoint(x: point.x - size.width / 2, y: below >= visible.minY ? below : point.y + gap), size: size, in: visible)
    }

    static func clamped(_ origin: NSPoint, size: CGSize, in visible: NSRect) -> NSPoint {
        NSPoint(x: max(min(origin.x, visible.maxX - size.width), visible.minX), y: max(min(origin.y, visible.maxY - size.height), visible.minY))
    }
}

/// Floats above other windows without taking the focus from the app in front.
final class ShelfPanel: NSPanel {
    /// Quick Look asks the key window's responders who fills its panel.
    weak var preview: ShelfController?

    init() {
        super.init(contentRect: NSRect(origin: .zero, size: ShelfLayout.size(itemCount: 0)),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isFloatingPanel = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        // Closing Settings hides Rondelle, but not the shelf.
        canHide = false
        animationBehavior = .utilityWindow
        title = Loc.t("Shelf", "暂存架")
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { preview?.hide() }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { preview != nil }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = preview
        // Otherwise the shelf would cover it.
        panel.level = level
    }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.level = .normal
    }
}

/// The shelf's frosted background, which also takes drops anywhere on it.
final class ShelfBackground: NSVisualEffectView {
    var onDrop: ((NSPasteboard) -> Bool)?
    private static let radius: CGFloat = 13

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .popover
        // The shelf is hardly ever the key window, and shouldn't look switched off.
        state = .active
        let edge = 2 * Self.radius + 1
        let mask = NSImage(size: NSSize(width: edge, height: edge), flipped: false) {
            NSBezierPath(roundedRect: $0, xRadius: Self.radius, yRadius: Self.radius).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: Self.radius, left: Self.radius, bottom: Self.radius, right: Self.radius)
        mask.resizingMode = .stretch
        maskImage = mask
        registerForDraggedTypes(ShelfStore.acceptedTypes)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        // Not what is being dragged off the shelf itself.
        guard !(sender.draggingSource is ShelfDragView) else { return [] }
        return sender.draggingSourceOperationMask.contains(.copy) ? .copy : sender.draggingSourceOperationMask.intersection([.link, .generic])
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { draggingEntered(sender) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { onDrop?(sender.draggingPasteboard) ?? false }
}

/// Rondelle isn't the active app, so the first click has to count.
private final class ShelfHostingView: NSHostingView<ShelfView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Drags items off the shelf. SwiftUI's own dragging can't take several files at once.
final class ShelfDragView: NSView, NSDraggingSource {
    var items: [ShelfItem] = []
    weak var controller: ShelfController?
    var onDoubleClick: () -> Void = {}
    private var pressed: NSEvent?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { pressed = event }

    override func mouseUp(with event: NSEvent) {
        pressed = nil
        if event.clickCount == 2 { onDoubleClick() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed, hypot(event.locationInWindow.x - pressed.locationInWindow.x, event.locationInWindow.y - pressed.locationInWindow.y) > 3 else { return }
        self.pressed = nil
        let dragged = controller?.draggingItems(for: items) ?? []
        guard !dragged.isEmpty else { return }
        let point = convert(pressed.locationInWindow, from: nil)
        for item in dragged { item.draggingFrame.origin = NSPoint(x: point.x - item.draggingFrame.width / 2, y: point.y - item.draggingFrame.height / 2) }
        beginDraggingSession(with: dragged, event: pressed, source: self).draggingFormation = .pile
    }

    override func rightMouseDown(with event: NSEvent) { controller?.showMenu(for: items, with: event, in: self) }

    /// As in Finder, the place it is dropped decides between copying and moving. The Trash is not offered.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .move, .link] : .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        // Finder may still be moving the files.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak controller] in controller?.store.refresh() }
    }
}

/// Shows and hides the shelf, and does what is chosen there.
final class ShelfController: NSObject, QLPreviewPanelDataSource {
    static let shared = ShelfController()

    let store: ShelfStore
    private var panel: ShelfPanel?
    private var watcher: AnyCancellable?
    private var previewed: [URL] = []

    init(store: ShelfStore = .shared) {
        self.store = store
        super.init()
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    /// Shows the shelf near `point` (screen coordinates), or near the pointer.
    func show(at point: NSPoint? = nil) {
        store.refresh()
        let panel = panel ?? makePanel()
        self.panel = panel
        // Already open: only move it when told where.
        if !panel.isVisible || point != nil {
            let point = point ?? NSEvent.mouseLocation
            let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
            let size = ShelfLayout.size(itemCount: store.items.count)
            let origin = ShelfLayout.origin(size: size, near: point, in: screen?.visibleFrame ?? .zero)
            panel.setFrame(NSRect(origin: origin, size: size), display: false)
        }
        panel.orderFrontRegardless()
    }

    /// The items stay on the shelf.
    func hide() { panel?.orderOut(nil) }

    func toggle() { if isVisible { hide() } else { show() } }

    private func makePanel() -> ShelfPanel {
        let panel = ShelfPanel()
        panel.preview = self
        let background = ShelfBackground(frame: panel.contentLayoutRect)
        background.onDrop = { [weak self] in self?.store.add(from: $0) ?? false }
        let content = ShelfHostingView(rootView: ShelfView(store: store, controller: self))
        content.sizingOptions = []
        content.frame = background.bounds
        content.autoresizingMask = [.width, .height]
        background.addSubview(content)
        panel.contentView = background
        watcher = store.$items.map(\.count).removeDuplicates().sink { [weak panel] count in
            guard let panel else { return }
            // Grows downward, so what is under the pointer stays there.
            let size = ShelfLayout.size(itemCount: count)
            let origin = NSPoint(x: panel.frame.minX, y: panel.frame.maxY - size.height)
            let visible = panel.screen?.visibleFrame
            panel.setFrame(NSRect(origin: visible.map { ShelfLayout.clamped(origin, size: size, in: $0) } ?? origin, size: size), display: true)
            panel.invalidateShadow()
        }
        return panel
    }

    // MARK: - Dragging

    fileprivate func draggingItems(for items: [ShelfItem]) -> [NSDraggingItem] {
        store.refresh()
        let ids = Set(items.map(\.id))
        do {
            return try store.items.filter { ids.contains($0.id) }.map { item in
                let dragged = NSDraggingItem(pasteboardWriter: try store.pasteboardWriter(for: item))
                dragged.setDraggingFrame(NSRect(x: 0, y: 0, width: 48, height: 48), contents: Self.icon(for: item))
                return dragged
            }
        } catch {
            store.notice = .failed(error.localizedDescription)
            return []
        }
    }

    fileprivate static func icon(for item: ShelfItem) -> NSImage? {
        switch item.content {
        case .file(let url): return NSWorkspace.shared.icon(forFile: url.path)
        case .link: return NSWorkspace.shared.icon(for: UTType("com.apple.web-internet-location") ?? .url)
        case .text: return NSWorkspace.shared.icon(for: .plainText)
        case .image(let data, _):
            guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
            // Fit into the square it is shown in.
            let scale = 48 / max(image.size.width, image.size.height)
            let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            return NSImage(size: NSSize(width: 48, height: 48), flipped: false) { bounds in
                image.draw(in: NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height))
                return true
            }
        }
    }

    // MARK: - Menus

    fileprivate func showMenu(for items: [ShelfItem], with event: NSEvent, in view: NSView) {
        guard !items.isEmpty else { return }
        NSMenu.popUpContextMenu(menu(for: items), with: event, for: view)
    }

    /// For everything on the shelf, at the pointer.
    fileprivate func showActions() { menu(for: store.items).popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) }

    func menu(for items: [ShelfItem]) -> NSMenu {
        let store = store
        let menu = NSMenu()
        menu.autoenablesItems = false
        let single = items.count == 1 ? items.first : nil

        if let single {
            if case .link(let url) = single.content {
                menu.addItem(ClosureMenuItem(Loc.t("Open", "打开")) { NSWorkspace.shared.open(url) })
            } else {
                menu.addItem(ClosureMenuItem(Loc.t("Quick Look", "快速查看")) { [weak self] in self?.preview(single) })
            }
            if case .file(let url) = single.content {
                menu.addItem(ClosureMenuItem(Loc.t("Open", "打开")) { NSWorkspace.shared.open(url) })
            }
        }
        let files = items.compactMap { item -> URL? in
            if case .file(let url) = item.content { return url }
            return nil
        }
        if !files.isEmpty {
            menu.addItem(ClosureMenuItem(Loc.t("Show in Finder", "在访达中显示")) { NSWorkspace.shared.activateFileViewerSelecting(files) })
        }
        if !items.isEmpty { menu.addItem(ClosureMenuItem(Loc.t("Copy", "复制")) { store.copy(items) }) }

        let commands = store.commands(for: items)
        if !commands.isEmpty {
            menu.addItem(.separator())
            let isBusy = store.activity != nil
            for command in commands {
                let entry = ClosureMenuItem(command.title) { store.perform(command, on: items) }
                entry.image = NSImage(systemSymbolName: command.symbol, accessibilityDescription: nil)
                entry.isEnabled = !isBusy
                menu.addItem(entry)
            }
        }
        if !store.renamable(items).isEmpty {
            let entry = ClosureMenuItem(Loc.t("Rename…", "重命名…")) { RenamePanel.ask(for: store.renamable(items)) { store.rename(items, pattern: $0) } }
            entry.image = NSImage(systemSymbolName: "character.cursor.ibeam", accessibilityDescription: nil)
            entry.isEnabled = store.activity == nil
            menu.addItem(entry)
        }
        if let single, single.string != nil {
            let entry = ClosureMenuItem(Loc.t("Make a QR Code", "生成二维码")) { store.makeQRCode(for: single) }
            entry.image = NSImage(systemSymbolName: "qrcode", accessibilityDescription: nil)
            menu.addItem(entry)
        }

        if !items.isEmpty { menu.addItem(.separator()) }
        if let single {
            menu.addItem(ClosureMenuItem(Loc.t("Remove from Shelf", "从暂存架移除")) { store.remove(single) })
        }
        let clear = ClosureMenuItem(Loc.t("Clear Shelf", "清空暂存架")) { store.clear() }
        clear.isEnabled = !store.items.isEmpty
        menu.addItem(clear)
        return menu
    }

    // MARK: - Quick Look

    /// Previews an item; the arrow keys lead to the others.
    fileprivate func preview(_ item: ShelfItem) {
        store.refresh()
        if case .link(let url) = item.content {
            NSWorkspace.shared.open(url)
            return
        }
        guard let current = store.items.first(where: { $0.id == item.id }) else { return }
        let file: URL
        do {
            guard let found = try store.file(for: current) else { return }
            file = found
        } catch {
            store.notice = .failed(error.localizedDescription)
            return
        }
        previewed = store.items.compactMap { try? store.file(for: $0) }
        guard let quickLook = QLPreviewPanel.shared() else { return }
        // Quick Look needs the keyboard, and only the active app has it.
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKey()
        quickLook.makeKeyAndOrderFront(nil)
        quickLook.updateController()
        guard quickLook.dataSource === self else { return }
        quickLook.reloadData()
        quickLook.currentPreviewItemIndex = previewed.firstIndex(of: file) ?? 0
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewed.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        previewed.indices.contains(index) ? previewed[index] as NSURL : nil
    }
}

// MARK: - Drawing

struct ShelfView: View {
    @ObservedObject var store: ShelfStore
    let controller: ShelfController

    var body: some View {
        VStack(spacing: 0) {
            header.frame(height: ShelfLayout.headerHeight)
            if store.items.isEmpty {
                Text(Loc.t("Drop files, links, text or pictures here", "把文件、链接、文字或图片拖到这里"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.primary.opacity(0.2), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                    .padding(.horizontal, ShelfLayout.padding)
            } else {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(ShelfLayout.cell.width), spacing: ShelfLayout.spacing), count: ShelfLayout.columns),
                              alignment: .leading, spacing: ShelfLayout.spacing) {
                        ForEach(store.items) { ShelfCell(item: $0, store: store, controller: controller) }
                    }
                    .padding(.horizontal, ShelfLayout.padding)
                }
            }
            footer
                .font(.system(size: 11))
                .padding(.horizontal, ShelfLayout.padding + 2)
                .frame(height: ShelfLayout.footerHeight)
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            ShelfButton(symbol: "xmark", label: Loc.t("Close", "关闭")) { controller.hide() }
            if !store.items.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "square.stack.3d.up.fill")
                    Text(store.items.count == 1 ? Loc.t("1 item", "1 项") : Loc.t("All \(store.items.count) items", "全部 \(store.items.count) 项"))
                }
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(Capsule().fill(Color.primary.opacity(0.1)))
                .overlay(ShelfDragSource(items: store.items, controller: controller))
                .help(Loc.t("Drag to take everything at once", "拖动即可一次取走全部"))
            }
            Spacer(minLength: 0)
            ShelfButton(symbol: "ellipsis", label: Loc.t("Actions", "操作")) { controller.showActions() }
        }
        .padding(.horizontal, ShelfLayout.padding)
        .background(WindowHandle())
    }

    @ViewBuilder private var footer: some View {
        if let activity = store.activity {
            HStack(spacing: 7) {
                ProgressView().controlSize(.small)
                Text(activity + "…").lineLimit(1)
                Spacer(minLength: 0)
            }
        } else {
            switch store.notice {
            case .done(let text, let output):
                HStack(spacing: 6) {
                    Text(text).lineLimit(2)
                    Spacer(minLength: 0)
                    if output != nil {
                        Button(Loc.t("Undo", "撤销")) { store.undo() }.controlSize(.small)
                    }
                    ShelfButton(symbol: "xmark", label: Loc.t("Dismiss", "关闭提示"), size: 16) { store.notice = nil }
                }
            case .failed(let text):
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(text).lineLimit(2).minimumScaleFactor(0.85).help(text)
                    Spacer(minLength: 0)
                    ShelfButton(symbol: "xmark", label: Loc.t("Dismiss", "关闭提示"), size: 16) { store.notice = nil }
                }
            case nil:
                Text(store.items.isEmpty ? "" : Loc.t("Drag items to where you need them", "把项目拖到需要的地方"))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
    }
}

private struct ShelfButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 22
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.45, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
                .background(Circle().fill(Color.primary.opacity(0.1)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct ShelfCell: View {
    let item: ShelfItem
    let store: ShelfStore
    let controller: ShelfController
    @State private var isHovered = false
    @State private var thumbnail: NSImage?
    @Environment(\.displayScale) private var scale

    private static let pictureSize = CGSize(width: 74, height: 52)

    var body: some View {
        VStack(spacing: 4) {
            picture.frame(width: Self.pictureSize.width, height: Self.pictureSize.height)
            Text(item.name)
                .font(.system(size: 11))
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .frame(height: 28, alignment: .top)
        }
        .padding(4)
        .frame(width: ShelfLayout.cell.width, height: ShelfLayout.cell.height)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(isHovered ? 0.1 : 0)))
        .overlay(ShelfDragSource(items: [item], controller: controller) { controller.preview(item) })
        .overlay(alignment: .topTrailing) {
            if isHovered {
                Button { store.remove(item) } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .gray)
                }
                .buttonStyle(.plain)
                .padding(3)
                .help(Loc.t("Remove from Shelf", "从暂存架移除"))
            }
        }
        .onHover { isHovered = $0 }
        .help(item.name)
        .task(id: item.content.previewKey) { await loadThumbnail() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.name)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { controller.preview(item) }
        .accessibilityAction(named: Loc.t("Remove from Shelf", "从暂存架移除")) { store.remove(item) }
    }

    @ViewBuilder private var picture: some View {
        switch item.content {
        case .text(let text):
            Text(text.prefix(200))
                .font(.system(size: 7))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(5)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .textBackgroundColor)))
        case .link:
            Image(systemName: "link").font(.system(size: 26)).foregroundStyle(Color.accentColor)
        case .image where thumbnail == nil:
            Image(systemName: "photo").font(.system(size: 26)).foregroundStyle(.secondary)
        case .file, .image:
            if let image = thumbnail ?? ShelfController.icon(for: item) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).shadow(color: .black.opacity(0.2), radius: 2, y: 1)
            }
        }
    }

    /// The icon shows until this is done, and stays if there is no preview.
    private func loadThumbnail() async {
        if case .image(let data, _) = item.content {
            // Small, so redrawing the shelf never has to decode the whole picture again.
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceThumbnailMaxPixelSize: Self.pictureSize.width * scale]
            thumbnail = CGImageSourceCreateWithData(data as CFData, nil)
                .flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary) }.map { NSImage(cgImage: $0, size: .zero) }
        }
        guard case .file(let url) = item.content else { return }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: Self.pictureSize, scale: scale, representationTypes: .thumbnail)
        thumbnail = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
    }
}

private extension ShelfItem.Content {
    /// Changes when another thumbnail is needed.
    var previewKey: URL? {
        if case .file(let url) = self { return url }
        return nil
    }
}

private struct ShelfDragSource: NSViewRepresentable {
    let items: [ShelfItem]
    let controller: ShelfController
    var onDoubleClick: () -> Void = {}

    func makeNSView(context: Context) -> ShelfDragView { ShelfDragView() }

    func updateNSView(_ view: ShelfDragView, context: Context) {
        view.items = items
        view.controller = controller
        view.onDoubleClick = onDoubleClick
    }
}

/// Moves the shelf when dragged.
private struct WindowHandle: NSViewRepresentable {
    final class HandleView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }

    func makeNSView(context: Context) -> HandleView { HandleView() }
    func updateNSView(_ view: HandleView, context: Context) {}
}
