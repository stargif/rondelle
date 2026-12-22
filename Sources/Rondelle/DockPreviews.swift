import AppKit
import SwiftUI

/// Resting on an app in the Dock shows its windows, or what it is playing, right beside the icon.
final class DockPreviews {
    private let hover = DockHover()
    private let model = RingModel()
    private var panel: NSPanel?
    private var player: MediaPlayer?
    private var lookup: AppWindows.Lookup?
    private var timer: Timer?
    private var clicks: Any?
    /// The icon and the card, in screen coordinates, with whatever lies between them.
    private var zone = NSRect.zero
    private var leftAt: Date?
    private var app: URL?

    /// Not while the ring is open.
    var isAllowed: () -> Bool = { true }

    init() {
        hover.onHover = { [weak self] app, icon in self?.show(app, icon: icon) }
        hover.onLeave = { [weak self] in
            guard let self else { return }
            // Too late for a card that isn't up yet. One that is stays while the pointer goes over to it.
            if self.panel == nil { self.hide() }
        }
    }

    @discardableResult
    func start() -> Bool { hover.start() }

    func stop() {
        hover.stop()
        hide()
    }

    private func show(_ url: URL, icon: CGRect) {
        guard isAllowed(), app != url || panel == nil else { return }
        hide()
        guard let item = AppProvider.item(for: url, running: [], isPinned: false),
              let running = AppProvider.runningApplication(for: item),
              let screen = NSScreen.screens.first(where: { $0.frame.intersects(icon) })
        else { return }
        app = url
        let playable = ["com.apple.Music", "com.spotify.client"].contains(running.bundleIdentifier ?? "")
        lookup = AppWindows.load(pids: AppProvider.runningApplications(for: item).map(\.processIdentifier)) { [weak self] update in
            guard let self, self.app == url, case .entries(let entries, _) = update else { return }
            if playable, entries.count <= 1 { self.showMedia(icon: icon, on: screen) } else if !entries.isEmpty { self.showWindows(entries, icon: icon, on: screen) }
        }
    }

    // MARK: - Windows

    private func showWindows(_ entries: [WindowEntry], icon: CGRect, on screen: NSScreen) {
        // The card finds its own place beside an icon, measuring from the top left of the screen.
        let center = CGPoint(x: icon.midX - screen.frame.minX, y: screen.frame.maxY - icon.midY)
        let bounds = CGRect(origin: .zero, size: screen.frame.size).insetBy(dx: 4, dy: 4)
        let previews = Settings.shared.showPreviews && WindowPreviews.isAllowed
        guard let layout = WindowCardLayout(windowCount: entries.count, hasNote: false, index: 0, icons: [center], bounds: bounds, previews: previews,
                                            reach: max(icon.width, icon.height) / 2 + 4)
        else { return }
        model.windows = entries
        model.firstRow = 0
        model.hoveredRow = nil
        model.previews = [:]
        model.appearance = Settings.shared.appearance
        model.card = layout
        let view = DockCardView(rootView: AnyView(DockCard(model: model)))
        view.onMove = { [weak self] in self?.point(at: $0) }
        view.onClick = { [weak self] in self?.click(at: $0) }
        view.onScroll = { [weak self] in self?.scroll(by: $0) }
        let frame = NSRect(x: screen.frame.minX + layout.frame.minX, y: screen.frame.maxY - layout.frame.maxY, width: layout.frame.width, height: layout.frame.height)
        present(view, frame: frame, icon: icon)
        if layout.showsPreviews, let lookup {
            WindowPreviews.load(entries.compactMap(\.windowID), lookup: lookup) { [weak self] id, image in self?.model.previews[id] = image }
        }
    }

    /// Converts a point in the card's view, measured from its top left, to the card's own coordinates.
    private func row(at point: CGPoint) -> (row: Int, isOnClose: Bool)? {
        guard let card = model.card else { return nil }
        let point = CGPoint(x: point.x + card.frame.minX, y: point.y + card.frame.minY)
        guard let row = card.row(at: point), model.firstRow + row < model.windows.count else { return nil }
        return (model.firstRow + row, card.isOnCloseButton(point))
    }

    private func point(at point: CGPoint) {
        let target = row(at: point)
        model.hoveredRow = target?.row
        model.isOnCloseButton = target.map { $0.isOnClose && model.showsCloseButton($0.row) } ?? false
    }

    private func click(at point: CGPoint) {
        guard let target = row(at: point) else { return }
        let window = model.windows[target.row]
        guard target.isOnClose, window.window != nil, window.isClosable else {
            guard window.canOpen else {
                hide()
                return AppWindows.requestPermission()
            }
            AppWindows.jump(to: window)
            return hide()
        }
        model.closing.insert(window.id)
        let list = lookup
        AppWindows.close(window) { [weak self] result in
            // By now it may be another app's card.
            guard let self, let card = self.model.card, self.lookup === list else { return }
            self.model.closing.remove(window.id)
            switch result {
            case .closed:
                self.model.windows.removeAll { $0.id == window.id }
                self.model.hoveredRow = nil
                if self.model.windows.isEmpty { return self.hide() }
                self.model.firstRow = min(self.model.firstRow, card.lastFirstRow(of: self.model.windows.count))
            case .asking:
                AppWindows.jump(to: window)
                self.hide()
            case .stillOpen: break
            }
        }
    }

