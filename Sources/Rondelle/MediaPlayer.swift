import SwiftUI

/// What is playing in Music or Spotify, and the controls for it. Neither app is ever opened by this: one that isn't
/// running is left alone. To be used on the main thread.
final class MediaPlayer: ObservableObject {
    enum Player: String, CaseIterable {
        case music = "com.apple.Music"
        case spotify = "com.spotify.client"

        var name: String { self == .music ? Loc.t("Music", "音乐") : "Spotify" }
    }

    struct Track: Equatable {
        var player: Player
        var title: String
        var artist: String
        var album: String
        /// In seconds; 0 when unknown, as for a radio station.
        var duration: TimeInterval
        /// Where it was at `readAt`.
        var position: TimeInterval
        var isPlaying: Bool
        var readAt: Date
        /// Spotify gives its covers as web addresses.
        var artworkAddress = ""

        /// Goes on between two looks at the player, so the progress moves smoothly.
        func position(at date: Date) -> TimeInterval {
            let position = position + (isPlaying ? max(0, date.timeIntervalSince(readAt)) : 0)
            return duration > 0 ? min(position, duration) : position
        }

        fileprivate var identity: [String] { [player.rawValue, title, artist, album] }
    }

    /// Runs an AppleScript and gives back what it returned, on any thread.
    typealias ScriptRunner = (String, @escaping (Result<String, Error>) -> Void) -> Void

    /// nil when nothing is loaded in either app.
    @Published private(set) var track: Track?
    @Published private(set) var artwork: NSImage?
    /// Why the player can't be read, such as a missing permission.
    @Published private(set) var problem: String?

    private let runScript: ScriptRunner
    private let isRunning: (Player) -> Bool
    private let load: (URL, @escaping (Data?) -> Void) -> Void
    private let now: () -> Date
    private var timer: Timer?
    private var isReading = false
    /// Counts the commands, so that a look at the player from before one doesn't undo what it did.
    private var commands = 0

