import Carbon.HIToolbox
import Foundation

/// Ready-made rings to start from.
struct RingTemplate: Identifiable {
    let id: String
    let name: String
    let detail: String
    let make: () -> RingDefinition

    static let all: [RingTemplate] = [
        RingTemplate(id: "windows", name: Loc.t("Window Snapping", "窗口贴边"), detail: Loc.t("Halves, quarters and thirds of the screen", "把窗口放到半屏、四角或三分之一")) {
            make(Loc.t("Windows", "窗口"), [.top, .topRight, .right, .bottomRight, .bottom, .bottomLeft, .left, .topLeft, .fill, .center, .leftThird, .centerThird, .rightThird, .nextDisplay].map(SlotAction.snap))
        },
        RingTemplate(id: "media", name: Loc.t("Music and Sound", "音乐与音量"), detail: Loc.t("Playback and volume; scroll over the volume to set it", "播放控制与音量，在音量上滚动可直接调节")) {
            make(Loc.t("Music", "音乐"), [.playPause, .nextTrack, .volumeUp, .mute, .volumeDown, .previousTrack].map(SlotAction.system) + [.media])
        },
        RingTemplate(id: "system", name: Loc.t("System", "系统"), detail: Loc.t("Screenshots, dark mode, lock and more", "截图、深色模式、锁屏等")) {
            make(Loc.t("System", "系统"), [.screenshotArea, .screenshotTools, .missionControl, .showDesktop, .darkMode, .lockScreen, .sleepDisplay, .hideOthers].map(SlotAction.system))
        },
        RingTemplate(id: "files", name: Loc.t("File Tools", "文件工具"), detail: Loc.t("Drop files on these to convert, shrink or pack them", "把文件拖上去就能转换、压缩、打包")) {
            make(Loc.t("Files", "文件"), ["to-jpg", "to-png", "shrink-1920", "images-to-pdf", "compress-video", "zip"].compactMap(FileCommands.command).map { SlotAction.files(command: $0.id) } + [.shelf])
        },
        RingTemplate(id: "folders", name: Loc.t("Folders", "文件夹"), detail: Loc.t("Downloads, Documents and others, opened in the ring", "下载、文稿等，直接在圆环里展开")) {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            return make(Loc.t("Folders", "文件夹"), ["Downloads", "Documents", "Desktop", "Pictures", "Movies", "Music"].map { SlotAction.file(path: home + "/" + $0) } + [.file(path: "/Applications")])
        },
        RingTemplate(id: "text", name: Loc.t("Text", "文字"), detail: Loc.t("Date, time, plain paste and emoji", "日期、时间、纯文本粘贴和表情")) {
            var ring = make(Loc.t("Text", "文字"), [.text("{date}"), .text("{time}"), .text("{clipboard}"), .emoji])
            ring.slots[0].name = Loc.t("Today's Date", "今天的日期")
            ring.slots[1].name = Loc.t("Time", "当前时间")
            ring.slots[2].name = Loc.t("Paste as Plain Text", "粘贴为纯文本")
            return ring
        },
        RingTemplate(id: "browser", name: Loc.t("Web Browser", "浏览器"), detail: Loc.t("Tabs and pages, while a browser is in front", "浏览器在前台时，控制标签页")) {
            var ring = keys(Loc.t("Browser", "浏览器"), [
                (Loc.t("New Tab", "新标签页"), "plus.square", kVK_ANSI_T, cmdKey, "T"),
                (Loc.t("Reopen Tab", "恢复标签页"), "arrow.uturn.backward.square", kVK_ANSI_T, cmdKey | shiftKey, "T"),
                (Loc.t("Forward", "前进"), "chevron.right", kVK_ANSI_RightBracket, cmdKey, "]"),
                (Loc.t("Reload", "刷新"), "arrow.clockwise", kVK_ANSI_R, cmdKey, "R"),
                (Loc.t("Close Tab", "关闭标签页"), "xmark.square", kVK_ANSI_W, cmdKey, "W"),
                (Loc.t("Find", "查找"), "magnifyingglass", kVK_ANSI_F, cmdKey, "F"),
                (Loc.t("Back", "后退"), "chevron.left", kVK_ANSI_LeftBracket, cmdKey, "["),
            ])
            ring.apps = ["com.apple.Safari", "com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser.Browser"]
            return ring
        },
        RingTemplate(id: "editing", name: Loc.t("Editing", "编辑"), detail: Loc.t("Copy, paste, undo and save", "拷贝、粘贴、撤销和保存")) {
            keys(Loc.t("Editing", "编辑"), [
                (Loc.t("Copy", "拷贝"), "doc.on.doc", kVK_ANSI_C, cmdKey, "C"),
                (Loc.t("Paste", "粘贴"), "doc.on.clipboard", kVK_ANSI_V, cmdKey, "V"),
                (Loc.t("Redo", "重做"), "arrow.uturn.forward", kVK_ANSI_Z, cmdKey | shiftKey, "Z"),
                (Loc.t("Save", "保存"), "square.and.arrow.down", kVK_ANSI_S, cmdKey, "S"),
                (Loc.t("Select All", "全选"), "selection.pin.in.out", kVK_ANSI_A, cmdKey, "A"),
                (Loc.t("Undo", "撤销"), "arrow.uturn.backward", kVK_ANSI_Z, cmdKey, "Z"),
                (Loc.t("Cut", "剪切"), "scissors", kVK_ANSI_X, cmdKey, "X"),
            ])
        },
        RingTemplate(id: "ai", name: Loc.t("Writing with Claude", "Claude 写作"), detail: Loc.t("Works on the selected text; needs your own API key", "处理选中的文字，需要你自己的 API 密钥")) {
            var ring = make("Claude", [
                Loc.t("Fix spelling and grammar. Keep the meaning, tone and language.", "修正错别字和语法，保持原意、语气和语言不变。"),
                Loc.t("Translate into English. If it already is English, translate into Simplified Chinese.", "翻译成英文；如果本来就是英文，就翻译成简体中文。"),
                Loc.t("Summarize in a few short sentences, in the same language.", "用原文的语言，几句话概括。"),
                Loc.t("Make it shorter and clearer, in the same language.", "用原文的语言，改得更短更清楚。"),
                Loc.t("Make it polite and professional, in the same language.", "用原文的语言，改得礼貌得体。"),
            ].map { SlotAction.ai(prompt: $0) })
            let names = [Loc.t("Proofread", "校对"), Loc.t("Translate", "翻译"), Loc.t("Summarize", "总结"), Loc.t("Shorten", "精简"), Loc.t("Make Polite", "改得礼貌")]
            for i in ring.slots.indices { ring.slots[i].name = names[i] }
            return ring
        },
    ]

    private static func make(_ name: String, _ actions: [SlotAction]) -> RingDefinition {
        RingDefinition(name: name, slots: actions.map { Slot(action: $0) })
    }

    private static func keys(_ name: String, _ list: [(name: String, symbol: String, key: Int, modifiers: Int, label: String)]) -> RingDefinition {
        RingDefinition(name: name, slots: list.map {
            Slot(name: $0.name, symbol: $0.symbol, action: .keys(KeyCombo(keyCode: UInt32($0.key), modifiers: UInt32($0.modifiers), key: $0.label)))
        })
    }
}
