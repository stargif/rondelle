import AppKit
import SwiftUI

/// Full-screen transparent panel that shows the ring without taking focus away from the current app.
final class RingPanel: NSPanel {
    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isFloatingPanel = true
        // Set after isFloatingPanel, which would otherwise reset the level to .floating.
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
        isMovable = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Hosts the SwiftUI ring. Takes the first click immediately (Rondelle is not the active app)
/// and turns right-clicks and control-clicks into the icon menu.
final class RingHostingView<Content: View>: NSHostingView<Content> {
    var onContextClick: ((NSEvent) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func rightMouseDown(with event: NSEvent) {
        onContextClick?(event)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            onContextClick?(event)
        } else {
            super.mouseDown(with: event)
        }
    }
}

final class RingController: NSObject, NSWindowDelegate {
    let model = RingModel()
    var onOpenSettings: (() -> Void)?
    private(set) var isVisible = false

    /// Whether the shortcut's modifier keys are still down.
    var shortcutIsHeld: () -> Bool = { true }

    // Replaceable so the tests can drive the ring without a real mouse, clock or apps.
    var pointerLocation: () -> NSPoint = { NSEvent.mouseLocation }
    var movePointer: (NSPoint) -> Void = RingController.warpPointer
    var mouseIsDown: () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var loadApps: () -> [AppItem] = AppProvider.load
    var openApp: (AppItem) -> Void = RingController.openInWorkspace
    var loadWindows: (AppItem, @escaping (AppWindows.Update) -> Void) -> AppWindows.Lookup = { item, report in
        AppWindows.load(pids: AppProvider.runningApplications(for: item).map(\.processIdentifier), report: report)
    }
    var jump: (WindowEntry) -> Void = AppWindows.jump
    var requestPermission: () -> Void = AppWindows.requestPermission
    var tap: () -> Void = { Haptics.tap() }

    private let panel = RingPanel()
    private let hostingView: RingHostingView<RingView>
    private var screen: NSScreen?
    private var screenFrame: NSRect = .zero
    /// Where the ring was asked to appear (screen coordinates), kept so the ring can be re-laid out in place.
    private var anchor: NSPoint = .zero
    private var hoverTimer: Timer?
    private var keyMonitor: Any?
    private var outsideClickMonitor: Any?
    private var pendingOrderOut: DispatchWorkItem?
    private var isShowingMenu = false
    /// True when the ring was opened mid-drag (e.g. shaking while dragging a file).
    private var openedDuringDrag = false
    /// A file drop on the ring is being handled (its URLs are still loading).
    private var dropInFlight = false
    /// Closes the ring if a drag ends without a drop on it; cancelled whenever the ring opens or closes.
    private var dragEndWork: DispatchWorkItem?
    /// Set while the shortcut that opened the ring is still held down.
    private var flick: FlickTracker?
    /// When the pointer reached the hovered app, and where it was at the last change of hover.
    private var hoverStartedAt: TimeInterval = 0
    private var hoverPointer: NSPoint = .zero
    /// The pointer is between an app and its window list: the closest it has come to the list, when, and how
    /// far away it started.
    private var approach: (closest: CGFloat, at: TimeInterval, start: CGFloat)?
    /// The pending window lookup for the hovered app, and its answer until the list is shown.
    private var windowLookup: AppWindows.Lookup?
    private var pendingCard: (entries: [WindowEntry], canJump: Bool)?

    override init() {
        hostingView = RingHostingView(rootView: RingView(model: model))
        super.init()
        panel.delegate = self
        panel.contentView = hostingView
        hostingView.onContextClick = { [weak self] event in self?.showContextMenu(for: event) }
        model.onTap = { [weak self] in self?.handleTap() }
        model.onDropBegan = { [weak self] in self?.dropInFlight = true }
        model.onDropFiles = { [weak self] item, urls in self?.openFiles(urls, with: item) }
        // Displays added, removed or rearranged: the stored frame is stale, so just close.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.hide(reason: "screens changed", immediately: true)
        }
    }

    // MARK: - Shortcut

