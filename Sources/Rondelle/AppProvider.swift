import AppKit

struct AppItem: Identifiable {
    let id: String // the app's real (symlink-resolved) path
    var name: String
    let url: URL
    var icon: NSImage
    let isRunning: Bool
    /// Part of the user's ring list (as opposed to shown only because it is running).
    let isPinned: Bool
    /// What it does when it isn't an app. `url` then means nothing.
    var slot: Slot?

    /// What opens in place when this is chosen: another ring, or a folder's contents.
    var submenu: RingPage?
    /// The app's own name, when the user gave it another. Searching finds both.
    var originalName: String?

    /// Whether things can be dropped on it, even though choosing it only opens another ring.
    var takesDrops: Bool {
        if case .ring = submenu { return false }
        return true
    }
}

/// Decides which apps the ring shows: the pinned list (the Dock by default, or the user's own list),
/// then, optionally, any other running apps.
enum AppProvider {
    /// How many fit in the ring at once; the rest go on further pages.
    static let maxItems = RingLayout.innerCapacity + RingLayout.outerCapacity
    static let finderPath = "/System/Library/CoreServices/Finder.app"

    // MARK: - Ring contents

    static func load() -> [AppItem] {
        let ownBundleID = Bundle.main.bundleIdentifier
        let runningApps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != ownBundleID }
        let runningKeys = Set(runningApps.compactMap { $0.bundleURL.map(key(for:)) })

