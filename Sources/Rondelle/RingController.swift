import AppKit
import Carbon.HIToolbox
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
/// turns right-clicks and control-clicks into the icon menu, and passes on scrolling.
final class RingHostingView<Content: View>: NSHostingView<Content> {
    var onContextClick: ((NSEvent) -> Void)?
    var onScroll: ((NSEvent) -> Void)?
    var onPress: (() -> Void)?

    override func scrollWheel(with event: NSEvent) { onScroll?(event) }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func rightMouseDown(with event: NSEvent) {
        onContextClick?(event)
    }

    override func mouseDown(with event: NSEvent) {
        onPress?()
        if event.modifierFlags.contains(.control) {
            onContextClick?(event)
        } else {
            super.mouseDown(with: event)
        }
    }
}

/// What the ring is showing.
enum RingPage: Equatable {
    /// The user's apps; the first page, or a further one when there are too many for one.
    case main(Int)
    case ring(UUID)
    /// What is in a folder, by its path.
    case folder(String)
    /// Things to do with the files being dragged.
    case files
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
    var closeWindow: (WindowEntry, @escaping (AppWindows.CloseResult) -> Void) -> Void = AppWindows.close
    var requestPermission: () -> Void = AppWindows.requestPermission
    var tap: () -> Void = { Haptics.tap() }
    /// How long resting on something opens it; nil when that is turned off.
    var hoverOpenDelay: () -> TimeInterval? = { Settings.shared.hoverOpen.delay }
    var isStillRunning: (AppItem) -> Bool = { AppProvider.runningApplication(for: $0) != nil }
    var terminate: (NSRunningApplication) -> Bool = { $0.terminate() }
    /// The user's own rings, and the one to start with because of the app in front.
    var rings: () -> [RingDefinition] = { [] }
    var ringForFrontApp: () -> UUID? = { nil }
    var loadRing: (RingDefinition) -> [AppItem] = AppProvider.load
    var loadFolder: (String) -> [AppItem] = AppProvider.load(folder:)
    /// How many of the apps have a fixed place; nil spreads all of them evenly.
    var fixedCount: ([AppItem]) -> Int? = { items in
        Settings.shared.keepsPositions && Settings.shared.showRunning ? items.filter(\.isPinned).count : nil
    }
    var appearance: () -> Appearance = { Appearance() }
    /// Around the middle of the screen, wherever the pointer is.
    var opensInCenter: () -> Bool = { false }
    /// Choosing something leaves the ring open for the next.
    var staysOpen: () -> Bool = { false }
    /// What can be done with the files being dragged.
    var fileActions: () -> [AppItem] = { [] }
    /// Finds things to open by what was typed. Gets everything in the rings.
    var search: (String, [AppItem]) -> [AppItem] = { query, items in AppSearch.rank(query, items, name: \.name) }
    /// Does what an item that isn't an app is for, with what was dropped on it, if anything.
    var runSlot: (Slot, DroppedContent, NSRunningApplication?) -> Void = { _, _, _ in }
    /// Hands links or text to an app.
    var give: (DroppedContent, AppItem) -> Void = { _, _ in }
    /// Runs each time the ring has opened.
    var onShow: () -> Void = {}
    /// nil when there is no shelf.
    var putOnShelf: ((DroppedContent) -> Void)?
    var previewsEnabled: () -> Bool = { false }
    var loadPreviews: ([CGWindowID], AppWindows.Lookup, @escaping (CGWindowID, CGImage) -> Void) -> Void = { ids, lookup, report in
        WindowPreviews.load(ids, lookup: lookup, report: report)
    }
    var performOnWindow: (AppWindows.WindowAction, WindowEntry.WindowRef) -> Void = AppWindows.perform
    var requestPreviews: () -> Void = WindowPreviews.requestPermission

