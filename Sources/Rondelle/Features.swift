import AppKit

/// Connects the ring to everything it can start, and turns the optional features on and off with the settings.
final class Features {
    private let ring: RingController
    private let settings = Settings.shared
    private let dock = DockPreviews()
    private let gestures = TitleBarGestures()
    private let corners = HotCorners()
    private let longPress = LongPressTrigger()
    private let doubleTap = ModifierTapTrigger()
    private let trackpad = TrackpadTapTrigger()
    private let controller = ControllerInput()
    private var usesController = false
    let sync = SettingsSync()
    var onSettingsReplaced: () -> Void = {}

    /// Asked before anything done with the mouse opens the ring.
    var mouseMayOpen: () -> Bool = { true }

    /// Whether a button that opened the ring is still held.
    var isTriggerHeld: Bool { longPress.isDown }

    /// What can be done with the files being dragged, worked out once for each drag.
    private var fileActions: (drag: Int, items: [AppItem])?

    init(ring: RingController) {
        self.ring = ring
        connectRing()
        connectActions()
        connectTriggers()
        dock.isAllowed = { [weak ring] in ring?.isVisible != true }
        gestures.isAllowed = { [weak ring] in ring?.isVisible != true }
        sync.mayApply = SettingsFiles.confirmScripts
        sync.onChange = { [weak self] in self?.settingsWereReplaced() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { AppProvider.noteUse(of: app) }
        }
        AppSearch.refreshInstalledApps()
    }

    /// To be called whenever a setting changed, or a permission.
    func apply() {
        if settings.dockPreviews { dock.start() } else { dock.stop() }
        gestures.gap = settings.snapGap
        if settings.titleBarGestures { _ = gestures.start() } else { gestures.stop() }
        applyTriggers()
        applySwitcher()
    }

    private func applyTriggers() {
        corners.corners = Set(settings.hotCorners.compactMap(HotCorners.Corner.init))
        if corners.corners.isEmpty { corners.stop() } else { corners.start() }
        longPress.delay = settings.longPress
        if settings.longPress > 0 { _ = longPress.start() } else { longPress.stop() }
        if let key = settings.doubleTapKey.flatMap(ModifierKey.init) { _ = doubleTap.start(key: key) } else { doubleTap.stop() }
        if settings.trackpadTap > 0 { _ = trackpad.start(fingers: settings.trackpadTap) } else { trackpad.stop() }
        if usesController != settings.usesController {
            usesController = settings.usesController
            if usesController { controller.start() } else { controller.stop() }
        }
        // Rings with shortcuts of their own.
        HotKeyCenter.shared.unregister { $0.hasPrefix("ring-") }
        for definition in RingStore.shared.rings {
            guard let combo = definition.hotKey else { continue }
            HotKeyCenter.shared.register(combo, as: "ring-" + definition.id.uuidString, onPress: { [weak ring] time in
                ring?.shortcutPressed(at: time, page: .ring(definition.id))
            }, onRelease: { [weak ring] time in ring?.shortcutReleased(at: time) })
        }
    }

    private func applySwitcher() {
        SwitcherController.shared.style = SwitcherStyle(rawValue: settings.switcherStyle) ?? .previews
        SwitcherKeys.shared.replacesCommandTab = settings.switcherReplacesCommandTab
        if settings.switcherEnabled {
            SwitcherController.shared.start()
            _ = SwitcherKeys.shared.start()
        } else {
            SwitcherKeys.shared.stop()
        }
        // The user may have allowed it since.
        BrowserTabs.forgetRefusals()
        if let edge = settings.sidebarEdge.flatMap(WindowSidebar.Edge.init) { WindowSidebar.shared.start(edge: edge) } else { WindowSidebar.shared.stop() }
        if !settings.switcherEnabled, settings.sidebarEdge == nil { SwitcherStore.shared.stopTracking() }
    }

