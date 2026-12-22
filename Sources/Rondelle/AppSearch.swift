import AppKit

/// Finds apps, windows and ring items by a few typed letters.
enum AppSearch {
    /// How well `query` fits `text`; nil when it doesn't. Letters may be left out, but starts of words count most, so
    /// "vsc" finds Visual Studio Code. Chinese names are also found by their pinyin or its initials.
    static func score(_ query: String, in text: String) -> Int? {
        let wanted = Array(fold(query).filter { !$0.isWhitespace })
        guard !wanted.isEmpty else { return 0 }
        return forms(of: text).compactMap { score(wanted, words: $0) }.max()
    }

    /// Best matches first; equally good ones stay in the order given.
    static func rank<Item>(_ query: String, _ items: [Item], name: (Item) -> String) -> [Item] {
        items.enumerated()
            .compactMap { offset, item in score(query, in: name(item)).map { (offset: offset, score: $0, item: item) } }
            .sorted { ($1.score, $0.offset) < ($0.score, $1.offset) }
            .map(\.item)
    }

    private static func score(_ wanted: [Character], words: [[Character]]) -> Int? {
        let text = words.flatMap { $0 }
        guard wanted.count <= text.count else { return nil }
        var starts = Set<Int>(), at = 0
        for word in words { starts.insert(at); at += word.count }

        // best[j]: the best score with the letters so far placed and the last one at j.
        var best: [Int?] = text.indices.map { $0 == 0 || starts.contains($0) ? (text[$0] == wanted[0] ? ($0 == 0 ? 14 : 10) : nil) : (text[$0] == wanted[0] ? 1 : nil) }
        for letter in wanted.dropFirst() {
            var next = [Int?](repeating: nil, count: text.count), before: Int?
            for j in text.indices.dropFirst() {
                // The best placement ending anywhere earlier than the letter right before this one.
                if j >= 2, let score = best[j - 2] { before = max(before ?? score, score) }
                guard text[j] == letter else { continue }
                let following = best[j - 1].map { $0 + 6 }
                let jumping = before.map { $0 + (starts.contains(j) ? 9 : 1) }
                next[j] = [following, jumping, starts.contains(j) ? best[j - 1].map { $0 + 9 } : nil].compactMap { $0 }.max()
            }
            best = next
        }
        guard let found = best.compactMap({ $0 }).max() else { return nil }
        // Scattered letters in a long title are hardly what was meant.
        guard found >= wanted.count * 3 else { return nil }
        return found * 10 - min(text.count, 60) / 6 + (text.count == wanted.count ? 40 : 0)
    }

    private static var cache: [String: [[[Character]]]] = [:]

    private static func forms(of text: String) -> [[[Character]]] {
        if let known = cache[text] { return known }
        var forms = [words(of: text)]
        if text.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }),
           let latin = text.applyingTransform(.mandarinToLatin, reverse: false) {
            forms.append(words(of: latin))
        }
        if cache.count > 2000 { cache.removeAll() }
        cache[text] = forms
        return forms
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).lowercased()
    }

    private static func words(of text: String) -> [[Character]] {
        var words: [[Character]] = [], word: [Character] = [], last: Character?
        for character in text {
            // "FaceTime" is two words.
            if !character.isLetter && !character.isNumber || (character.isUppercase && last?.isLowercase == true) {
                if !word.isEmpty { words.append(word) }
                word = []
            }
            if character.isLetter || character.isNumber { word += Array(fold(String(character))) }
            last = character
        }
        if !word.isEmpty { words.append(word) }
        return words
    }

    // MARK: - Installed apps

    private static let queue = DispatchQueue(label: "rondelle.installed-apps", qos: .utility)
    private static var installed: [(url: URL, name: String)] = []
    private static var scannedAt: Date?

    /// Every installed app, as of the last scan. Main queue only.
    static var installedApps: [(url: URL, name: String)] { installed }

    /// Looks for installed apps again, at most once a minute.
    static func refreshInstalledApps() {
        if let scannedAt, Date().timeIntervalSince(scannedAt) < 60 { return }
        scannedAt = Date()
        queue.async {
            let folders = ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications", "/System/Library/CoreServices/Applications"]
            var found = [URL(fileURLWithPath: AppProvider.finderPath)]
            for folder in folders { found += apps(in: URL(fileURLWithPath: folder), depth: 2) }
            // Reading a couple of hundred names takes a moment, so it is done here too.
            let named = found.map { ($0, AppProvider.displayName(for: $0)) }
            DispatchQueue.main.async { installed = named }
        }
    }

    /// The best matches among what is in the rings and everything installed.
    static func find(_ query: String, in items: [AppItem], limit: Int = RingLayout.innerCapacity) -> [AppItem] {
        struct Candidate { let name: String, item: AppItem?, url: URL? }
        let ids = Set(items.map(\.id))
        // What is in the rings comes first among equals.
        let candidates = items.map { Candidate(name: $0.name, item: $0, url: nil) }
            + items.compactMap { item in item.originalName.map { Candidate(name: $0, item: item, url: nil) } }
            + installed.map { Candidate(name: $0.name, item: nil, url: $0.url) }
        var seen = Set<String>(), found: [AppItem] = []
        let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL.map(AppProvider.key(for:)) })
        for candidate in rank(query, candidates, name: \.name) {
            guard found.count < limit else { break }
            if let url = candidate.url, ids.contains(AppProvider.key(for: url)) { continue }
            guard let item = candidate.item ?? candidate.url.flatMap({ AppProvider.item(for: $0, running: running, isPinned: false) }),
                  seen.insert(item.id).inserted
            else { continue }
            found.append(item)
        }
        return found
    }

    static func apps(in folder: URL, depth: Int) -> [URL] {
        let contents = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
        return contents.flatMap { url -> [URL] in
            if url.pathExtension == "app" { return [url] }
            guard depth > 0, url.pathExtension.isEmpty, (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return [] }
            return apps(in: url, depth: depth - 1)
        }
    }
}
