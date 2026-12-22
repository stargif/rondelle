import Carbon.HIToolbox
import SwiftUI

struct Emoji: Identifiable, Equatable {
    let character: String
    /// Unicode's own name, in lower case.
    let name: String
    /// Other words to find it by, in English and Chinese.
    var keywords: [String] = []

    var id: String { character }
}

/// All the emoji this version of macOS knows, the faces first.
enum EmojiList {
    static let all: [Emoji] = {
        let keywords = EmojiList.keywords
        var list = scalars().map { scalar -> Emoji in
            // Some are plain symbols unless told to be colourful.
            let character = scalar.properties.isEmojiPresentation ? String(scalar) : String(scalar) + "\u{FE0F}"
            return Emoji(character: character, name: (scalar.properties.name ?? "").lowercased(), keywords: keywords[key(character)] ?? [])
        }
        let known = Set(list.map { key($0.character) })
        // Those made of several characters have no name of their own, only the words in the table.
        list += table.compactMap { entry in
            guard !known.contains(key(entry.character)), let name = entry.words.first else { return nil }
            return Emoji(character: entry.character, name: name, keywords: entry.words)
        }
        return list + flags()
    }()

    private static func scalars() -> [Unicode.Scalar] {
        let ranges: [ClosedRange<UInt32>] = [0x1F600...0x1F64F, 0x1F900...0x1F9FF, 0x1FA70...0x1FAFF, 0x1F300...0x1F5FF, 0x1F680...0x1F6FF,
                                             0x2190...0x2BFF, 0x3030...0x3299, 0x1F000...0x1F2FF, 0x1F7E0...0x1F7F0]
        return ranges.joined().compactMap(Unicode.Scalar.init).filter { scalar in
            let properties = scalar.properties
            // Skin tones and the letters flags are made of mean nothing alone.
            return properties.isEmoji && !properties.isEmojiModifier && !(0x1F1E6...0x1F1FF).contains(scalar.value)
        }
    }

    private static func flags() -> [Emoji] {
        let english = Locale(identifier: "en"), chinese = Locale(identifier: "zh-Hans")
        return Locale.Region.isoRegions.map(\.identifier).filter { $0.count == 2 && $0.allSatisfy(\.isLetter) }.sorted().compactMap { code in
            let letters = code.unicodeScalars.compactMap { Unicode.Scalar(0x1F1E6 + $0.value - 65) }
            guard letters.count == 2, let name = english.localizedString(forRegionCode: code), name != code else { return nil }
            var flag = String.UnicodeScalarView()
            flag.append(contentsOf: letters)
            return Emoji(character: String(flag), name: "flag \(name.lowercased())",
                         keywords: ["国旗", "旗", chinese.localizedString(forRegionCode: code) ?? "", code.lowercased()].filter { !$0.isEmpty })
        }
    }

    /// The same emoji with and without the mark that makes it colourful.
    private static func key(_ character: String) -> String { character.replacingOccurrences(of: "\u{FE0F}", with: "") }

    private static let keywords = Dictionary(table.map { (key($0.character), $0.words) }, uniquingKeysWith: +)