        var items = items(for: pinnedSlots(), running: runningKeys)
        if Settings.shared.showRunning {
            let pinned = Set(items.map(\.id))
            let hidden = Set(Settings.shared.hiddenApps)
            items += runningApps.filter { !hidden.contains($0.bundleIdentifier ?? "") }.compactMap(\.bundleURL)
                .compactMap { item(for: $0, running: runningKeys, isPinned: false) }
                .filter { !pinned.contains($0.id) }
        }
        if Settings.shared.showRecent {
            // Only as many as there is room for on the first page.
            let room = maxItems - Set(items.map(\.id)).count
            let shown = Set(items.map(\.id))
            items += Settings.shared.recentApps.compactMap { item(for: URL(fileURLWithPath: $0), running: runningKeys, isPinned: false) }
                .filter { !shown.contains($0.id) }.prefix(max(room, 0))
        }
        var seen = Set<String>()
        return disambiguated(items.filter { seen.insert($0.id).inserted })
    }

    /// Remembers an app that came to the front, while the ring shows recent apps.
    static func noteUse(of app: NSRunningApplication) {
        guard Settings.shared.showRecent, app.activationPolicy == .regular, let path = app.bundleURL?.path,
              app.bundleIdentifier != Bundle.main.bundleIdentifier
        else { return }
        Settings.shared.recentApps = Array(([path] + Settings.shared.recentApps.filter { $0 != path }).prefix(maxItems))
    }

    /// The contents of one of the user's own rings.
    static func load(_ ring: RingDefinition) -> [AppItem] {
        var seen = Set<String>()
        let items = items(for: ring.slots, running: Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL.map(key(for:)) }))
        return disambiguated(items.filter { seen.insert($0.id).inserted })
    }

    static func items(for slots: [Slot], running: Set<String>) -> [AppItem] {
        slots.compactMap { slot in
            // An app by any other name or icon is still an app, with its windows and its dot.
            if case .app(let path) = slot.action {
                guard var item = item(for: URL(fileURLWithPath: path), running: running, isPinned: true) else { return nil }
                let name = slot.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty {
                    item.originalName = item.name
                    item.name = name
                }
                if !slot.symbol.allSatisfy(\.isWhitespace) { item.icon = slot.image }
                return item
            }
            return AppItem(id: slot.id.uuidString, name: slot.title, url: URL(fileURLWithPath: "/"), icon: slot.image,
                           isRunning: false, isPinned: true, slot: slot, submenu: submenu(of: slot.action))
        }
    }

    private static func submenu(of action: SlotAction) -> RingPage? {
        switch action {
        case .ring(let id): return .ring(id)
        case .file(let path) where isFolder(path): return .folder(path)
        default: return nil
        }
    }

    /// A folder to look into, which an app or another package isn't.
    static func isFolder(_ path: String) -> Bool {
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return values?.isDirectory == true && values?.isPackage != true
    }

    /// The folder itself, which opens in Finder, and what is in it, the latest first.
    static func load(folder path: String) -> [AppItem] {
        let folder = URL(fileURLWithPath: path)
        let contents = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)) ?? []
        func date(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast }
        let latest = contents.map { (url: $0, date: date($0)) }.sorted { $0.date > $1.date }.prefix(maxItems - 1).map(\.url)
        func item(_ url: URL, name: String, submenu: RingPage?) -> AppItem {
            AppItem(id: url.path, name: name, url: url, icon: NSWorkspace.shared.icon(forFile: url.path), isRunning: false, isPinned: false,
                    slot: Slot(name: name, action: .file(path: url.path)), submenu: submenu)
        }
        return [item(folder, name: Loc.t("Open in Finder", "在访达中打开"), submenu: nil)] + latest.map { url in
            item(url, name: FileManager.default.displayName(atPath: url.path), submenu: isFolder(url.path) ? .folder(url.path) : nil)
        }
    }

    /// nil when there is no app there (any more).
    static func item(for url: URL, running: Set<String>, isPinned: Bool) -> AppItem? {
        let path = url.standardizedFileURL.path
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let key = key(for: url)
        return AppItem(id: key, name: displayName(for: url), url: URL(fileURLWithPath: path), icon: icon(for: path),
                       isRunning: running.contains(key), isPinned: isPinned)
    }

    /// What is always in the main ring: the user's own list if they made one, otherwise Finder + the Dock's apps.
    static func pinnedSlots() -> [Slot] {
        Settings.shared.mainSlots ?? ([finderPath] + dockApps().map(\.path)).map { path in
            // The same each time, so that Settings can tell which one is being edited.
            let slot = dockSlots[path] ?? Slot(action: .app(path: path))
            dockSlots[path] = slot
            return slot
        }
    }

    private static var dockSlots: [String: Slot] = [:]

    /// The id an item for this slot has in the ring.
    static func id(of slot: Slot) -> String {
        if case .app(let path) = slot.action { return key(for: URL(fileURLWithPath: path)) }
        return slot.id.uuidString
    }

    /// Removes something from the ring. The first edit turns "follow the Dock" into the user's own list.
    static func unpin(id: String) {
        Settings.shared.mainSlots = pinnedSlots().filter { self.id(of: $0) != id }
    }

    /// Adds apps to the end of the ring, skipping ones already there.
    static func pin(_ urls: [URL]) {
        var slots = pinnedSlots()
        var ids = Set(slots.map(id(of:)))
        for url in urls where url.pathExtension == "app" {
            let slot = Slot(action: .app(path: url.standardizedFileURL.path))
            if ids.insert(id(of: slot)).inserted { slots.append(slot) }
        }
        Settings.shared.mainSlots = slots
    }

    // MARK: - Helpers

    /// Identity of an app: its real (symlink-resolved) path. Not the bundle id, so two copies of an app
    /// (e.g. Xcode and Xcode-beta) stay separate. The Dock stores e.g. /Applications/Safari.app,
    /// which is a symlink into the system volume, so resolving symlinks matters.
    static func key(for url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    static func displayName(for url: URL) -> String {
        var name = FileManager.default.displayName(atPath: url.path)
        if name.hasSuffix(".app") { name.removeLast(4) }
        return name
    }

    static func icon(for path: String) -> NSImage {
        // Resolve symlinks first: the icon of a link (e.g. /Applications/Safari.app) carries an alias arrow.
        let image = NSWorkspace.shared.icon(forFile: key(for: URL(fileURLWithPath: path)))
        image.size = NSSize(width: 128, height: 128)
        return image
    }

    static func runningApplication(for item: AppItem) -> NSRunningApplication? {
        runningApplications(for: item).first
    }

    /// Usually one; more when the user started extra copies of the app.
    static func runningApplications(for item: AppItem) -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { $0.bundleURL.map(key(for:)) == item.id }
    }

    /// Two apps with the same name (e.g. a second copy of a chat app) get their file name added.
    private static func disambiguated(_ items: [AppItem]) -> [AppItem] {
        var counts: [String: Int] = [:]
        for item in items { counts[item.name, default: 0] += 1 }
        return items.map { item in
            guard counts[item.name, default: 0] > 1, item.slot == nil else { return item }
            let file = item.url.deletingPathExtension().lastPathComponent
            guard file != item.name else { return item }
            var item = item
            item.name += " (\(file))"
            return item
        }
    }

    /// Apps pinned in the Dock, read from the Dock's own preferences.
    static func dockApps() -> [URL] {
        guard let entries = CFPreferencesCopyAppValue("persistent-apps" as CFString, "com.apple.dock" as CFString) as? [[String: Any]] else {
            return []
        }
        return entries.compactMap { entry in
            guard let tile = entry["tile-data"] as? [String: Any],
                  let fileData = tile["file-data"] as? [String: Any],
                  let string = fileData["_CFURLString"] as? String
            else { return nil }
            let type = fileData["_CFURLStringType"] as? Int ?? 15
            let url = type == 0 ? URL(fileURLWithPath: string) : URL(string: string)
            guard let url, url.isFileURL, url.pathExtension == "app" else { return nil }
            return url.standardizedFileURL
        }
    }
}
