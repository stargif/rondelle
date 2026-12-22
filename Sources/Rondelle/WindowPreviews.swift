import AppKit
import ScreenCaptureKit

/// Small pictures of windows, wherever they are: also on other desktops, behind others or minimized.
///
/// Needs the Screen Recording permission; without it the window list shows titles only. Pictures stay in memory,
/// for the few windows last shown, and are never written anywhere.
enum WindowPreviews {
    static var isAllowed: Bool { CGPreflightScreenCaptureAccess() }

    static func requestPermission() {
        // Shows macOS's own prompt the first time only, and says no from then on, so open the settings page as well.
        guard !CGRequestScreenCaptureAccess(), Settings.shared.askedForScreenRecording,
              let page = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        else {
            Settings.shared.askedForScreenRecording = true
            return
        }
        NSWorkspace.shared.open(page)
    }

    private static let queue = DispatchQueue(label: "rondelle.previews", qos: .userInitiated)
    private static let cache: NSCache<NSNumber, CGImage> = {
        let cache = NSCache<NSNumber, CGImage>()
        cache.countLimit = 60
        return cache
    }()

    /// Reports each window's picture on the main queue: the last known one at once, then a fresh one.
    static func load(_ windows: [CGWindowID], maxPixels: CGFloat = 720, lookup: AppWindows.Lookup, report: @escaping (CGWindowID, CGImage) -> Void) {
        guard isAllowed else { return }
        for id in windows {
            if let known = cache.object(forKey: NSNumber(value: id)) { report(id, known) }
        }
        for id in windows {
            queue.async {
                guard !lookup.isCancelled else { return }
                func finish(_ image: CGImage?) {
                    guard let image, let small = scaled(image, maxPixels: maxPixels) else { return }
                    // Not the enlarged ones: each takes up to 14 MB.
                    if maxPixels <= 720 { cache.setObject(small, forKey: NSNumber(value: id)) }
                    DispatchQueue.main.async { if !lookup.isCancelled { report(id, small) } }
                }
                if let image = capture(id) { finish(image) } else { captureWithKit(id, completion: finish) }
            }
        }
    }

    static func scaled(_ image: CGImage, maxPixels: CGFloat) -> CGImage? {
        let scale = min(1, maxPixels / CGFloat(max(image.width, image.height, 1)))
        guard scale < 1 else { return image }
        let size = CGSize(width: max(1, (CGFloat(image.width) * scale).rounded()), height: max(1, (CGFloat(image.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: size))
        return context.makeImage()
    }

    // MARK: - Capturing

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CaptureWindows = @convention(c) (Int32, UnsafeMutablePointer<CGWindowID>, Int32, UInt32) -> Unmanaged<CFArray>?

    /// The window server's own capture, undocumented like the functions in `AppWindows` and looked up the same way.
    /// Unlike the public one it also has the last contents of minimized windows.
    private static let serverCapture: ((CGWindowID) -> CGImage?)? = {
        guard let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let connect = dlsym(library, "SLSMainConnectionID"), let capture = dlsym(library, "SLSHWCaptureWindowList")
        else { return nil }
        let connection = unsafeBitCast(connect, to: MainConnection.self)()
        let captureWindows = unsafeBitCast(capture, to: CaptureWindows.self)
        let ignoreClipping: UInt32 = 1 << 11, nominalResolution: UInt32 = 1 << 9
        return { id in
            var id = id
            let images = captureWindows(connection, &id, 1, ignoreClipping | nominalResolution)?.takeRetainedValue() as? [CGImage]
            return images?.first
        }
    }()

    private static func capture(_ id: CGWindowID) -> CGImage? {
        guard let image = serverCapture?(id), image.width > 1, image.height > 1 else { return nil }
        return image
    }

    private static func captureWithKit(_ id: CGWindowID, completion: @escaping (CGImage?) -> Void) {
        guard #available(macOS 14, *) else { return completion(nil) }
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: false) { content, _ in
            guard let window = content?.windows.first(where: { $0.windowID == id }) else { return completion(nil) }
            let configuration = SCStreamConfiguration()
            configuration.width = Int(max(window.frame.width, 1))
            configuration.height = Int(max(window.frame.height, 1))
            configuration.showsCursor = false
            SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration) { image, _ in
                completion(image)
            }
        }
    }
}
