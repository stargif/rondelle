import AppKit
import ApplicationServices
import XCTest
@testable import Rondelle

/// All in Accessibility's coordinates: y grows downwards.
final class WindowSnapGeometryTests: XCTestCase {
    private let main = CGRect(x: 0, y: 32, width: 1512, height: 950)
    /// Above and to the left of the primary display.
    private let second = CGRect(x: -195, y: -1080, width: 1920, height: 1080)
    private let window = CGRect(x: 100, y: 100, width: 600, height: 400)

    private func snap(_ position: SnapPosition, _ window: CGRect? = nil, _ screens: [CGRect]? = nil, gap: CGFloat = 0) -> CGRect {
        WindowSnap.frame(for: position, window: window ?? self.window, visibleFrames: screens ?? [main, second], gap: gap)
    }

    func testHalvesAndCorners() {
        XCTAssertEqual(snap(.left), CGRect(x: 0, y: 32, width: 756, height: 950))
        XCTAssertEqual(snap(.right), CGRect(x: 756, y: 32, width: 756, height: 950))
        XCTAssertEqual(snap(.top), CGRect(x: 0, y: 32, width: 1512, height: 475))
        XCTAssertEqual(snap(.bottom), CGRect(x: 0, y: 507, width: 1512, height: 475))
        XCTAssertEqual(snap(.topLeft), CGRect(x: 0, y: 32, width: 756, height: 475))
        XCTAssertEqual(snap(.topRight), CGRect(x: 756, y: 32, width: 756, height: 475))
        XCTAssertEqual(snap(.bottomLeft), CGRect(x: 0, y: 507, width: 756, height: 475))
        XCTAssertEqual(snap(.bottomRight), CGRect(x: 756, y: 507, width: 756, height: 475))
        XCTAssertEqual(snap(.fill), main)
    }

    func testThirdsMeetWithoutGapsOnAnyWidth() {
        for width in [1000, 1001, 1002, 1366] as [CGFloat] {
            let screen = CGRect(x: 0, y: 0, width: width, height: 700)
            let left = snap(.leftThird, nil, [screen]), center = snap(.centerThird, nil, [screen]), right = snap(.rightThird, nil, [screen])
            XCTAssertEqual(left.maxX, center.minX)
            XCTAssertEqual(center.maxX, right.minX)
            XCTAssertEqual(right.maxX, width)
            XCTAssertEqual(snap(.leftTwoThirds, nil, [screen]), left.union(center))
            XCTAssertEqual(snap(.rightTwoThirds, nil, [screen]), center.union(right))
        }
    }

    func testTheGapIsTheSameEverywhere() {
        let left = snap(.leftThird, gap: 10), center = snap(.centerThird, gap: 10), right = snap(.rightThird, gap: 10)
        XCTAssertEqual(left.minX, main.minX + 10)
        XCTAssertEqual(center.minX - left.maxX, 10)
        XCTAssertEqual(right.minX - center.maxX, 10)
        XCTAssertEqual(right.maxX, main.maxX - 10)
        XCTAssertEqual(snap(.bottom, gap: 10).minY - snap(.top, gap: 10).maxY, 10)
        XCTAssertEqual(snap(.fill, gap: 10), main.insetBy(dx: 10, dy: 10))
    }

    func testNonsenseGapsStillLeaveAWindow() {
        XCTAssertEqual(snap(.fill, gap: -50), main)
        for position in SnapPosition.allCases {
            let frame = snap(position, gap: 100_000)
            XCTAssertGreaterThan(frame.width, 100)
            XCTAssertGreaterThan(frame.height, 100)
        }
    }

    func testEveryPositionStaysOnItsDisplay() {
        for screens in [[main, second], [second, main]] {
            for start in [window, CGRect(x: -100, y: -700, width: 500, height: 300), CGRect(x: 0, y: 0, width: 5000, height: 5000)] {
                for position in SnapPosition.allCases where position != .nextDisplay {
                    let frame = snap(position, start, screens, gap: 7)
                    XCTAssertTrue(screens.contains { $0.contains(frame) }, "\(position) \(frame)")
                }
            }
        }
    }

    func testTheDisplayShowingMostOfTheWindowCounts() {
        XCTAssertEqual(snap(.fill, CGRect(x: 200, y: -300, width: 400, height: 400)), second)
        XCTAssertEqual(snap(.fill, CGRect(x: 200, y: -100, width: 400, height: 400)), main)
        // On neither: the nearest one.
        XCTAssertEqual(snap(.fill, CGRect(x: 1600, y: 600, width: 100, height: 100)), main)
        XCTAssertEqual(snap(.fill, CGRect(x: -500, y: -900, width: 100, height: 100)), second)
        XCTAssertEqual(snap(.fill, window, []), window)
    }

    func testCenterKeepsTheSizeUnlessTooLarge() {
        XCTAssertEqual(snap(.center), CGRect(x: 456, y: 307, width: 600, height: 400))
        XCTAssertEqual(snap(.center, CGRect(x: 0, y: 40, width: 3000, height: 200)), CGRect(x: 0, y: 407, width: 1512, height: 200))
    }

    func testNextDisplayKeepsRelativeSizeAndPosition() {
        XCTAssertEqual(snap(.nextDisplay, snap(.right)), CGRect(x: 765, y: -1080, width: 960, height: 1080))
        XCTAssertEqual(snap(.nextDisplay, second), main)
        for position in [SnapPosition.left, .bottomRight, .fill, .topLeft] {
            let there = snap(.nextDisplay, snap(position))
            XCTAssertEqual(snap(.nextDisplay, there), snap(position), "and back")
        }
        XCTAssertEqual(snap(.nextDisplay, window, [main]), window)
    }