    func shortcutPressed(at time: TimeInterval) {
        if isVisible {
            // The shortcut closes instantly so the next keystrokes go straight back to the user's app.
            hide(reason: "shortcut", immediately: true)
            return
        }
        let pointer = pointerLocation()
        show(at: pointer)
        // With a file in hand, letting go of the mouse is what matters, not the shortcut.
        guard isVisible, !openedDuringDrag else { return }

        // Near a screen edge the ring is pushed inward. Bring the pointer to its middle, so every app
        // is again reachable by flicking in its direction.
        let center = NSPoint(x: screenFrame.minX + model.center.x, y: screenFrame.maxY - model.center.y)
        if hypot(center.x - pointer.x, center.y - pointer.y) > 1 { movePointer(center) }
        flick = FlickTracker(start: center, startedAt: time)
    }

    func shortcutReleased(at time: TimeInterval) {
        guard isVisible, var flick else { return }
        self.flick = nil
        model.isFlicking = false

        let pointer = pointerLocation()
        flick.update(pointer: pointer)
        let outcome = flick.outcome(selection: model.layout.index(toward: ringPoint(pointer)), at: time)
        debugLog("shortcut released after \(String(format: "%.2f", time - flick.startedAt))s: \(outcome)")
        switch outcome {
        case .keepOpen:
            break
        case .open(let index):
            if index < model.items.count {
                tap()
                launch(model.items[index], fromKeyboard: true)
            }
        case .cancel:
            hide(reason: "flick cancelled", immediately: true)
        }
    }

    /// Converts a screen point to ring coordinates (relative to the ring's center, y downward).
    private func ringPoint(_ p: NSPoint) -> CGPoint {
        let point = panelPoint(p)
        return CGPoint(x: point.x - model.center.x, y: point.y - model.center.y)
    }

    /// Converts a screen point to the panel's coordinates (top-left origin).
    private func panelPoint(_ p: NSPoint) -> CGPoint {
        CGPoint(x: p.x - screenFrame.minX, y: screenFrame.maxY - p.y)
    }

