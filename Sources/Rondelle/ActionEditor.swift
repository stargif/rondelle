import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The kinds of things a slot can do, as offered in Settings.
enum ActionKind: String, CaseIterable, Identifiable {
    case app, file, website, text, keys, system, snap, layout, ring, files, shortcut, shell, appleScript, ai, emoji, shelf, switcher, media, wait, steps

    var id: String { rawValue }

    var title: String {
        switch self {
        case .app: return Loc.t("App", "应用")
        case .file: return Loc.t("File or Folder", "文件或文件夹")
        case .website: return Loc.t("Website", "网站")
        case .text: return Loc.t("Type Text", "输入文字")
        case .keys: return Loc.t("Press Keys", "按下快捷键")
        case .system: return Loc.t("System", "系统功能")
        case .snap: return Loc.t("Move Window", "移动窗口")
        case .layout: return Loc.t("Window Layout", "窗口布局")
        case .ring: return Loc.t("Another Ring", "另一个圆环")
        case .files: return Loc.t("File Tool", "文件工具")
        case .shortcut: return Loc.t("Apple Shortcut", "快捷指令")
        case .shell: return Loc.t("Shell Command", "终端命令")
        case .appleScript: return "AppleScript"
        case .ai: return Loc.t("Ask Claude", "问 Claude")
        case .emoji: return Loc.t("Emoji", "表情符号")
        case .shelf: return Loc.t("Shelf", "暂存架")
        case .switcher: return Loc.t("Window Switcher", "窗口切换器")
        case .media: return Loc.t("Now Playing", "正在播放")
        case .wait: return Loc.t("Wait", "等待")
        case .steps: return Loc.t("Several Steps", "多个步骤")
        }
    }

    init(_ action: SlotAction) {
        switch action {
        case .app: self = .app
        case .file: self = .file
        case .website: self = .website
        case .text: self = .text
        case .keys: self = .keys
        case .system: self = .system
        case .snap: self = .snap
        case .layout: self = .layout
        case .ring: self = .ring
        case .files: self = .files
        case .shortcut: self = .shortcut
        case .shell: self = .shell
        case .appleScript: self = .appleScript
        case .ai: self = .ai
        case .emoji: self = .emoji
        case .shelf: self = .shelf
        case .switcher: self = .switcher
        case .media: self = .media
        case .wait: self = .wait
        case .steps: self = .steps
        }
    }

