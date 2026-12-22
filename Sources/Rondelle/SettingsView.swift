import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// The list of apps in the ring, as shown and edited in Settings.
final class RingAppsStore: ObservableObject {
    struct Entry: Identifiable {
        let id: String
        let path: String
        let name: String
        let icon: NSImage
        /// The app isn't at this path right now (e.g. it's on a disconnected drive). Kept, but shown dimmed.
        let isMissing: Bool
    }

    @Published private(set) var entries: [Entry] = []
    @Published private(set) var followsDock = true
    @Published var showRunning = Settings.shared.showRunning {
        didSet { Settings.shared.showRunning = showRunning }
    }

    private var observer: NSObjectProtocol?

    init() {
        reload()
        // The ring's right-click menu can change the list while Settings is open.
        observer = NotificationCenter.default.addObserver(forName: Settings.ringAppsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.reload()
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func reload() {
        followsDock = Settings.shared.customApps == nil
        // One entry per pinned path, missing apps included, so list positions match the saved list exactly.
        var seen = Set<String>()
        entries = AppProvider.pinnedPaths().compactMap { path in
            let url = URL(fileURLWithPath: path)
            let id = AppProvider.key(for: url)
            guard seen.insert(id).inserted else { return nil }
            let exists = FileManager.default.fileExists(atPath: path)
            return Entry(id: id, path: path, name: AppProvider.displayName(for: url),
                         icon: AppProvider.icon(for: path), isMissing: !exists)
        }
    }

    func move(from source: IndexSet, to destination: Int) {
        var paths = entries.map(\.path)
        paths.move(fromOffsets: source, toOffset: destination)
        Settings.shared.customApps = paths
    }

    func remove(_ entry: Entry) {
        AppProvider.unpin(id: entry.id)
    }

    func addApps() {
        let panel = NSOpenPanel()
        panel.title = Loc.t("Add Apps to Rondelle", "添加应用到 Rondelle")
        panel.prompt = Loc.t("Add", "添加")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK else { return }
        AppProvider.pin(panel.urls)
    }

    func useDockApps() {
        Settings.shared.customApps = nil
    }
}

struct SettingsView: View {
    @ObservedObject var store: RingAppsStore
    let onTriggersChanged: () -> Void
    let onToggleLaunchAtLogin: () -> Void

    @State private var hotKeyID = Settings.shared.hotKeyID
    @State private var shakeEnabled = Settings.shared.shakeEnabled
    @State private var hapticLevel = Settings.shared.hapticLevel
    @State private var showWindows = Settings.shared.showWindows
    @State private var canJump = AppWindows.canJump
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Apps
            Text(Loc.t("Apps in the Ring", "圆环里的应用")).font(.headline)
            Text(store.followsDock
                 ? Loc.t("Following your Dock. Reorder, add or remove apps to make your own ring.",
                         "目前跟随程序坞。拖动排序、添加或移除应用，就会变成你自己的圆环。")
                 : Loc.t("Your own ring. Drag to reorder.", "你自己的圆环，可以拖动排序。"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            List {
                ForEach(store.entries) { entry in
                    HStack(spacing: 10) {
                        Image(nsImage: entry.icon)
                            .resizable()
                            .frame(width: 22, height: 22)
                            .opacity(entry.isMissing ? 0.4 : 1)
                        Text(entry.name)
                            .foregroundStyle(entry.isMissing ? .secondary : .primary)
                        if entry.isMissing {
                            Text(Loc.t("not found", "找不到")).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            store.remove(entry)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help(Loc.t("Remove from the ring", "从圆环中移除"))
                    }
                    .padding(.vertical, 2)
                }
                .onMove(perform: store.move)
            }
            .frame(minHeight: 220)

            if store.entries.count > AppProvider.maxItems {
                Text(Loc.t("Only the first \(AppProvider.maxItems) apps fit in the ring.",
                           "圆环最多放 \(AppProvider.maxItems) 个应用，排在后面的不会显示。"))
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack {
                Button(Loc.t("Add Apps…", "添加应用…")) { store.addApps() }
                Button(Loc.t("Use Dock Apps", "恢复为程序坞应用")) { store.useDockApps() }
                    .disabled(store.followsDock)
                Spacer()
            }

            Toggle(Loc.t("Also show other running apps", "同时显示其他正在运行的应用"), isOn: $store.showRunning)

            Divider()

            // How to open
            Text(Loc.t("Open Rondelle", "呼出方式")).font(.headline)
            Toggle(Loc.t("Shake the mouse (also while dragging a file)", "晃动鼠标（拖着文件时也可以）"), isOn: $shakeEnabled)
                .onChange(of: shakeEnabled) { value in
                    Settings.shared.shakeEnabled = value
                    onTriggersChanged()
                }
            Picker(Loc.t("Keyboard shortcut", "快捷键"), selection: $hotKeyID) {
                ForEach(HotKeyPreset.all, id: \.id) { preset in
                    Text(preset.display).tag(preset.id)
                }
                Text(Loc.t("Off", "关闭")).tag(HotKeyPreset.offID)
            }
            .frame(maxWidth: 260)
            .onChange(of: hotKeyID) { value in
                Settings.shared.hotKeyID = value
                onTriggersChanged()
            }
            if hotKeyID != HotKeyPreset.offID {
                Text(Loc.t("Tap it to open the ring. Or hold it, flick toward an app and let go.",
                           "按一下打开圆环。也可以按住不放，朝应用的方向一甩，松手就打开。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            Toggle(Loc.t("Show an app's windows on hover", "悬停时显示应用开着的窗口"), isOn: $showWindows)
                .onChange(of: showWindows) { Settings.shared.showWindows = $0 }
            if showWindows, !canJump {
                HStack {
                    Text(Loc.t("To show titles and jump to a window, Rondelle needs Accessibility.", "要显示标题并跳到指定窗口，需要“辅助功能”权限。"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(Loc.t("Allow…", "授权…")) { AppWindows.requestPermission() }
                }
            }
            Picker(Loc.t("Trackpad haptics", "触控板触动反馈"), selection: $hapticLevel) {
                Text(Loc.t("Off", "关")).tag(Haptics.Level.off)
                Text(Loc.t("Light", "轻")).tag(Haptics.Level.light)
                Text(Loc.t("Medium", "中")).tag(Haptics.Level.medium)
                Text(Loc.t("Strong", "强")).tag(Haptics.Level.strong)
            }
            .pickerStyle(.segmented)
            .onChange(of: hapticLevel) { level in
                Settings.shared.hapticLevel = level
                // Let the user feel the choice, a moment after the click's own tap.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { Haptics.tap(level) }
            }
            Toggle(Loc.t("Launch at login", "开机自动启动"), isOn: Binding(
                get: { launchAtLogin },
                set: { _ in
                    onToggleLaunchAtLogin()
                    launchAtLogin = SMAppService.mainApp.status == .enabled
                }
            ))
        }
        .padding(20)
        .frame(width: 400)
        // The user may have just granted the permission in System Settings.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            canJump = AppWindows.canJump
        }
        .onAppear {
            store.reload()
            hotKeyID = Settings.shared.hotKeyID
            shakeEnabled = Settings.shared.shakeEnabled
            hapticLevel = Settings.shared.hapticLevel
            showWindows = Settings.shared.showWindows
            canJump = AppWindows.canJump
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

/// Owns the Settings window. Rondelle has no Dock icon, so it brings itself forward when the window opens
/// and steps back (returning focus to the previous app) when it closes.
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let store = RingAppsStore()
    private let onTriggersChanged: () -> Void
    private let onToggleLaunchAtLogin: () -> Void

    init(onTriggersChanged: @escaping () -> Void, onToggleLaunchAtLogin: @escaping () -> Void) {
        self.onTriggersChanged = onTriggersChanged
        self.onToggleLaunchAtLogin = onToggleLaunchAtLogin
        super.init()
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.hide(nil)
    }

    func show() {
        if window == nil {
            let view = SettingsView(store: store, onTriggersChanged: onTriggersChanged, onToggleLaunchAtLogin: onToggleLaunchAtLogin)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = Loc.t("Rondelle Settings", "Rondelle 设置")
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        store.reload()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
