import AppKit
import ApplicationServices
import XCTest
@testable import Rondelle

private let mainScreen = CGRect(x: 0, y: 32, width: 1512, height: 950)
private let secondScreen = CGRect(x: -195, y: -1080, width: 1920, height: 1080)

final class WindowLayoutTests: XCTestCase {
    func testCapturingNotesDisplayFractionsAndOrder() {
        let layout = WindowLayouts.layout(name: "Work", windows: [("a", CGRect(x: 756, y: 32, width: 756, height: 475)),
                                                                  ("b", CGRect(x: -195, y: -540, width: 960, height: 540))],
                                          visibleFrames: [mainScreen, secondScreen])
        XCTAssertEqual(layout.name, "Work")
        XCTAssertEqual(layout.entries, [
            .init(app: "a", frame: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5), display: 0, order: 0),
            .init(app: "b", frame: CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5), display: 1, order: 1),
        ])
    }

    func testFramesSurviveTheTripThroughFractions() throws {
        for (display, screen) in [mainScreen, secondScreen].enumerated() {
            for size in stride(from: 201, to: 901, by: 77) as StrideTo<CGFloat> {
                let frame = CGRect(x: screen.minX + size / 3, y: screen.minY + 11, width: size, height: size - 50).integral
                let layout = WindowLayouts.layout(name: "", windows: [("a", frame)], visibleFrames: [mainScreen, secondScreen])
                XCTAssertEqual(layout.entries.first?.display, display)
                XCTAssertEqual(layout.entries.first?.place(on: [mainScreen, secondScreen])?.frame, frame)
            }
        }
    }

    func testPlacesOnOtherDisplaysThanBefore() throws {
        let entry = WindowLayout.Entry(app: "a", frame: CGRect(x: 0.5, y: 0, width: 0.5, height: 1), display: 1, order: 0)
        XCTAssertEqual(entry.place(on: [mainScreen, secondScreen])?.frame, CGRect(x: 765, y: -1080, width: 960, height: 1080))
        XCTAssertEqual(entry.place(on: [mainScreen])?.frame, CGRect(x: 756, y: 32, width: 756, height: 950), "the display is gone")
        XCTAssertNil(entry.place(on: []))
        let outside = WindowLayout.Entry(app: "a", frame: CGRect(x: 0.8, y: -0.2, width: 0.5, height: 1.5), display: 0, order: 0)
        XCTAssertTrue(mainScreen.contains(try XCTUnwrap(outside.place(on: [mainScreen])).frame))
    }

    func testEncodingRoundTrip() throws {
        let layout = WindowLayout(name: "工作", entries: [.init(app: "com.example.a", frame: CGRect(x: 1 / 3.0, y: 0, width: 2 / 3.0, height: 1), display: 1, order: 0)])
        XCTAssertEqual(try JSONDecoder().decode(WindowLayout.self, from: JSONEncoder().encode(layout)), layout)
    }

    func testWindowsAlreadyInPlaceStay() {
        let left = CGRect(x: 0, y: 0, width: 100, height: 100), right = CGRect(x: 100, y: 0, width: 100, height: 100), other = CGRect(x: 7, y: 7, width: 50, height: 50)
        XCTAssertEqual(WindowLayouts.pair([right, left], with: [left, right]), [1, 0])
        XCTAssertEqual(WindowLayouts.pair([other, left], with: [left, right]), [1, 0])
        XCTAssertEqual(WindowLayouts.pair([other, other], with: [left, right]), [0, 1])
        XCTAssertEqual(WindowLayouts.pair([other], with: [left, right]), [0, nil])
        XCTAssertEqual(WindowLayouts.pair([other, right, left], with: [left]), [2])
        XCTAssertEqual(WindowLayouts.pair([], with: [left]), [nil])
    }
}