    private func connectTriggers() {
        let mayOpen = { [weak self] in self.map { !$0.ring.isVisible && NSApp.modalWindow == nil && !SwitcherController.shared.isVisible && $0.mouseMayOpen() } ?? false }
        corners.isAllowed = mayOpen
        corners.onHit = { [weak ring] _ in ring?.show() }
        longPress.isAllowed = mayOpen
        longPress.onPress = { [weak ring] time in ring?.shortcutPressed(at: time, isMouse: true) }
        longPress.onRelease = { [weak ring] time in ring?.shortcutReleased(at: time) }
        trackpad.isAllowed = mayOpen
        trackpad.onTap = { [weak ring] in ring?.show() }
        doubleTap.isAllowed = { NSApp.modalWindow == nil && !SwitcherController.shared.isVisible }
        SwitcherKeys.shared.onConsume = { [weak self] in self?.doubleTap.interrupt() }
        doubleTap.onDoubleTap = { [weak ring] in
            guard let ring else { return }
            if ring.isVisible { ring.hide(reason: "tapped again", immediately: true) } else { ring.show() }
        }
        controller.isAllowed = mayOpen
        controller.onOpen = { [weak ring] in ring?.show() }
        controller.onMove = { [weak ring] in ring?.aim($0) }
        controller.onConfirm = { [weak ring] in ring?.confirm() }
        controller.onBack = { [weak ring] in ring?.stepBack() }
        controller.onPage = { [weak ring] in ring?.turnPage(forward: $0 > 0) }
        SwitcherController.shared.previewsAllowed = { Settings.shared.showPreviews && WindowPreviews.isAllowed }
        BrowserTabs.isEnabled = { Settings.shared.browserTabs }
    }

    /// After an import or a sync.
    func settingsWereReplaced() {
        RingStore.shared.reload()
        WindowLayoutStore.shared.reload()
        NotificationCenter.default.post(name: Settings.ringAppsChanged, object: nil)
        NotificationCenter.default.post(name: Settings.excludedAppsChanged, object: nil)
        onSettingsReplaced()
    }

    // MARK: - The ring

    private func connectRing() {
        ring.rings = { RingStore.shared.rings }
        ring.ringForFrontApp = { RingStore.shared.ring(forApp: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)?.id }
        ring.appearance = { Settings.shared.appearance }
        ring.opensInCenter = { Settings.shared.opensInCenter }
        ring.staysOpen = { Settings.shared.staysOpen || NSEvent.modifierFlags.contains(.shift) }
        ring.previewsEnabled = { Settings.shared.showPreviews && WindowPreviews.isAllowed }
        ring.search = { AppSearch.find($0, in: $1) }
        ring.onShow = { AppSearch.refreshInstalledApps() }
        ring.putOnShelf = { content in
            ShelfStore.shared.add(urls: content.files + content.links)
            if content.files.isEmpty, content.links.isEmpty, let text = content.text { ShelfStore.shared.add(text: text) }
            ShelfController.shared.show()
        }
        ring.fileActions = { [weak self] in self?.actionsForDraggedFiles() ?? [] }
        ring.runSlot = { slot, content, app in
            let context = ActionRunner.Context(files: content.files, text: content.plainText, targetApp: app)
            ActionRunner.shared.run(slot.action, context: context) { result in
                if case .failure(let error) = result { Toast.shared.show(error) }
            }
        }
        ring.give = { [weak self] content, item in self?.give(content, to: item) }
    }

    private func actionsForDraggedFiles() -> [AppItem] {
        let pasteboard = NSPasteboard(name: .drag)
        if let fileActions, fileActions.drag == pasteboard.changeCount { return fileActions.items }
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let slots = files.isEmpty ? [] : FileCommands.suggestions(for: files).map { Slot(name: $0.title, action: .files(command: $0.id)) }
        let items = AppProvider.items(for: slots, running: [])
        fileActions = (pasteboard.changeCount, items)
        return items
    }

