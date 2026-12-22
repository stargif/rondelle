import AppKit
import Carbon.HIToolbox

/// A key with its modifiers, e.g. ⇧⌘4.
struct KeyCombo: Codable, Hashable {
    let keyCode: UInt32
    /// Carbon modifier flags (`cmdKey`, `optionKey`, …), which is what hot keys are registered with.
    let modifiers: UInt32
    /// What the key types on the layout it was recorded with, e.g. "4" or "Space".
    let key: String

    init(keyCode: UInt32, modifiers: UInt32, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
    }

    init(event: NSEvent) {
        self.init(keyCode: UInt32(event.keyCode), modifiers: Self.carbon(event.modifierFlags),
                  key: Self.name(of: Int(event.keyCode)) ?? (event.charactersIgnoringModifiers ?? "").uppercased())
    }

    var display: String {
        var text = ""
        if modifiers & UInt32(controlKey) != 0 { text += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { text += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { text += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { text += "⌘" }
        return text + key
    }

    var flags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        return flags
    }

    static func carbon(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var result = 0
        if flags.contains(.control) { result |= controlKey }
        if flags.contains(.option) { result |= optionKey }
        if flags.contains(.shift) { result |= shiftKey }
        if flags.contains(.command) { result |= cmdKey }
        return UInt32(result)
    }

    /// Keys whose character says nothing, such as the arrows.
    static func name(of keyCode: Int) -> String? {
        switch keyCode {
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Escape: return "⎋"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_Home: return "↖"
        case kVK_End: return "↘"
        case kVK_PageUp: return "⇞"
        case kVK_PageDown: return "⇟"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        default: return nil
        }
    }
}

/// Things macOS itself can do from the ring.
enum SystemAction: String, Codable, CaseIterable {
    case volumeUp, volumeDown, mute, brightnessUp, brightnessDown
    case playPause, nextTrack, previousTrack
    case screenshotArea, screenshotScreen, screenshotTools
    case lockScreen, sleepDisplay, darkMode, missionControl, showDesktop, launchpad, emptyTrash
    case quitOthers, hideOthers

    var title: String {
        switch self {
        case .volumeUp: return Loc.t("Volume Up", "调高音量")
        case .volumeDown: return Loc.t("Volume Down", "调低音量")
        case .mute: return Loc.t("Mute", "静音")
        case .brightnessUp: return Loc.t("Brightness Up", "调高亮度")
        case .brightnessDown: return Loc.t("Brightness Down", "调低亮度")
        case .playPause: return Loc.t("Play or Pause", "播放/暂停")
        case .nextTrack: return Loc.t("Next Track", "下一首")
        case .previousTrack: return Loc.t("Previous Track", "上一首")
        case .screenshotArea: return Loc.t("Screenshot of an Area", "区域截图")
        case .screenshotScreen: return Loc.t("Screenshot of the Screen", "全屏截图")
        case .screenshotTools: return Loc.t("Screenshot Tools", "截图工具")
        case .lockScreen: return Loc.t("Lock Screen", "锁定屏幕")
        case .sleepDisplay: return Loc.t("Turn Display Off", "关闭显示器")
        case .darkMode: return Loc.t("Switch Dark Mode", "切换深色模式")
        case .missionControl: return Loc.t("Mission Control", "调度中心")
        case .showDesktop: return Loc.t("Show Desktop", "显示桌面")
        case .launchpad: return Loc.t("All Apps", "所有应用")
        case .emptyTrash: return Loc.t("Empty Trash…", "清倒废纸篓…")
        case .quitOthers: return Loc.t("Quit All Other Apps…", "退出其他所有应用…")
        case .hideOthers: return Loc.t("Hide Other Apps", "隐藏其他应用")
        }
    }

    var symbol: String {
        switch self {
        case .volumeUp: return "speaker.wave.3.fill"
        case .volumeDown: return "speaker.wave.1.fill"
        case .mute: return "speaker.slash.fill"
        case .brightnessUp: return "sun.max.fill"
        case .brightnessDown: return "sun.min.fill"
        case .playPause: return "playpause.fill"
        case .nextTrack: return "forward.fill"
        case .previousTrack: return "backward.fill"
        case .screenshotArea: return "rectangle.dashed"
        case .screenshotScreen: return "camera.viewfinder"
        case .screenshotTools: return "camera.fill"
        case .lockScreen: return "lock.fill"
        case .sleepDisplay: return "display"
        case .darkMode: return "circle.lefthalf.filled"
        case .missionControl: return "rectangle.3.group.fill"
        case .showDesktop: return "menubar.dock.rectangle"
        case .launchpad: return "square.grid.3x3.fill"
        case .emptyTrash: return "trash.fill"
        case .quitOthers: return "xmark.app.fill"
        case .hideOthers: return "eye.slash.fill"
        }
    }
}

/// Where a window can be put on its screen.
enum SnapPosition: String, Codable, CaseIterable {
    case left, right, top, bottom, topLeft, topRight, bottomLeft, bottomRight
    case leftThird, centerThird, rightThird, leftTwoThirds, rightTwoThirds
    case fill, center, nextDisplay

    var title: String {
        switch self {
        case .left: return Loc.t("Left Half", "左半屏")
        case .right: return Loc.t("Right Half", "右半屏")
        case .top: return Loc.t("Top Half", "上半屏")
        case .bottom: return Loc.t("Bottom Half", "下半屏")
        case .topLeft: return Loc.t("Top Left", "左上角")
        case .topRight: return Loc.t("Top Right", "右上角")
        case .bottomLeft: return Loc.t("Bottom Left", "左下角")
        case .bottomRight: return Loc.t("Bottom Right", "右下角")
        case .leftThird: return Loc.t("Left Third", "左三分之一")
        case .centerThird: return Loc.t("Center Third", "中三分之一")
        case .rightThird: return Loc.t("Right Third", "右三分之一")
        case .leftTwoThirds: return Loc.t("Left Two Thirds", "左三分之二")
        case .rightTwoThirds: return Loc.t("Right Two Thirds", "右三分之二")
        case .fill: return Loc.t("Fill Screen", "铺满屏幕")
        case .center: return Loc.t("Center", "居中")
        case .nextDisplay: return Loc.t("Next Display", "移到下一个显示器")
        }
    }

    var symbol: String {
        switch self {
        case .left, .leftTwoThirds: return "rectangle.lefthalf.filled"
        case .right, .rightTwoThirds: return "rectangle.righthalf.filled"
        case .top: return "rectangle.tophalf.filled"
        case .bottom: return "rectangle.bottomhalf.filled"
        case .topLeft: return "rectangle.inset.topleft.filled"
        case .topRight: return "rectangle.inset.topright.filled"
        case .bottomLeft: return "rectangle.inset.bottomleft.filled"
        case .bottomRight: return "rectangle.inset.bottomright.filled"
        case .leftThird: return "rectangle.leadingthird.inset.filled"
        case .centerThird, .center: return "rectangle.center.inset.filled"
        case .rightThird: return "rectangle.trailingthird.inset.filled"
        case .fill: return "rectangle.fill"
        case .nextDisplay: return "display.2"
        }
    }
}

/// What choosing something in the ring does.
indirect enum SlotAction: Codable, Hashable {
    case app(path: String)
    /// A file or a folder. Files dropped on a folder are copied into it.
    case file(path: String)
    /// `{query}` in the address stands for the selected or dropped text.
    case website(address: String)
    /// Typed into the front app. `{date}`, `{time}` and `{clipboard}` are filled in.
    case text(String)
    case keys(KeyCombo)
    case shell(String)
    case appleScript(String)
    /// An Apple Shortcut, by name.
    case shortcut(name: String)
    case system(SystemAction)
    case snap(SnapPosition)
    /// A saved arrangement of windows.
    case layout(id: UUID)
    /// Another ring, opened in place of this one.
    case ring(id: UUID)
    /// Something done to files, by the id of a `FileCommand`.
    case files(command: String)
    /// Sends the selected text with this instruction to Claude and pastes the answer.
    case ai(prompt: String)
    case emoji
    case shelf
    case switcher
    /// What Music or Spotify is playing, with its controls.
    case media
    case wait(seconds: Double)
    case steps([SlotAction])
}

/// One place in a ring.
struct Slot: Codable, Hashable, Identifiable {
    var id = UUID()
    /// Empty: named after what it does.
    var name = ""
    /// An SF Symbol or an emoji. Empty: chosen by what it does.
    var symbol = ""
    var action: SlotAction
}

/// A ring the user made, besides the main one with their apps.
struct RingDefinition: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var slots: [Slot] = []
    /// Opens instead of the main ring while one of these apps is in front.
    var apps: [String] = []
    /// Opens this ring directly.
    var hotKey: KeyCombo?
    /// Whether scrolling through the rings stops here. Rings that only serve as submenus are left out.
    var isInRotation = true
}

/// The user's own rings, kept in the app's preferences.
final class RingStore {
    static let shared = RingStore()
    static let changed = Notification.Name("RondelleRingsChanged")

    private let defaults: UserDefaults
    private(set) var rings: [RingDefinition]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        rings = Self.read(defaults)
    }

    func ring(_ id: UUID) -> RingDefinition? { rings.first { $0.id == id } }

    /// The ring made for the app in front, if any.
    func ring(forApp bundleID: String?) -> RingDefinition? {
        guard let bundleID else { return nil }
        return rings.first { $0.apps.contains(bundleID) }
    }

    func save(_ rings: [RingDefinition]) {
        guard rings != self.rings else { return }
        self.rings = rings
        defaults.set(try? JSONEncoder().encode(rings), forKey: "rings")
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    func update(_ ring: RingDefinition) {
        var rings = rings
        if let i = rings.firstIndex(where: { $0.id == ring.id }) { rings[i] = ring } else { rings.append(ring) }
        save(rings)
    }

    func remove(_ id: UUID) { save(rings.filter { $0.id != id }) }

    /// After the preferences were replaced from outside, by an import or a sync.
    func reload() {
        rings = Self.read(defaults)
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    private static func read(_ defaults: UserDefaults) -> [RingDefinition] {
        defaults.data(forKey: "rings").flatMap { try? JSONDecoder().decode([RingDefinition].self, from: $0) } ?? []
    }
}
