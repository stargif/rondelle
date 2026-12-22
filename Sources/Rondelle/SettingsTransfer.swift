import AppKit
import CryptoKit
import UniformTypeIdentifiers

/// Settings as a file: to keep a copy, move to another Mac, share a ring or theme, or keep Macs alike through a
/// synced folder.
///
/// The file is plain JSON. It holds no API key, no list of recent apps, and nothing about permissions.
enum SettingsTransfer {
    enum Problem: LocalizedError {
        case notOurs, tooNew, damaged(String)

        var errorDescription: String? {
            switch self {
            case .notOurs: return Loc.t("This isn't a Rondelle file.", "这不是 Rondelle 的文件。")
            case .tooNew: return Loc.t("This file is from a newer version of Rondelle.", "这个文件来自更新版本的 Rondelle。")
            case .damaged(let key): return Loc.t("The file is damaged (\(key)). Nothing was changed.", "文件已损坏（\(key)），没有做任何改动。")
            }
        }
    }

    static let version = 1

    /// Settings kept as they are, with a check of the type each must have.
    private static let plain: [(key: String, isValid: (Any) -> Bool)] = [
        "shakeEnabled", "keepsPositions", "showRunning", "showWindows", "showPreviews", "playsSounds", "opensInCenter", "staysOpen",
        "showRecent", "usesController", "switcherEnabled", "switcherReplacesCommandTab", "browserTabs", "dockPreviews", "titleBarGestures",
    ].map { ($0, { $0 is Bool }) } + ["shakeSensitivity", "hapticLevel", "hoverOpen", "hotKey", "switcherStyle", "sidebarEdge", "doubleTapKey"]
        .map { ($0, { $0 is String }) } + ["mouseButton", "longPress", "trackpadTap", "snapGap"]
        .map { ($0, { $0 is NSNumber }) } + ["mouseExcludedApps", "hiddenApps", "hotCorners", "customApps"]
        .map { ($0, { $0 is [String] }) }

    /// Settings kept as encoded data, written into the file as readable JSON.
    private static let encoded: [(key: String, isValid: (Data) -> Bool)] = [
        ("mainSlots", { decodes([Slot].self, $0) }),
        ("rings", { decodes([RingDefinition].self, $0) }),
        ("appearance", { decodes(Appearance.self, $0) }),
        ("hotKeyCombo", { decodes(KeyCombo.self, $0) }),
        ("windowLayouts", { decodes([WindowLayout].self, $0) }),
    ]

    static var knownKeys: [String] { plain.map(\.key) + encoded.map(\.key) }

    private static func decodes<T: Decodable>(_ type: T.Type, _ data: Data) -> Bool { (try? JSONDecoder().decode(type, from: data)) != nil }

    // MARK: - All settings

