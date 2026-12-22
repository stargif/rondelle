import AppKit
import SwiftUI

/// `Rondelle --snapshot out.png` renders the ring to a PNG and exits; add `--flick` to show it mid-flick,
/// or `--windows` to show an app's window list.
/// Always uses apps that ship with macOS, so the picture never reveals what is installed on this Mac.
enum Snapshot {
    private static let appPaths = [
        AppProvider.finderPath,
        "/Applications/Safari.app",
        "/System/Applications/Mail.app",
        "/System/Applications/Messages.app",
        "/System/Applications/Calendar.app",
        "/System/Applications/Notes.app",
        "/System/Applications/Reminders.app",
        "/System/Applications/Maps.app",
        "/System/Applications/Photos.app",
        "/System/Applications/Music.app",
        "/System/Applications/Podcasts.app",
        "/System/Applications/FaceTime.app",
        "/System/Applications/Weather.app",
        "/System/Applications/Books.app",
        "/System/Applications/App Store.app",
        "/System/Applications/Calculator.app",
        "/System/Applications/Freeform.app",
        "/System/Applications/Shortcuts.app",
        "/System/Applications/Utilities/Terminal.app",
        "/System/Applications/System Settings.app",
    ]
    private static let runningPaths: Set<String> = [AppProvider.finderPath, "/Applications/Safari.app", "/System/Applications/Notes.app", "/System/Applications/Music.app", "/System/Applications/Books.app"]

    @MainActor
    static func render(to url: URL, flicking: Bool, windows: Bool) {
        let items = appPaths.filter { FileManager.default.fileExists(atPath: $0) }.map { path in
            let appURL = URL(fileURLWithPath: path)
            return AppItem(id: path, name: AppProvider.displayName(for: appURL), url: appURL, icon: AppProvider.icon(for: path),
                           isRunning: runningPaths.contains(path), isPinned: true)
        }

        let model = RingModel()
        model.items = items
        model.layout = RingLayout(count: items.count)
        model.hoveredIndex = items.isEmpty ? nil : 1
        model.isFlicking = flicking
        model.appeared = true

        let side = model.layout.discDiameter + 120
        model.center = CGPoint(x: side / 2, y: side / 2)

        var width = side
        if windows {
            width += WindowCardLayout.width - 60
            let rows: [(String, Int, Bool)] = [("Trip to Kyoto", 1, true), ("Recipes: weeknight dinners", 1, true), ("Apartment listings", 3, false)]
            let index = 13 // an icon on the right edge
            model.windows = rows.enumerated().map { i, row in
                WindowEntry(id: i, title: row.0, place: .desktop(Desktop(number: row.1, isFullScreen: false, isCurrent: row.2)), menuItem: nil)
            }
            model.hoveredIndex = index
            model.hoveredRow = 2
            model.windowCount = rows.count
            model.card = WindowCardLayout(windowCount: rows.count, hasNote: false, index: index,
                                          icons: model.layout.positions.map { CGPoint(x: model.center.x + $0.x, y: model.center.y + $0.y) },
                                          bounds: CGRect(x: 0, y: 0, width: width, height: side))
        }

        let view = RingScene(model: model)
            .frame(width: width, height: side)
            .background(LinearGradient(colors: [Color(red: 0.36, green: 0.42, blue: 0.78), Color(red: 0.80, green: 0.55, blue: 0.72)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))

        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let cgImage = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
        else {
            print("snapshot failed")
            exit(1)
        }
        do {
            try png.write(to: url)
            print("snapshot: \(items.count) apps -> \(url.path)")
        } catch {
            print("snapshot write failed: \(error.localizedDescription)")
            exit(1)
        }
    }
}
