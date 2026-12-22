import AppKit

/// How a slot looks and what it is called when the user hasn't said otherwise.
extension Slot {
    var title: String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? action.title : name
    }

    /// 128 points a side, sharp at any size.
    var image: NSImage {
        let own = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
        if own.isEmpty, let path = action.iconPath { return SlotImages.icon(of: path) }
        // An emoji, or a symbol this version of macOS doesn't have.
        let mark = own.isEmpty || !SlotImages.canDraw(own) ? action.symbol : own
        return SlotImages.tile(mark, color: action.tileColor)
    }
}

/// Names of things that are kept elsewhere. Whoever keeps them fills these in.
enum SlotNames {
    static var ring: (UUID) -> String? = { RingStore.shared.ring($0)?.name }
    static var layout: (UUID) -> String? = { _ in nil }
    static var fileCommand: (String) -> (title: String, symbol: String)? = { _ in nil }
}

extension SlotAction {
    /// What it does, in a few words.
    var title: String {
        switch self {
        case .app(let path), .file(let path): return AppProvider.displayName(for: Self.url(path))
        case .website(let address): return Self.siteName(address)
        case .text(let text): return Self.firstLine(of: text) ?? Loc.t("Text", "文字")
        case .keys(let combo): return combo.display
        case .shell(let command): return Self.firstLine(of: command) ?? Loc.t("Shell Command", "终端命令")
        case .appleScript: return Loc.t("AppleScript", "AppleScript")
        case .shortcut(let name): return name.isEmpty ? Loc.t("Shortcut", "快捷指令") : name
        case .system(let system): return system.title
        case .snap(let position): return position.title
        case .layout(let id): return SlotNames.layout(id) ?? Loc.t("Window Layout", "窗口布局")
        case .ring(let id): return SlotNames.ring(id) ?? Loc.t("Ring", "圆环")
        case .files(let command): return SlotNames.fileCommand(command)?.title ?? Loc.t("File Action", "文件操作")
        case .ai(let prompt): return Self.firstLine(of: prompt) ?? Loc.t("Ask Claude", "问 Claude")
        case .emoji: return Loc.t("Emoji", "表情符号")
        case .shelf: return Loc.t("Shelf", "暂存架")
        case .switcher: return Loc.t("Switch Windows", "切换窗口")
        case .media: return Loc.t("Now Playing", "正在播放")
        case .wait(let seconds): return Loc.t("Wait \(Self.number(seconds)) s", "等待 \(Self.number(seconds)) 秒")
        case .steps(let steps): return steps.count == 1 ? Loc.t("1 Step", "1 个步骤") : Loc.t("\(steps.count) Steps", "\(steps.count) 个步骤")
        }
    }

    /// An SF Symbol that every macOS since 13 has.
    var symbol: String {
        switch self {
        case .app: return "app.fill"
        case .file: return "doc.fill"
        case .website: return "globe"
        case .text: return "text.cursor"
        case .keys: return "keyboard"
        case .shell: return "terminal.fill"
        case .appleScript: return "applescript.fill"
        case .shortcut: return "square.stack.3d.up.fill"
        case .system(let system): return system.symbol
        case .snap(let position): return position.symbol
        case .layout: return "macwindow.on.rectangle"
        case .ring: return "circle.dashed"
        case .files(let command): return SlotNames.fileCommand(command)?.symbol ?? "doc.badge.gearshape.fill"
        case .ai: return "sparkles"
        case .emoji: return "face.smiling"
        case .shelf: return "tray.full.fill"
        case .switcher: return "square.on.square"
        case .media: return "music.note"
        case .wait: return "clock.fill"
        case .steps: return "list.number"
        }
    }

    /// The app or file whose own icon says it best.
    fileprivate var iconPath: String? {
        switch self {
        case .app(let path), .file(let path): return Self.url(path).path
        default: return nil
        }
    }

