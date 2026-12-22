import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A field that takes the next key pressed as a shortcut.
struct KeyRecorder: View {
    @Binding var combo: KeyCombo?
    /// The shortcut must work in every app, which macOS doesn't allow for every combination.
    var requiresSystemWide = false
    /// What else in Rondelle the shortcut already opens, if anything.
    var owner: (KeyCombo) -> String? = { _ in nil }

    @State private var isRecording = false
    @State private var problem: String?
    @State private var monitor: Any?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Button {
                    if isRecording { stop() } else { start() }
                } label: {
                    Text(isRecording ? Loc.t("Press keys…", "请按下按键…") : combo?.display ?? Loc.t("Record…", "录制…"))
                        .frame(minWidth: 110)
                }
                if combo != nil, !isRecording {
                    Button {
                        combo = nil
                        problem = nil
                    } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help(Loc.t("Turn the shortcut off", "关闭快捷键"))
                }
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(.orange) }
        }
        .onDisappear(perform: stop)
        // Closing the window doesn't make its contents disappear, and the keys belong to someone else then.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in if isRecording { stop() } }
    }

    private func start() {
        problem = nil
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let new = KeyCombo(event: event)
            // Esc by itself means never mind.
            if Int(event.keyCode) == kVK_Escape, new.modifiers == 0 {
                stop()
                return nil
            }
            if requiresSystemWide, let why = new.problem {
                problem = why
                return nil
            }
            if let owner = owner(new) {
                problem = Loc.t("\(new.display) already opens “\(owner)”.", "\(new.display) 已用于打开“\(owner)”。")
                return nil
            }
            combo = new
            problem = nil
            stop()
            return nil
        }
    }

    private func stop() {
        isRecording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
