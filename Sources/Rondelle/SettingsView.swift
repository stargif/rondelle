import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// The apps where the mouse doesn't open the ring, as shown and edited in Settings.
final class ExcludedAppsStore: ObservableObject {
    struct Entry: Identifiable {
        let id: String
        let name: String
        let icon: NSImage
    }

    @Published private(set) var entries: [Entry] = []
    private var observer: NSObjectProtocol?

    init() {
        reload()
        // The menu bar menu can change the list while Settings is open.
        observer = NotificationCenter.default.addObserver(forName: Settings.excludedAppsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.reload()
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    private func reload() {
        entries = Settings.shared.mouseExcludedApps.map { id in
            // An app that has been uninstalled is still listed, so it can be removed.
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
                return Entry(id: id, name: id, icon: NSWorkspace.shared.icon(for: .application))
            }
            return Entry(id: id, name: AppProvider.displayName(for: url), icon: AppProvider.icon(for: url.path))
        }
    }

    func remove(_ entry: Entry) {
        Settings.shared.setMouseExcluded(false, app: entry.id)
    }

    func addApps() {
        let panel = NSOpenPanel()
        panel.title = Loc.t("Don't Open with the Mouse in", "停用鼠标呼出的应用")
        panel.prompt = Loc.t("Add", "添加")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK else { return }
        for id in panel.urls.compactMap({ Bundle(url: $0)?.bundleIdentifier }) {
            Settings.shared.setMouseExcluded(true, app: id)
        }
    }
}

/// What the Settings window can ask the rest of the app to do.
struct SettingsActions {
    var applyTriggers: () -> Void = {}
    var toggleLaunchAtLogin: () -> Void = {}
    /// Everything was replaced by a file.
    var settingsReplaced: () -> Void = {}
    var sync = SettingsSync()
}

/// A setting that is written as soon as it changes.
@propertyWrapper
struct Setting<Value: Equatable>: DynamicProperty {
    @State private var value: Value
    private let path: ReferenceWritableKeyPath<Settings, Value>

    init(_ path: ReferenceWritableKeyPath<Settings, Value>) {
        self.path = path
        _value = State(initialValue: Settings.shared[keyPath: path])
    }

    var wrappedValue: Value {
        get { value }
        nonmutating set {
            value = newValue
            Settings.shared[keyPath: path] = newValue
        }
    }

    var projectedValue: Binding<Value> { Binding(get: { wrappedValue }, set: { wrappedValue = $0 }) }
}

struct SettingsView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case rings, opening, windows, looks, claude, general

        var id: String { rawValue }

        var title: String {
            switch self {
            case .rings: return Loc.t("Rings", "圆环")
            case .opening: return Loc.t("Opening", "呼出")
            case .windows: return Loc.t("Windows", "窗口")
            case .looks: return Loc.t("Appearance", "外观")
            case .claude: return "Claude"
            case .general: return Loc.t("General", "通用")
            }
        }

