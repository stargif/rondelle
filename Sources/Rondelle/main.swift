import AppKit

let arguments = CommandLine.arguments
if let i = arguments.firstIndex(of: "--snapshot"), i + 1 < arguments.count {
    let output = URL(fileURLWithPath: arguments[i + 1])
    MainActor.assumeIsolated { Snapshot.render(to: output, flicking: arguments.contains("--flick"), windows: arguments.contains("--windows")) }
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
