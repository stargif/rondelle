import AppKit
import SwiftUI

/// One app and its windows in the sidebar.
struct WindowSidebarGroup: Identifiable {
    let app: SwitcherApp
    let windows: [SwitcherEntry]
    var id: pid_t { app.pid }

    /// In the order the apps were started and each app lists its windows. Not by last use, or everything would change
    /// places with each click.
    static func all(apps: [SwitcherApp], entries: (SwitcherApp) -> [SwitcherEntry]) -> [WindowSidebarGroup] {
        apps.compactMap { app in
            let windows = entries(app).filter { $0.kind == .window }
            return windows.isEmpty ? nil : WindowSidebarGroup(app: app, windows: windows)
        }
    }
}

final class WindowSidebarModel: ObservableObject {
    @Published var groups: [WindowSidebarGroup] = []
    @Published var isExpanded = false
    /// The window used last.
    @Published var current: CGWindowID?
    var edge = WindowSidebar.Edge.left
    var onChoose: ((SwitcherEntry) -> Void)?
}

/// A slim strip at the edge of the main display with all open windows. Shows icons only until the pointer is on it.
final class WindowSidebar: NSObject {
    static let shared = WindowSidebar()

    enum Edge: String, CaseIterable { case left, right }

    static let slimWidth: CGFloat = 40, fullWidth: CGFloat = 250
    static let rowHeight: CGFloat = 28, groupGap: CGFloat = 6, padding: CGFloat = 6

    private let store: SwitcherStore
    private let model = WindowSidebarModel()
    private var panel: NSPanel?
    private var expansion: DispatchWorkItem?
    private var refreshTimer: Timer?
    private var screenObserver: NSObjectProtocol?

    init(store: SwitcherStore = .shared) {
        self.store = store
        super.init()
        store.observe { [weak self] _ in self?.update() }
        model.onChoose = { SwitcherController.shared.go(to: $0) }
    }

    func start(edge: Edge) {
        model.edge = edge
        store.startTracking()
        if panel == nil {
            panel = makePanel()
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in self?.place() }
            // Titles change, and windows open and close, without anyone saying so. That happens mostly in the app in
            // front; the others are looked up when the pointer arrives.
            let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
                guard let self, let front = NSWorkspace.shared.frontmostApplication?.processIdentifier,
                      self.store.apps.contains(where: { $0.pid == front })
                else { return }
                self.store.refresh([front])
            }
            timer.tolerance = 2
            RunLoop.main.add(timer, forMode: .common)
            refreshTimer = timer
        }
        update()
        place()
        panel?.orderFrontRegardless()
    }

    func stop() {
        expansion?.cancel()
        refreshTimer?.invalidate()
        refreshTimer = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        panel?.orderOut(nil)
        panel = nil
        model.isExpanded = false
    }

    private func makePanel() -> NSPanel {
        // Borderless, so it never takes the keyboard.
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        // Closing Settings hides Rondelle, but not this.
        panel.canHide = false
        panel.isMovable = false
        panel.animationBehavior = .none
        let view = SidebarHostingView(rootView: WindowSidebarView(model: model))
        // The panel's size is decided here, not by what is in it.
        view.sizingOptions = []
        view.onHover = { [weak self] in self?.pointerIsInside($0) }
        panel.contentView = view
        return panel
    }

    /// Passing by on the way to a scroll bar doesn't open it, and slipping off for a moment doesn't close it.
    private func pointerIsInside(_ isInside: Bool) {
        expansion?.cancel()
        guard isInside != model.isExpanded else { return }
        if isInside {
            store.reloadApps()
            store.refreshAll()
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.model.isExpanded = isInside
            self.place()
        }
        expansion = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (isInside ? 0.15 : 0.35), execute: work)
    }

    private func update() {
        guard panel != nil else { return }
        model.groups = WindowSidebarGroup.all(apps: store.apps, entries: store.entries(for:))
        if model.current != store.usage.current { model.current = store.usage.current }
        place()
    }

    private func place() {
        guard let panel, let screen = NSScreen.screens.first else { return }
        let frame = Self.frame(groups: model.groups.map(\.windows.count), edge: model.edge, isExpanded: model.isExpanded, screen: screen.visibleFrame)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        panel.alphaValue = model.groups.isEmpty ? 0 : 1
    }

    /// As high as its contents, in the middle of the edge.
    static func frame(groups: [Int], edge: Edge, isExpanded: Bool, screen: NSRect) -> NSRect {
        let contents = CGFloat(groups.reduce(0, +)) * rowHeight + CGFloat(max(groups.count - 1, 0)) * groupGap + 2 * padding
        let height = min(contents, screen.height - 20), width = isExpanded ? fullWidth : slimWidth
        return NSRect(x: edge == .left ? screen.minX : screen.maxX - width, y: (screen.midY - height / 2).rounded(), width: width, height: height)
    }
}

