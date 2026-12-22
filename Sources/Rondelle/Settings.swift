import AppKit
import Carbon.HIToolbox

/// Tiny two-language helper: Chinese if the user's first preferred language is Chinese, English otherwise.
enum Loc {
    static let isChinese: Bool = Locale.preferredLanguages.first?.hasPrefix("zh") ?? false
    static func t(_ en: String, _ zh: String) -> String { isChinese ? zh : en }
}

extension KeyCombo {
    static let standard = KeyCombo(keyCode: UInt32(kVK_ANSI_H), modifiers: UInt32(controlKey | optionKey), key: "H")

    /// The shortcuts that could be chosen up to version 0.1, by the names they were kept under.
    static let presets: [String: KeyCombo] = [
        "ctrl-opt-h": standard,
        "ctrl-grave": KeyCombo(keyCode: UInt32(kVK_ANSI_Grave), modifiers: UInt32(controlKey), key: "`"),
        "cmd-shift-space": KeyCombo(keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey | shiftKey), key: "Space"),
        "ctrl-opt-space": KeyCombo(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey), key: "Space"),
    ]

    /// Whether the shortcut's modifier keys are all down right now.
    var modifiersAreHeld: Bool { NSEvent.modifierFlags.isSuperset(of: flags) }

    /// Why this can't be a system-wide shortcut, or nil when it can.
    var problem: String? {
        let isFunctionKey = key.hasPrefix("F") && key.count > 1
        if modifiers & UInt32(controlKey | cmdKey) == 0, !isFunctionKey {
            // Since macOS 15, shortcuts that use only ⌥ (or ⌥⇧) are restricted.
            return Loc.t("Include ⌘ or ⌃, or use a function key.", "请包含 ⌘ 或 ⌃，或使用功能键。")
        }
        return nil
    }
}

final class Settings {
    static let shared = Settings()
    private let defaults = UserDefaults.standard

