import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let settings = Settings.shared
    private let ring = RingController()
    private let shake = ShakeDetector()
    private let mouseButton = MouseButtonTrigger()
    private lazy var features = Features(ring: ring)
    private var statusItem: NSStatusItem?
    private lazy var settingsWindow = SettingsWindowController(
        actions: SettingsActions(
            applyTriggers: { [weak self] in self?.applyTriggers(reportConflict: true) },
            toggleLaunchAtLogin: { [weak self] in self?.toggleLaunchAtLogin() },
            settingsReplaced: { [weak self] in self?.features.settingsWereReplaced() },
            sync: features.sync
        )
    )

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "circle.circle", accessibilityDescription: "Rondelle")
            button.image?.isTemplate = true
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item

        ring.shortcutIsHeld = { [weak self] in
            self?.mouseButton.isDown == true || self?.features.isTriggerHeld == true || self?.heldModifiers == true || Settings.shared.hotKey?.modifiersAreHeld ?? false
        }
        ring.onOpenSettings = { [weak self] in self?.settingsWindow.show() }
        shake.onShake = { [weak self] in
            guard let self, !self.ring.isVisible else { return }
            self.ring.show(afterShake: true)
        }
        shake.isAllowed = { [weak self] in !SwitcherController.shared.isVisible && self?.mouseMayOpen ?? false }
        // While an Open panel or alert of ours is up the ring can't open, so leave the click to the app.
        mouseButton.isAllowed = { [weak self] in NSApp.modalWindow == nil && !SwitcherController.shared.isVisible && self?.mouseMayOpen ?? false }
        mouseButton.onPress = { [weak self] time in self?.ring.shortcutPressed(at: time) }
        mouseButton.onRelease = { [weak self] time in self?.ring.shortcutReleased(at: time) }
        features.mouseMayOpen = { [weak self] in self?.mouseMayOpen ?? false }
        features.onSettingsReplaced = { [weak self] in
            self?.applyTriggers(reportConflict: false)
            self?.settingsWindow.fill()
        }
        applyTriggers(reportConflict: true)
        features.sync.start()
        // Sent when the Accessibility permission of some app changes, a moment before it takes effect. The mouse
        // button can only be watched with it.
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.accessibility.api"), object: nil, queue: .main
        ) { [weak self] _ in
            for delay in [0.5, 2] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self?.permissionsChanged() }
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.permissionsChanged() }

        if CommandLine.arguments.contains("--settings") {
            // `open Rondelle.app --args --settings` opens straight into Settings.
            settingsWindow.show()
        } else if !settings.hasLaunchedBefore {
            settings.hasLaunchedBefore = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.showWelcome() }
        }
    }

    // MARK: - Triggers

    private func applyTriggers(reportConflict: Bool) {
        // Note: macOS does not report shortcuts owned by other apps, so this only catches outright failures.
        let ok = HotKeyCenter.shared.register(
            settings.hotKey, as: "main",
            onPress: { [weak self] time in self?.ring.shortcutPressed(at: time) },
            onRelease: { [weak self] time in self?.ring.shortcutReleased(at: time) }
        )
        if !ok, reportConflict, let combo = settings.hotKey {
            showAlert(
                Loc.t("Couldn't set \(combo.display) as the shortcut", "无法使用 \(combo.display) 作为快捷键"),
                Loc.t("Pick a different shortcut in Rondelle Settings.", "请在 Rondelle 设置里换一个快捷键。")
            )
        }
        shake.sensitivity = settings.shakeSensitivity
        if settings.shakeEnabled { shake.start() } else { shake.stop() }
        permissionsChanged()
    }

    /// Opened again while already running, from Finder, Spotlight or a terminal. There is no Dock icon and maybe no
    /// room for the menu bar one, so this is a way to the settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        settingsWindow.show()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        // The last changes, if a folder keeps several Macs alike.
        features.sync.check(mayAsk: false)
    }

    private func permissionsChanged() {
        applyMouseButton()
        features.apply()
    }

    /// For rings opened with a shortcut of their own.
    private var heldModifiers: Bool { RingStore.shared.rings.contains { $0.hotKey?.modifiersAreHeld == true } }

    private func applyMouseButton() {
        let button = settings.mouseButton
        if button == .off { mouseButton.stop() } else { mouseButton.start(button: button.rawValue) }
    }

    /// Not in the apps the user has excluded.
    private var mouseMayOpen: Bool {
        guard let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return true }
        return !settings.mouseExcludedApps.contains(app)
    }

    private var howToOpen: String {
        let key = settings.hotKey?.display
        switch (settings.shakeEnabled, key) {
        case (true, let key?):
            return Loc.t("Shake your mouse or press \(key) to open Rondelle anywhere", "晃一晃鼠标，或按 \(key)，在任何地方呼出 Rondelle")
        case (true, nil):
            return Loc.t("Shake your mouse to open Rondelle anywhere", "晃一晃鼠标，在任何地方呼出 Rondelle")
        case (false, let key?):
            return Loc.t("Press \(key) to open Rondelle anywhere", "按 \(key)，在任何地方呼出 Rondelle")
        case (false, nil):
            return Loc.t("Open Rondelle from its menu bar icon", "从菜单栏图标打开 Rondelle")
        }
    }

    private func showWelcome() {
        guard let screen = NSScreen.main else { return }
        ring.show(at: NSPoint(x: screen.frame.midX, y: screen.frame.midY), hint: howToOpen)
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        menu.addItem(ClosureMenuItem(Loc.t("Open Rondelle", "打开 Rondelle")) { [weak self] in
            guard let self else { return }
            // Let the menu close first, then show the ring at the pointer.
            DispatchQueue.main.async { self.ring.show() }
        })
        let tip = NSMenuItem(title: howToOpen, action: nil, keyEquivalent: "")
        tip.isEnabled = false
        menu.addItem(tip)
        let dragTip = NSMenuItem(title: Loc.t("Tip: drag a file onto an app in the ring to open it there",
                                              "小技巧：把文件拖到圆环里的应用上，就用它打开"), action: nil, keyEquivalent: "")
        dragTip.isEnabled = false
        menu.addItem(dragTip)
        if let key = settings.hotKey?.display {
            let flickTip = NSMenuItem(title: Loc.t("Tip: hold \(key), flick toward an app and let go to open it",
                                                   "小技巧：按住 \(key)，朝应用的方向一甩再松手，直接打开"), action: nil, keyEquivalent: "")
            flickTip.isEnabled = false
            menu.addItem(flickTip)
        }
        menu.addItem(.separator())

        if settings.shakeEnabled || settings.mouseButton != .off,
           let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier {
            let name = app.localizedName ?? id
            let isExcluded = settings.mouseExcludedApps.contains(id)
            menu.addItem(ClosureMenuItem(Loc.t("Don't Open with the Mouse in \(name)", "在“\(name)”里停用鼠标呼出"), checked: isExcluded) { [weak self] in
                self?.settings.setMouseExcluded(!isExcluded, app: id)
            })
        }
        menu.addItem(ClosureMenuItem(Loc.t("Shelf", "暂存架")) { ShelfController.shared.toggle() })
        menu.addItem(ClosureMenuItem(Loc.t("Switch Windows", "切换窗口")) { SwitcherController.shared.show(stayOpen: true) })
        menu.addItem(ClosureMenuItem(Loc.t("Settings…", "设置…"), key: ",") { [weak self] in
            self?.settingsWindow.show()
        })

        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(Loc.t("About Rondelle", "关于 Rondelle")) {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.orderFrontStandardAboutPanel(nil)
        })
        menu.addItem(ClosureMenuItem(Loc.t("Quit Rondelle", "退出 Rondelle"), key: "q") {
            NSApp.terminate(nil)
        })
    }

    private func toggleLaunchAtLogin() {
        let service = SMAppService.mainApp
        // Turned off by the user in System Settings: only they can turn it back on there.
        if service.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
            return
        }
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
                if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
        } catch {
            showAlert(Loc.t("Couldn't change Launch at Login", "无法修改开机启动设置"), error.localizedDescription)
        }
    }

    private func showAlert(_ title: String, _ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}

/// NSMenuItem that runs a closure, so menus can be built inline.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, key: String = "", checked: Bool = false, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
        state = checked ? .on : .off
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func fire() { handler() }
}