    static func export(from defaults: UserDefaults = .standard) throws -> Data {
        var settings: [String: Any] = [:]
        for (key, isValid) in plain {
            if let value = defaults.object(forKey: key), isValid(value) { settings[key] = value }
        }
        for (key, _) in encoded {
            if let data = defaults.data(forKey: key) { settings[key] = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) }
        }
        return try write(["settings": settings])
    }

    /// The settings in a file, checked but not yet applied.
    struct Contents {
        fileprivate let values: [String: Any]

        /// Everything in the rings that runs code. Someone else's file could do anything with these.
        var scripts: [String] {
            var slots: [Slot] = []
            if let data = values["mainSlots"] as? Data { slots += (try? JSONDecoder().decode([Slot].self, from: data)) ?? [] }
            if let data = values["rings"] as? Data { slots += ((try? JSONDecoder().decode([RingDefinition].self, from: data)) ?? []).flatMap(\.slots) }
            // How older versions kept them.
            slots += (values["customApps"] as? [String] ?? []).map { Slot(action: .app(path: $0)) }
            return slots.flatMap { SettingsTransfer.scripts(in: $0.action) }
        }
    }

    static func read(_ data: Data) throws -> Contents {
        let file = try open(data)
        guard let settings = file["settings"] as? [String: Any] else { throw Problem.notOurs }
        var values: [String: Any] = [:]
        for (key, isValid) in plain {
            guard let value = settings[key] else { continue }
            guard isValid(value) else { throw Problem.damaged(key) }
            values[key] = value
        }
        for (key, isValid) in encoded {
            guard let object = settings[key] else { continue }
            guard let data = try? JSONSerialization.data(withJSONObject: object, options: .fragmentsAllowed), isValid(data) else { throw Problem.damaged(key) }
            values[key] = data
        }
        return Contents(values: values)
    }

    /// Takes over only some of the settings.
    static func apply(_ contents: Contents, only keys: Set<String>, to defaults: UserDefaults) {
        for (key, value) in contents.values where keys.contains(key) { defaults.set(value, forKey: key) }
    }

    /// Replaces the current settings. Whatever the file doesn't mention goes back to normal.
    static func apply(_ contents: Contents, to defaults: UserDefaults = .standard) {
        for key in knownKeys {
            if let value = contents.values[key] { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
    }

    // MARK: - One ring or theme

    static func export(_ ring: RingDefinition) throws -> Data {
        // What opens it is up to whoever gets it.
        var ring = ring
        ring.hotKey = nil
        return try write(["ring": JSONSerialization.jsonObject(with: JSONEncoder().encode(ring))])
    }

    static func export(_ theme: Theme) throws -> Data {
        try write(["theme": JSONSerialization.jsonObject(with: JSONEncoder().encode(theme))])
    }

    static func readRing(_ data: Data) throws -> RingDefinition {
        guard let object = try open(data)["ring"] else { throw Problem.notOurs }
        guard var ring = try? JSONDecoder().decode(RingDefinition.self, from: JSONSerialization.data(withJSONObject: object)) else { throw Problem.damaged("ring") }
        // A copy, never a replacement for one of the user's own.
        ring.id = UUID()
        ring.hotKey = nil
        for i in ring.slots.indices { ring.slots[i].id = UUID() }
        return ring
    }

    static func readTheme(_ data: Data) throws -> Theme {
        guard let object = try open(data)["theme"] else { throw Problem.notOurs }
        guard var theme = try? JSONDecoder().decode(Theme.self, from: JSONSerialization.data(withJSONObject: object)) else { throw Problem.damaged("theme") }
        theme.id = UUID().uuidString
        return theme
    }

    // MARK: -

    /// What in an action could do harm when it comes from someone else: code, whatever amounts to code, and whatever
    /// sends the user's text somewhere. Also inside steps.
    static func scripts(in action: SlotAction) -> [String] {
        switch action {
        case .shell(let script), .appleScript(let script): return [script]
        case .shortcut(let name): return [Loc.t("Shortcut “\(name)”", "快捷指令“\(name)”")]
        case .website(let address):
            // Other apps' addresses can start things in them, such as a shortcut.
            if !["http", "https"].contains(ActionRunner.splitAddress(address).scheme) { return [Loc.t("Opens \(address)", "打开 \(address)")] }
            return address.contains("{query}") ? [Loc.t("Sends the selected text to \(address)", "把选中的文字发送到 \(address)")] : []
        case .app(let path): return isInstalledApp(path) ? [] : [Loc.t("Opens \(path)", "打开 \(path)")]
        case .ai(let prompt): return [Loc.t("Sends the selected text to Claude and pastes the answer: \(prompt)", "把选中的文字发送给 Claude 并粘贴回答：\(prompt)")]
        // In a terminal, the end of a line is what runs it.
        case .text(let text): return text.contains(where: \.isNewline) ? [Loc.t("Types: \(text)", "输入：\(text)")] : []
        case .file(let path): return isDocument(path) ? [] : [Loc.t("Opens \(path)", "打开 \(path)")]
        case .steps(let steps):
            // Typing into a terminal is as good as code, by text or key by key.
            var found: [String] = [], keys: [String] = []
            func endKeys() {
                if !keys.isEmpty { found.append(Loc.t("Presses: ", "按键：") + keys.joined(separator: " ")) }
                keys = []
            }
            for step in steps {
                switch step {
                case .keys(let combo): keys.append(combo.display)
                case .wait: continue
                case .text(let text):
                    endKeys()
                    found.append(Loc.t("Types: \(text)", "输入：\(text)"))
                default:
                    endKeys()
                    found += scripts(in: step)
                }
            }
            endKeys()
            return found
        case .keys, .system, .snap, .layout, .ring, .files, .emoji, .shelf, .switcher, .media, .wait: return []
        }
    }

    /// One in the usual places, where nothing gets by being downloaded.
    private static func isInstalledApp(_ path: String) -> Bool {
        let path = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
        return path.hasSuffix(".app") && ["/Applications/", "/System/", NSHomeDirectory() + "/Applications/"].contains(where: path.hasPrefix)
    }

    /// A folder, or a kind of file that only shows something. Anything else might run, so it is worth a question.
    private static func isDocument(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath), ext = url.pathExtension.lowercased()
        var isFolder: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue {
            return !NSWorkspace.shared.isFilePackage(atPath: url.path) || ["pages", "numbers", "key", "rtfd"].contains(ext)
        }
        if ["pdf", "txt", "md", "rtf", "csv", "tsv", "json", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "epub"].contains(ext) { return true }
        guard let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .image) || type.conforms(to: .audiovisualContent)
    }

    /// The new settings, with whatever a file from a newer version has that this one doesn't know.
    static func export(from defaults: UserDefaults, keepingUnknownFrom old: Data?) throws -> Data {
        let new = try export(from: defaults)
        guard let old = old.flatMap({ try? open($0) })?["settings"] as? [String: Any],
              var settings = try open(new)["settings"] as? [String: Any]
        else { return new }
        let known = Set(knownKeys)
        for (key, value) in old where !known.contains(key) { settings[key] = value }
        return try write(["settings": settings])
    }

    private static func write(_ contents: [String: Any]) throws -> Data {
        var file = contents
        file["app"] = "Rondelle"
        file["version"] = version
        return try JSONSerialization.data(withJSONObject: file, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    private static func open(_ data: Data) throws -> [String: Any] {
        guard let file = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], file["app"] as? String == "Rondelle",
              let number = file["version"] as? Int
        else { throw Problem.notOurs }
        guard number <= version else { throw Problem.tooNew }
        return file
    }
}