final class WindowLayoutStoreTests: XCTestCase {
    private let suite = "RondelleWindowLayoutTests"
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
    }
    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    func testSavingUpdatingAndRemoving() {
        let store = WindowLayoutStore(defaults: defaults)
        XCTAssertEqual(store.layouts, [])
        var changes = 0
        let token = NotificationCenter.default.addObserver(forName: WindowLayoutStore.changed, object: nil, queue: nil) { _ in changes += 1 }
        defer { NotificationCenter.default.removeObserver(token) }

        var layout = WindowLayout(name: "One")
        store.update(layout)
        store.update(WindowLayout(name: "Two"))
        store.update(layout) // no change
        XCTAssertEqual(changes, 2)
        layout.name = "First"
        store.update(layout)
        XCTAssertEqual(WindowLayoutStore(defaults: defaults).layouts.map(\.name), ["First", "Two"])
        XCTAssertEqual(store.layout(layout.id)?.name, "First")
        store.remove(layout.id)
        XCTAssertEqual(WindowLayoutStore(defaults: defaults).layouts.map(\.name), ["Two"])
    }

    func testReloadingAfterAnImport() {
        let store = WindowLayoutStore(defaults: defaults)
        WindowLayoutStore(defaults: defaults).update(WindowLayout(name: "Imported"))
        XCTAssertEqual(store.layouts, [])
        store.reload()
        XCTAssertEqual(store.layouts.map(\.name), ["Imported"])
        defaults.set(Data("nonsense".utf8), forKey: "windowLayouts")
        store.reload()
        XCTAssertEqual(store.layouts, [])
    }
}

/// Restoring on a pretend Mac: no real app or window is touched.
final class WindowLayoutRestoreTests: XCTestCase {
    /// Used from one background thread at a time, and read only once that is done.
    private final class Mac {
        struct App {
            var isInstalled = true, isRunning = true
            var windows: [CGRect] = []
            /// Windows that come after it was opened, with the seconds each takes.
            var later: [(after: TimeInterval, frame: CGRect)] = []
            var opened: TimeInterval?
        }
        var apps: [String: App] = [:]
        var time: TimeInterval = 100
        var front: String? = "com.example.front"
        var log: [String] = []
        private var elements: [(element: AXUIElement, app: String, index: Int)] = []

        /// Stands for a window; the made-up process ids keep them apart.
        private func element(_ app: String, _ index: Int) -> AXUIElement {
            if let known = elements.first(where: { $0.app == app && $0.index == index }) { return known.element }
            let element = AXUIElementCreateApplication(pid_t(900_000 + elements.count))
            elements.append((element, app, index))
            return element
        }

        private func name(_ element: AXUIElement) -> (app: String, index: Int) {
            elements.first { CFEqual($0.element, element) }.map { ($0.app, $0.index) } ?? ("?", 0)
        }

        var system: WindowLayouts.System {
            .init(visibleFrames: { [mainScreen] },
                  isRunning: { self.apps[$0]?.isRunning ?? false },
                  open: { app in
                      guard self.apps[app]?.isInstalled == true else { return false }
                      self.log.append("open \(app)")
                      self.apps[app]?.opened = self.time
                      return true
                  },
                  windows: { app in
                      guard var state = self.apps[app] else { return [] }
                      if let opened = state.opened {
                          state.windows += state.later.filter { self.time - opened >= $0.after }.map(\.frame)
                          state.later.removeAll { self.time - opened >= $0.after }
                          self.apps[app] = state
                      }
                      return state.windows.enumerated().map { .init(element: self.element(app, $0), frame: $1) }
                  },
                  move: { element, target, _ in
                      let window = self.name(element)
                      self.apps[window.app]?.windows[window.index] = target
                      self.log.append("move \(window.app)\(window.index)")
                      return true
                  },
                  raise: { let window = self.name($0); self.log.append("raise \(window.app)\(window.index)") },
                  frontApp: { self.front },
                  bringForward: { self.front = $0; self.log.append("front \($0)") },
                  now: { self.time },
                  sleep: { self.time += $0 })
        }
    }