    /// Best matches first. Every word has to be found.
    static func search(_ query: String, in list: [Emoji] = all) -> [Emoji] {
        let words = query.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return list }
        return list.enumerated().compactMap { index, emoji -> (score: Int, index: Int, emoji: Emoji)? in
            if emoji.character == query { return (-1, index, emoji) }
            var total = 0
            for word in words {
                guard let score = score(word, emoji) else { return nil }
                total += score
            }
            return (total, index, emoji)
        }
        .sorted { ($0.score, $0.index) < ($1.score, $1.index) }
        .map(\.emoji)
    }

    private static func score(_ word: String, _ emoji: Emoji) -> Int? {
        if emoji.keywords.contains(word) { return 0 }
        let parts = emoji.name.split { !$0.isLetter && !$0.isNumber }
        if parts.contains(Substring(word)) { return 1 }
        if emoji.keywords.contains(where: { $0.hasPrefix(word) }) { return 2 }
        if parts.contains(where: { $0.hasPrefix(word) }) { return 3 }
        // Chinese isn't written with spaces, so a match in the middle counts. In English, "cat" in "location" doesn't.
        let isChinese = word.unicodeScalars.contains { $0.properties.isIdeographic }
        return isChinese && emoji.keywords.contains { $0.contains(word) } ? 4 : nil
    }

    /// Words people look for that aren't in Unicode's names, and all the Chinese ones.
    private static let table: [(character: String, words: [String])] = """
    😀 smile happy 笑 开心 高兴
    😃 smile happy 大笑 开心
    😄 smile happy 笑 开心
    😁 grin 呲牙 露齿笑
    😆 laugh haha 哈哈 大笑
    😅 sweat phew 尴尬 汗 苦笑
    🤣 rofl lol 笑死 打滚
    😂 lol joy tears 笑哭 哈哈
    🙂 smile 微笑
    🙃 upside sarcasm 倒脸 无奈
    😉 wink 眨眼
    😊 blush smile 害羞 微笑 开心
    😇 angel innocent 天使 无辜
    🥰 love hearts 喜欢 爱 可爱
    😍 love crush 花痴 喜欢 爱
    🤩 wow starstruck 崇拜 星星眼
    😘 kiss 亲亲 飞吻
    😋 yum delicious 好吃 馋
    😛 tongue 吐舌
    😜 crazy joke 调皮 吐舌
    🤪 crazy silly 疯 搞怪
    🤑 rich money 发财 财迷
    🤗 hug 抱抱 拥抱
    🤭 oops giggle 偷笑 捂嘴
    🤫 quiet shh 嘘 安静
    🤔 think hmm 思考 想 疑问
    🤐 secret 闭嘴 保密
    😐 meh neutral 无语 面无表情
    😑 meh 无语
    😶 speechless 沉默 无语
    😏 smirk 坏笑 得意
    😒 unamused 不爽 嫌弃
    🙄 eyeroll 白眼 翻白眼
    😬 awkward 尴尬 呲牙
    😌 relieved calm 放松 安心
    😔 sad 失落 难过
    😪 sleepy 困
    🤤 drool 流口水 馋
    😴 sleep zzz 睡觉 困
    😷 sick mask 口罩 生病
    🤒 sick fever 发烧 生病
    🤕 hurt 受伤
    🤢 sick disgusted 恶心
    🤮 vomit 呕吐 吐
    🤧 sneeze cold 感冒 打喷嚏
    🥵 hot 热
    🥶 cold 冷
    🥴 dizzy drunk 晕 醉
    🤯 mindblown wow 震惊 爆炸
    🥳 party celebrate 庆祝 派对 生日
    😎 cool 酷 墨镜
    🤓 nerd geek 书呆子 学霸
    🧐 inspect 观察 打量
    😕 confused 困惑
    😟 worried 担心
    🙁 sad 难过 不开心
    😮 wow surprised 惊讶 哇
    😲 shocked 震惊
    😳 embarrassed 脸红 害羞
    🥺 please beg 求求 可怜 拜托
    😨 scared 害怕
    😰 anxious 焦虑 冷汗
    😢 sad cry 哭 难过 伤心
    😭 cry sob 大哭 哭 伤心
    😱 scream omg 尖叫 惊恐
    😞 disappointed 失望
    😩 tired 累
    😫 tired 累 崩溃
    🥱 bored yawn 哈欠 困 无聊
    😤 proud huff 哼 生气
    😡 angry mad 生气 愤怒
    😠 angry 生气
    🤬 swear 骂人 脏话
    😈 devil 恶魔 坏笑
    💀 dead 骷髅 笑死
    💩 poop 便便 屎
    🤡 clown 小丑
    👻 ghost halloween 鬼 幽灵
    👽 alien 外星人
    🤖 robot ai 机器人
    🙈 monkey shy 猴子 不看 害羞
    👋 hi hello bye 你好 再见 挥手
    ✋ stop highfive 手 停
    👌 ok 好的 可以
    ✌️ peace victory 耶 胜利
    🤞 luck fingers 好运 祈祷
    🤟 love 爱你
    🤘 rock 摇滚
    🤙 call 打电话
    👈 left point 左 指
    👉 right point 右 指
    👆 up point 上 指
    👇 down point 下 指
    👍 like yes good approve 赞 好 点赞 同意
    👎 dislike no bad 踩 差 反对
    ✊ fist 拳头 加油
    👊 punch 拳头 碰拳
    👏 clap bravo 鼓掌 拍手
    🙌 hooray praise 万岁 庆祝
    🤝 deal agree 握手 合作
    🙏 please thanks pray 谢谢 拜托 祈祷 感谢
    ✍️ write 写 写字
    💪 strong muscle 加油 强壮 肌肉
    👀 look see 看 眼睛 围观
    🧠 smart 大脑 聪明
    👶 baby 宝宝 婴儿
    👨‍💻 programmer coder developer 程序员 写代码
    👩‍💻 programmer coder developer 程序员 写代码
    🤷 shrug dunno 耸肩 不知道
    🤦 facepalm 捂脸 无语
    🙋 me question 举手 我
    🙇 sorry bow 鞠躬 抱歉 对不起
    🏃 run 跑步 跑
    💃 dance 跳舞
    ❤️ love red 爱 爱心 红心
    🧡 love 爱心 橙心
    💛 love 爱心 黄心
    💚 love 爱心 绿心
    💙 love 爱心 蓝心
    💜 love 爱心 紫心
    🖤 love 黑心 爱心
    🤍 love 白心 爱心
    💔 heartbreak 心碎 分手
    ❤️‍🔥 heart on fire love 热恋 爱心
    💕 love 爱心 喜欢
    💖 love 爱心 闪亮
    💯 perfect hundred 满分 一百
    💢 angry 生气 怒
    💥 boom explosion 爆炸
    💦 sweat water 汗 水
    💤 sleep zzz 睡觉
    💬 comment message 消息 评论
    🐶 puppy 狗 小狗
    🐱 kitty 猫 小猫
    🐭 mouse 老鼠
    🐰 bunny 兔子
    🦊 fox 狐狸
    🐻 bear 熊
    🐼 panda 熊猫
    🐯 tiger 老虎
    🦁 lion 狮子
    🐮 cow 牛
    🐷 pig 猪
    🐸 frog 青蛙
    🐔 chicken 鸡
    🐧 linux 企鹅
    🐴 horse 马
    🦄 unicorn 独角兽
    🐝 bee 蜜蜂
    🦋 butterfly 蝴蝶
    🐍 snake python 蛇
    🐉 dragon 龙
    🐟 fish 鱼
    🐛 bug insect 虫子 毛毛虫 漏洞
    🌹 flower love 玫瑰 花
    🌸 flower spring sakura 樱花 花
    🌻 flower 向日葵 花
    🌱 plant grow 发芽 植物
    🍀 luck clover 四叶草 幸运
    🌲 tree 树
    🌍 world earth 地球 世界
    🌙 moon night 月亮 晚安
    ⭐ star favorite 星星 收藏
    ✨ sparkle new shiny 闪亮 闪光 星星
    ⚡ lightning fast 闪电 快
    🔥 hot lit 火 热门
    🌈 rainbow pride 彩虹
    ☀️ sun sunny 太阳 晴天
    ☁️ cloud 云 多云
    🌧️ rain 下雨 雨
    ❄️ snow winter cold 雪 冬天
    🍎 apple 苹果
    🍉 watermelon 西瓜 吃瓜
    🍓 strawberry 草莓
    🍔 burger food 汉堡
    🍕 pizza 披萨
    🍜 noodles ramen 面条 拉面
    🍚 rice 米饭 饭
    🥟 dumpling 饺子
    🍣 sushi 寿司
    🍰 cake dessert 蛋糕
    🎂 birthday cake 生日 蛋糕 生日快乐
    ☕ coffee tea 咖啡 茶
    🧋 boba milk 奶茶
    🍺 beer 啤酒
    🍻 cheers beer 干杯 啤酒
    🍷 wine 红酒
    🎉 party congrats celebrate tada 庆祝 恭喜 撒花
    🎁 gift present 礼物
    🎈 balloon 气球 生日
    🧧 red envelope 红包 过年
    🏮 lantern 灯笼 过年
    🏆 trophy win 奖杯 冠军
    🥇 gold first 金牌 第一
    ⚽ football soccer 足球
    🏀 basketball 篮球
    🎮 game 游戏
    🎵 music song 音乐 歌
    🎨 art design 画画 设计
    🎬 movie film 电影
    📷 photo 相机 照片
    🚗 car 汽车 车
    🚀 rocket launch ship 火箭 发布 起飞
    ✈️ plane travel flight 飞机 旅行
    🚲 bike 自行车
    🏠 home 家 房子
    🏖️ holiday vacation 海滩 度假
    ⏰ alarm time 闹钟 时间
    ⏳ wait loading 沙漏 等待
    📱 iphone phone 手机
    💻 mac computer 电脑
    ⌨️ typing 键盘
    💡 idea 灯泡 主意 想法
    🔋 battery 电池
    🔒 secure 锁 安全
    🔑 password 钥匙 密码
    🔍 search find 搜索 放大镜
    🔗 url 链接
    📌 pin 图钉 置顶
    📎 attachment 回形针 附件
    ✂️ cut 剪刀 剪切
    🗑️ trash delete 垃圾桶 删除
    📝 note todo 笔记 备忘
    📅 date schedule 日历 日期
    📈 growth up stocks 上涨 增长 图表
    📉 down stocks 下跌 图表
    📊 stats data 图表 数据
    📚 study read 书 学习
    📧 email 邮件 邮箱
    📦 box delivery 包裹 快递
    💰 money 钱 钱袋
    💸 money spend 花钱
    🔧 fix tool 扳手 修理
    🛠️ tools build 工具
    🔔 notification 铃铛 通知
    📢 announcement 喇叭 公告
    ✅ done yes check 完成 对 勾
    ❌ no wrong 错 叉 不
    ❗ important 感叹号 重要
    ❓ why 问号 疑问
    ⚠️ caution alert 警告 注意
    🚫 forbidden no 禁止
    ♻️ recycle 回收 循环
    ➡️ next arrow 右箭头 箭头
    ⬅️ back arrow 左箭头 箭头
    ⬆️ arrow 上箭头 箭头
    ⬇️ arrow 下箭头 箭头
    🏳️‍🌈 rainbow flag pride 彩虹旗
    """.split(separator: "\n").compactMap { line in
        let parts = line.split(separator: " ").map(String.init)
        return parts.first.map { ($0, Array(parts.dropFirst())) }
    }
}