    /// Opens the ring. nil: turned off.
    var hotKey: KeyCombo? {
        get {
            if let data = defaults.data(forKey: "hotKeyCombo"), let combo = try? JSONDecoder().decode(KeyCombo.self, from: data) { return combo }
            let id = defaults.string(forKey: "hotKey")
            return id == "off" ? nil : id.flatMap { KeyCombo.presets[$0] } ?? .standard
        }
        set {
            defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "hotKeyCombo")
            defaults.set(newValue == nil ? "off" : nil, forKey: "hotKey")
        }
    }

    var shakeEnabled: Bool {
        get { defaults.object(forKey: "shakeEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "shakeEnabled") }
    }

    var shakeSensitivity: ShakeDetector.Sensitivity {
        get { defaults.string(forKey: "shakeSensitivity").flatMap(ShakeDetector.Sensitivity.init) ?? .medium }
        set { defaults.set(newValue.rawValue, forKey: "shakeSensitivity") }
    }

    /// A mouse button that opens the ring, numbered as in `NSEvent.buttonNumber`.
    enum MouseButton: Int, CaseIterable {
        case off = 0, middle = 2, back = 3, forward = 4
    }

    var mouseButton: MouseButton {
        get { MouseButton(rawValue: defaults.integer(forKey: "mouseButton")) ?? .off }
        set { defaults.set(newValue.rawValue, forKey: "mouseButton") }
    }

    /// Bundle ids of apps, such as games and drawing tools, where the mouse doesn't open the ring. The keyboard
    /// shortcut still does.
    var mouseExcludedApps: [String] {
        get { defaults.stringArray(forKey: "mouseExcludedApps") ?? [] }
        set {
            defaults.set(newValue, forKey: "mouseExcludedApps")
            NotificationCenter.default.post(name: Settings.excludedAppsChanged, object: nil)
        }
    }

    func setMouseExcluded(_ excluded: Bool, app bundleID: String) {
        mouseExcludedApps = mouseExcludedApps.filter { $0 != bundleID } + (excluded ? [bundleID] : [])
    }

    static let excludedAppsChanged = Notification.Name("RondelleExcludedAppsChanged")

    /// The user's own main ring. nil means "follow the Dock".
    var mainSlots: [Slot]? {
        get {
            if let data = defaults.data(forKey: "mainSlots"), let slots = try? JSONDecoder().decode([Slot].self, from: data) { return slots }
            // Up to version 0.1 the ring could only hold apps, kept as paths.
            return defaults.stringArray(forKey: "customApps")?.map { Slot(action: .app(path: $0)) }
        }
        set {
            defaults.removeObject(forKey: "customApps")
            if let newValue { defaults.set(try? JSONEncoder().encode(newValue), forKey: "mainSlots") } else { defaults.removeObject(forKey: "mainSlots") }
            NotificationCenter.default.post(name: Settings.ringAppsChanged, object: nil)
        }
    }

    /// The user's apps keep their places; running ones come and go in the outer ring only.
    var keepsPositions: Bool {
        get { defaults.object(forKey: "keepsPositions") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "keepsPositions") }
    }

    /// Also show running apps that are not in the pinned list.
    var showRunning: Bool {
        get { defaults.object(forKey: "showRunning") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "showRunning") }
    }

    /// How hard the trackpad taps when the ring opens and when the pointer reaches an app or a window.
    var hapticLevel: Haptics.Level {
        get { defaults.string(forKey: "hapticLevel").flatMap(Haptics.Level.init) ?? .medium }
        set { defaults.set(newValue.rawValue, forKey: "hapticLevel") }
    }

    /// Hovering an app shows how many windows it has open, and lists them to choose from.
    var showWindows: Bool {
        get { defaults.object(forKey: "showWindows") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "showWindows") }
    }

    /// The window list shows pictures of the windows, given the Screen Recording permission.
    var showPreviews: Bool {
        get { defaults.object(forKey: "showPreviews") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "showPreviews") }
    }

    var askedForScreenRecording: Bool {
        get { defaults.bool(forKey: "askedForScreenRecording") }
        set { defaults.set(newValue, forKey: "askedForScreenRecording") }
    }

    /// Resting on a running app, or on one of its windows in the list, opens it without a click.
    enum HoverOpen: String, CaseIterable {
        case off, fast, medium, slow

        /// How long to rest, in seconds. nil: never opens by itself.
        var delay: TimeInterval? {
            switch self {
            case .off: return nil
            case .fast: return 0.4
            case .medium: return 0.7
            case .slow: return 1.1
            }
        }
    }

    var hoverOpen: HoverOpen {
        get { defaults.string(forKey: "hoverOpen").flatMap(HoverOpen.init) ?? .off }
        set { defaults.set(newValue.rawValue, forKey: "hoverOpen") }
    }

    var askedForAccessibility: Bool {
        get { defaults.bool(forKey: "askedForAccessibility") }
        set { defaults.set(newValue, forKey: "askedForAccessibility") }
    }

    // MARK: - Looks

    var appearance: Appearance {
        get { defaults.data(forKey: "appearance").flatMap { try? JSONDecoder().decode(Appearance.self, from: $0) } ?? Appearance() }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "appearance") }
    }

    var playsSounds: Bool {
        get { defaults.bool(forKey: "playsSounds") }
        set { defaults.set(newValue, forKey: "playsSounds") }
    }

    /// The ring opens in the middle of the screen instead of around the pointer.
    var opensInCenter: Bool {
        get { defaults.bool(forKey: "opensInCenter") }
        set { defaults.set(newValue, forKey: "opensInCenter") }
    }

    /// The ring stays open after something was chosen.
    var staysOpen: Bool {
        get { defaults.bool(forKey: "staysOpen") }
        set { defaults.set(newValue, forKey: "staysOpen") }
    }

    // MARK: - More about the main ring

    /// Running apps that the ring leaves out, by bundle id.
    var hiddenApps: [String] {
        get { defaults.stringArray(forKey: "hiddenApps") ?? [] }
        set {
            defaults.set(newValue, forKey: "hiddenApps")
            NotificationCenter.default.post(name: Settings.ringAppsChanged, object: nil)
        }
    }

    /// Apps used lately fill the places that are left.
    var showRecent: Bool {
        get { defaults.bool(forKey: "showRecent") }
        set { defaults.set(newValue, forKey: "showRecent") }
    }

    /// Paths of the apps used lately, the last one first. Only kept while `showRecent` is on.
    var recentApps: [String] {
        get { defaults.stringArray(forKey: "recentApps") ?? [] }
        set { defaults.set(newValue, forKey: "recentApps") }
    }

    // MARK: - More ways to open the ring

    var hotCorners: [String] {
        get { defaults.stringArray(forKey: "hotCorners") ?? [] }
        set { defaults.set(newValue, forKey: "hotCorners") }
    }

    /// The name of the modifier key that opens the ring when tapped twice.
    var doubleTapKey: String? {
        get { defaults.string(forKey: "doubleTapKey") }
        set { defaults.set(newValue, forKey: "doubleTapKey") }
    }

    /// How long the left button must be held to open the ring. 0: off.
    var longPress: TimeInterval {
        get { defaults.double(forKey: "longPress") }
        set { defaults.set(newValue, forKey: "longPress") }
    }

    /// How many fingers tapping the trackpad open the ring. 0: off.
    var trackpadTap: Int {
        get { defaults.integer(forKey: "trackpadTap") }
        set { defaults.set(newValue, forKey: "trackpadTap") }
    }

    var usesController: Bool {
        get { defaults.bool(forKey: "usesController") }
        set { defaults.set(newValue, forKey: "usesController") }
    }

    // MARK: - Windows elsewhere

    var switcherEnabled: Bool {
        get { defaults.bool(forKey: "switcherEnabled") }
        set { defaults.set(newValue, forKey: "switcherEnabled") }
    }

    var switcherReplacesCommandTab: Bool {
        get { defaults.bool(forKey: "switcherReplacesCommandTab") }
        set { defaults.set(newValue, forKey: "switcherReplacesCommandTab") }
    }

    var switcherStyle: String {
        get { defaults.string(forKey: "switcherStyle") ?? "previews" }
        set { defaults.set(newValue, forKey: "switcherStyle") }
    }

    var browserTabs: Bool {
        get { defaults.bool(forKey: "browserTabs") }
        set { defaults.set(newValue, forKey: "browserTabs") }
    }

    /// "left", "right" or nil for no sidebar.
    var sidebarEdge: String? {
        get { defaults.string(forKey: "sidebarEdge") }
        set { defaults.set(newValue, forKey: "sidebarEdge") }
    }

    var dockPreviews: Bool {
        get { defaults.bool(forKey: "dockPreviews") }
        set { defaults.set(newValue, forKey: "dockPreviews") }
    }

    var titleBarGestures: Bool {
        get { defaults.bool(forKey: "titleBarGestures") }
        set { defaults.set(newValue, forKey: "titleBarGestures") }
    }

    /// Space left around snapped windows, in points.
    var snapGap: Double {
        get { defaults.double(forKey: "snapGap") }
        set { defaults.set(newValue, forKey: "snapGap") }
    }

    /// Off until the user turns it on and adds a key.
    var aiEnabled: Bool {
        get { defaults.bool(forKey: "aiEnabled") }
        set { defaults.set(newValue, forKey: "aiEnabled") }
    }

    static let ringAppsChanged = Notification.Name("RondelleRingAppsChanged")

    var hasLaunchedBefore: Bool {
        get { defaults.bool(forKey: "hasLaunchedBefore") }
        set { defaults.set(newValue, forKey: "hasLaunchedBefore") }
    }
}