        var symbol: String {
            switch self {
            case .rings: return "circle.circle"
            case .opening: return "cursorarrow.motionlines"
            case .windows: return "macwindow.on.rectangle"
            case .looks: return "paintpalette"
            case .claude: return "sparkles"
            case .general: return "gearshape"
            }
        }
    }

    @ObservedObject var store: RingsStore
    @ObservedObject var excluded: ExcludedAppsStore
    let actions: SettingsActions
    @State var tab = Tab.rings

    @State private var hotKey = Settings.shared.hotKey
    @Setting(\.shakeEnabled) private var shakeEnabled
    @Setting(\.shakeSensitivity) private var shakeSensitivity
    @Setting(\.mouseButton) private var mouseButton
    @Setting(\.hotCorners) private var hotCorners
    @Setting(\.doubleTapKey) private var doubleTapKey
    @Setting(\.longPress) private var longPress
    @Setting(\.trackpadTap) private var trackpadTap
    @Setting(\.usesController) private var usesController
    @Setting(\.opensInCenter) private var opensInCenter
    @Setting(\.staysOpen) private var staysOpen
    @Setting(\.hapticLevel) private var hapticLevel
    @Setting(\.playsSounds) private var playsSounds
    @Setting(\.showWindows) private var showWindows
    @Setting(\.showPreviews) private var showPreviews
    @Setting(\.hoverOpen) private var hoverOpen
    @Setting(\.switcherEnabled) private var switcherEnabled
    @Setting(\.switcherReplacesCommandTab) private var replacesCommandTab
    @Setting(\.switcherStyle) private var switcherStyle
    @Setting(\.browserTabs) private var browserTabs
    @Setting(\.sidebarEdge) private var sidebarEdge
    @Setting(\.dockPreviews) private var dockPreviews
    @Setting(\.titleBarGestures) private var titleBarGestures
    @Setting(\.snapGap) private var snapGap
    @State private var isTrusted = AppWindows.canJump
    @State private var canCapture = WindowPreviews.isAllowed
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var layouts = WindowLayoutStore.shared.layouts
    @State private var syncFolder: String?
    @State private var isSyncPaused = false

    var body: some View {
        HStack(spacing: 0) {
            List(Tab.allCases, selection: Binding(get: { tab }, set: { if let new = $0 { tab = new } })) { tab in
                Label(tab.title, systemImage: tab.symbol).tag(tab)
            }
            .listStyle(.sidebar)
            .frame(width: 150)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: 700, height: 600)
        // The user may have just granted a permission, or changed the login item, in System Settings.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: WindowLayoutStore.changed)) { _ in layouts = WindowLayoutStore.shared.layouts }
        .onAppear(perform: refresh)
    }

    private func refresh() {
        isTrusted = AppWindows.canJump
        canCapture = WindowPreviews.isAllowed
        launchAtLogin = SMAppService.mainApp.status == .enabled
        syncFolder = actions.sync.folder
        isSyncPaused = actions.sync.isPaused
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .rings: RingsSettings(store: store, onHotKeysChanged: actions.applyTriggers).padding(20)
        case .opening: page { opening }
        case .windows: page { windows }
        case .looks: page { AppearanceSettings() }
        case .claude: page { ClaudeSettings(store: store) }
        case .general: page { general }
        }
    }

    private func page<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) { content() }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func permissionNote(_ text: String, request: @escaping () -> Void = AppWindows.requestPermission) -> some View {
        HStack {
            note(text)
            Spacer()
            Button(Loc.t("Allow…", "授权…")) { request() }
        }
    }

    private func appRow(name: String, icon: NSImage, isMissing: Bool = false, removeHelp: String, remove: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 22, height: 22)
                .opacity(isMissing ? 0.4 : 1)
            Text(name)
                .foregroundStyle(isMissing ? .secondary : .primary)
            if isMissing {
                Text(Loc.t("not found", "找不到")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(action: remove) {
                Image(systemName: "minus.circle.fill")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help(removeHelp)
        }
        .padding(.vertical, 2)
    }

    // MARK: - Ways to open the ring

    @ViewBuilder private var opening: some View {
        Toggle(Loc.t("Shake the mouse (also while dragging files, links or text)", "晃动鼠标（拖着文件、链接或文字时也可以）"), isOn: $shakeEnabled)
            .onChange(of: shakeEnabled) { _ in onTriggersChanged()
            }
        Picker(Loc.t("Sensitivity", "灵敏度"), selection: $shakeSensitivity) {
            Text(Loc.t("Low", "低")).tag(ShakeDetector.Sensitivity.low)
            Text(Loc.t("Medium", "中")).tag(ShakeDetector.Sensitivity.medium)
            Text(Loc.t("High", "高")).tag(ShakeDetector.Sensitivity.high)
        }
        .pickerStyle(.segmented)
        .disabled(!shakeEnabled)
        .onChange(of: shakeSensitivity) { _ in onTriggersChanged()
        }

        Divider()

        Grid(alignment: .leading, verticalSpacing: 10) {
            GridRow {
                Text(Loc.t("Keyboard shortcut", "快捷键"))
                KeyRecorder(combo: $hotKey, requiresSystemWide: true, owner: { ShortcutOwner.name(of: $0, except: nil) })
                    .onChange(of: hotKey) { value in
                        Settings.shared.hotKey = value
                        onTriggersChanged()
                    }
            }
            GridRow {
                Text(Loc.t("Tap a key twice", "双击修饰键"))
                Picker("", selection: $doubleTapKey) {
                    Text(Loc.t("Off", "关闭")).tag(String?.none)
                    ForEach(ModifierKey.allCases, id: \.rawValue) { Text($0.title).tag(String?.some($0.rawValue)) }
                }
                .labelsHidden().frame(width: 170, alignment: .leading)
            }
            GridRow {
                Text(Loc.t("Mouse button", "鼠标按键"))
                Picker(Loc.t("Mouse button", "鼠标按键"), selection: $mouseButton) {
                    Text(Loc.t("Off", "关闭")).tag(Settings.MouseButton.off)
                    Text(Loc.t("Middle button", "中键")).tag(Settings.MouseButton.middle)
                    Text(Loc.t("Side button, back", "侧键（后退）")).tag(Settings.MouseButton.back)
                    Text(Loc.t("Side button, forward", "侧键（前进）")).tag(Settings.MouseButton.forward)
                }
                .labelsHidden()
                .frame(width: 170, alignment: .leading)
                .onChange(of: mouseButton) { _ in onTriggersChanged()
                }
            }
            GridRow {
                Text(Loc.t("Hold the left button", "长按左键"))
                Picker("", selection: $longPress) {
                    Text(Loc.t("Off", "关闭")).tag(0.0)
                    ForEach([0.5, 0.8, 1.2], id: \.self) { Text(Loc.t("\($0.formatted()) seconds", "\($0.formatted()) 秒")).tag($0) }
                }
                .labelsHidden().frame(width: 170, alignment: .leading)
            }
            GridRow {
                Text(Loc.t("Tap the trackpad", "轻点触控板"))
                Picker("", selection: $trackpadTap) {
                    Text(Loc.t("Off", "关闭")).tag(0)
                    Text(Loc.t("Three fingers", "三指")).tag(3)
                    Text(Loc.t("Four fingers", "四指")).tag(4)
                }
                .labelsHidden().frame(width: 170, alignment: .leading)
                .disabled(!TrackpadTapTrigger.isAvailable)
            }
            GridRow {
                Text(Loc.t("Screen corners", "屏幕角"))
                HStack(spacing: 10) {
                    ForEach(HotCorners.Corner.allCases, id: \.rawValue) { corner in
                        Toggle(corner.title, isOn: Binding(get: { hotCorners.contains(corner.rawValue) }, set: { on in
                            hotCorners = hotCorners.filter { $0 != corner.rawValue } + (on ? [corner.rawValue] : [])
                        }))
                    }
                }
            }
        }
        .onChange(of: [doubleTapKey ?? "", "\(longPress)", "\(trackpadTap)", hotCorners.joined()]) { _ in onTriggersChanged() }
        if mouseButton != .off {
            if isTrusted {
                note(Loc.t("The button then no longer does what it did in other apps, such as closing a tab or going back.",
                           "这个键在其他应用里原来的作用（比如关标签页、后退）会失效。"))
            } else {
                permissionNote(Loc.t("To use a mouse button, Rondelle needs Accessibility.", "使用鼠标按键需要“辅助功能”权限。"))
            }
        }
        if hotKey != nil || mouseButton != .off {
            note(Loc.t("Press once to open the ring. Or hold, flick toward an app and let go. Pause on the app to pick one of its windows.",
                       "按一下打开圆环。也可以按住不放，朝应用的方向一甩，松手就打开；停一下，还能移到它的某个窗口上再松手。"))
        }

        if doubleTapKey != nil || longPress > 0, !isTrusted {
            permissionNote(Loc.t("Tapping a key twice and holding the left button work best with Accessibility.", "双击修饰键和长按左键需要“辅助功能”权限才能完整工作。"))
        }
        Toggle(Loc.t("Use a game controller: the menu button opens the ring, a stick aims", "使用游戏手柄：菜单键呼出，摇杆选择"), isOn: $usesController)
            .onChange(of: usesController) { _ in onTriggersChanged() }

        Divider()

        Toggle(Loc.t("Open in the middle of the screen", "在屏幕中央打开"), isOn: $opensInCenter)
        Toggle(Loc.t("Stay open after choosing something", "选中后不关闭圆环"), isOn: $staysOpen)
        note(Loc.t("Or hold ⇧ while clicking to keep it open just this once. Type to search, scroll to change rings.",
                   "也可以按住 ⇧ 再点击，只保留这一次。直接打字可以搜索，滚动可以切换圆环。"))

        Divider()

        HStack {
            note(Loc.t("Don't open with the mouse in these apps, such as games. The keyboard shortcut still works.",
                       "在这些应用里（比如游戏）停用鼠标呼出，快捷键仍然可用。"))
            Spacer()
            Button(Loc.t("Add…", "添加…")) { excluded.addApps() }
        }
        if !excluded.entries.isEmpty {
            ForEach(excluded.entries) { entry in
                appRow(name: entry.name, icon: entry.icon,
                       removeHelp: Loc.t("Open with the mouse here again", "恢复鼠标呼出")) { excluded.remove(entry) }
            }
        }
    }

    private func onTriggersChanged() { actions.applyTriggers() }

    // MARK: - Windows

    @ViewBuilder private var windows: some View {
        Toggle(Loc.t("Show an app's windows on hover", "悬停时显示应用开着的窗口"), isOn: $showWindows)
        if showWindows {
            if isTrusted {
                note(Loc.t("Click a window to go to it, or × to close it.", "点窗口跳过去，点 × 关闭它。"))
            } else {
                permissionNote(Loc.t("To show titles, and to go to or close a window, Rondelle needs Accessibility.",
                                     "要显示标题、跳到或关闭指定窗口，需要“辅助功能”权限。"))
            }
        }

        if showWindows {
            Toggle(Loc.t("Show pictures of the windows", "显示窗口预览图"), isOn: $showPreviews)
            if showPreviews, !canCapture {
                permissionNote(Loc.t("Previews need Screen Recording. Pictures stay in memory and never leave this Mac.",
                                     "预览图需要“屏幕录制”权限。图片只留在内存里，不会离开这台 Mac。"), request: WindowPreviews.requestPermission)
            }
        }

        Divider()

        Picker(Loc.t("Open by resting on it", "停留自动打开"), selection: $hoverOpen) {
            Text(Loc.t("Off", "关")).tag(Settings.HoverOpen.off)
            Text(Loc.t("Fast", "快")).tag(Settings.HoverOpen.fast)
            Text(Loc.t("Medium", "中")).tag(Settings.HoverOpen.medium)
            Text(Loc.t("Slow", "慢")).tag(Settings.HoverOpen.slow)
        }
        .pickerStyle(.segmented)
        if hoverOpen != .off {
            note(Loc.t("Rest on a running app to open it, no click. With several windows, rest on the one you want.",
                       "停在正在运行的应用上，不用点击就打开。有多个窗口时会先列出来，停在哪个上就打开哪个。"))
        }

        Divider()

        Toggle(Loc.t("Switch windows with ⌥Tab", "用 ⌥Tab 切换所有窗口"), isOn: $switcherEnabled)
        if switcherEnabled {
            Toggle(Loc.t("Use ⌘Tab for it too", "同时接管 ⌘Tab"), isOn: $replacesCommandTab)
            Picker(Loc.t("Show", "显示方式"), selection: $switcherStyle) {
                Text(Loc.t("Previews", "预览图")).tag("previews")
                Text(Loc.t("Icons", "图标")).tag("icons")
                Text(Loc.t("Titles", "标题")).tag("titles")
            }
            .pickerStyle(.segmented)
            Toggle(Loc.t("Include browser tabs", "包含浏览器标签页"), isOn: $browserTabs)
            if browserTabs { note(Loc.t("macOS will ask to let Rondelle control each browser. If you said no, change it in System Settings → Privacy & Security → Automation.", "macOS 会询问是否允许 Rondelle 控制各个浏览器。如果曾选择不允许，可以在系统设置 → 隐私与安全性 → 自动化里改。")) }
        }
        Toggle(Loc.t("Show windows when resting on an app in the Dock", "停在程序坞图标上时显示窗口"), isOn: $dockPreviews)
        Toggle(Loc.t("Swipe on a title bar to arrange the window", "在标题栏上双指轻扫来排列窗口"), isOn: $titleBarGestures)
        if titleBarGestures {
            note(Loc.t("Left or right for half the screen, up to fill it, down to minimize.", "左右轻扫占半屏，向上铺满，向下最小化。"))
        }
        Picker(Loc.t("Window list at the screen edge", "屏幕边缘的窗口列表"), selection: $sidebarEdge) {
            Text(Loc.t("Off", "关")).tag(String?.none)
            Text(Loc.t("Left", "左")).tag(String?.some("left"))
            Text(Loc.t("Right", "右")).tag(String?.some("right"))
        }
        .pickerStyle(.segmented)
        if !isTrusted, switcherEnabled || dockPreviews || titleBarGestures || sidebarEdge != nil {
            permissionNote(Loc.t("These need Accessibility.", "这些功能需要“辅助功能”权限。"))
        }
        Stepper(Loc.t("Gap around arranged windows: \(Int(snapGap)) pt", "排列窗口时的间距：\(Int(snapGap)) 点"), value: $snapGap, in: 0...40, step: 2)
            .onChange(of: "\(switcherEnabled)\(replacesCommandTab)\(switcherStyle)\(browserTabs)\(dockPreviews)\(titleBarGestures)\(sidebarEdge ?? "")\(snapGap)") { _ in onTriggersChanged() }

        Divider()

        HStack {
            Text(Loc.t("Window layouts", "窗口布局"))
            Spacer()
            Button(Loc.t("Save Current Layout", "保存当前布局")) { saveLayout() }
        }
        note(Loc.t("Remembers where the windows on this desktop are. Add a layout to a ring to bring it back.",
                   "记住当前桌面上各窗口的位置。把布局加到圆环里，就能一键恢复。"))
        ForEach(layouts) { layout in
            HStack {
                TextField("", text: Binding(get: { layout.name }, set: { name in
                    var layout = layout
                    layout.name = name
                    WindowLayoutStore.shared.update(layout)
                }))
                .textFieldStyle(.roundedBorder).frame(width: 200)
                Text(Loc.t("\(layout.entries.count) windows", "\(layout.entries.count) 个窗口")).foregroundStyle(.secondary)
                Spacer()
                Button { WindowLayoutStore.shared.remove(layout.id) } label: { Image(systemName: "minus.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).help(Loc.t("Delete layout", "删除布局"))
            }
        }
    }

    private func saveLayout() {
        guard isTrusted else { return AppWindows.requestPermission() }
        let layout = WindowLayouts.capture(name: Loc.t("Layout \(layouts.count + 1)", "布局 \(layouts.count + 1)"))
        guard !layout.entries.isEmpty else { return NSSound.beep() }
        WindowLayoutStore.shared.update(layout)
    }

    // MARK: - Feedback, login and files

    @ViewBuilder private var general: some View {
        Picker(Loc.t("Trackpad haptics", "触控板触动反馈"), selection: $hapticLevel) {
            Text(Loc.t("Off", "关")).tag(Haptics.Level.off)
            Text(Loc.t("Light", "轻")).tag(Haptics.Level.light)
            Text(Loc.t("Medium", "中")).tag(Haptics.Level.medium)
            Text(Loc.t("Strong", "强")).tag(Haptics.Level.strong)
        }
        .pickerStyle(.segmented)
        .onChange(of: hapticLevel) { level in
            // Let the user feel the choice, a moment after the click's own tap.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { Haptics.tap(level) }
        }
        Toggle(Loc.t("Play sounds", "播放音效"), isOn: $playsSounds)
        Toggle(Loc.t("Launch at login", "开机自动启动"), isOn: Binding(
            get: { launchAtLogin },
            set: { _ in
                actions.toggleLaunchAtLogin()
                launchAtLogin = SMAppService.mainApp.status == .enabled
            }
        ))

        Divider()

        HStack {
            Text(Loc.t("All settings", "全部设置"))
            Spacer()
            Button(Loc.t("Export…", "导出…")) { SettingsFiles.save(name: "Rondelle") { try SettingsTransfer.export() } }
            Button(Loc.t("Import…", "导入…")) { importSettings() }
        }
        HStack {
            Text(Loc.t("Keep Macs in sync", "在多台 Mac 间同步"))
            Spacer()
            if let syncFolder {
                Text(FileManager.default.displayName(atPath: syncFolder)).foregroundStyle(.secondary)
                Button(Loc.t("Stop", "停止")) { setSync(nil) }
            } else {
                Button(Loc.t("Choose Folder…", "选择文件夹…")) { chooseSyncFolder() }
            }
        }
        if syncFolder != nil, isSyncPaused {
            HStack {
                Text(Loc.t("Paused: you turned down what another Mac sent.", "已暂停：你拒绝了另一台 Mac 发来的设置。")).foregroundStyle(.orange)
                Spacer()
                Button(Loc.t("Use This Mac's", "使用这台 Mac 的")) { setSync(syncFolder, keepingMine: true) }
            }
        }
        note(Loc.t("Uses a file in a folder that iCloud Drive, Dropbox or another service syncs. Your Claude API key is never included.",
                   "通过 iCloud 云盘、Dropbox 等同步的文件夹里的一个文件来同步，不包含你的 Claude API 密钥。"))
            .onReceive(NotificationCenter.default.publisher(for: SettingsSync.stateChanged)) { _ in isSyncPaused = actions.sync.isPaused }
    }

    private func importSettings() {
        SettingsFiles.open { data in
            let contents = try SettingsTransfer.read(data)
            guard SettingsFiles.confirmScripts(contents.scripts) else { return }
            let alert = NSAlert()
            alert.messageText = Loc.t("Replace all current settings?", "替换当前的全部设置？")
            alert.informativeText = Loc.t("Export them first if you want to keep a copy.", "如果想保留一份，请先导出。")
            alert.addButton(withTitle: Loc.t("Replace", "替换"))
            alert.addButton(withTitle: Loc.t("Cancel", "取消"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            SettingsTransfer.apply(contents)
            actions.settingsReplaced()
        }
    }

    private func chooseSyncFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard SettingsSync.hasSettings(in: url.path) else { return setSync(url.path) }
        let alert = NSAlert()
        alert.messageText = Loc.t("This folder already has Rondelle settings", "这个文件夹里已有 Rondelle 的设置")
        alert.informativeText = Loc.t("Which ones do you want to keep?", "要保留哪一份？")
        alert.addButton(withTitle: Loc.t("Use Those in the Folder", "使用文件夹里的"))
        alert.addButton(withTitle: Loc.t("Use This Mac's", "使用这台 Mac 的"))
        alert.addButton(withTitle: Loc.t("Cancel", "取消"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: setSync(url.path)
        case .alertSecondButtonReturn: setSync(url.path, keepingMine: true)
        default: break
        }
    }

    private func setSync(_ folder: String?, keepingMine: Bool = false) {
        actions.sync.folder = folder
        syncFolder = folder
        actions.sync.start(keepingMine: keepingMine)
    }
}

/// Owns the Settings window. Rondelle has no Dock icon, so it brings itself forward when the window opens
/// and steps back (returning focus to the previous app) when it closes.
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let store = RingsStore()
    private let excluded = ExcludedAppsStore()
    private let actions: SettingsActions

    init(actions: SettingsActions) {
        self.actions = actions
        super.init()
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.hide(nil)
    }

    func show() {
        if window == nil {
            let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = Loc.t("Rondelle Settings", "Rondelle 设置")
            window.isReleasedWhenClosed = false
            window.delegate = self
            self.window = window
            fill()
            window.center()
        }
        store.reload()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Starts the page over, for when the settings were replaced as a whole.
    func fill() {
        window?.contentViewController = NSHostingController(rootView: SettingsView(store: store, excluded: excluded, actions: actions))
    }
}