/// Keeps the settings the same on several Macs through a file in a folder that something else syncs, such as iCloud
/// Drive or Dropbox. The last change wins.
final class SettingsSync {
    static let fileName = "Rondelle Settings.json"
    /// `isPaused` is different now.
    static let stateChanged = Notification.Name("RondelleSyncStateChanged")

    /// Settings from another Mac are in place now.
    var onChange: () -> Void = {}
    /// Asked before taking over settings with scripts this Mac hasn't had before.
    var mayApply: (_ newScripts: [String]) -> Bool = { $0.isEmpty }

    private let defaults: UserDefaults
    private var timer: Timer?
    /// A version of the file the user turned down.
    private var refused: Data? { didSet { if (refused == nil) != (oldValue == nil) { NotificationCenter.default.post(name: Self.stateChanged, object: self) } } }
    /// While the user is being asked, the timer goes on.
    private var isChecking = false

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// The folder's path. nil: not syncing.
    var folder: String? {
        get { defaults.string(forKey: "syncFolder") }
        set {
            defaults.set(newValue, forKey: "syncFolder")
            (lastFile, lastMine) = (nil, nil)
            keepsMine = false
        }
    }

    /// The user turned down what another Mac sent, so nothing goes either way until one side changes.
    var isPaused: Bool { refused != nil }

    /// What the file and this Mac's settings were when they last agreed. Kept as digests, also between launches: the
    /// file may differ from what this version would write, and still say the same.
    private var lastFile: String? {
        get { defaults.string(forKey: "syncLastFile") }
        set { defaults.set(newValue, forKey: "syncLastFile") }
    }
    private var lastMine: String? {
        get { defaults.string(forKey: "syncLastMine") }
        set { defaults.set(newValue, forKey: "syncLastMine") }
    }