/// Tells when the pointer comes and goes, also while Rondelle isn't the active app, and takes the first click.
private final class SidebarHostingView: NSHostingView<WindowSidebarView> {
    var onHover: ((Bool) -> Void)?
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: ["sidebar": true])
        addTrackingArea(area)
        tracking = area
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseEntered(with event: NSEvent) {
        if event.trackingArea === tracking { onHover?(true) } else { super.mouseEntered(with: event) }
    }

    override func mouseExited(with event: NSEvent) {
        if event.trackingArea === tracking { onHover?(false) } else { super.mouseExited(with: event) }
    }
}

/// Every window has its row whether or not the titles show, so nothing moves when they appear.
struct WindowSidebarView: View {
    @ObservedObject var model: WindowSidebarModel

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: WindowSidebar.groupGap) {
                ForEach(model.groups) { group in
                    VStack(spacing: 0) {
                        ForEach(Array(group.windows.enumerated()), id: \.element.id) { offset, entry in
                            row(entry, isFirst: offset == 0)
                        }
                    }
                }
            }
            .padding(.vertical, WindowSidebar.padding)
        }
        .background(shape.fill(.regularMaterial))
        .clipShape(shape)
    }

    private var shape: some Shape { SidebarShape(edge: model.edge) }

    private func row(_ entry: SwitcherEntry, isFirst: Bool) -> some View {
        Button { model.onChoose?(entry) } label: {
            HStack(spacing: 8) {
                Group {
                    if isFirst, let icon = entry.icon {
                        Image(nsImage: icon).resizable().interpolation(.high).frame(width: 22, height: 22)
                    } else {
                        // Further windows of the same app.
                        Circle().fill(Color.primary.opacity(0.35)).frame(width: 5, height: 5)
                    }
                }
                .frame(width: 24)
                if model.isExpanded {
                    Text(entry.displayTitle).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    if let label = entry.label {
                        Text(label).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).fixedSize()
                    }
                }
            }
            .padding(.horizontal, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: WindowSidebar.rowHeight)
            .opacity(entry.window?.isMinimized == true || entry.app.isHidden ? 0.6 : 1)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(isCurrent(entry) ? 0.13 : 0)).padding(.horizontal, 3))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(entry.title.isEmpty ? entry.appName : "\(entry.appName), \(entry.title)")
    }

    private func isCurrent(_ entry: SwitcherEntry) -> Bool {
        guard let current = model.current else { return false }
        return entry.window?.windowID == current
    }
}

/// Round on the side away from the screen's edge, straight along it.
private struct SidebarShape: Shape {
    let edge: WindowSidebar.Edge

    func path(in rect: CGRect) -> Path {
        let radius: CGFloat = 12
        let wide = CGRect(x: rect.minX - (edge == .left ? radius : 0), y: rect.minY, width: rect.width + radius, height: rect.height)
        return Path(roundedRect: wide, cornerRadius: radius)
    }
}