/// What the emoji panel shows and which one is chosen. The panel only passes on keys and clicks.
final class EmojiModel: ObservableObject {
    static let columns = 9
    static let maxRecents = 18

    @Published var query = "" {
        didSet { if query != oldValue { search() } }
    }
    @Published private(set) var results: [Emoji] = []
    /// Used lately, newest first. Only shown while nothing is searched for.
    @Published private(set) var recents: [Emoji] = []
    /// Counted through the recents first, then the results.
    @Published private(set) var selection = 0

    var onPick: (String) -> Void = { _ in }
    var onClose: () -> Void = {}

    private let defaults: UserDefaults
    private static let recentsKey = "emojiRecents"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        reset()
    }

    /// As it is when the panel opens.
    func reset() {
        let byCharacter = Dictionary(EmojiList.all.map { ($0.character, $0) }, uniquingKeysWith: { first, _ in first })
        recents = (defaults.stringArray(forKey: Self.recentsKey) ?? []).prefix(Self.maxRecents).compactMap { byCharacter[$0] }
        query = ""
        search()
    }

    var shownRecents: [Emoji] { isSearching ? [] : recents }
    var isSearching: Bool { !query.allSatisfy(\.isWhitespace) }

    var selected: Emoji? {
        let recents = shownRecents
        if selection < recents.count { return recents[selection] }
        let index = selection - recents.count
        return results.indices.contains(index) ? results[index] : nil
    }

    private func search() {
        results = EmojiList.search(query)
        selection = 0
    }

    func pick(_ emoji: Emoji) {
        let characters = [emoji.character] + recents.map(\.character).filter { $0 != emoji.character }
        defaults.set(Array(characters.prefix(Self.maxRecents)), forKey: Self.recentsKey)
        onPick(emoji.character)
    }

    /// Returns whether the key was for the grid. All others go to the search field.
    func handleKey(_ keyCode: Int) -> Bool {
        switch keyCode {
        case kVK_LeftArrow: move(by: -1)
        case kVK_RightArrow: move(by: 1)
        case kVK_UpArrow: moveRow(by: -1)
        case kVK_DownArrow: moveRow(by: 1)
        case kVK_Return, kVK_ANSI_KeypadEnter: if let selected { pick(selected) }
        case kVK_Escape: if query.isEmpty { onClose() } else { query = "" }
        default: return false
        }
        return true
    }

    private func move(by step: Int) {
        let count = shownRecents.count + results.count
        guard count > 0 else { return }
        selection = min(max(selection + step, 0), count - 1)
    }

    /// Straight up or down, also from the recents, whose last row may be short, to the rest.
    private func moveRow(by step: Int) {
        let recents = shownRecents.count
        let rows = Self.rows(0..<recents) + Self.rows(recents..<(recents + results.count))
        guard let row = rows.firstIndex(where: { $0.contains(selection) }), rows.indices.contains(row + step) else { return }
        let next = rows[row + step]
        selection = min(next.lowerBound + selection - rows[row].lowerBound, next.upperBound - 1)
    }

    private static func rows(_ range: Range<Int>) -> [Range<Int>] {
        stride(from: range.lowerBound, to: range.upperBound, by: columns).map { $0..<min($0 + columns, range.upperBound) }
    }
}

