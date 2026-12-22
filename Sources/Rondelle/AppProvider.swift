import AppKit

struct AppItem: Identifiable {
    let id: String // the app's real (symlink-resolved) path
    let name: String
    let url: URL
    let icon: NSImage
    let isRunning: Bool
    /// Part of the user's ring list (as opposed to shown only because it is running).
    let isPinned: Bool
}

/// Decides which apps the ring shows: the pinned list (the Dock by default, or the user's own list),
/// then, optionally, any other running apps.
enum AppProvider {
    static let maxItems = 24
    static let finderPath = "/System/Library/CoreServices/Finder.app"

    // MARK: - Ring contents

    static func load() -> [AppItem] {
        let ownBundleID = Bundle.main.bundleIdentifier
        let runningApps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != ownBundleID }
        let runningKeys = Set(runningApps.compactMap { $0.bundleURL.map(key(for:)) })

        var candidates: [(url: URL, pinned: Bool)] = pinnedPaths().map { (URL(fileURLWithPath: $0), true) }
        if Settings.shared.showRunning {
            candidates += runningApps.compactMap(\.bundleURL).map { ($0, false) }
        }

        var seen = Set<String>()
        var items: [AppItem] = []
        for candidate in candidates {
            let path = candidate.url.standardizedFileURL.path
            guard FileManager.default.fileExists(atPath: path) else { continue }
            let key = key(for: candidate.url)
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            items.append(AppItem(
                id: key,
                name: displayName(for: candidate.url),
                url: URL(fileURLWithPath: path),
                icon: icon(for: path),
                isRunning: runningKeys.contains(key),
                isPinned: candidate.pinned
            ))
            if items.count >= maxItems { break }
        }
        return disambiguated(items)
    }

    /// The pinned list as paths: the user's own list if they made one, otherwise Finder + the Dock's apps.
    static func pinnedPaths() -> [String] {
        Settings.shared.customApps ?? ([finderPath] + dockApps().map(\.path))
    }

    /// Removes an app from the ring. The first edit turns "follow the Dock" into the user's own list.
    static func unpin(id: String) {
        Settings.shared.customApps = pinnedPaths().filter { key(for: URL(fileURLWithPath: $0)) != id }
    }

    /// Adds apps to the end of the ring, skipping ones already there.
    static func pin(_ urls: [URL]) {
        var list = pinnedPaths()
        var keys = Set(list.map { key(for: URL(fileURLWithPath: $0)) })
        for url in urls where url.pathExtension == "app" {
            let key = key(for: url)
            guard !keys.contains(key) else { continue }
            keys.insert(key)
            list.append(url.standardizedFileURL.path)
        }
        Settings.shared.customApps = list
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
            guard counts[item.name, default: 0] > 1 else { return item }
            let file = item.url.deletingPathExtension().lastPathComponent
            guard file != item.name else { return item }
            return AppItem(id: item.id, name: "\(item.name) (\(file))", url: item.url, icon: item.icon,
                           isRunning: item.isRunning, isPinned: item.isPinned)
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
