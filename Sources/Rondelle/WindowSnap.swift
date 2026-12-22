import AppKit
import ApplicationServices

/// Puts windows into halves, corners and thirds of their screen, or on the next one.
///
/// Every rectangle here is in Accessibility's coordinates: the origin is the top left corner of the primary
/// display and y grows downwards, so displays above or to the left of it have negative origins. AppKit counts from
/// the bottom left instead; `flipped` converts between the two.
enum WindowSnap {
    // MARK: - Geometry

    /// Where the window goes. `visibleFrames` are the displays without menu bar and Dock, in the order that
    /// `nextDisplay` steps through them. The gap is kept both around the edges and between neighbouring windows.
    static func frame(for position: SnapPosition, window: CGRect, visibleFrames: [CGRect], gap: CGFloat = 0) -> CGRect {
        guard let index = displayIndex(of: window, in: visibleFrames) else { return window }
        let screen = visibleFrames[index]
        let gap = min(max(gap, 0), min(screen.width, screen.height) / 8)
        let area = screen.insetBy(dx: gap, dy: gap)
        let columns: ClosedRange<CGFloat>, rows: ClosedRange<CGFloat>
        switch position {
        case .left: (columns, rows) = (0...0.5, 0...1)
        case .right: (columns, rows) = (0.5...1, 0...1)
        case .top: (columns, rows) = (0...1, 0...0.5)
        case .bottom: (columns, rows) = (0...1, 0.5...1)
        case .topLeft: (columns, rows) = (0...0.5, 0...0.5)
        case .topRight: (columns, rows) = (0.5...1, 0...0.5)
        case .bottomLeft: (columns, rows) = (0...0.5, 0.5...1)
        case .bottomRight: (columns, rows) = (0.5...1, 0.5...1)
        case .leftThird: (columns, rows) = (0...1 / 3, 0...1)
        case .centerThird: (columns, rows) = (1 / 3...2 / 3, 0...1)
        case .rightThird: (columns, rows) = (2 / 3...1, 0...1)
        case .leftTwoThirds: (columns, rows) = (0...2 / 3, 0...1)
        case .rightTwoThirds: (columns, rows) = (1 / 3...1, 0...1)
        case .fill: (columns, rows) = (0...1, 0...1)
        case .center:
            let centered = CGRect(x: (area.midX - window.width / 2).rounded(), y: (area.midY - window.height / 2).rounded(),
                                  width: window.width, height: window.height)
            return inside(centered, area)
        case .nextDisplay:
            guard visibleFrames.count > 1 else { return window }
            let next = visibleFrames[(index + 1) % visibleFrames.count]
            return inside(rect(of: fractions(of: window, in: screen), in: next), next)
        }
        // Rounding the edges rather than the sizes makes neighbours meet exactly, whatever the screen's width.
        let left = (area.minX + (area.width + gap) * columns.lowerBound).rounded()
        let right = (area.minX + (area.width + gap) * columns.upperBound - gap).rounded()
        let top = (area.minY + (area.height + gap) * rows.lowerBound).rounded()
        let bottom = (area.minY + (area.height + gap) * rows.upperBound - gap).rounded()
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// The display that shows most of the window, or the nearest one when it is on none of them.
    static func displayIndex(of window: CGRect, in visibleFrames: [CGRect]) -> Int? {
        func overlap(_ frame: CGRect) -> CGFloat {
            let shared = frame.intersection(window)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        func distance(_ frame: CGRect) -> CGFloat {
            hypot(max(frame.minX - window.midX, 0, window.midX - frame.maxX), max(frame.minY - window.midY, 0, window.midY - frame.maxY))
        }
        return visibleFrames.indices.min {
            let a = overlap(visibleFrames[$0]), b = overlap(visibleFrames[$1])
            return a != b ? a > b : distance(visibleFrames[$0]) < distance(visibleFrames[$1])
        }
    }

    /// A rectangle as fractions of a screen, which hold on to their meaning on a screen of another size.
    static func fractions(of rect: CGRect, in screen: CGRect) -> CGRect {
        guard screen.width > 0, screen.height > 0 else { return .zero }
        return CGRect(x: (rect.minX - screen.minX) / screen.width, y: (rect.minY - screen.minY) / screen.height,
                      width: rect.width / screen.width, height: rect.height / screen.height)
    }

    static func rect(of fractions: CGRect, in screen: CGRect) -> CGRect {
        CGRect(x: (screen.minX + fractions.minX * screen.width).rounded(), y: (screen.minY + fractions.minY * screen.height).rounded(),
               width: (fractions.width * screen.width).rounded(), height: (fractions.height * screen.height).rounded())
    }

    /// Shrinks and shifts a rectangle just as much as it takes to fit on the screen.
    static func inside(_ rect: CGRect, _ screen: CGRect) -> CGRect {
        let width = min(rect.width, screen.width), height = min(rect.height, screen.height)
        return CGRect(x: min(max(rect.minX, screen.minX), screen.maxX - width),
                      y: min(max(rect.minY, screen.minY), screen.maxY - height), width: width, height: height)
    }

    /// Where a window goes that didn't take the size it was given: against the same screen edge as the target, in
    /// the middle if the target spans the screen, and with its title bar on screen even if it is too tall.
    static func refit(_ size: CGSize, to target: CGRect, on screen: CGRect) -> CGRect {
        let left = target.minX - screen.minX, right = screen.maxX - target.maxX
        let top = target.minY - screen.minY, bottom = screen.maxY - target.maxY
        var x = left < right ? target.minX : target.maxX - size.width
        if abs(left - right) <= 1 { x = (target.midX - size.width / 2).rounded() }
        let y = bottom < top - 1 ? target.maxY - size.height : target.minY
        return CGRect(x: max(min(x, screen.maxX - size.width), screen.minX), y: max(min(y, screen.maxY - size.height), screen.minY),
                      width: size.width, height: size.height)
    }

    /// Between AppKit's coordinates and Accessibility's. The same sum works both ways.
    static func flipped(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// The displays' visible frames, the primary one first. Call on the main thread.
    static func visibleFrames() -> [CGRect] {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return [] }
        return screens.map { flipped($0.visibleFrame, primaryHeight: primary.frame.height) }
    }

    // MARK: - Moving windows (Accessibility permission)

    /// Moves the given window, or the front app's focused one. False when there is none to move: no permission,
    /// a full-screen window, a window that can't be moved, or no other display to go to.
    @discardableResult
    static func apply(_ position: SnapPosition, to element: AXUIElement? = nil, gap: CGFloat = 0) -> Bool {
        apply(position, to: element, visibleFrames: visibleFrames(), gap: gap)
    }

    /// For use off the main thread, with the visible frames read beforehand.
    static func apply(_ position: SnapPosition, to element: AXUIElement?, visibleFrames: [CGRect], gap: CGFloat) -> Bool {
        guard AXIsProcessTrusted(), let window = element ?? focusedWindow() else { return false }
        AXUIElementSetMessagingTimeout(window, timeout)
        guard let current = frame(of: window), !isFullScreen(window), position != .nextDisplay || visibleFrames.count > 1 else { return false }
        let target = frame(for: position, window: current, visibleFrames: visibleFrames, gap: gap)
        guard let display = displayIndex(of: target, in: visibleFrames) else { return false }
        return move(window, to: target, on: visibleFrames[display])
    }

    /// A hung app must not hold things up for the default six seconds per question.
    static let timeout: Float = 0.5

    /// The window that has the keyboard, in the app in front.
    static func focusedWindow(of app: NSRunningApplication? = NSWorkspace.shared.frontmostApplication) -> AXUIElement? {
        guard let front = app else { return nil }
        let app = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetMessagingTimeout(app, timeout)
        return app.element(kAXFocusedWindowAttribute) ?? app.element(kAXMainWindowAttribute)
    }

    static func frame(of window: AXUIElement) -> CGRect? {
        var origin = CGPoint.zero, size = CGSize.zero
        guard let position = window.axValue(kAXPositionAttribute), AXValueGetValue(position, .cgPoint, &origin),
              let extent = window.axValue(kAXSizeAttribute), AXValueGetValue(extent, .cgSize, &size)
        else { return nil }
        return CGRect(origin: origin, size: size)
    }

    static func isFullScreen(_ window: AXUIElement) -> Bool { window.value("AXFullScreen") as? Bool == true }

    /// Gives a window a new frame, and puts it back on screen if it insists on another size.
    static func move(_ window: AXUIElement, to target: CGRect, on screen: CGRect) -> Bool {
        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        // Rondelle's own windows are moved on the calling thread, and AppKit crashes unless that is the main one.
        if pid == getpid(), !Thread.isMainThread { return DispatchQueue.main.sync { move(window, to: target, on: screen) } }

        AXUIElementSetMessagingTimeout(window, timeout)
        let before = frame(of: window)
        if let before, isClose(before, target) { return true }

        // Apps that think a screen reader is watching animate every change, and the steps get in each other's way.
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        let enhanced = "AXEnhancedUserInterface"
        let wasEnhanced = app.value(enhanced) as? Bool == true
        if wasEnhanced { AXUIElementSetAttributeValue(app, enhanced as CFString, kCFBooleanFalse) }
        defer { if wasEnhanced { AXUIElementSetAttributeValue(app, enhanced as CFString, kCFBooleanTrue) } }

        // macOS keeps a window's size within the display it is on. Smaller first, so that it fits where it is
        // going; then again once it is there, for a larger display.
        window.set(size: target.size)
        guard window.set(position: target.origin) else { return false }
        window.set(size: target.size)

        guard var actual = frame(of: window) else { return true }
        // Some apps take a moment, and a window that changed displays is held to the old one's size until its app
        // has noticed the move.
        let changedDisplay = before.map { !screen.contains(CGPoint(x: $0.midX, y: $0.midY)) } ?? false
        for _ in 0..<(changedDisplay ? 6 : 1) where !isClose(actual, target) {
            if pid == getpid() {
                // The app that has to notice is this one, on this thread.
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            } else {
                usleep(50_000)
            }
            window.set(position: target.origin)
            window.set(size: target.size)
            actual = frame(of: window) ?? actual
        }
        // The size may have been refused: windows have limits, and terminals grow by whole characters.
        let fitted = refit(actual.size, to: target, on: screen)
        if !isClose(actual, fitted) { window.set(position: fitted.origin) }
        return true
    }

    static func isClose(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1 && abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
    }
}

private extension AXUIElement {
    func value(_ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success ? value : nil
    }

    func element(_ attribute: String) -> AXUIElement? {
        guard let value = value(attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    func axValue(_ attribute: String) -> AXValue? {
        guard let value = value(attribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return (value as! AXValue)
    }

    @discardableResult
    func set(position: CGPoint) -> Bool {
        var position = position
        guard let value = AXValueCreate(.cgPoint, &position) else { return false }
        return AXUIElementSetAttributeValue(self, kAXPositionAttribute as CFString, value) == .success
    }

    @discardableResult
    func set(size: CGSize) -> Bool {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return false }
        return AXUIElementSetAttributeValue(self, kAXSizeAttribute as CFString, value) == .success
    }
}