    /// The settings this version knew about at the time. A newer one finds more in the same file.
    private var lastKeys: [String]? {
        get { defaults.stringArray(forKey: "syncLastKeys") }
        set { defaults.set(newValue, forKey: "syncLastKeys") }
    }
    /// The user wants this Mac's settings in the folder. Holds until they are there: the file may take a while to turn up.
    private var keepsMine: Bool {
        get { defaults.bool(forKey: "syncKeepsMine") }
        set { defaults.set(newValue, forKey: "syncKeepsMine") }
    }

    private func agree(file: Data, mine: Data) {
        (lastFile, lastMine, lastKeys) = (Self.digest(file), Self.digest(mine), SettingsTransfer.knownKeys)
        keepsMine = false
        refused = nil
    }

    private static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    private var file: URL? { folder.map { URL(fileURLWithPath: $0).appendingPathComponent(Self.fileName) } }

    /// Whether a folder already has settings in it, which joining would take over.
    static func hasSettings(in folder: String) -> Bool {
        let file = URL(fileURLWithPath: folder).appendingPathComponent(fileName)
        return [file, standIn(for: file)].contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// - Parameter keepingMine: this Mac's settings replace those in the folder, rather than the other way round.
    func start(keepingMine: Bool = false) {
        stop()
        guard folder != nil else { return }
        refused = nil
        if keepingMine { keepsMine = true }
        check()
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.check() }
        timer.tolerance = 2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// - Parameter mayAsk: whether there is time for a question; not while quitting.
    func check(mayAsk: Bool = true) {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        guard let file, let mine = try? SettingsTransfer.export(from: defaults) else { return }
        guard let theirs = try? Data(contentsOf: file) else {
            // Missing, not merely unreadable for the moment.
            guard !FileManager.default.fileExists(atPath: file.path), !isWaitingForDownload(file) else { return }
            return write(mine, over: nil, to: file)
        }
        if keepsMine { return write(mine, over: theirs, to: file) }
        let isSeen = Self.digest(theirs) == lastFile
        // After an update there may be more in the same file than there was before.
        let newKeys = isSeen ? Set(SettingsTransfer.knownKeys).subtracting(lastKeys ?? SettingsTransfer.knownKeys) : []
        if isSeen, newKeys.isEmpty {
            if Self.digest(mine) != lastMine { write(mine, over: theirs, to: file) } else { refused = nil }
            return
        }
        guard theirs != refused, let contents = try? SettingsTransfer.read(theirs) else { return }
        let known = Set((try? SettingsTransfer.read(mine))?.scripts ?? [])
        let new = contents.scripts.filter { !known.contains($0) }
        if !new.isEmpty {
            guard mayAsk else { return }
            guard mayApply(new) else { return refused = theirs }
        }
        if isSeen { SettingsTransfer.apply(contents, only: newKeys, to: defaults) } else { SettingsTransfer.apply(contents, to: defaults) }
        let applied = (try? SettingsTransfer.export(from: defaults)) ?? mine
        // Changes made here before the update are still to be sent.
        if isSeen, Self.digest(mine) != lastMine { write(applied, over: theirs, to: file) } else { agree(file: theirs, mine: applied) }
        if applied != mine { onChange() }
    }

    private func write(_ mine: Data, over theirs: Data?, to file: URL) {
        guard let new = try? SettingsTransfer.export(from: defaults, keepingUnknownFrom: theirs), (try? new.write(to: file, options: .atomic)) != nil else { return }
        agree(file: new, mine: mine)
    }

    /// iCloud Drive leaves a hidden stand-in for a file it hasn't fetched yet.
    private static func standIn(for file: URL) -> URL {
        file.deletingLastPathComponent().appendingPathComponent("." + file.lastPathComponent + ".icloud")
    }

    private func isWaitingForDownload(_ file: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: Self.standIn(for: file).path) else { return false }
        try? FileManager.default.startDownloadingUbiquitousItem(at: file)
        return true
    }
}