    /// Links open in the app; text is typed into it.
    private func give(_ content: DroppedContent, to item: AppItem) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        if !content.links.isEmpty {
            NSWorkspace.shared.open(content.links, withApplicationAt: item.url, configuration: configuration) { _, error in
                if let error { DispatchQueue.main.async { Toast.shared.show(error) } }
            }
        } else if let text = content.text {
            NSWorkspace.shared.openApplication(at: item.url, configuration: configuration) { app, error in
                DispatchQueue.main.async {
                    if let error { return Toast.shared.show(error) }
                    ActionRunner.shared.insert(text, into: app) { if case .failure(let error) = $0 { Toast.shared.show(error) } }
                }
            }
        }
    }

    // MARK: - Actions

    private static let snapQueue = DispatchQueue(label: "rondelle.snap", qos: .userInteractive)

    private func connectActions() {
        SlotNames.layout = { WindowLayoutStore.shared.layout($0)?.name }
        SlotNames.fileCommand = { id in FileCommands.command(id).map { ($0.title, $0.symbol) } }
        let runner = ActionRunner.shared
        runner.openRing = { [weak ring] id in ring?.show(page: .ring(id)) }
        runner.snap = { position in
            guard AppWindows.canJump else { return AppWindows.requestPermission() }
            let front = NSWorkspace.shared.frontmostApplication, frames = WindowSnap.visibleFrames(), gap = Settings.shared.snapGap
            // An app that is busy takes its time to answer.
            Self.snapQueue.async {
                let worked = WindowSnap.focusedWindow(of: front).map { WindowSnap.apply(position, to: $0, visibleFrames: frames, gap: gap) } ?? false
                if !worked { DispatchQueue.main.async { NSSound.beep() } }
            }
        }
        runner.restoreLayout = { id in
            guard AppWindows.canJump else { return AppWindows.requestPermission() }
            guard let layout = WindowLayoutStore.shared.layout(id) else {
                return Toast.shared.show(Loc.t("That layout has been deleted.", "这个布局已被删除。"), isError: true)
            }
            WindowLayouts.restore(layout) { missing in
                guard !missing.isEmpty else { return }
                Toast.shared.show(Loc.t("\(missing.count) window(s) couldn't be placed; they may be closed or on another desktop.",
                                        "有 \(missing.count) 个窗口没能放好，可能已关闭或在其他桌面。"), isError: true)
            }
        }
        runner.runFileCommand = Self.run
        runner.showShelf = { ShelfController.shared.show() }
        runner.showSwitcher = { SwitcherController.shared.show(stayOpen: true) }
        runner.showEmoji = {
            let app = NSWorkspace.shared.frontmostApplication
            EmojiPicker.shared.show { emoji in
                ActionRunner.shared.insert(emoji, into: app) { if case .failure(let error) = $0 { Toast.shared.show(error) } }
            }
        }
        runner.showMedia = { MediaController.shared.show() }
    }

    private static func run(_ id: String, on files: [URL], done: @escaping (Result<Void, Error>) -> Void) {
        func fail(_ message: String) { done(.failure(ActionError(message: message))) }
        guard let command = FileCommands.command(id) else { return fail(Loc.t("This file tool no longer exists.", "这个文件工具已不存在。")) }
        guard !files.isEmpty else {
            return fail(Loc.t("Drop files on “\(command.title)” to use it.", "把文件拖到“\(command.title)”上使用。"))
        }
        guard command.accepts(files) else {
            return fail(Loc.t("“\(command.title)” doesn't work with these files.", "“\(command.title)”不支持这些文件。"))
        }
        FileCommands.run(command, on: files) { result in
            switch result {
            case .failure(let error): done(.failure(error))
            case .success(let output):
                done(.success(()))
                var buttons: [Toast.Button] = []
                if !output.files.isEmpty {
                    buttons.append(.init(title: Loc.t("Show", "显示")) { NSWorkspace.shared.activateFileViewerSelecting(output.files) })
                }
                if output.canUndo {
                    buttons.append(.init(title: Loc.t("Undo", "撤销")) { do { try FileCommands.undo(output) } catch { Toast.shared.show(error) } })
                }
                Toast.shared.show(output.message ?? Loc.t("\(command.title): done", "\(command.title)：完成"), buttons: buttons)
            }
        }
    }
}