/// The panel with all the emoji. It takes the keyboard but leaves the app in front where it is.
final class EmojiPicker: NSObject, NSWindowDelegate {
    static let shared = EmojiPicker()

    let model: EmojiModel
    private var panel: EmojiPanel?

    init(model: EmojiModel = EmojiModel()) {
        self.model = model
    }

    /// - Parameters:
    ///   - point: where the panel is centred, in screen coordinates; the pointer if nil.
    ///   - onPick: called once the panel is gone and the app in front has the keyboard again.
    func show(at point: NSPoint? = nil, onPick: @escaping (String) -> Void) {
        close()
        model.reset()
        model.onPick = { [weak self] emoji in
            self?.close()
            onPick(emoji)
        }
        model.onClose = { [weak self] in self?.close() }

        let panel = EmojiPanel(model: model)
        panel.delegate = self
        let point = point ?? NSEvent.mouseLocation, size = EmojiGrid.size
        let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
        var origin = NSPoint(x: point.x - size.width / 2, y: point.y - size.height / 2)
        if let visible = screen?.visibleFrame {
            origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
            origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - size.height - 8)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
    }

    func close() {
        let panel = panel
        self.panel = nil // first: ordering it out reports that it lost the keyboard, which closes it again
        panel?.delegate = nil
        panel?.orderOut(nil)
    }

