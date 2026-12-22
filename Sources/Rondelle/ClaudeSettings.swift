import SwiftUI

/// Turns the Claude actions on, with the user's own key, and makes slots from a description.
struct ClaudeSettings: View {
    @ObservedObject var store: RingsStore
    @Setting(\.aiEnabled) private var isEnabled
    @State private var hasKey = false
    @State private var key = ""
    @State private var wish = ""
    @State private var problem: String?
    @State private var request: ClaudeRequest?
    @State private var suggestion: Slot?

    var body: some View {
        Toggle(Loc.t("Use Claude", "使用 Claude"), isOn: $isEnabled)
            .onAppear { hasKey = ClaudeClient.shared.hasKey }
            .sheet(item: $suggestion) { slot in SlotEditor(slot: slot, onSave: store.put) }
        text(Loc.t("Fix, translate or rewrite the text you have selected, from the ring. Off by default. When you choose such an action, the selected text and your instruction are sent to Anthropic, and to nobody else. Anthropic keeps requests to this model for up to 30 days, and bills your own API account.",
                   "从圆环里直接校对、翻译或改写选中的文字。默认关闭。只有当你选择这类动作时，才会把选中的文字和指令发送给 Anthropic，不会发给别人。Anthropic 会将发给该模型的请求保留最多 30 天，费用计入你自己的 API 账户。"))
        if isEnabled {
            Divider()
            HStack {
                if hasKey {
                    Label(Loc.t("API key saved in the Keychain", "API 密钥已存入钥匙串"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Spacer()
                    Button(Loc.t("Remove Key", "移除密钥")) { save("") }
                } else {
                    SecureField(Loc.t("Your Anthropic API key", "你的 Anthropic API 密钥"), text: $key).textFieldStyle(.roundedBorder).onSubmit { save(key) }
                    Button(Loc.t("Save", "保存")) { save(key) }.disabled(key.isEmpty)
                }
            }
            if !hasKey, let url = URL(string: "https://platform.claude.com/settings/keys") {
                Link(Loc.t("Get a key from the Claude Console", "到 Claude Console 获取密钥"), destination: url)
            }
            if hasKey {
                Divider()
                Text(Loc.t("Describe something for the ring", "用一句话描述想要的功能")).font(.headline)
                HStack {
                    TextField(Loc.t("e.g. search the dropped text on Wikipedia", "例如：在维基百科搜索拖上来的文字"), text: $wish).textFieldStyle(.roundedBorder).onSubmit(make)
                    if request == nil {
                        Button(Loc.t("Make", "生成"), action: make).disabled(wish.isEmpty)
                    } else {
                        ProgressView().controlSize(.small)
                        Button(Loc.t("Stop", "停止")) {
                            request?.cancel()
                            request = nil
                        }
                    }
                }
                text(Loc.t("You see what it does before it is added, to the ring chosen under Rings. Nothing runs by itself.",
                           "添加前你可以先检查它做什么，会加到“圆环”页当前选中的圆环里。不会自动运行。"))
            }
        }
        if let problem { Text(problem).foregroundStyle(.orange) }
    }

    private func text(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func save(_ new: String) {
        do {
            try ClaudeClient.shared.setKey(new)
            problem = nil
            key = ""
        } catch { problem = error.localizedDescription }
        hasKey = ClaudeClient.shared.hasKey
    }

    private func make() {
        guard request == nil, !wish.isEmpty else { return }
        problem = nil
        request = ClaudeClient.shared.slot(describing: wish) { result in
            request = nil
            switch result {
            case .success(let slot): suggestion = slot
            case .failure(let error): if error as? ClaudeError != .cancelled { problem = error.localizedDescription }
            }
        }
    }
}
