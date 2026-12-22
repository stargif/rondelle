import SwiftUI
import XCTest
@testable import Rondelle

final class MediaPlayerTests: XCTestCase {
    private var running: Set<MediaPlayer.Player> = []
    private var states: [MediaPlayer.Player: Result<String, Error>] = [:]
    private var artwork = ""
    private var scripts: [String] = []
    private var loaded: [URL] = []
    private var time = Date(timeIntervalSince1970: 1000)
    /// Scripts waiting to be answered, while set.
    private var held: [() -> Void]?

    private func player() -> MediaPlayer {
        MediaPlayer(runScript: { [unowned self] script, done in
            scripts.append(script)
            let app = MediaPlayer.Player.allCases.first { script.contains($0.rawValue) }
            var answer: Result<String, Error> = .success("")
            if script.contains("raw data") { answer = .success(artwork) } else if script.contains("theState"), let app { answer = states[app] ?? .success("") }
            if held != nil { held?.append { done(answer) } } else { done(answer) }
        }, isRunning: { [unowned self] in running.contains($0) }, load: { [unowned self] url, done in
            loaded.append(url)
            done(nil)
        }, now: { [unowned self] in time })
    }

    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }

    private func state(_ state: String, _ title: String, duration: String = "200", position: String = "10", cover: String = "") -> Result<String, Error> {
        .success([state, title, "Artist", "Album", duration, position, cover].joined(separator: "\u{1F}") + "\n")
    }

    func testAppsThatAreNotRunningAreLeftAlone() {
        let player = player()
        player.refresh()
        player.playPause()
        player.next()
        player.seek(to: 3)
        settle()
        XCTAssertEqual(scripts, [])
        XCTAssertNil(player.track)
    }

    func testEveryScriptChecksAgainThatTheAppIsRunning() {
        running = [.music, .spotify]
        states = [.music: state("playing", "Song")]
        let player = player()
        player.refresh()
        settle()
        player.playPause()
        player.next()
        player.previous()
        player.seek(to: 42)
        settle()
        XCTAssertGreaterThan(scripts.count, 6)
        for script in scripts {
            XCTAssertTrue(script.hasPrefix("if application id \"com.") && script.contains("\" is running then\ntell application id"), script)
        }
        for command in ["playpause", "next track", "previous track", "set player position to 42.0"] {
            XCTAssertTrue(scripts.contains { $0.contains("com.apple.Music") && $0.contains(command) }, command)
        }
    }

    func testReadingATrack() throws {
        let read = { (text: Result<String, Error>, player: MediaPlayer.Player) in
            MediaPlayer.track(from: try text.get(), player: player, at: Date(timeIntervalSince1970: 0))
        }
        let music = try XCTUnwrap(try read(state("playing", "Song, \"quoted\"", duration: "201,5", position: "1,25E+1"), .music))
        XCTAssertEqual(music.title, "Song, \"quoted\"")
        XCTAssertEqual(music.duration, 201.5)
        XCTAssertEqual(music.position, 12.5)
        XCTAssertTrue(music.isPlaying)
        XCTAssertEqual(try read(state("paused", "Song", duration: "201500"), .spotify)?.duration, 201.5)
        XCTAssertEqual(try read(state("playing", "Radio", duration: "missing value"), .music)?.duration, 0)
        XCTAssertNil(try read(.success("\n"), .music))
    }

    func testThePositionGoesOnWhilePlaying() {
        let start = Date(timeIntervalSince1970: 0)
        var track = MediaPlayer.Track(player: .music, title: "", artist: "", album: "", duration: 100, position: 90, isPlaying: true, readAt: start)
        XCTAssertEqual(track.position(at: start.addingTimeInterval(5)), 95)
        XCTAssertEqual(track.position(at: start.addingTimeInterval(50)), 100)
        track.isPlaying = false
        XCTAssertEqual(track.position(at: start.addingTimeInterval(5)), 90)
    }

    func testTheAppThatPlaysIsShown() {
        running = [.music, .spotify]
        states = [.music: state("paused", "Quiet"), .spotify: state("playing", "Loud")]
        let player = player()
        player.refresh()
        settle()
        XCTAssertEqual(player.track?.title, "Loud")
        states[.spotify] = state("paused", "Loud")
        player.refresh()
        settle()
        XCTAssertEqual(player.track?.title, "Loud", "stays with the one it was showing")
        running = [.music]
        player.refresh()
        settle()
        XCTAssertEqual(player.track?.title, "Quiet")
    }

    func testAPauseShowsAtOnceAndAnOlderAnswerDoesNotUndoIt() {
        running = [.music]
        states = [.music: state("playing", "Song")]
        let player = player()
        player.refresh()
        settle()
        held = []
        player.refresh()
        time.addTimeInterval(4)
        player.playPause()
        XCTAssertEqual(player.track?.isPlaying, false)
        XCTAssertEqual(player.track?.position, 14)
        let old = held ?? []
        states[.music] = state("paused", "Song", position: "14")
        held = nil
        old.first?() // the look from before the pause, which still says "playing"
        settle()
        XCTAssertEqual(player.track?.isPlaying, false)
    }

    func testArtworkIsReadOncePerTrack() throws {
        let image = NSImage(size: NSSize(width: 2, height: 2), flipped: false) { _ in true }
        artwork = "«data tdta" + (try XCTUnwrap(image.tiffRepresentation)).map { String(format: "%02X", $0) }.joined() + "»\n"
        running = [.music]
        states = [.music: state("playing", "One")]
        let player = player()
        for _ in 0..<3 {
            player.refresh()
            settle()
        }
        XCTAssertNotNil(player.artwork)
        XCTAssertEqual(scripts.filter { $0.contains("raw data") }.count, 1)
        artwork = ""
        states = [.music: state("playing", "Two")]
        player.refresh()
        settle()
        XCTAssertNil(player.artwork)
    }

    func testCoversAreOnlyLoadedOverHTTPS() {
        running = [.spotify]
        states = [.spotify: state("playing", "One", cover: "file:///etc/hosts")]
        let player = player()
        player.refresh()
        settle()
        states = [.spotify: state("playing", "Two", cover: "https://example.com/cover")]
        player.refresh()
        settle()
        XCTAssertEqual(loaded.map(\.absoluteString), ["https://example.com/cover"])
    }

    func testAMissingPermissionIsShown() {
        running = [.music]
        states = [.music: .failure(ActionError(message: "Not allowed"))]
        let player = player()
        player.refresh()
        settle()
        XCTAssertEqual(player.problem, "Not allowed")
        running = []
        player.refresh()
        XCTAssertNil(player.problem)
    }

    func testPictureData() {
        XCTAssertEqual(MediaPlayer.data(fromScript: "«data tdta00FF10»"), Data([0, 255, 16]))
        for bad in ["", "«data tdta»", "«data tdta0»", "«data tdtaXY»", "missing value"] { XCTAssertNil(MediaPlayer.data(fromScript: bad), bad) }
    }

    @MainActor func testTheCard() {
        XCTAssertEqual(MediaCard.time(65), "1:05")
        XCTAssertEqual(MediaCard.time(3725), "1:02:05")
        XCTAssertEqual(ImageRenderer(content: MediaCard(player: player())).nsImage?.size, NSSize(width: 290, height: 110))
    }
}