    func windowDidResignKey(_ notification: Notification) { close() }
}

private final class EmojiPanel: NSPanel {
    private let model: EmojiModel

    init(model: EmojiModel) {
        self.model = model
        super.init(contentRect: NSRect(origin: .zero, size: EmojiGrid.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        isFloatingPanel = true
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        contentView = NSHostingView(rootView: EmojiGrid(model: model))
    }

    override var canBecomeKey: Bool { true }

    /// Before the search field gets them, or the arrows would move its insertion point.
    override func sendEvent(_ event: NSEvent) {
        // While a word is being composed, as with Pinyin, the arrows and Return belong to the input method.
        let isComposing = (firstResponder as? NSTextView)?.hasMarkedText() ?? false
        let isPlain = event.type == .keyDown && event.modifierFlags.isDisjoint(with: [.command, .control, .option])
        if isPlain, !isComposing, model.handleKey(Int(event.keyCode)) { return }
        super.sendEvent(event)
    }
}

struct EmojiGrid: View {
    static let size = CGSize(width: 340, height: 360)
    private static let cell: CGFloat = 34

    @ObservedObject var model: EmojiModel
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(Loc.t("Search emoji", "搜索表情"), text: $model.query)
                    .textFieldStyle(.plain)
                    .focused($isSearchFocused)
            }
            .font(.system(size: 14))
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.08)))

            ScrollViewReader { scroller in
                ScrollView { emoji }
                    .onChange(of: model.selection) { scroller.scrollTo($0) }
                    .onChange(of: model.query) { _ in scroller.scrollTo(0) }
            }
            Text(model.selected?.name.capitalized ?? Loc.t("No emoji found", "没有找到表情"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(12)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(RoundedRectangle(cornerRadius: 13).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
        .onAppear { isSearchFocused = true }
    }

    private var emoji: some View {
        let recents = model.shownRecents
        return LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.cell), spacing: 0), count: EmojiModel.columns), spacing: 0) {
            if !recents.isEmpty {
                Section { cells(recents, from: 0) } header: { header(Loc.t("Recent", "最近使用")) }
            }
            Section { cells(model.results, from: recents.count) } header: {
                if !recents.isEmpty { header(Loc.t("All", "全部")) }
            }
        }
    }

    private func header(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(4)
    }

    private func cells(_ list: [Emoji], from start: Int) -> some View {
        // By place, not by emoji: the same one can be among the recents and further down.
        ForEach(Array(list.enumerated()).map { (place: start + $0.offset, emoji: $0.element) }, id: \.place) { place, emoji in
            Text(emoji.character)
                .font(.system(size: 24))
                .frame(width: Self.cell, height: Self.cell)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.accentColor.opacity(model.selection == place ? 0.35 : 0)))
                .contentShape(Rectangle())
                .onTapGesture { model.pick(emoji) }
                .help(emoji.name)
                .accessibilityLabel(emoji.name)
                .accessibilityAddTraits(.isButton)
                .id(place)
        }
    }
}
