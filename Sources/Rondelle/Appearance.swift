import AppKit
import SwiftUI

/// A color kept as "#RRGGBB", so that themes can be written and shared as plain text.
struct HexColor: Codable, Hashable {
    let red: Double, green: Double, blue: Double

    init?(_ text: String) {
        let digits = text.hasPrefix("#") ? String(text.dropFirst()) : text
        guard digits.count == 6, digits.allSatisfy(\.isHexDigit), let value = UInt32(digits, radix: 16) else { return nil }
        red = Double(value >> 16 & 0xff) / 255
        green = Double(value >> 8 & 0xff) / 255
        blue = Double(value & 0xff) / 255
    }

    init(_ color: NSColor) {
        let color = color.usingColorSpace(.sRGB) ?? .gray
        (red, green, blue) = (Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent))
    }

    init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let color = HexColor(text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "\"\(text)\" is not a color like #3366FF"))
        }
        self = color
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }

    var text: String {
        let parts = [red, green, blue].map { Int(($0 * 255).rounded()) }
        return String(format: "#%02X%02X%02X", parts[0], parts[1], parts[2])
    }

    var color: Color { Color(red: red, green: green, blue: blue) }
}

/// How the ring is colored.
struct Theme: Codable, Hashable, Identifiable {
    enum Background: String, Codable, CaseIterable {
        /// macOS's Liquid Glass; frosted where macOS doesn't have it.
        case glass
        case frosted, solid
        /// Icons only, nothing behind them.
        case none
    }

    enum Scheme: String, Codable, CaseIterable { case system, light, dark }

    var id: String
    var name: String
    var background = Background.frosted
    var scheme = Scheme.system
    /// Laid over the background, or all of it when solid.
    var tint: HexColor?
    /// For whatever is highlighted. nil: the accent color chosen in System Settings.
    var accent: HexColor?

    static let standard = Theme(id: "standard", name: Loc.t("Standard", "标准"))
    static let builtIn: [Theme] = [
        standard,
        Theme(id: "glass", name: Loc.t("Liquid Glass", "液态玻璃"), background: .glass),
        Theme(id: "dark", name: Loc.t("Dark", "深色"), scheme: .dark),
        Theme(id: "light", name: Loc.t("Light", "浅色"), scheme: .light),
        Theme(id: "midnight", name: Loc.t("Midnight", "午夜"), background: .solid, scheme: .dark, tint: HexColor("#12172B"), accent: HexColor("#7C9BFF")),
        Theme(id: "forest", name: Loc.t("Forest", "森林"), scheme: .dark, tint: HexColor("#1F5B43"), accent: HexColor("#7FE0A8")),
        Theme(id: "sunset", name: Loc.t("Sunset", "日落"), scheme: .dark, tint: HexColor("#A2413D"), accent: HexColor("#FFC27A")),
        Theme(id: "paper", name: Loc.t("Paper", "纸张"), background: .solid, scheme: .light, tint: HexColor("#F6F1E4"), accent: HexColor("#B4632D")),
        Theme(id: "bare", name: Loc.t("Icons Only", "仅图标"), background: .none),
    ]

    var colorScheme: ColorScheme? {
        switch scheme {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var accentColor: Color { accent?.color ?? .accentColor }
}

/// Everything about how the ring looks that the user can change.
struct Appearance: Codable, Equatable {
    var themeID = Theme.standard.id
    /// The user's own themes, made here or opened from a file.
    var customThemes: [Theme] = []
    /// The size of everything in the ring, 1 being normal.
    var scale = 1.0
    /// The gaps between icons, 1 being normal.
    var spacing = 1.0
    /// How much the screen behind the ring darkens.
    var dim = 0.14
    /// Names under the icons, not only that of the highlighted one in the middle.
    var showsNames = false
    var reducesMotion = false

    static let scales = 0.7...1.5
    static let spacings = 0.4...2.0

    var themes: [Theme] { Theme.builtIn + customThemes }
    var theme: Theme { themes.first { $0.id == themeID } ?? .standard }

    init() {}

    /// Anything missing, as in a file from an older version, keeps its normal value.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        themeID = try values.decodeIfPresent(String.self, forKey: .themeID) ?? themeID
        customThemes = try values.decodeIfPresent([Theme].self, forKey: .customThemes) ?? customThemes
        scale = min(max(try values.decodeIfPresent(Double.self, forKey: .scale) ?? scale, Self.scales.lowerBound), Self.scales.upperBound)
        spacing = min(max(try values.decodeIfPresent(Double.self, forKey: .spacing) ?? spacing, Self.spacings.lowerBound), Self.spacings.upperBound)
        dim = min(max(try values.decodeIfPresent(Double.self, forKey: .dim) ?? dim, 0), 0.6)
        showsNames = try values.decodeIfPresent(Bool.self, forKey: .showsNames) ?? showsNames
        reducesMotion = try values.decodeIfPresent(Bool.self, forKey: .reducesMotion) ?? reducesMotion
    }

    /// Whether to leave out movement, by this setting or the one for the whole Mac.
    var isStill: Bool { reducesMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}

/// The surface behind the ring, a window list or the bar, in the theme's colors.
struct ThemedSurface<S: InsettableShape>: View {
    let theme: Theme
    let shape: S
    var isThick = false
    var shadow: CGFloat = 0

    var body: some View {
        content
            .overlay(shape.strokeBorder(Color.white.opacity(theme.background == .none && !isThick ? 0 : 0.22), lineWidth: 1))
    }

    @ViewBuilder private var content: some View {
        if theme.background == .none, !isThick {
            // Not quite nothing: clicks between the icons still belong to the ring.
            shape.fill(Color.black.opacity(0.001))
        } else if theme.background == .solid || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            shape.fill(theme.tint?.color ?? Color(nsColor: .windowBackgroundColor)).modifier(Shadow(size: shadow))
        } else {
            frostedOrGlass
        }
    }

    @ViewBuilder private var frostedOrGlass: some View {
        #if compiler(>=6.2)
        if theme.background == .glass, #available(macOS 26, *) {
            Color.clear.glassEffect(.regular.tint(theme.tint?.color.opacity(0.4)), in: shape)
        } else {
            frosted
        }
        #else
        frosted
        #endif
    }

    private var frosted: some View {
        shape.fill(isThick ? AnyShapeStyle(.regularMaterial) : AnyShapeStyle(.ultraThinMaterial))
            .overlay(shape.fill((theme.tint?.color ?? .clear).opacity(0.55)))
            .modifier(Shadow(size: shadow))
    }

    private struct Shadow: ViewModifier {
        let size: CGFloat
        func body(content: Content) -> some View { content.shadow(color: .black.opacity(size > 0 ? 0.28 : 0), radius: size, y: size * 0.42) }
    }
}

/// Short sounds for opening the ring and choosing something, off unless turned on.
enum Sounds {
    enum Moment { case open, choose, close }

    static func play(_ moment: Moment) {
        guard Settings.shared.playsSounds else { return }
        let name: String
        switch moment {
        case .open: name = "Pop"
        case .choose: name = "Tink"
        case .close: name = "Bottle"
        }
        guard let sound = NSSound(named: name) else { return }
        sound.volume = 0.35
        // Still sounding from a moment ago: start over.
        sound.stop()
        sound.play()
    }
}