    func testThreeDisplaysTakeTurns() {
        let third = CGRect(x: 1512, y: 0, width: 1000, height: 800)
        var frame = window, seen: [Int?] = []
        for _ in 0..<4 {
            frame = snap(.nextDisplay, frame, [main, second, third])
            seen.append(WindowSnap.displayIndex(of: frame, in: [main, second, third]))
        }
        XCTAssertEqual(seen, [1, 2, 0, 1])
    }

    func testAWindowThatRefusesItsSize() {
        // Too wide for the right half: against the right edge instead of beyond it.
        XCTAssertEqual(WindowSnap.refit(CGSize(width: 900, height: 950), to: snap(.right), on: main), CGRect(x: 612, y: 32, width: 900, height: 950))
        // Too small: at its own edge or corner, not adrift.
        XCTAssertEqual(WindowSnap.refit(CGSize(width: 700, height: 400), to: snap(.right), on: main).maxX, 1512)
        XCTAssertEqual(WindowSnap.refit(CGSize(width: 700, height: 400), to: snap(.bottomRight), on: main), CGRect(x: 812, y: 582, width: 700, height: 400))
        XCTAssertEqual(WindowSnap.refit(CGSize(width: 700, height: 400), to: snap(.left), on: main).origin, CGPoint(x: 0, y: 32))
        XCTAssertEqual(WindowSnap.refit(CGSize(width: 712, height: 500), to: snap(.fill), on: main), CGRect(x: 400, y: 32, width: 712, height: 500))
        // Larger than the screen: the title bar stays within reach.
        XCTAssertEqual(WindowSnap.refit(CGSize(width: 2000, height: 1200), to: snap(.bottomRight), on: main).origin, CGPoint(x: 0, y: 32))
    }

    func testFlippingBetweenCoordinates() {
        // A display above and to the left, as AppKit describes it.
        let appKit = CGRect(x: -195, y: 982, width: 1920, height: 1080)
        XCTAssertEqual(WindowSnap.flipped(appKit, primaryHeight: 982), second)
        XCTAssertEqual(WindowSnap.flipped(second, primaryHeight: 982), appKit)
        XCTAssertEqual(WindowSnap.flipped(CGRect(x: 0, y: 0, width: 1512, height: 950), primaryHeight: 982), main)
    }
}

/// Moves a real window, but only one of its own.
final class WindowSnapApplyTests: XCTestCase {
    private var window: NSWindow!

    override func setUpWithError() throws {
        try XCTSkipUnless(AXIsProcessTrusted(), "needs the Accessibility permission")
        // Accessibility answers only for apps that have finished launching.
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.finishLaunching()
        let screen = try XCTUnwrap(NSScreen.main, "needs a display").visibleFrame
        window = NSWindow(contentRect: NSRect(x: screen.midX - 200, y: screen.midY - 150, width: 400, height: 300),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "RondelleSnapTest"
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    }

    override func tearDown() {
        window?.close()
        window = nil
    }

    /// The window as Accessibility sees it. Never anyone else's.
    private func element() throws -> AXUIElement {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as CFString, &value)
        let found = (value as? [AXUIElement] ?? []).first {
            var title: CFTypeRef?
            AXUIElementCopyAttributeValue($0, kAXTitleAttribute as CFString, &title)
            return title as? String == "RondelleSnapTest"
        }
        guard let found else { throw XCTSkip("Accessibility doesn't list the test's window") }
        return found
    }

    /// Off the main thread, as title bar swipes and layouts do it.
    private func apply(_ position: SnapPosition, to element: AXUIElement, gap: CGFloat = 0) -> Bool {
        let screens = WindowSnap.visibleFrames(), done = expectation(description: "moved")
        var result = false
        DispatchQueue.global().async {
            result = WindowSnap.apply(position, to: element, visibleFrames: screens, gap: gap)
            DispatchQueue.main.async { done.fulfill() }
        }
        wait(for: [done], timeout: 5)
        return result
    }

    private func frame() throws -> CGRect {
        WindowSnap.flipped(window.frame, primaryHeight: try XCTUnwrap(NSScreen.screens.first).frame.height)
    }

    func testTheWindowGoesWhereItShould() throws {
        let element = try element(), screens = WindowSnap.visibleFrames()
        for position in SnapPosition.allCases where position != .nextDisplay || screens.count > 1 {
            let target = WindowSnap.frame(for: position, window: try frame(), visibleFrames: screens, gap: 8)
            XCTAssertTrue(apply(position, to: element, gap: 8), "\(position)")
            let actual = try frame()
            XCTAssertTrue(WindowSnap.isClose(actual, target), "\(position): \(actual) instead of \(target)")
        }
    }

    func testAWindowWithLimitsStaysOnScreen() throws {
        window.contentMinSize = NSSize(width: 900, height: 200)
        window.contentMaxSize = NSSize(width: 1000, height: 300)
        let element = try element(), screens = WindowSnap.visibleFrames()
        let index = try XCTUnwrap(WindowSnap.displayIndex(of: try frame(), in: screens))
        XCTAssertTrue(apply(.bottomRight, to: element))
        XCTAssertEqual(try frame().maxX, screens[index].maxX, accuracy: 1)
        XCTAssertEqual(try frame().maxY, screens[index].maxY, accuracy: 1)
        XCTAssertGreaterThanOrEqual(try frame().width, 900)
    }

    func testFromTheMainThreadToo() throws {
        let element = try element(), screens = WindowSnap.visibleFrames()
        let target = WindowSnap.frame(for: .left, window: try frame(), visibleFrames: screens)
        XCTAssertTrue(WindowSnap.apply(.left, to: element))
        XCTAssertTrue(WindowSnap.isClose(try frame(), target))
    }
}