    private func scroll(by lines: Int) {
        guard let card = model.card else { return }
        model.firstRow = min(max(model.firstRow - lines * card.columns, 0), card.lastFirstRow(of: model.windows.count))
    }

    // MARK: - Music

    private func showMedia(icon: CGRect, on screen: NSScreen) {
        let player = MediaPlayer()
        self.player = player
        player.start()
        let size = MediaCard.size
        let visible = screen.frame
        // Toward the middle of the screen from wherever the Dock is.
        var frame = NSRect(x: icon.midX - size.width / 2, y: icon.maxY + 10, width: size.width, height: size.height)
        if icon.midX < visible.minX + 120, icon.minX - visible.minX < 20 { frame.origin = NSPoint(x: icon.maxX + 10, y: icon.midY - size.height / 2) }
        if visible.maxX - icon.maxX < 20 { frame.origin = NSPoint(x: icon.minX - 10 - size.width, y: icon.midY - size.height / 2) }
        frame.origin.x = min(max(frame.minX, visible.minX + 4), visible.maxX - 4 - size.width)
        frame.origin.y = min(max(frame.minY, visible.minY + 4), visible.maxY - 4 - size.height)
        present(NSHostingView(rootView: MediaCard(player: player)), frame: frame, icon: icon)
    }

    // MARK: - The panel

    private func present(_ view: NSView, frame: NSRect, icon: CGRect) {
        let panel = CardPanel(frame: frame, content: view)
        panel.orderFrontRegardless()
        self.panel = panel
        zone = frame.union(icon).insetBy(dx: -12, dy: -12)
        leftAt = nil
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.check() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // Clicking the icon, or anything else that isn't the card. Clicks on the card itself don't come through here.
        clicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.hide() }
    }

    /// Stays while the pointer is on the icon, the card or between them, and a moment longer.
    private func check() {
        if zone.contains(NSEvent.mouseLocation), isAllowed() { return leftAt = nil }
        guard let leftAt else { return self.leftAt = Date() }
        if Date().timeIntervalSince(leftAt) > 0.2 { hide() }
    }

    private func hide() {
        timer?.invalidate()
        timer = nil
        if let clicks { NSEvent.removeMonitor(clicks) }
        clicks = nil
        lookup?.cancel()
        lookup = nil
        player?.stop()
        player = nil
        panel?.orderOut(nil)
        panel = nil
        app = nil
        model.card = nil
        model.windows = []
        model.previews = [:]
        model.closing = []
    }
}

/// A small borderless panel that never takes the keyboard.
final class CardPanel: NSPanel {
    init(frame: NSRect, content: NSView) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        canHide = false
        acceptsMouseMovedEvents = true
        contentView = content
    }

    override var canBecomeKey: Bool { false }
}

private struct DockCard: View {
    @ObservedObject var model: RingModel

    var body: some View {
        if let card = model.card { WindowCard(model: model, layout: card) }
    }
}

private final class DockCardView: NSHostingView<AnyView> {
    var onMove: (CGPoint) -> Void = { _ in }
    var onClick: (CGPoint) -> Void = { _ in }
    var onScroll: (Int) -> Void = { _ in }
    private var scrolled: CGFloat = 0

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    private func point(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return isFlipped ? point : CGPoint(x: point.x, y: bounds.height - point.y)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseMoved(with event: NSEvent) { onMove(point(event)) }
    override func mouseExited(with event: NSEvent) { onMove(CGPoint(x: -1, y: -1)) }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { onClick(point(event)) }
    override func scrollWheel(with event: NSEvent) {
        scrolled += event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 40
        guard abs(scrolled) >= 40 else { return }
        onScroll(scrolled > 0 ? 1 : -1)
        scrolled = 0
    }
}

/// What is playing, in a panel of its own, opened from the ring.
final class MediaController {
    static let shared = MediaController()
    private var panel: NSPanel?
    private var player: MediaPlayer?
    private var monitors: [Any] = []

    func show() {
        close()
        let player = MediaPlayer()
        self.player = player
        player.start()
        let pointer = NSEvent.mouseLocation, size = MediaCard.size
        let visible = (NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let origin = NSPoint(x: min(max(pointer.x - size.width / 2, visible.minX + 8), visible.maxX - 8 - size.width),
                             y: min(max(pointer.y - size.height / 2, visible.minY + 8), visible.maxY - 8 - size.height))
        let panel = CardPanel(frame: NSRect(origin: origin, size: size), content: NSHostingView(rootView: MediaCard(player: player)))
        panel.orderFrontRegardless()
        self.panel = panel
        // A click anywhere else puts it away.
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in self?.close() }) { monitors.append(monitor) }
    }

    func close() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        player?.stop()
        player = nil
        panel?.orderOut(nil)
        panel = nil
    }
}