    init(runScript: @escaping ScriptRunner = MediaPlayer.osascript,
         isRunning: @escaping (Player) -> Bool = { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.rawValue).isEmpty },
         load: @escaping (URL, @escaping (Data?) -> Void) -> Void = MediaPlayer.download,
         now: @escaping () -> Date = Date.init) {
        self.runScript = runScript
        self.isRunning = isRunning
        self.load = load
        self.now = now
    }

    deinit { timer?.invalidate() }

    /// Keeps up with the player while it is on screen.
    func start(every seconds: TimeInterval = 2) {
        stop()
        refresh()
        let timer = Timer(timeInterval: seconds, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - Reading

    func refresh() {
        guard !isReading else { return }
        let running = Player.allCases.filter(isRunning)
        guard !running.isEmpty else {
            problem = nil
            return show(nil)
        }
        isReading = true
        read(running[...], found: [], problem: nil, commands: commands)
    }

    /// One player after the other.
    private func read(_ players: ArraySlice<Player>, found: [Track], problem: String?, commands: Int) {
        guard let player = players.first else {
            isReading = false
            guard commands == self.commands else { return refresh() }
            self.problem = found.isEmpty ? problem : nil
            // The one that plays; between two that don't, the one already showing.
            return show(found.first(where: \.isPlaying) ?? found.first { $0.player == track?.player } ?? found.first)
        }
        run(Self.stateScript(for: player)) { [weak self] result in
            guard let self else { return }
            var found = found, problem = problem
            switch result {
            case .success(let text): if let track = Self.track(from: text, player: player, at: self.now()) { found.append(track) }
            case .failure(let error): problem = problem ?? error.localizedDescription
            }
            self.read(players.dropFirst(), found: found, problem: problem, commands: commands)
        }
    }

    private func show(_ new: Track?) {
        let isSame = new?.identity == track?.identity
        if new != track { track = new }
        guard !isSame else { return }
        artwork = nil
        guard let new else { return }
        let use = { [weak self] (data: Data?) in
            // The next track may have started while this one's cover was on its way.
            guard let self, self.track?.identity == new.identity else { return }
            self.artwork = data.flatMap(NSImage.init(data:))
        }
        switch new.player {
        case .music:
            run(Self.artworkScript) { result in use((try? result.get()).flatMap(Self.data(fromScript:))) }
        case .spotify:
            guard let url = URL(string: new.artworkAddress), url.scheme == "https" else { return }
            load(url) { data in DispatchQueue.main.async { use(data) } }
        }
    }

    private func run(_ script: String, _ done: @escaping (Result<String, Error>) -> Void) {
        runScript(script) { result in DispatchQueue.main.async { done(result) } }
    }

    // MARK: - Controls

    func playPause() {
        command("playpause") { [now] track in
            track.position = track.position(at: now())
            track.readAt = now()
            track.isPlaying.toggle()
        }
    }

    func next() { command("next track") }
    func previous() { command("previous track") }

    func seek(to position: TimeInterval) {
        guard let track, track.duration > 0, position.isFinite else { return }
        let position = min(max(position, 0), track.duration)
        // Written with a point in every language, as AppleScript wants it.
        command("set player position to \(String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), position))") { [now] track in
            track.position = position
            track.readAt = now()
        }
    }

    /// - Parameter change: what it will do, shown at once.
    private func command(_ command: String, change: ((inout Track) -> Void)? = nil) {
        guard var track, isRunning(track.player) else { return refresh() }
        commands += 1
        if let change {
            change(&track)
            self.track = track
        }
        run(Self.script(for: track.player, command)) { [weak self] result in
            guard let self else { return }
            if case .failure(let error) = result { self.problem = error.localizedDescription }
            self.refresh()
        }
    }

    // MARK: - Scripts

    /// Asks again whether the app is running: it may have quit since, and telling it something would open it.
    private static func script(for player: Player, _ body: String) -> String {
        """
        if application id "\(player.rawValue)" is running then
        tell application id "\(player.rawValue)"
        \(body)
        end tell
        end if
        """
    }

    /// Joined by a character that no title contains.
    static func stateScript(for player: Player) -> String {
        script(for: player, """
        if player state is stopped then return ""
        set theState to "paused"
        if player state is playing then set theState to "playing"
        set theTrack to current track
        set theMark to character id 31
        return theState & theMark & (name of theTrack) & theMark & (artist of theTrack) & theMark & (album of theTrack) & theMark \
        & (duration of theTrack) & theMark & (player position) & theMark & \(player == .spotify ? "(artwork url of theTrack)" : "\"\"")
        """)
    }

    static let artworkScript = script(for: .music, "return raw data of artwork 1 of current track")

    static func track(from text: String, player: Player, at date: Date) -> Track? {
        let parts = text.trimmingCharacters(in: .newlines).components(separatedBy: "\u{1F}")
        guard parts.count == 7, !parts[1].isEmpty else { return nil }
        // AppleScript writes numbers the way the user's language does: 12,5.
        func number(_ text: String) -> Double {
            guard let value = Double(text.replacingOccurrences(of: ",", with: ".")), value.isFinite else { return 0 }
            return max(0, value)
        }
        // Spotify gives the duration in milliseconds, though the position in seconds.
        return Track(player: player, title: parts[1], artist: parts[2], album: parts[3],
                     duration: number(parts[4]) / (player == .spotify ? 1000 : 1), position: number(parts[5]),
                     isPlaying: parts[0] == "playing", readAt: date, artworkAddress: parts[6])
    }

    /// Reads "«data tdta89504E47…»", which is how `osascript` prints a picture.
    static func data(fromScript text: String) -> Data? {
        guard let start = text.range(of: "«data "), let end = text.range(of: "»", range: start.upperBound..<text.endIndex) else { return nil }
        let digits = Array(text[start.upperBound..<end.lowerBound].utf8.dropFirst(4))
        guard !digits.isEmpty, digits.count.isMultiple(of: 2) else { return nil }
        func value(_ digit: UInt8) -> UInt8? { Character(UnicodeScalar(digit)).hexDigitValue.map(UInt8.init) }
        var data = Data(capacity: digits.count / 2)
        for i in stride(from: 0, to: digits.count, by: 2) {
            guard let high = value(digits[i]), let low = value(digits[i + 1]) else { return nil }
            data.append(high << 4 | low)
        }
        return data
    }

    static func osascript(_ source: String, done: @escaping (Result<String, Error>) -> Void) {
        _ = ProcessRunner.start(ProcessRequest(path: "/usr/bin/osascript", arguments: ["-e", source], keepsOutput: true)) { output in
            if output.status == 0 { return done(.success(output.text)) }
            // "Can't get current track": nothing is loaded, as after opening the app.
            if output.errors.contains("(-1728)") { return done(.success("")) }
            done(.failure(ActionRunner.scriptError(output)))
        }
    }

    /// Covers only, without cookies or anything kept.
    static func download(_ url: URL, done: @escaping (Data?) -> Void) {
        let session = URLSession(configuration: .ephemeral)
        session.dataTask(with: url) { data, response, _ in done((response as? HTTPURLResponse)?.statusCode == 200 ? data : nil) }.resume()
        session.finishTasksAndInvalidate()
    }
}

/// What is playing, at a glance, with the buttons for it.
struct MediaCard: View {
    static let size = CGSize(width: 290, height: 110)

    @ObservedObject var player: MediaPlayer

    var body: some View {
        HStack(spacing: 12) {
            cover
            if let track = player.track { details(track) } else { nothing }
        }
        .padding(12)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(RoundedRectangle(cornerRadius: 13).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
    }

    private var cover: some View {
        ZStack {
            Color.primary.opacity(0.1)
            if let artwork = player.artwork {
                Image(nsImage: artwork).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "music.note").font(.system(size: 28)).foregroundStyle(.secondary)
            }
        }
        .frame(width: 86, height: 86)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
    }

    private var nothing: some View {
        Text(player.problem ?? Loc.t("Nothing is playing in Music or Spotify.", "“音乐”和 Spotify 都没有在播放。"))
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func details(_ track: MediaPlayer.Track) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(track.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Text([track.artist, track.album].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
            TimelineView(.periodic(from: track.readAt, by: 1)) { progress(track, at: track.position(at: $0.date)) }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                button("backward.fill", Loc.t("Previous Track", "上一首"), player.previous)
                button(track.isPlaying ? "pause.fill" : "play.fill", track.isPlaying ? Loc.t("Pause", "暂停") : Loc.t("Play", "播放"), player.playPause)
                button("forward.fill", Loc.t("Next Track", "下一首"), player.next)
            }
            .frame(maxWidth: .infinity)
        }
        .help(player.problem ?? track.player.name)
    }

    @ViewBuilder private func progress(_ track: MediaPlayer.Track, at position: TimeInterval) -> some View {
        if track.duration > 0 {
            HStack(spacing: 6) {
                Text(Self.time(position))
                GeometryReader { area in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.15))
                        Capsule().fill(Color.accentColor).frame(width: area.size.width * position / track.duration)
                    }
                    .frame(height: 4)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onEnded { player.seek(to: $0.location.x / area.size.width * track.duration) })
                }
                .frame(height: 14)
                Text(Self.time(track.duration))
            }
            .font(.system(size: 10).monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private func button(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14)).frame(width: 36, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }

    static func time(_ seconds: TimeInterval) -> String {
        let seconds = Int(min(max(seconds, 0), 359_999))
        let minutes = seconds / 60 % 60
        return seconds >= 3600 ? String(format: "%d:%02d:%02d", seconds / 3600, minutes, seconds % 60) : String(format: "%d:%02d", minutes, seconds % 60)
    }
}
