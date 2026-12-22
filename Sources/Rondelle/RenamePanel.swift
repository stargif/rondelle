import AppKit
import SwiftUI

/// Asks for a new name for one or many files, and shows what they would be called.
enum RenamePanel {
    static func ask(for files: [URL], then rename: @escaping (String) -> Void) {
        guard !files.isEmpty else { return }
        let input = RenameInput(files: files)
        let view = NSHostingView(rootView: RenameView(input: input))
        view.frame.size = view.fittingSize
        let alert = NSAlert()
        alert.messageText = files.count == 1 ? Loc.t("Rename “\(files[0].lastPathComponent)”", "重命名“\(files[0].lastPathComponent)”")
            : Loc.t("Rename \(files.count) items", "重命名 \(files.count) 项")
        alert.accessoryView = view
        alert.addButton(withTitle: Loc.t("Rename", "重命名"))
        alert.addButton(withTitle: Loc.t("Cancel", "取消"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        rename(input.pattern)
    }
}

final class RenameInput: ObservableObject {
    let files: [URL]
    @Published var pattern: String

    init(files: [URL]) {
        self.files = files
        pattern = files.count == 1 ? "{name}" : "{name} {n}"
    }

    var names: [(from: String, to: String)] { FileCommands.renamed(files, pattern: pattern).map { ($0.from.lastPathComponent, $0.to.lastPathComponent) } }
}

struct RenameView: View {
    @ObservedObject var input: RenameInput
    private static let shown = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("", text: $input.pattern).textFieldStyle(.roundedBorder)
            HStack {
                ForEach([("{name}", Loc.t("Old Name", "原名")), ("{n}", Loc.t("Number", "序号")), ("{date}", Loc.t("Date", "日期"))], id: \.0) { token, title in
                    Button(title) { input.pattern += token }.controlSize(.small)
                }
            }
            ForEach(Array(input.names.prefix(Self.shown).enumerated()), id: \.offset) { _, name in
                HStack(spacing: 6) {
                    Text(name.from).foregroundStyle(.secondary)
                    Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
                    Text(name.to)
                }
                .font(.caption).lineLimit(1).truncationMode(.middle)
            }
            if input.files.count > Self.shown {
                Text(Loc.t("and \(input.files.count - Self.shown) more", "还有 \(input.files.count - Self.shown) 项")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(width: 340, alignment: .leading)
        .frame(minHeight: 150, alignment: .top)
    }
}
