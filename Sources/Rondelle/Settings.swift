import AppKit
import Carbon.HIToolbox

/// Tiny two-language helper: Chinese if the user's first preferred language is Chinese, English otherwise.
enum Loc {
    static let isChinese: Bool = Locale.preferredLanguages.first?.hasPrefix("zh") ?? false
    static func t(_ en: String, _ zh: String) -> String { isChinese ? zh : en }
}

/// A global shortcut the user can pick from the menu.
struct HotKeyPreset: Equatable {
    let id: String
    let keyCode: UInt32
    let modifiers: UInt32 // Carbon modifier flags
    let display: String

    /// Whether the shortcut's modifier keys are all down right now.
    var modifiersAreHeld: Bool {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        return NSEvent.modifierFlags.isSuperset(of: flags)
    }

    // Every preset includes ⌘ or ⌃: since macOS 15, shortcuts that use only ⌥ (or ⌥⇧) are restricted.
    static let all: [HotKeyPreset] = [
        HotKeyPreset(id: "ctrl-opt-h", keyCode: UInt32(kVK_ANSI_H), modifiers: UInt32(controlKey | optionKey), display: "⌃⌥H"),
        HotKeyPreset(id: "ctrl-grave", keyCode: UInt32(kVK_ANSI_Grave), modifiers: UInt32(controlKey), display: "⌃`"),
        HotKeyPreset(id: "cmd-shift-space", keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey | shiftKey), display: "⇧⌘Space"),
        HotKeyPreset(id: "ctrl-opt-space", keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey), display: "⌃⌥Space"),
    ]

    static let defaultID = "ctrl-opt-h"
    static let offID = "off"

    static func find(_ id: String) -> HotKeyPreset? { all.first { $0.id == id } }
}

final class Settings {
    static let shared = Settings()
    private let defaults = UserDefaults.standard

    /// Preset id, or `HotKeyPreset.offID` when the shortcut is turned off.
    var hotKeyID: String {
        get {
            // Unknown ids (e.g. a preset removed in an update) fall back to the default.
            guard let id = defaults.string(forKey: "hotKey"),
                  id == HotKeyPreset.offID || HotKeyPreset.find(id) != nil
            else { return HotKeyPreset.defaultID }
            return id
        }
        set { defaults.set(newValue, forKey: "hotKey") }
    }

    var hotKey: HotKeyPreset? { HotKeyPreset.find(hotKeyID) }

    var shakeEnabled: Bool {
        get { defaults.object(forKey: "shakeEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "shakeEnabled") }
    }

    /// The user's own ring, as app paths in order. nil means "follow the Dock".
    var customApps: [String]? {
        get { defaults.stringArray(forKey: "customApps") }
        set {
            if let newValue { defaults.set(newValue, forKey: "customApps") } else { defaults.removeObject(forKey: "customApps") }
            NotificationCenter.default.post(name: Settings.ringAppsChanged, object: nil)
        }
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

    var askedForAccessibility: Bool {
        get { defaults.bool(forKey: "askedForAccessibility") }
        set { defaults.set(newValue, forKey: "askedForAccessibility") }
    }

    static let ringAppsChanged = Notification.Name("RondelleRingAppsChanged")

    var hasLaunchedBefore: Bool {
        get { defaults.bool(forKey: "hasLaunchedBefore") }
        set { defaults.set(newValue, forKey: "hasLaunchedBefore") }
    }
}