    /// Something of this kind to start from. nil when there is nothing to choose, such as a layout before one is saved.
    var starting: SlotAction? {
        switch self {
        case .app: return .app(path: AppProvider.finderPath)
        case .file: return .file(path: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads").path)
        case .website: return .website(address: "https://")
        case .text: return .text("")
        case .keys: return .keys(KeyCombo(keyCode: 8, modifiers: KeyCombo.carbon(.command), key: "C"))
        case .system: return .system(.screenshotArea)
        case .snap: return .snap(.left)
        case .layout: return WindowLayoutStore.shared.layouts.first.map { .layout(id: $0.id) }
        case .ring: return RingStore.shared.rings.first.map { .ring(id: $0.id) }
        case .files: return FileCommands.all.first.map { .files(command: $0.id) }
        case .shortcut: return .shortcut(name: "")
        case .shell: return .shell("")
        case .appleScript: return .appleScript("")
        case .ai: return .ai(prompt: "")
        case .emoji: return .emoji
        case .shelf: return .shelf
        case .switcher: return .switcher
        case .media: return .media
        case .wait: return .wait(seconds: 1)
        case .steps: return .steps([])
        }
    }
}

/// Edits one slot in a sheet. Nothing changes until Done.
struct SlotEditor: View {
    @State var slot: Slot
    let onSave: (Slot) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: slot.image).resizable().frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 6) {
                    TextField(slot.action.title, text: $slot.name, prompt: Text(slot.action.title))
                    TextField(Loc.t("Icon", "图标"), text: $slot.symbol, prompt: Text(Loc.t("Icon: an emoji or SF Symbol name", "图标：一个表情，或 SF Symbols 名称")))
                }
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
            }
            Divider()
            ScrollView {
                ActionEditor(action: $slot.action, allowsSteps: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button(Loc.t("Cancel", "取消"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(Loc.t("Done", "完成")) {
                    onSave(slot)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460, height: 420)
    }
}

/// The kind of an action, and whatever that kind needs to know.
struct ActionEditor: View {
    @Binding var action: SlotAction
    let allowsSteps: Bool

    private var kinds: [ActionKind] {
        ActionKind.allCases.filter { kind in
            if kind == ActionKind(action) { return true }
            if kind == .steps { return allowsSteps }
            if kind == .wait { return !allowsSteps }
            return kind.starting != nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker(Loc.t("Does", "作用"), selection: Binding(get: { ActionKind(action) }, set: { kind in
                if kind != ActionKind(action), let start = kind.starting { action = start }
            })) {
                ForEach(kinds) { Text($0.title).tag($0) }
            }
            .frame(maxWidth: 300, alignment: .leading)
            details
        }
    }

    @ViewBuilder private var details: some View {
        switch action {
        case .app(let path):
            chosen(path) { choose([.application], directories: false) { action = .app(path: $0) } }
        case .file(let path):
            chosen(path) { choose([], directories: true) { action = .file(path: $0) } }
            hint(Loc.t("A folder opens inside the ring. Files dropped on it are copied into it.", "文件夹会在圆环里展开；拖文件到上面会复制进去。"))
        case .website(let address):
            TextField(Loc.t("Address", "网址"), text: binding(address) { .website(address: $0) }).textFieldStyle(.roundedBorder)
            hint(Loc.t("{query} stands for the selected text, or text you drop on it.", "{query} 代表选中的文字，或你拖上去的文字。"))
        case .text(let text):
            editor(binding(text) { .text($0) })
            hint(Loc.t("Filled in: {date}, {time}, {clipboard}. The cursor ends up at {cursor}.", "会自动填入 {date}、{time}、{clipboard}；光标停在 {cursor} 处。"))
        case .keys(let combo):
            KeyRecorder(combo: Binding(get: { combo }, set: { if let new = $0 { action = .keys(new) } }))
            hint(Loc.t("Pressed in the app you were using.", "会在你刚才使用的应用里按下。"))
        case .system(let system):
            Picker(Loc.t("Function", "功能"), selection: binding(system) { .system($0) }) {
                ForEach(SystemAction.allCases, id: \.self) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }.frame(maxWidth: 300, alignment: .leading)
        case .snap(let position):
            Picker(Loc.t("Position", "位置"), selection: binding(position) { .snap($0) }) {
                ForEach(SnapPosition.allCases, id: \.self) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }.frame(maxWidth: 300, alignment: .leading)
        case .layout(let id):
            Picker(Loc.t("Layout", "布局"), selection: binding(id) { .layout(id: $0) }) {
                ForEach(WindowLayoutStore.shared.layouts) { Text($0.name).tag($0.id) }
            }.frame(maxWidth: 300, alignment: .leading)
        case .ring(let id):
            Picker(Loc.t("Ring", "圆环"), selection: binding(id) { .ring(id: $0) }) {
                ForEach(RingStore.shared.rings) { Text($0.name).tag($0.id) }
            }.frame(maxWidth: 300, alignment: .leading)
        case .files(let command):
            Picker(Loc.t("Tool", "工具"), selection: binding(command) { .files(command: $0) }) {
                ForEach(FileCommands.all) { Text($0.title).tag($0.id) }
            }.frame(maxWidth: 300, alignment: .leading)
            hint(Loc.t("Drop files on it. The originals are never changed.", "把文件拖上去即可，原文件不会被改动。"))
        case .shortcut(let name):
            ShortcutPicker(name: binding(name) { .shortcut(name: $0) })
        case .shell(let command):
            editor(binding(command) { .shell($0) })
            hint(Loc.t("Runs in zsh. Dropped files are $1, $2 and so on.", "在 zsh 中运行，拖上去的文件是 $1、$2……"))
        case .appleScript(let source):
            editor(binding(source) { .appleScript($0) })
        case .ai(let prompt):
            editor(binding(prompt) { .ai(prompt: $0) })
            hint(Loc.t("Sends the selected text to Anthropic with this instruction and pastes the answer. Needs your API key in Settings → Claude.",
                       "把选中的文字和这条指令发送给 Anthropic，再把回答粘贴回来。需要先在“设置 → Claude”里填写 API 密钥。"))
        case .wait(let seconds):
            Stepper(Loc.t("\(seconds.formatted()) seconds", "\(seconds.formatted()) 秒"), value: binding(seconds) { .wait(seconds: $0) }, in: 0.5...60, step: 0.5)
        case .steps(let steps):
            StepsEditor(steps: binding(steps) { .steps($0) })
        case .emoji, .shelf, .switcher, .media:
            EmptyView()
        }
    }

    private func binding<T>(_ value: T, _ make: @escaping (T) -> SlotAction) -> Binding<T> { Binding(get: { value }, set: { action = make($0) }) }

    private func hint(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func editor(_ text: Binding<String>) -> some View {
        TextEditor(text: text)
            .font(.system(size: 12, design: .monospaced))
            .frame(height: 90)
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.secondary.opacity(0.3)))
    }

    private func chosen(_ path: String, choose: @escaping () -> Void) -> some View {
        HStack {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(width: 22, height: 22)
            Text(FileManager.default.displayName(atPath: path)).lineLimit(1).truncationMode(.middle)
            Button(Loc.t("Choose…", "选择…"), action: choose)
        }
    }

    private func choose(_ types: [UTType], directories: Bool, then: (String) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types
        panel.canChooseDirectories = directories
        if types == [.application] { panel.directoryURL = URL(fileURLWithPath: "/Applications") }
        if panel.runModal() == .OK, let url = panel.url { then(url.path) }
    }
}

/// The steps of a macro, one below the other.
private struct StepsEditor: View {
    @Binding var steps: [SlotAction]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(steps.indices, id: \.self) { i in
                HStack(alignment: .top) {
                    Text("\(i + 1).").foregroundStyle(.secondary).monospacedDigit()
                    ActionEditor(action: Binding(get: { steps.indices.contains(i) ? steps[i] : .shelf }, set: { if steps.indices.contains(i) { steps[i] = $0 } }), allowsSteps: false)
                    Spacer()
                    Button { steps.swapAt(i, i - 1) } label: { Image(systemName: "arrow.up") }
                        .disabled(i == 0)
                        .help(Loc.t("Do this earlier", "上移"))
                    Button { steps.remove(at: i) } label: { Image(systemName: "minus.circle.fill") }
                        .help(Loc.t("Remove step", "移除步骤"))
                }
                .buttonStyle(.borderless)
                Divider()
            }
            Button(Loc.t("Add Step", "添加步骤")) { steps.append(.app(path: AppProvider.finderPath)) }
        }
    }
}

private struct ShortcutPicker: View {
    @Binding var name: String
    @State private var names: [String] = []
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker(Loc.t("Shortcut", "快捷指令"), selection: $name) {
                if !names.contains(name) { Text(name.isEmpty ? Loc.t("Choose…", "请选择…") : name).tag(name) }
                ForEach(names, id: \.self) { Text($0).tag($0) }
            }
            .frame(maxWidth: 300, alignment: .leading)
            if let problem { Text(problem).font(.caption).foregroundStyle(.orange) }
        }
        .onAppear {
            ActionRunner.shortcutNames { result in
                switch result {
                case .success(let found): names = found.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                case .failure(let error): problem = error.localizedDescription
                }
            }
        }
    }
}