    /// One colour for each kind of thing, so that they can be told apart at a glance.
    fileprivate var tileColor: NSColor {
        switch self {
        case .app, .file, .files, .shelf: return .systemBlue
        case .website: return .systemTeal
        case .text, .emoji: return .systemOrange
        case .keys, .shell: return NSColor(srgbRed: 0.33, green: 0.35, blue: 0.4, alpha: 1)
        case .appleScript, .shortcut, .steps, .wait: return .systemIndigo
        case .system(.emptyTrash), .system(.quitOthers): return .systemRed
        case .system: return .systemGray
        case .snap, .layout, .switcher: return .systemGreen
        case .ring, .media: return .systemPink
        case .ai: return .systemPurple
        }
    }

    private static func url(_ path: String) -> URL { URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }

    private static func firstLine(of text: String) -> String? {
        let line = text.split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        return line.map { $0.count > 28 ? $0.prefix(27) + "…" : $0 }
    }

    /// "www.example.com/start" is known as "example.com".
    private static func siteName(_ address: String) -> String {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return Loc.t("Website", "网站") }
        let full = address.contains("://") ? address : "https://" + address
        // A "{query}" would keep it from being read as an address.
        let host = full.components(separatedBy: "://").dropFirst().first?.prefix { !"/?#".contains($0) } ?? ""
        guard !host.isEmpty, !address.lowercased().hasPrefix("mailto:") else { return firstLine(of: address) ?? address }
        return host.lowercased().hasPrefix("www.") ? String(host.dropFirst(4)) : String(host)
    }

    private static func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...1))) }
}

/// Draws the pictures and remembers them: the ring asks for them every time it opens.
enum SlotImages {
    private static let side: CGFloat = 128
    private static let cache = NSCache<NSString, NSImage>()

    static func icon(of path: String) -> NSImage {
        cached("icon " + path) { AppProvider.icon(for: path) }
    }

    /// Whether something the user typed as a symbol can be shown: a symbol macOS knows, or a single emoji or character.
    static func canDraw(_ mark: String) -> Bool { mark.count == 1 || NSImage(systemSymbolName: mark, accessibilityDescription: nil) != nil }

    /// A symbol or an emoji on a rounded tile, in the proportions of a macOS app icon.
    static func tile(_ mark: String, color: NSColor) -> NSImage {
        cached("tile \(mark) \(color)") {
            NSImage(size: NSSize(width: side, height: side), flipped: false) { bounds in
                let tile = bounds.insetBy(dx: side * 0.095, dy: side * 0.095)
                let radius = tile.width * 0.225
                let top = color.blended(withFraction: 0.22, of: .white) ?? color
                NSGradient(starting: color, ending: top)?.draw(in: NSBezierPath(roundedRect: tile, xRadius: radius, yRadius: radius), angle: 90)
                drawMark(mark, in: tile)
                return true
            }
        }
    }

    private static func drawMark(_ mark: String, in tile: NSRect) {
        let configuration = NSImage.SymbolConfiguration(pointSize: tile.width * 0.46, weight: .medium)
            .applying(.preferringMonochrome())
        if let symbol = NSImage(systemSymbolName: mark, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) {
            // Wide symbols would otherwise reach the edges.
            let scale = min(1, tile.width * 0.68 / max(symbol.size.width, symbol.size.height))
            let size = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
            // Drawn as a stencil: with colours, the parts of a symbol cover each other, such as the cross in a filled square.
            let white = NSImage(size: size, flipped: false) { bounds in
                symbol.draw(in: bounds)
                NSColor.white.set()
                bounds.fill(using: .sourceAtop)
                return true
            }
            white.draw(in: NSRect(x: tile.midX - size.width / 2, y: tile.midY - size.height / 2, width: size.width, height: size.height))
        } else {
            let text = NSAttributedString(string: mark, attributes: [.font: NSFont.systemFont(ofSize: tile.width * 0.56), .foregroundColor: NSColor.white])
            let size = text.size()
            text.draw(at: NSPoint(x: tile.midX - size.width / 2, y: tile.midY - size.height / 2))
        }
    }

    private static func cached(_ key: String, _ make: () -> NSImage) -> NSImage {
        if let image = cache.object(forKey: key as NSString) { return image }
        let image = make()
        cache.setObject(image, forKey: key as NSString)
        return image
    }
}
