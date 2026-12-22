import AppKit
import SwiftUI

/// A short message near the bottom of the screen that goes away by itself, for things done after the ring closed.
final class Toast {
    static let shared = Toast()

    struct Button: Identifiable {
        let id = UUID()
        let title: String
        let action: () -> Void
    }

    private var panel: NSPanel?
    private var timer: Timer?

    /// Text the user should read, with up to a couple of things to do about it.
    func show(_ text: String, isError: Bool = false, buttons: [Button] = []) {
        close()
        let view = ToastView(text: text, isError: isError, buttons: buttons.map { button in
            Button(title: button.title) { [weak self] in
                self?.close()
                button.action()
            }
        })
        let hosting = NSHostingView(rootView: view)
        let size = hosting.fittingSize
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.canHide = false
        panel.contentView = hosting
        let pointer = NSEvent.mouseLocation
        let visible = (NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main)?.visibleFrame ?? .zero
        panel.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.minY + 60))
        panel.orderFrontRegardless()
        self.panel = panel
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        // Long enough to read, and to reach for a button.
        timer = Timer.scheduledTimer(withTimeInterval: min(max(3, Double(text.count) / 12), 8) + (buttons.isEmpty ? 0 : 3), repeats: false) { [weak self] _ in self?.close() }
    }

    func show(_ error: Error) {
        // Stopped by the user, who knows.
        if error as? ActionError == .cancelled || error as? ClaudeError == .cancelled { return }
        let detail = (error as? ActionError)?.detail ?? ""
        show(error.localizedDescription, isError: true, buttons: detail.isEmpty ? [] : [Button(title: Loc.t("Copy Details", "复制详情")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(detail, forType: .string)
        }])
    }

    func close() {
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

private struct ToastView: View {
    let text: String
    let isError: Bool
    let buttons: [Toast.Button]

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? Color.orange : Color.green)
            Text(text).font(.system(size: 13)).lineLimit(4).frame(maxWidth: 380, alignment: .leading).fixedSize()
            ForEach(buttons) { button in Button(button.title, action: button.action).controlSize(.small) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: 14).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
        .padding(8)
    }
}