    private let mac = Mac()
    private let small = CGRect(x: 50, y: 60, width: 300, height: 200)
    private let left = CGRect(x: 0, y: 32, width: 756, height: 950), right = CGRect(x: 756, y: 32, width: 756, height: 950)

    private func restore(_ windows: [(String, CGRect)]) -> [String] {
        let layout = WindowLayouts.layout(name: "", windows: windows, visibleFrames: [mainScreen])
        var missing: [String] = []
        let done = expectation(description: "restored")
        WindowLayouts.restore(layout, system: mac.system) {
            XCTAssertTrue(Thread.isMainThread)
            missing = $0.map(\.app)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        return missing
    }

    func testRunningAppsArePutBackInTheirOldOrder() {
        mac.apps = ["a": .init(windows: [small, small]), "b": .init(windows: [small])]
        XCTAssertEqual(restore([("b", left), ("a", right), ("a", left)]), [])
        XCTAssertEqual(mac.apps["a"]?.windows, [right, left])
        XCTAssertEqual(mac.apps["b"]?.windows, [left])
        XCTAssertEqual(mac.log.suffix(4), ["raise a1", "raise a0", "raise b0", "front b"])
        XCTAssertEqual(mac.time, 100, "nothing to wait for")
    }

    func testAMissingAppIsStartedAndGivenTimeForAllItsWindows() {
        mac.apps = ["a": .init(isRunning: false, later: [(3, small), (4, small)])]
        XCTAssertEqual(restore([("a", left), ("a", right)]), [])
        XCTAssertEqual(mac.log.filter { $0.hasPrefix("open") }, ["open a"])
        XCTAssertEqual(mac.apps["a"]?.windows, [left, right])
        XCTAssertEqual(mac.log.last, "front a")
    }

    func testAnAppThatNeverShowsAWindowIsGivenUp() {
        mac.apps = ["a": .init(isRunning: false), "b": .init(windows: [small]), "c": .init(isInstalled: false, isRunning: false), "d": .init()]
        XCTAssertEqual(restore([("a", left), ("b", right), ("c", left), ("d", left)]), ["a", "c", "d"])
        XCTAssertEqual(mac.apps["b"]?.windows, [right])
        XCTAssertEqual(mac.time - 100, WindowLayouts.launchLimit, accuracy: 0.5)
    }

    func testFewerWindowsThanBefore() {
        mac.apps = ["a": .init(windows: [small])]
        XCTAssertEqual(restore([("a", left), ("a", right)]), ["a"])
        XCTAssertEqual(mac.apps["a"]?.windows, [left])
    }

    func testLatecomersDoNotInterruptTheUser() {
        mac.apps = ["a": .init(isRunning: false, later: [(5, small)]), "b": .init(windows: [small])]
        var system = mac.system
        let sleep = system.sleep
        system.sleep = { sleep($0); self.mac.front = "com.example.other" }
        let done = expectation(description: "restored")
        WindowLayouts.restore(WindowLayouts.layout(name: "", windows: [("a", left), ("b", right)], visibleFrames: [mainScreen]), system: system) { _ in done.fulfill() }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(mac.apps["a"]?.windows, [left])
        XCTAssertEqual(mac.log.filter { $0.hasPrefix("front") }, ["front b"])
    }

    func testAnotherLayoutEndsTheFirst() {
        mac.apps = ["a": .init(isRunning: false)]
        var system = mac.system
        system.sleep = { _ in usleep(1000) } // its clock stands still, so it would wait forever
        let second = expectation(description: "second"), later = expectation(description: "the first had time to end")
        let layout = WindowLayouts.layout(name: "", windows: [("a", left)], visibleFrames: [mainScreen])
        WindowLayouts.restore(layout, system: system) { _ in XCTFail("it was given up, so nothing is missing from it") }
        WindowLayouts.restore(WindowLayout(name: ""), system: Mac().system) { XCTAssertEqual($0, []); second.fulfill() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { later.fulfill() }
        wait(for: [second, later], timeout: 5)
        XCTAssertEqual(mac.log.filter { $0.hasPrefix("front") }, [])
    }
}