    private static func warpPointer(to point: NSPoint) {
        // Core Graphics measures from the top left of the primary display, AppKit from its bottom left.
        guard let primary = NSScreen.screens.first else { return }
        CGWarpMouseCursorPosition(CGPoint(x: point.x, y: primary.frame.maxY - point.y))
        // Without this, macOS ignores the mouse for a quarter of a second after a warp.
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    // MARK: - Showing and hiding

    /// Shows the ring around `point` (screen coordinates, bottom-left origin), or around the pointer.
    func show(at requestedPoint: NSPoint? = nil, hint: String = "") {
        let point = requestedPoint ?? pointerLocation()
        // While an Open panel or alert is up, the ring could not take clicks.
        guard NSApp.modalWindow == nil else { return }
        pendingOrderOut?.cancel()
        pendingOrderOut = nil
        dragEndWork?.cancel()
        dragEndWork = nil
        dropInFlight = false
        flick = nil

        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) })
            ?? NSScreen.main ?? NSScreen.screens.first
        else { return }
        self.screen = screen
        screenFrame = screen.frame
        anchor = point

        let items = loadApps()
        model.appeared = false
        setHover(nil)
        model.isDropTargeting = false
        model.isFlicking = false
        model.hint = items.isEmpty
            ? Loc.t("No apps yet. Click the menu bar icon → Settings… to add some.", "还没有应用。点菜单栏图标 → 设置…，添加一些吧。")
            : hint
        apply(items)

        panel.ignoresMouseEvents = false
        panel.setFrame(screenFrame, display: false)
        panel.orderFrontRegardless()
        panel.makeKey()
        isVisible = true
        openedDuringDrag = mouseIsDown()
        startMonitors()
        tap()
        debugLog("show: \(items.count) apps, key=\(panel.isKeyWindow), duringDrag=\(openedDuringDrag)")

        DispatchQueue.main.async { [weak self] in
            guard let self, self.isVisible else { return }
            self.model.appeared = true
        }
    }

    /// Closes the ring. Mouse-driven closes fade out; keyboard-driven ones (`immediately`) vanish at once,
    /// because the panel holds keyboard focus until it is ordered out.
    func hide(reason: String = "", immediately: Bool = false) {
        guard isVisible else { return }
        debugLog("hide: \(reason)")
        isVisible = false
        openedDuringDrag = false
        dragEndWork?.cancel()
        dragEndWork = nil
        flick = nil
        stopMonitors()
        model.appeared = false
        setHover(nil)
        model.isDropTargeting = false
        model.isFlicking = false
        // Let clicks fall through to whatever is underneath while the ring fades.
        panel.ignoresMouseEvents = true

        pendingOrderOut?.cancel()
        if immediately {
            pendingOrderOut = nil
            panel.orderOut(nil)
            return
        }
        let work = DispatchWorkItem { [weak self] in self?.panel.orderOut(nil) }
        pendingOrderOut = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// Lays out `items` around the anchor, keeping the whole disc on the usable part of the screen.
    private func apply(_ items: [AppItem]) {
        let layout = RingLayout(count: items.count)
        let visible = screen?.visibleFrame ?? screenFrame
        let margin = layout.discDiameter / 2 + 8
        var center = anchor
        center.x = visible.width > margin * 2 ? min(max(center.x, visible.minX + margin), visible.maxX - margin) : visible.midX
        center.y = visible.height > margin * 2 ? min(max(center.y, visible.minY + margin), visible.maxY - margin) : visible.midY

        model.items = items
        model.layout = layout
        model.center = CGPoint(x: center.x - screenFrame.minX, y: screenFrame.maxY - center.y)
    }

    /// Re-reads the apps (after pinning, unpinning or quitting one) and animates the ring to its new shape.
    private func reloadInPlace() {
        guard isVisible else { return }
        let items = loadApps()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
            setHover(nil)
            apply(items)
        }
    }

    // MARK: - Opening apps and files

    private func handleTap() {
        guard isVisible else { return }
        let point = panelPoint(pointerLocation())
        if let card = model.card, card.contains(point) {
            if let row = card.row(at: point), row < model.windows.count {
                open(model.windows[row])
            } else if pendingCard?.canJump == false {
                askForPermission()
            }
        } else if let index = clickedIndex, index < model.items.count {
            launch(model.items[index])
        } else {
            hide(reason: "tap outside")
        }
    }

    private func launch(_ item: AppItem, fromKeyboard: Bool = false) {
        openApp(item)
        hide(reason: "launched \(item.name)", immediately: fromKeyboard)
    }

    private func open(_ window: WindowEntry) {
        // Close first, so the keyboard is free for the window that is about to come forward.
        guard window.menuItem != nil else { return askForPermission() }
        hide(reason: "chose window \(window.id + 1)", immediately: true)
        jump(window)
    }

    private func askForPermission() {
        hide(reason: "asked for permission", immediately: true)
        requestPermission()
    }

    /// The app a click lands on: what is under the pointer, which on the way to a window list is not
    /// necessarily the highlighted app. While flicking, the app being aimed at.
    private var clickedIndex: Int? {
        model.isFlicking ? model.hoveredIndex : model.layout.index(at: ringPoint(pointerLocation()))
    }

    private static func openInWorkspace(_ item: AppItem) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: item.url, configuration: configuration) { _, error in
            if let error {
                NSLog("Rondelle: could not open \(item.url.path): \(error.localizedDescription)")
            }
        }
    }

    /// Files dropped onto an icon open in that app.
    private func openFiles(_ urls: [URL], with item: AppItem?) {
        dropInFlight = false
        guard let item, !urls.isEmpty else {
            hide(reason: "drop outside the icons")
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open(urls, withApplicationAt: item.url, configuration: configuration) { _, error in
            if let error {
                NSLog("Rondelle: could not open \(urls.count) file(s) with \(item.url.path): \(error.localizedDescription)")
                DispatchQueue.main.async { NSSound.beep() }
            }
        }
        hide(reason: "opened \(urls.count) file(s) with \(item.name)")
    }

    // MARK: - Right-click menu

    private func showContextMenu(for event: NSEvent) {
        // The shortcut itself includes Control: a left click while holding it is a click, not a right-click.
        if flick != nil, event.type == .leftMouseDown {
            handleTap()
            return
        }
        // The window list has no menu of its own.
        guard model.card?.contains(panelPoint(pointerLocation())) != true else { return }
        guard isVisible, let index = clickedIndex, index < model.items.count else { return }
        let item = model.items[index]
        let running = AppProvider.runningApplication(for: item)
        let frontmostBefore = NSWorkspace.shared.frontmostApplication?.processIdentifier

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ClosureMenuItem(Loc.t("Open", "打开")) { [weak self] in self?.launch(item) })
        if let running {
            menu.addItem(ClosureMenuItem(Loc.t("Hide", "隐藏")) { [weak self] in
                running.hide()
                self?.hide(reason: "hid \(item.name)")
            })
            // Like the Dock, never offer to quit Finder.
            if running.bundleIdentifier != "com.apple.finder" {
                menu.addItem(ClosureMenuItem(Loc.t("Quit", "退出")) { [weak self] in
                    running.terminate()
                    // If the ring is still up after the app quits, refresh its running dots and icons.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self?.reloadInPlace() }
                })
            }
        }
        menu.addItem(ClosureMenuItem(Loc.t("Show in Finder", "在访达中显示")) { [weak self] in
            NSWorkspace.shared.activateFileViewerSelecting([item.url])
            self?.hide(reason: "show in Finder")
        })
        menu.addItem(.separator())
        if item.isPinned {
            menu.addItem(ClosureMenuItem(Loc.t("Remove from Ring", "从圆环中移除")) { [weak self] in
                AppProvider.unpin(id: item.id)
                self?.reloadInPlace()
            })
        } else {
            menu.addItem(ClosureMenuItem(Loc.t("Keep in Ring", "固定到圆环")) { [weak self] in
                AppProvider.pin([item.url])
                self?.reloadInPlace()
            })
        }
        menu.addItem(ClosureMenuItem(Loc.t("Customize Ring…", "自定义圆环…")) { [weak self] in
            self?.hide(reason: "open settings", immediately: true)
            self?.onOpenSettings?()
        })

        // From here the menu is in charge: letting go of the shortcut no longer opens anything.
        flick = nil
        model.isFlicking = false
        isShowingMenu = true
        NSMenu.popUpContextMenu(menu, with: event, for: hostingView)
        isShowingMenu = false
        // The user switched apps (e.g. ⌘Tab) while the menu was open: the ring no longer belongs on screen.
        if isVisible, NSWorkspace.shared.frontmostApplication?.processIdentifier != frontmostBefore {
            hide(reason: "app switched during menu", immediately: true)
        }
    }

    // MARK: - Hover, keys, outside clicks

    /// Hover is tracked by polling the pointer, which works the same whether or not Rondelle is the active app,
    /// and also while a file is being dragged.
    private func tick() {
        if !isShowingMenu {
            flick?.update(pointer: pointerLocation())
            // Letting go of the modifiers counts as letting go of the shortcut, whichever key goes first.
            if flick != nil, !shortcutIsHeld() {
                shortcutReleased(at: now())
                guard isVisible else { return }
            }
            let isFlicking = flick?.isAiming(at: now()) ?? false
            if isFlicking != model.isFlicking { model.isFlicking = isFlicking }
            updateHover()
        }

        // Opened mid-drag and the button is now up: if the file wasn't dropped on the ring, close it.
        if openedDuringDrag, !mouseIsDown() {
            openedDuringDrag = false
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.isVisible, !self.dropInFlight else { return }
                self.hide(reason: "drag ended elsewhere")
            }
            dragEndWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
        }
    }

    private func updateHover() {
        let pointer = pointerLocation()
        if model.isFlicking {
            let index = model.layout.index(toward: ringPoint(pointer))
            if index != model.hoveredIndex { setHover(index) }
            return
        }

        if let card = model.card, card.contains(panelPoint(pointer)) {
            approach = nil
            let row = card.row(at: panelPoint(pointer))
            if row != model.hoveredRow {
                model.hoveredRow = row
                if row != nil { tap() }
            }
            return
        }
        if model.hoveredRow != nil { model.hoveredRow = nil }

        let index = model.layout.index(at: ringPoint(pointer))
        if index == model.hoveredIndex {
            approach = nil
        } else if let card = model.card, isApproaching(card, from: panelPoint(pointer)) {
            return
        } else {
            setHover(index)
        }
        showCardIfReady()
    }

    /// Like a submenu: on the way from an app to its window list the pointer may cross other apps without
    /// selecting them. Stopping, or heading elsewhere, ends that.
    private func isApproaching(_ card: WindowCardLayout, from point: CGPoint) -> Bool {
        let distance = card.distance(from: point)
        guard var approach else {
            self.approach = (distance, now(), distance)
            return true
        }
        if distance < approach.closest - 1 {
            approach.closest = distance
            approach.at = now()
            self.approach = approach
        }
        return now() - approach.at < 0.25 && distance < approach.start + 16
    }

    private func setHover(_ index: Int?) {
        windowLookup?.cancel()
        windowLookup = nil
        pendingCard = nil
        approach = nil
        if model.card != nil { model.card = nil }
        if !model.windows.isEmpty { model.windows = [] }
        if model.hoveredRow != nil { model.hoveredRow = nil }
        if model.windowCount != 0 { model.windowCount = 0 }
        if model.hoveredIndex != index { model.hoveredIndex = index }

        guard isVisible, let index, index < model.items.count else { return }
        // After pinning or removing an app the ring moves under a still pointer; only real movement taps.
        let pointer = pointerLocation()
        if pointer != hoverPointer { tap() }
        hoverPointer = pointer
        hoverStartedAt = now()

        // No list while flicking or carrying a file: both need the icons themselves.
        let item = model.items[index]
        guard item.isRunning, Settings.shared.showWindows, !model.isFlicking, !openedDuringDrag else { return }
        windowLookup = loadWindows(item) { [weak self] update in
            // Late answers for an app the pointer has already left are dropped.
            guard let self, self.isVisible, self.model.hoveredIndex == index, self.model.items[index].id == item.id else { return }
            switch update {
            case .count(let count):
                self.model.windowCount = count
            case .entries(let entries, let canJump):
                self.model.windowCount = max(self.model.windowCount, entries.count)
                debugLog("windows of \(item.name): count=\(self.model.windowCount) rows=\(entries.count) canJump=\(canJump)")
                self.pendingCard = (entries, canJump)
                self.showCardIfReady()
            }
        }
    }

    /// Shows the window list once there is something to choose from and the pointer has settled on the app.
    private func showCardIfReady() {
        guard model.card == nil, let pending = pendingCard, pending.entries.count > 1, !model.isFlicking, !isShowingMenu,
              let index = model.hoveredIndex, index < model.layout.positions.count,
              now() - hoverStartedAt >= 0.2
        else { return }
        let extra = pending.entries.count - WindowCardLayout.maxRows
        let note = !pending.canJump
            ? Loc.t("Click to allow Accessibility: then Rondelle shows titles and jumps to the window", "点击授权“辅助功能”，就能显示标题并直接跳到窗口")
            : extra > 0 ? Loc.t("and \(extra) more", "还有 \(extra) 个") : nil

        let visible = screen?.visibleFrame ?? screenFrame
        let origin = panelPoint(NSPoint(x: visible.minX, y: visible.maxY))
        guard let layout = WindowCardLayout(
            windowCount: pending.entries.count, hasNote: note != nil, index: index,
            icons: model.layout.positions.map { CGPoint(x: model.center.x + $0.x, y: model.center.y + $0.y) },
            bounds: CGRect(origin: origin, size: visible.size).insetBy(dx: 8, dy: 8)
        ) else {
            pendingCard = nil
            return
        }
        model.windows = pending.entries
        model.windowNote = note
        withAnimation(.easeOut(duration: 0.12)) { model.card = layout }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard !isShowingMenu else { return }
        hide(reason: "panel resigned key")
    }

    private func startMonitors() {
        stopMonitors()

        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible, !self.isShowingMenu else { return event }
            if event.keyCode == 53 { // Escape
                self.hide(reason: "escape", immediately: true)
                return nil
            }
            // 1–9 open the matching app in the ring.
            let plain = event.modifierFlags.intersection([.command, .option, .control]).isEmpty
            if plain, let chars = event.charactersIgnoringModifiers, let n = Int(chars), (1...9).contains(n), n <= self.model.items.count {
                self.launch(self.model.items[n - 1], fromKeyboard: true)
                return nil
            }
            // Swallow every other key while the ring is up, so nothing beeps.
            return nil
        }

        // Clicks that land in other apps or on another display close the ring.
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.hide(reason: "click in another app")
        }
    }

    private func stopMonitors() {
        hoverTimer?.invalidate()
        hoverTimer = nil
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
    }
}

/// Logs only when the `RONDELLE_DEBUG` environment variable is set.
func debugLog(_ message: @autoclosure () -> String) {
    guard ProcessInfo.processInfo.environment["RONDELLE_DEBUG"] != nil else { return }
    NSLog("Rondelle: %@", message())
}
