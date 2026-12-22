// Draws Rondelle's app icon and writes an .icns file.
// Usage: swift scripts/make-icon.swift build/AppIcon.icns
import AppKit

guard CommandLine.arguments.count > 1 else {
    print("usage: swift make-icon.swift <output.icns>")
    exit(1)
}
let output = URL(fileURLWithPath: CommandLine.arguments[1])
let iconset = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("Rondelle-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)

func drawIcon(pixels: Int) -> Data {
    let s = CGFloat(pixels)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    // macOS icon grid: the rounded body sits inside a ~10% margin.
    let inset = s * 100 / 1024
    let body = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let bodyPath = NSBezierPath(roundedRect: body, xRadius: body.width * 0.225, yRadius: body.width * 0.225)

    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
    shadow.shadowBlurRadius = s * 0.025
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.012)
    shadow.set()
    NSGradient(colors: [
        NSColor(srgbRed: 0.33, green: 0.30, blue: 0.96, alpha: 1),
        NSColor(srgbRed: 0.88, green: 0.36, blue: 0.80, alpha: 1),
    ])!.draw(in: bodyPath, angle: -60)
    NSShadow().set()

    let center = NSPoint(x: s / 2, y: s / 2)
    let radius = body.width * 0.28

    // faint orbit line
    NSColor.white.withAlphaComponent(0.32).setStroke()
    let orbit = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    orbit.lineWidth = max(1, s * 0.008)
    orbit.stroke()

    // ring of "apps"
    let dot = body.width * 0.095
    for i in 0..<8 {
        let angle = CGFloat(i) * .pi / 4 + .pi / 2
        let p = NSPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
        NSColor.white.withAlphaComponent(i == 0 ? 1 : 0.88).setFill()
        NSBezierPath(roundedRect: NSRect(x: p.x - dot / 2, y: p.y - dot / 2, width: dot, height: dot),
                     xRadius: dot * 0.3, yRadius: dot * 0.3).fill()
    }

    // the cursor in the middle
    let core = body.width * 0.11
    NSColor.white.setFill()
    NSBezierPath(ovalIn: NSRect(x: center.x - core / 2, y: center.y - core / 2, width: core, height: core)).fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let sizes: [(Int, String)] = [
    (16, "16x16"), (32, "16x16@2x"), (32, "32x32"), (64, "32x32@2x"),
    (128, "128x128"), (256, "128x128@2x"), (256, "256x256"), (512, "256x256@2x"),
    (512, "512x512"), (1024, "512x512@2x"),
]
for (pixels, name) in sizes {
    try drawIcon(pixels: pixels).write(to: iconset.appendingPathComponent("icon_\(name).png"))
}

let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", "-o", output.path, iconset.path]
try task.run()
task.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
if task.terminationStatus != 0 {
    print("iconutil failed")
    exit(1)
}
print("icon written to \(output.path)")