    private(set) var page = RingPage.main(0)
    /// The pages to go back to from a submenu.
    private var backStack: [RingPage] = []
    /// Everything for the main ring, all its pages.
    private var mainItems: [AppItem] = []
    /// The app in front when the ring opened, which is where text and keys go.
    private var frontApp: NSRunningApplication?
    /// What the pointer rests on that opens by itself while the hand is busy: a submenu or a page, and since when.
    private var dwell: (on: Dwell, since: TimeInterval)?
    private enum Dwell: Equatable { case item(String), page(Int) }
    /// Scrolling that hasn't added up to a change of page yet, and when the last one was.
    private var pageScroll: CGFloat = 0
    private var pageTurnedAt: TimeInterval = -.infinity
    /// Something was chosen that leaves the ring open.
    private var keepsOpenUntil: TimeInterval = -.infinity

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
    /// Set while the app was chosen with the keyboard: where the pointer was. Moving the mouse takes over again.
    private var keyboardPointer: NSPoint?
    /// While flicking: where the pointer last came to rest, and since when.
    private var rest: (point: NSPoint, since: TimeInterval)?
    /// Where the pointer was when a window list opened under it or right beside it. Until it moves, no window is chosen, so
    /// letting go still opens the app that was aimed at.
    private var listOpenedUnder: NSPoint?
    /// When the pointer came to rest on what `model.opening` says.
    private var openingSince: TimeInterval = 0
    /// The hovered app got under the pointer without the user aiming at it, so resting there opens nothing.
    private var hoverIsAccidental = false
    /// Where the pointer was when something last moved under it: the ring appearing or closing a gap, the list
    /// scrolling, a menu going away. Until the pointer itself moves, resting there opens nothing.
    private var stillPointer: NSPoint?
    /// Set when a shake opened the ring, until the hand stops: where the pointer last was, and since when.
    private var shake: (point: NSPoint, since: TimeInterval)?
    /// Scrolling over the window list that hasn't added up to a whole row yet.
    private var scrollRemainder: CGFloat = 0
    /// When closing a window last moved the others up. A click right after that was meant for the one that was there.
    private var listShrankAt: TimeInterval = -.infinity
    /// When the mouse button of the click under way went down.
    private var pressedAt: TimeInterval?
    /// Apps told to quit from the ring, and when. They may take a while, e.g. to ask about unsaved changes.
    private var quitting: [pid_t: TimeInterval] = [:]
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
        hostingView.onScroll = { [weak self] event in
            guard let self else { return }
            guard let card = self.model.card, card.contains(self.panelPoint(self.pointerLocation())) else {
                // Coasting on after the fingers have left would run through all the pages.
                if event.momentumPhase.isEmpty { self.scrollPages(by: event) }
                return
            }
            if event.phase == .began { self.scrollRemainder = 0 }
            // A trackpad counts in points, a mouse wheel in lines, or tenths of one when turned slowly.
            let delta = event.scrollingDeltaY
            let isWheel = !event.hasPreciseScrollingDeltas && delta != 0
            self.scrollWindows(by: isWheel ? (delta > 0 ? max(delta, 1) : min(delta, -1)) * card.cell.height : delta)
        }
        hostingView.onPress = { [weak self] in self?.mouseWentDown() }
        model.onTap = { [weak self] in self?.handleTap() }
        model.onDropBegan = { [weak self] in self?.dropInFlight = true }
        model.onDrop = { [weak self] target, content in self?.receive(content, on: target) }
        // Displays added, removed or rearranged: the stored frame is stale, so just close.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.hide(reason: "screens changed", immediately: true)
        }
        // An app quit from the ring is gone: refresh the running dots and icons.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let self, let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let asked = self.quitting.removeValue(forKey: app.processIdentifier),
                  // Much later, the quit was cancelled and this is another one: leave the icons where they are.
                  self.now() - asked < 60
            else { return }
            self.reloadInPlace()
        }
    }

    // MARK: - Shortcut

    /// - Parameter page: a ring with a shortcut of its own.
    /// - Parameter isMouse: it is the left mouse button that is held, which otherwise means something is being dragged.
    func shortcutPressed(at time: TimeInterval, page: RingPage? = nil, isMouse: Bool = false) {
        if isVisible {
            // The shortcut closes instantly so the next keystrokes go straight back to the user's app.
            hide(reason: "shortcut", immediately: true)
            return
        }
        let pointer = pointerLocation()
        show(at: pointer, page: page, isPress: isMouse)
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
        let target = flickTarget(at: pointer)
        if flick.isAiming(at: time), let row = target.row {
            tap()
            open(model.windows[row])
            return
        }
        let outcome = flick.outcome(selection: target.app, at: time)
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
    /// - Parameter requestedPage: what to show instead of the ring for the app in front.
    /// - Parameter isPress: the left button is down only to open the ring, not because it is dragging something.
    func show(at requestedPoint: NSPoint? = nil, hint: String = "", afterShake: Bool = false, page requestedPage: RingPage? = nil, isPress: Bool = false) {
        let point = requestedPoint ?? pointerLocation()
        // While an Open panel or alert is up, the ring could not take clicks.
        guard NSApp.modalWindow == nil else { return }
        pendingOrderOut?.cancel()
        pendingOrderOut = nil
        dragEndWork?.cancel()
        dragEndWork = nil
        dropInFlight = false
        flick = nil
        keyboardPointer = nil
        rest = nil
        stillPointer = pointerLocation()
        shake = afterShake ? (pointerLocation(), now()) : nil

        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) })
            ?? NSScreen.main ?? NSScreen.screens.first
        else { return }
        self.screen = screen
        screenFrame = screen.frame
        // With something in hand the ring must come to the hand.
        let isDragging = mouseIsDown() && !isPress
        let isCentered = opensInCenter() && !isDragging
        anchor = isCentered ? NSPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY) : point

        frontApp = NSWorkspace.shared.frontmostApplication
        openedDuringDrag = isDragging
        mainItems = loadApps()
        backStack = []
        keepsOpenUntil = -.infinity
        dwell = nil
        pageScroll = 0
        page = requestedPage ?? ringForFrontApp().map(RingPage.ring) ?? .main(0)
        var items = contents(of: page)
        if items.isEmpty, page != .main(0) {
            page = .main(0)
            items = contents(of: page)
        }
        model.query = ""
        model.submenu = nil
        model.appearance = appearance()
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
        startMonitors()
        tap()
        Sounds.play(.open)
        onShow()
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
        model.isOverShelf = false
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
        let layout = RingLayout(count: items.count, fixed: model.query.isEmpty && page == .main(0) ? fixedCount(items) : nil,
                                scale: model.appearance.scale, spacing: model.appearance.spacing)
        let visible = screen?.visibleFrame ?? screenFrame
        let margin = layout.discDiameter / 2 + 8
        var center = anchor
        center.x = visible.width > margin * 2 ? min(max(center.x, visible.minX + margin), visible.maxX - margin) : visible.midX
        center.y = visible.height > margin * 2 ? min(max(center.y, visible.minY + margin), visible.maxY - margin) : visible.midY

        model.items = items
        model.layout = layout
        model.center = CGPoint(x: center.x - screenFrame.minX, y: screenFrame.maxY - center.y)
        placePageBar(visible: visible)
    }

    // MARK: - Pages

    private func contents(of page: RingPage) -> [AppItem] {
        switch page {
        case .main(let number):
            let pages = mainPages
            return pages.indices.contains(number) ? pages[number] : []
        case .ring(let id):
            return rings().first { $0.id == id }.map(loadRing).map { Array($0.prefix(AppProvider.maxItems)) } ?? []
        case .folder(let path):
            return loadFolder(path)
        case .files:
            return Array(fileActions().prefix(AppProvider.maxItems))
        }
    }

    /// The user's apps, as many to a page as fit.
    private var mainPages: [[AppItem]] {
        let first = fixedCount(mainItems).map { $0 > 0 ? min($0, RingLayout.innerCapacity) + RingLayout.outerCapacity : AppProvider.maxItems } ?? AppProvider.maxItems
        guard mainItems.count > first else { return [mainItems] }
        let rest = Array(mainItems.dropFirst(first))
        return [Array(mainItems.prefix(first))] + stride(from: 0, to: rest.count, by: AppProvider.maxItems).map {
            Array(rest[$0..<min($0 + AppProvider.maxItems, rest.count)])
        }
    }

    /// The pages that scrolling goes through and the bar shows, with their names.
    private var rotation: [(page: RingPage, name: String)] {
        var pages: [(page: RingPage, name: String)] = mainPages.indices.map {
            (.main($0), $0 == 0 ? Loc.t("Apps", "应用") : Loc.t("Apps \($0 + 1)", "应用 \($0 + 1)"))
        }
        pages += rings().filter { $0.isInRotation || $0.id == ringForFrontApp() }.map { (.ring($0.id), $0.name) }
        if openedDuringDrag, !fileActions().isEmpty { pages.append((.files, Loc.t("Files", "文件处理"))) }
        return pages
    }

    private func placePageBar(visible: NSRect) {
        let pages = rotation
        let current = backStack.first ?? page
        model.pages = pages.map { RingPageLabel(name: $0.name, isCurrent: $0.page == current) }
        guard pages.count > 1 else {
            model.pageBar = nil
            return
        }
        let size = CGSize(width: min(CGFloat(pages.count) * 92, visible.width - 40), height: 30)
        let radius = model.layout.discDiameter / 2
        let top = screenFrame.maxY - visible.maxY, bottom = screenFrame.maxY - visible.minY
        var y = model.center.y + radius + 12
        if y + size.height > bottom - 4 { y = max(model.center.y - radius - 12 - size.height, top + 4) }
        let left = visible.minX - screenFrame.minX, right = visible.maxX - screenFrame.minX
        model.pageBar = CGRect(origin: CGPoint(x: min(max(model.center.x - size.width / 2, left + 8), right - 8 - size.width), y: y), size: size)
    }

    private func pageIndex(at point: CGPoint) -> Int? {
        guard let bar = model.pageBar, model.query.isEmpty, bar.contains(point) else { return nil }
        return min(Int((point.x - bar.minX) / (bar.width / CGFloat(model.pages.count))), model.pages.count - 1)
    }

    /// Shows another page in place. `asSubmenu` keeps the way back.
    func open(_ page: RingPage, asSubmenu: Bool = false) {
        guard isVisible else { return }
        if asSubmenu { backStack.append(self.page) } else { backStack = [] }
        self.page = page
        refresh()
    }

    /// One submenu up. False when this isn't a submenu.
    @discardableResult
    private func goBack() -> Bool {
        guard let last = backStack.popLast() else { return false }
        page = last
        refresh()
        return true
    }

    /// Shows the current page, or what the search finds, again from scratch.
    private func refresh() {
        dwell = nil
        keyboardPointer = nil
        let items = model.query.isEmpty ? contents(of: page) : Array(search(model.query, everything).prefix(RingLayout.innerCapacity))
        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
            setHover(nil)
            model.submenu = backStack.isEmpty ? nil : name(of: page)
            apply(items)
        }
        stillPointer = pointerLocation()
        if !model.query.isEmpty, !items.isEmpty { select(0) }
    }

    private func name(of page: RingPage) -> String? {
        switch page {
        case .ring(let id): return rings().first { $0.id == id }?.name
        case .folder(let path): return FileManager.default.displayName(atPath: path)
        case .main, .files: return nil
        }
    }

    /// Everything in every ring, each thing once under each of its names.
    private var everything: [AppItem] {
        var seen = Set<String>()
        return (mainItems + rings().flatMap(loadRing)).filter { seen.insert($0.id + "\n" + $0.name).inserted }
    }

    /// The main ring, or a search, which goes through it as well.
    private var isShowingMain: Bool {
        if case .main = page { return true }
        return !model.query.isEmpty
    }

    private func scrollPages(by event: NSEvent) {
        // Over something with a level, scrolling sets that instead.
        if let item = model.item(at: panelPoint(pointerLocation()))?.item, let slot = item.slot, let adjusting = Self.adjusting(slot) {
            let delta = event.scrollingDeltaY
            if event.phase == .began { pageScroll = 0 }
            pageScroll += event.hasPreciseScrollingDeltas ? delta : delta == 0 ? 0 : delta > 0 ? 12 : -12
            guard abs(pageScroll) >= 12 else { return }
            // Natural scrolling turns the wheel around; fingers moving up should always mean more.
            let up = (pageScroll > 0) != event.isDirectionInvertedFromDevice
            pageScroll = 0
            runSlot(Slot(action: .system(up ? adjusting.up : adjusting.down)), DroppedContent(), frontApp)
            return
        }
        let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        if event.phase == .began { pageScroll = 0 }
        turnPage(by: event.hasPreciseScrollingDeltas ? delta : delta == 0 ? 0 : delta > 0 ? 60 : -60)
    }

    static func adjusting(_ slot: Slot) -> (up: SystemAction, down: SystemAction)? {
        guard case .system(let action) = slot.action else { return nil }
        switch action {
        case .volumeUp, .volumeDown, .mute: return (.volumeUp, .volumeDown)
        case .brightnessUp, .brightnessDown: return (.brightnessUp, .brightnessDown)
        default: return nil
        }
    }

    /// Goes to the next or previous page once enough scrolling has come together. Positive moves back.
    func turnPage(by delta: CGFloat) {
        guard isVisible, flick == nil, model.query.isEmpty, model.pages.count > 1 else { return }
        guard now() - pageTurnedAt >= 0.25 else { return }
        pageScroll += delta
        guard abs(pageScroll) >= 50 else { return }
        turnPage(forward: pageScroll < 0)
        pageScroll = 0
        pageTurnedAt = now()
    }

    func turnPage(forward: Bool) {
        let pages = rotation
        guard isVisible, model.query.isEmpty, pages.count > 1 else { return }
        let current = pages.firstIndex { $0.page == (backStack.first ?? page) } ?? 0
        tap()
        open(pages[(current + (forward ? 1 : pages.count - 1)) % pages.count].page)
    }

    /// Re-reads the apps (after pinning, unpinning or quitting one) and animates the ring to its new shape.
    private func reloadInPlace() {
        guard isVisible else { return }
        mainItems = loadApps()
        guard model.query.isEmpty else { return refresh() }
        let items = contents(of: page)
        keyboardPointer = nil
        let hovered = model.hoveredIndex.map { model.items[$0].id }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
            setHover(nil)
            apply(items)
        }
        // Another app may have slid under the pointer.
        let pointer = pointerLocation()
        if hovered == nil || model.item(at: panelPoint(pointer))?.item.id != hovered { stillPointer = pointer }
    }

    // MARK: - Opening apps and files

    func mouseWentDown() { pressedAt = now() }

    private func handleTap() {
        guard isVisible else { return }
        let pressed = pressedAt ?? now()
        pressedAt = nil
        let point = panelPoint(pointerLocation())
        if let card = model.card, card.contains(point) {
            if let row = windowRow(at: point, in: card) {
                let window = model.windows[row]
                // A second click on a window that is already closing does nothing.
                guard !model.closing.contains(window.id), pressed - listShrankAt >= 0.3 else { return }
                if card.isOnCloseButton(point), window.window != nil, window.isClosable, !model.isFlicking { close(window) } else { open(window) }
            } else if pendingCard?.canJump == false {
                askForPermission()
            }
        } else if let index = pageIndex(at: point) {
            let pages = rotation
            if pages.indices.contains(index) { open(pages[index].page) }
        } else if let index = clickedIndex, index < model.items.count {
            launch(model.items[index])
        } else if !backStack.isEmpty || !model.query.isEmpty, hypot(point.x - model.center.x, point.y - model.center.y) < model.layout.middle {
            stepBack()
        } else {
            hide(reason: "tap outside")
        }
    }

    private func launch(_ item: AppItem, fromKeyboard: Bool = false) {
        if let submenu = item.submenu {
            model.query = ""
            open(submenu, asSubmenu: true)
            return
        }
        if let slot = item.slot {
            // Gone before anything happens, so that keys and text reach the app underneath.
            let app = frontApp
            hide(reason: "ran \(item.name)", immediately: true)
            runSlot(slot, DroppedContent(), app)
            return
        }
        openApp(item)
        Sounds.play(.choose)
        if staysOpen(), !fromKeyboard {
            // The app comes to the front and takes the keyboard; take it back when it does.
            keepsOpenUntil = now() + 1.5
            // Resting on it opened it once, which is enough until the pointer has been elsewhere.
            hoverIsAccidental = true
            model.opening = nil
            return
        }
        hide(reason: "launched \(item.name)", immediately: fromKeyboard)
    }

    private func open(_ window: WindowEntry) {
        // Close first, so the keyboard is free for the window that is about to come forward.
        guard window.canOpen else { return askForPermission() }
        hide(reason: "chose window \(window.id + 1)", immediately: true)
        jump(window)
    }

    /// Closes a window and leaves the list open, for closing several.
    private func close(_ window: WindowEntry) {
        model.closing.insert(window.id)
        model.isOnCloseButton = false
        let list = windowLookup
        closeWindow(window) { [weak self] result in
            // The pointer may have moved on to another app, or the ring closed.
            guard let self, self.isVisible, let list, self.windowLookup === list else { return }
            self.model.closing.remove(window.id)
            switch result {
            case .closed: self.removeFromList(window)
            // The question may be on another desktop: go and see.
            case .asking: self.open(window)
            case .stillOpen: break
            }
        }
    }

    private func removeFromList(_ window: WindowEntry) {
        model.windows.removeAll { $0.id == window.id }
        pendingCard?.entries = model.windows
        model.windowCount = model.windows.count
        model.hoveredRow = nil
        model.isOnCloseButton = false
        stillPointer = pointerLocation()
        guard let card = model.card, !model.windows.isEmpty else {
            model.card = nil
            return
        }
        if model.windows.count <= card.rowCount { model.windowNote = nil }
        else { model.windowNote = Self.scrollNote(model.windows.count) }
        let layout = card.shortened(to: model.windows.count, hasNote: model.windowNote != nil)
        model.firstRow = min(model.firstRow, layout.lastFirstRow(of: model.windows.count))
        withAnimation(.easeOut(duration: 0.12)) { model.card = layout }
        listShrankAt = now()
        // The next window is under the pointer now; no tap, as the pointer didn't move there.
        model.hoveredRow = windowRow(at: panelPoint(pointerLocation()), in: layout)
    }

    private static func scrollNote(_ count: Int) -> String {
        Loc.t("Scroll to see all \(count) windows", "滚动查看全部 \(count) 个窗口")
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
                DispatchQueue.main.async { NSSound.beep() }
            }
        }
    }

    /// Something was dropped: files on an app open in it, and other items do their thing with it.
    private func receive(_ content: DroppedContent, on target: RingModel.DropTarget) {
        dropInFlight = false
        guard !content.isEmpty else { return hide(reason: "drop outside the icons") }
        switch target {
        case .outside:
            hide(reason: "drop outside the icons")
        case .shelf:
            hide(reason: "put on the shelf")
            putOnShelf?(content)
        case .item(let item):
            if let slot = item.slot, item.takesDrops {
                let app = frontApp
                hide(reason: "dropped on \(item.name)", immediately: true)
                runSlot(slot, content, app)
            } else if !item.takesDrops {
                hide(reason: "dropped on a submenu")
            } else if content.files.isEmpty {
                give(content, item)
                hide(reason: "gave text or links to \(item.name)")
            } else {
                openFiles(content.files, with: item)
            }
        }
    }

    private func openFiles(_ urls: [URL], with item: AppItem) {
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
        guard isVisible else { return }
        let point = panelPoint(pointerLocation())
        if let card = model.card, card.contains(point) {
            if let row = windowRow(at: point, in: card) { show(windowMenu(for: model.windows[row]), for: event) }
            return
        }
        guard let index = clickedIndex, index < model.items.count else { return }
        show(menu(for: model.items[index]), for: event)
    }

    private func windowMenu(for window: WindowEntry) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ClosureMenuItem(Loc.t("Go to Window", "转到窗口")) { [weak self] in self?.open(window) })
        if let ref = window.window {
            if !window.isMinimized {
                menu.addItem(ClosureMenuItem(Loc.t("Minimize", "最小化")) { [weak self] in self?.minimize([window]) })
            }
            menu.addItem(ClosureMenuItem(Loc.t("Enter or Leave Full Screen", "进入或退出全屏")) { [weak self] in
                self?.hide(reason: "full screen", immediately: true)
                self?.performOnWindow(.toggleFullScreen, ref)
            })
            if window.isClosable {
                menu.addItem(.separator())
                menu.addItem(ClosureMenuItem(Loc.t("Close", "关闭")) { [weak self] in self?.close(window) })
            }
        }
        let closable = model.windows.filter { $0.window != nil && $0.isClosable }
        if closable.count > 1 {
            menu.addItem(ClosureMenuItem(Loc.t("Close All \(closable.count) Windows", "关闭全部 \(closable.count) 个窗口")) { [weak self] in
                closable.forEach { self?.close($0) }
            })
            menu.addItem(ClosureMenuItem(Loc.t("Minimize All", "全部最小化")) { [weak self] in
                self?.minimize(closable.filter { !$0.isMinimized })
            })
        }
        if Settings.shared.showPreviews, !WindowPreviews.isAllowed {
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(Loc.t("Show Window Previews…", "显示窗口预览图…")) { [weak self] in
                self?.hide(reason: "asked for previews", immediately: true)
                self?.requestPreviews()
            })
        }
        return menu
    }

    private func minimize(_ windows: [WindowEntry]) {
        for ref in windows.compactMap(\.window) { performOnWindow(.minimize, ref) }
        for window in windows {
            guard let i = model.windows.firstIndex(where: { $0.id == window.id }) else { continue }
            model.windows[i].isMinimized = true
        }
        pendingCard?.entries = model.windows
    }

    private func menu(for item: AppItem) -> NSMenu {
        let running = item.slot == nil ? AppProvider.runningApplication(for: item) : nil
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ClosureMenuItem(item.slot == nil || item.submenu != nil ? Loc.t("Open", "打开") : Loc.t("Run", "执行")) { [weak self] in self?.launch(item) })
        if let running {
            menu.addItem(ClosureMenuItem(Loc.t("Hide", "隐藏")) { [weak self] in
                running.hide()
                self?.hide(reason: "hid \(item.name)")
            })
            // Like the Dock, never offer to quit Finder.
            if running.bundleIdentifier != "com.apple.finder" {
                menu.addItem(ClosureMenuItem(Loc.t("Quit", "退出")) { [weak self] in
                    self?.quit(running)
                })
                let force = ClosureMenuItem(Loc.t("Force Quit", "强制退出")) { running.forceTerminate() }
                force.isAlternate = true
                force.keyEquivalentModifierMask = .option
                menu.addItem(force)
            }
        }
        if item.slot == nil {
            menu.addItem(ClosureMenuItem(Loc.t("Show in Finder", "在访达中显示")) { [weak self] in
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
                self?.hide(reason: "show in Finder")
            })
        }
        menu.addItem(.separator())
        // Only the main ring is changed from here; the others are edited in Settings.
        if item.isPinned, isShowingMain, mainItems.contains(where: { $0.id == item.id }) {
            menu.addItem(ClosureMenuItem(Loc.t("Remove from Ring", "从圆环中移除")) { [weak self] in
                AppProvider.unpin(id: item.id)
                self?.reloadInPlace()
            })
        } else if item.slot == nil, !mainItems.contains(where: { $0.id == item.id && $0.isPinned }) {
            if let id = Bundle(url: item.url)?.bundleIdentifier {
                menu.addItem(ClosureMenuItem(Loc.t("Don't Show in Ring", "不在圆环中显示")) { [weak self] in
                    Settings.shared.hiddenApps = Settings.shared.hiddenApps.filter { $0 != id } + [id]
                    self?.reloadInPlace()
                })
            }
            menu.addItem(ClosureMenuItem(Loc.t("Keep in Ring", "固定到圆环")) { [weak self] in
                AppProvider.pin([item.url])
                self?.reloadInPlace()
            })
        }
        menu.addItem(ClosureMenuItem(Loc.t("Customize Ring…", "自定义圆环…")) { [weak self] in
            self?.hide(reason: "open settings", immediately: true)
            self?.onOpenSettings?()
        })
        return menu
    }

    private func show(_ menu: NSMenu, for event: NSEvent) {
        let frontmostBefore = NSWorkspace.shared.frontmostApplication?.processIdentifier
        // From here the menu is in charge: letting go of the shortcut no longer opens anything.
        flick = nil
        model.isFlicking = false
        isShowingMenu = true
        NSMenu.popUpContextMenu(menu, with: event, for: hostingView)
        isShowingMenu = false
        menuClosed()
        // The user switched apps (e.g. ⌘Tab) while the menu was open: the ring no longer belongs on screen.
        if isVisible, NSWorkspace.shared.frontmostApplication?.processIdentifier != frontmostBefore {
            hide(reason: "app switched during menu", immediately: true)
        }
    }

    /// The pointer was choosing from the menu, not whatever is under it now.
    func menuClosed() {
        stillPointer = pointerLocation()
        hoverIsAccidental = true
    }

    /// If the ring is still up when the app has quit, it refreshes.
    func quit(_ app: NSRunningApplication) {
        quitting[app.processIdentifier] = now()
        if !terminate(app) { quitting[app.processIdentifier] = nil }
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
            followPointer()
            updateHover()
            openIfResting()
            guard isVisible else { return }
            openIfDwelling()
            guard isVisible else { return }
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

    /// Notices when the pointer moves by itself again, and when the shake that opened the ring is over.
    private func followPointer() {
        let pointer = pointerLocation()
        if let still = stillPointer, hypot(pointer.x - still.x, pointer.y - still.y) >= 8 { stillPointer = nil }
        guard let last = shake else { return }
        if hypot(pointer.x - last.point.x, pointer.y - last.point.y) > 10 {
            shake = (pointer, now())
        } else if now() - last.since >= 0.12 { // longer than the turn at the end of each stroke
            shake = nil
        }
    }

    private func updateHover() {
        let pointer = pointerLocation()
        let page = model.isFlicking ? nil : pageIndex(at: panelPoint(pointer))
        if page != model.hoveredPage { model.hoveredPage = page }
        let isOverShelf = openedDuringDrag && putOnShelf != nil && hypot(ringPoint(pointer).x, ringPoint(pointer).y) < model.layout.middle
        if isOverShelf != model.isOverShelf { model.isOverShelf = isOverShelf }

        if model.isFlicking {
            if let rest, hypot(pointer.x - rest.point.x, pointer.y - rest.point.y) < 6 {} else { rest = (pointer, now()) }
            let target = flickTarget(at: pointer)
            if target.app != model.hoveredIndex { setHover(target.app) }
            if target.row != model.hoveredRow {
                model.hoveredRow = target.row
                if target.row != nil { tap() }
            }
            showCardIfReady()
            return
        }

        // An app chosen with the keyboard stays chosen until the mouse really moves.
        if let resting = keyboardPointer {
            if hypot(pointer.x - resting.x, pointer.y - resting.y) < 4 {
                showCardIfReady()
                return
            }
            keyboardPointer = nil
        }

        if let card = model.card, card.contains(panelPoint(pointer)) {
            approach = nil
            let row = windowRow(at: panelPoint(pointer), in: card)
            if row != model.hoveredRow {
                model.hoveredRow = row
                if row != nil { tap() }
            }
            let onClose = row.map(model.showsCloseButton) == true && card.isOnCloseButton(panelPoint(pointer))
            if onClose != model.isOnCloseButton { model.isOnCloseButton = onClose }
            return
        }
        if model.hoveredRow != nil { model.hoveredRow = nil }
        if model.isOnCloseButton { model.isOnCloseButton = false }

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

    /// What letting go of the shortcut would open: the app aimed at or, once its window list is open and the
    /// pointer has moved onto it, one of its windows.
    private func flickTarget(at pointer: NSPoint) -> (app: Int?, row: Int?) {
        // The middle always cancels, at once.
        guard let aimed = model.layout.index(toward: ringPoint(pointer)) else { return (nil, nil) }
        guard let card = model.card, let current = model.hoveredIndex else { return (aimed, nil) }
        let point = panelPoint(pointer)
        if let start = listOpenedUnder {
            if hypot(pointer.x - start.x, pointer.y - start.y) < 12 { return (current, nil) }
            listOpenedUnder = nil
        }
        if card.contains(point) {
            // Slipping just off the edge is forgiven for a moment.
            approach = (0, now(), 0)
            return (current, windowRow(at: point, in: card))
        }
        if aimed == current {
            approach = startOfApproach(to: card, from: point)
            return (current, nil)
        }
        return (isApproaching(card, from: point) ? current : aimed, nil)
    }

    /// Only actually getting closer from here counts as heading for the list; turning to another app doesn't.
    private func startOfApproach(to card: WindowCardLayout, from point: CGPoint) -> (closest: CGFloat, at: TimeInterval, start: CGFloat) {
        let distance = card.distance(from: point)
        return (distance, -.infinity, distance)
    }

    /// The window under a point in the list, counting the ones scrolled out of view.
    private func windowRow(at point: CGPoint, in card: WindowCardLayout) -> Int? {
        guard let row = card.row(at: point), model.firstRow + row < model.windows.count else { return nil }
        return model.firstRow + row
    }

    /// Scrolls the window list by whole rows. Positive moves toward the start, as in `scrollingDeltaY`.
    func scrollWindows(by delta: CGFloat) {
        guard let card = model.card else { return }
        stillPointer = pointerLocation()
        scrollRemainder += delta
        let lines = Int(scrollRemainder / card.cell.height)
        scrollRemainder -= CGFloat(lines) * card.cell.height
        let wanted = model.firstRow - lines * card.columns
        let first = min(max(wanted, 0), card.lastFirstRow(of: model.windows.count))
        // Past either end nothing is saved up, so scrolling back responds at once.
        if first != wanted { scrollRemainder = 0 }
        guard first != model.firstRow else { return }
        model.firstRow = first
        // Scrolling is the mouse taking over from the keyboard. The highlight moves along right away, without
        // the tap that the pointer reaching another row would give.
        keyboardPointer = nil
        listOpenedUnder = nil
        model.hoveredRow = windowRow(at: panelPoint(pointerLocation()), in: card)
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

    /// With the shortcut or something else in hand there is no clicking, so a submenu opens when the pointer pauses on
    /// it, and so does another page.
    private func openIfDwelling() {
        var target: Dwell?
        if model.isFlicking || openedDuringDrag {
            if let index = model.hoveredIndex, index < model.items.count, model.items[index].submenu != nil {
                target = .item(model.items[index].id)
            } else if openedDuringDrag, let index = model.hoveredPage, model.pages.indices.contains(index), !model.pages[index].isCurrent {
                target = .page(index)
            }
        }
        // A flick on its way past isn't a pause.
        if model.isFlicking, now() - (rest?.since ?? now()) < 0.1 { target = nil }
        guard let target else { return dwell = nil }
        guard let dwell, dwell.on == target else { return self.dwell = (target, now()) }
        guard now() - dwell.since >= 0.35 else { return }
        self.dwell = nil
        tap()
        switch target {
        case .page(let index):
            let pages = rotation
            if pages.indices.contains(index) { open(pages[index].page) }
        case .item(let id):
            guard let submenu = model.items.first(where: { $0.id == id })?.submenu else { return }
            open(submenu, asSubmenu: true)
            guard flick != nil else { return }
            // Start the next flick from the middle again.
            let center = NSPoint(x: screenFrame.minX + model.center.x, y: screenFrame.maxY - model.center.y)
            movePointer(center)
            flick = FlickTracker(start: center, startedAt: now())
            model.isFlicking = false
            rest = nil
        }
    }

    /// Opens a running app, or a window in the list, once the pointer has rested on it for long enough.
    /// An app with several windows shows its list instead.
    private func openIfResting() {
        let delay = hoverOpenDelay()
        let target = delay == nil ? nil : restingTarget()
        guard let delay, let target else {
            if model.opening != nil { model.opening = nil }
            return
        }
        guard model.opening?.target == target else {
            model.opening = RingModel.Opening(target: target, delay: delay)
            openingSince = now()
            return
        }
        guard now() - openingSince >= delay else { return }
        switch target {
        case .app(let index):
            // It may have quit since the ring opened; starting it again takes a click.
            guard isStillRunning(model.items[index]) else {
                hoverIsAccidental = true
                return
            }
            tap()
            launch(model.items[index])
        case .window(let row):
            tap()
            open(model.windows[row])
        }
    }

    private func restingTarget() -> RingModel.Opening.Target? {
        // Holding the shortcut, the mouse button or a file, or using the keys: those have their own way to open.
        guard flick == nil, !openedDuringDrag, !dropInFlight, dragEndWork == nil, keyboardPointer == nil, !mouseIsDown(),
              stillPointer == nil
        else { return nil }
        if model.card != nil {
            // Without the permission a window can't be opened, and asking for it takes a click.
            guard let row = model.hoveredRow, row < model.windows.count, model.windows[row].canOpen,
                  !model.isOnCloseButton, !model.closing.contains(model.windows[row].id)
            else { return nil }
            return .window(row)
        }
        guard !hoverIsAccidental, let index = model.hoveredIndex, index < model.items.count, model.items[index].isRunning else { return nil }
        // Wait to hear how many windows there are, unless the list is turned off.
        if Settings.shared.showWindows {
            guard let pending = pendingCard, pending.entries.count <= 1 else { return nil }
        }
        return .app(index)
    }

    private func setHover(_ index: Int?) {
        windowLookup?.cancel()
        windowLookup = nil
        pendingCard = nil
        approach = nil
        listOpenedUnder = nil
        if model.opening != nil { model.opening = nil }
        if model.card != nil { model.card = nil }
        if !model.windows.isEmpty { model.windows = [] }
        if model.hoveredRow != nil { model.hoveredRow = nil }
        if model.firstRow != 0 { model.firstRow = 0 }
        if !model.previews.isEmpty { model.previews = [:] }
        if model.isOnCloseButton { model.isOnCloseButton = false }
        if !model.closing.isEmpty { model.closing = [] }
        scrollRemainder = 0
        if model.windowCount != 0 { model.windowCount = 0 }
        if model.hoveredIndex != index { model.hoveredIndex = index }

        guard isVisible, let index, index < model.items.count else { return }
        // After pinning or removing an app the ring moves under a still pointer; only real movement taps.
        let pointer = pointerLocation()
        if pointer != hoverPointer { tap() }
        hoverPointer = pointer
        hoverStartedAt = now()
        hoverIsAccidental = stillPointer != nil || shake != nil

        // No list while carrying a file: it can only be dropped on an app.
        let item = model.items[index]
        guard item.isRunning, Settings.shared.showWindows, !openedDuringDrag else { return }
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
            case .noAnswer:
                // The count has to do, also for opening it by resting.
                if self.model.windowCount <= 1 { self.pendingCard = ([], true) }
            }
        }
    }

    /// Shows the window list once there is something to choose from and the pointer has settled on the app.
    private func showCardIfReady() {
        let previews = previewsEnabled()
        // One window is nothing to choose from, but its picture is worth showing, unless resting is to open the app.
        guard model.card == nil, let pending = pendingCard, !isShowingMenu,
              pending.entries.count > (previews && hoverOpenDelay() == nil ? 0 : 1),
              let index = model.hoveredIndex, index < model.layout.positions.count,
              now() - hoverStartedAt >= 0.2
        else { return }
        // A flick aims by direction and may still be on its way: wait for a pause.
        if model.isFlicking, now() - (rest?.since ?? now()) < 0.2 { return }
        let count = pending.entries.count
        let note = !pending.canJump
            ? Loc.t("Click to allow Accessibility: then Rondelle shows titles and jumps to the window", "点击授权“辅助功能”，就能显示标题并直接跳到窗口")
            : count > (previews ? 3 * WindowCardLayout.maxPreviewLines : WindowCardLayout.maxRows) ? Self.scrollNote(count) : nil

        let visible = screen?.visibleFrame ?? screenFrame
        let origin = panelPoint(NSPoint(x: visible.minX, y: visible.maxY))
        guard let layout = WindowCardLayout(
            windowCount: count, hasNote: note != nil, index: index,
            icons: model.layout.positions.map { CGPoint(x: model.center.x + $0.x, y: model.center.y + $0.y) },
            bounds: CGRect(origin: origin, size: visible.size).insetBy(dx: 8, dy: 8), previews: previews, reach: model.layout.reach
        ) else {
            pendingCard = nil
            return
        }
        model.windows = pending.entries
        model.windowNote = note
        if model.isFlicking {
            let pointer = pointerLocation()
            approach = startOfApproach(to: layout, from: panelPoint(pointer))
            // Under the pointer, or so near that a trembling hand would reach it.
            listOpenedUnder = layout.distance(from: panelPoint(pointer)) < 12 ? pointer : nil
        }
        withAnimation(.easeOut(duration: 0.12)) { model.card = layout }
        guard layout.showsPreviews, let lookup = windowLookup else { return }
        loadPreviews(pending.entries.compactMap(\.windowID), lookup) { [weak self] id, image in self?.model.previews[id] = image }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard !isShowingMenu else { return }
        if now() < keepsOpenUntil {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isVisible else { return }
                // What is chosen next is meant for the app that has just come forward.
                if let front = NSWorkspace.shared.frontmostApplication, front != .current { self.frontApp = front }
                self.panel.makeKey()
            }
            return
        }
        hide(reason: "panel resigned key")
    }

    private func startMonitors() {
        stopMonitors()

        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible, !self.isShowingMenu else { return event }
            // Swallow every key while the ring is up, so nothing beeps.
            self.handleKey(event)
            return nil
        }

        // Clicks that land in other apps or on another display close the ring.
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.hide(reason: "click in another app")
        }
    }

    func handleKey(_ event: NSEvent) {
        let key = Int(event.keyCode)
        if key == kVK_Escape {
            // One step at a time: out of the search, out of a submenu, out of the ring.
            stepBack()
            return
        }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control])
        if modifiers == .command { return handleCommand(key) }
        guard modifiers.isEmpty else { return }
        if moveInList(key) { return }
        let count = model.items.count
        switch key {
        case kVK_Delete where !model.query.isEmpty:
            setQuery(String(model.query.dropLast()))
        case kVK_Space:
            if !model.query.isEmpty { setQuery(model.query + " ") } else if model.card != nil { enterList() }
        case kVK_LeftArrow: select(model.layout.index(from: model.hoveredIndex, direction: CGVector(dx: -1, dy: 0)))
        case kVK_RightArrow: select(model.layout.index(from: model.hoveredIndex, direction: CGVector(dx: 1, dy: 0)))
        case kVK_UpArrow: select(model.layout.index(from: model.hoveredIndex, direction: CGVector(dx: 0, dy: -1)))
        case kVK_DownArrow: select(model.layout.index(from: model.hoveredIndex, direction: CGVector(dx: 0, dy: 1)))
        case kVK_Tab:
            guard count > 0 else { return }
            let backward = event.modifierFlags.contains(.shift)
            select(model.hoveredIndex.map { ($0 + (backward ? count - 1 : 1)) % count } ?? (backward ? count - 1 : 0))
        case kVK_Return, kVK_ANSI_KeypadEnter:
            // Opens what is highlighted: a window in the list, or the app. With a file in hand, the drop decides.
            guard !openedDuringDrag else { return }
            if let row = model.hoveredRow, row < model.windows.count {
                open(model.windows[row])
            } else if let index = model.hoveredIndex, index < count {
                launch(model.items[index], fromKeyboard: true)
            }
        default:
            guard let typed = event.charactersIgnoringModifiers, !typed.isEmpty, !openedDuringDrag else { return }
            // 1–9 open the matching app in the ring. Once a search is under way they are part of it.
            if model.query.isEmpty, let n = Int(typed) {
                if (1...9).contains(n), n <= count { launch(model.items[n - 1], fromKeyboard: true) }
            } else if typed.allSatisfy({ $0.isLetter || $0.isNumber }) {
                setQuery(model.query + typed.lowercased())
            }
        }
    }

    // MARK: - Game controllers

    /// Highlights what a stick points at, all the way out for the outer ring. `direction` is at most 1 long, y downward.
    func aim(_ direction: CGVector) {
        guard isVisible, flick == nil else { return }
        let length = hypot(direction.dx, direction.dy)
        let radius = length > 0.85 ? model.layout.outerRadius : model.layout.innerRadius
        guard length > 0, let index = model.layout.index(toward: CGPoint(x: direction.dx / length * radius, y: direction.dy / length * radius)),
              index != model.hoveredIndex
        else { return }
        select(index)
    }

    func confirm() {
        guard isVisible, let index = model.hoveredIndex, index < model.items.count else { return }
        if let row = model.hoveredRow, row < model.windows.count { open(model.windows[row]) } else { launch(model.items[index], fromKeyboard: true) }
    }

    /// Out of a search or submenu, or closes the ring.
    func stepBack() {
        guard isVisible else { return }
        if !model.query.isEmpty { setQuery("") } else if !goBack() { hide(reason: "stepped back", immediately: true) }
    }

    private func setQuery(_ query: String) {
        guard !openedDuringDrag else { return }
        flick = nil
        model.isFlicking = false
        model.query = query.trimmingCharacters(in: .whitespaces).isEmpty ? "" : query
        refresh()
    }

    /// ⌘ and a key: what it does in any app, done to the highlighted app or window.
    private func handleCommand(_ key: Int) {
        switch key {
        case kVK_LeftArrow, kVK_ANSI_LeftBracket: if model.query.isEmpty { turnPage(forward: false) }
        case kVK_RightArrow, kVK_ANSI_RightBracket: if model.query.isEmpty { turnPage(forward: true) }
        case kVK_ANSI_Comma:
            hide(reason: "open settings", immediately: true)
            onOpenSettings?()
        case kVK_ANSI_W, kVK_ANSI_M:
            guard let row = model.hoveredRow, row < model.windows.count, model.windows[row].window != nil else { return }
            let window = model.windows[row]
            if key == kVK_ANSI_M { minimize([window]) } else if window.isClosable, !model.closing.contains(window.id) { close(window) }
        case kVK_ANSI_Q, kVK_ANSI_H:
            guard let index = model.hoveredIndex, index < model.items.count, model.items[index].slot == nil,
                  let app = AppProvider.runningApplication(for: model.items[index])
            else { return }
            if key == kVK_ANSI_H { app.hide() } else if app.bundleIdentifier != "com.apple.finder" { quit(app) }
        default: break
        }
    }

    // MARK: - Keys in the window list

    /// Whether the highlighted window was chosen with the keys, so that the arrows move among the windows.
    private var isInList: Bool { model.card != nil && model.hoveredRow != nil && keyboardPointer != nil }

    private func enterList() {
        guard !model.windows.isEmpty else { return }
        keyboardPointer = pointerLocation()
        model.hoveredRow = isInList ? nil : model.firstRow
    }

    /// True when the key was for the list.
    private func moveInList(_ key: Int) -> Bool {
        guard isInList, let card = model.card, let row = model.hoveredRow else { return false }
        let step: Int
        switch key {
        case kVK_LeftArrow: step = -1
        case kVK_RightArrow, kVK_Tab: step = 1
        case kVK_UpArrow: step = -card.columns
        case kVK_DownArrow: step = card.columns
        default: return false
        }
        // Out at the start goes back to the apps.
        guard row + step >= 0 else {
            model.hoveredRow = nil
            return true
        }
        let target = min(row + step, model.windows.count - 1)
        while target < model.firstRow { model.firstRow = max(model.firstRow - card.columns, 0) }
        while target >= model.firstRow + card.rowCount { model.firstRow += card.columns }
        model.hoveredRow = target
        return true
    }

    /// Highlights an app from the keyboard.
    private func select(_ index: Int?) {
        // With a file in hand the highlight shows where it would land, so it has to follow the pointer.
        guard let index, !openedDuringDrag else { return }
        let pointer = pointerLocation()
        keyboardPointer = pointer
        guard index != model.hoveredIndex else {
            if model.hoveredRow != nil { model.hoveredRow = nil }
            return
        }
        // The trackpad taps for the pointer's moves, not for keys.
        hoverPointer = pointer
        setHover(index)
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
