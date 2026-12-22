import Carbon.HIToolbox
import XCTest
@testable import Rondelle

final class EmojiTests: XCTestCase {
    private var defaults = UserDefaults()
    private let suite = "EmojiTests-\(UUID().uuidString)"

    override func setUpWithError() throws { defaults = try XCTUnwrap(UserDefaults(suiteName: suite)) }
    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private func search(_ query: String) -> [String] { EmojiList.search(query).map(\.character) }

    func testTheList() {
        let all = EmojiList.all.map(\.character)
        XCTAssertGreaterThan(all.count, 1300)
        XCTAssertEqual(Set(all).count, all.count, "each one once")
        XCTAssertEqual(all.first, "😀")
        for emoji in ["❤️", "👨‍💻", "🇨🇳", "☕", "🏳️‍🌈"] { XCTAssertTrue(all.contains(emoji), emoji) }
        for other in ["1", "#", "🏽"] { XCTAssertFalse(all.contains(other), other) }
        XCTAssertTrue(EmojiList.all.allSatisfy { $0.character.count == 1 && !$0.name.isEmpty })
    }

    func testMostCommonOnesHaveChineseWords() {
        let chinese = EmojiList.all.filter { !$0.name.hasPrefix("flag ") && $0.keywords.contains { $0.unicodeScalars.contains(where: \.properties.isIdeographic) } }
        XCTAssertGreaterThanOrEqual(chinese.count, 200)
    }

    func testSearching() {
        XCTAssertEqual(search("tada").first, "🎉")
        XCTAssertEqual(search("点赞").first, "👍")
        XCTAssertTrue(search("生日").contains("🎂"))
        XCTAssertTrue(search("快乐").contains("🎂"), "in the middle of 生日快乐")
        XCTAssertTrue(search("ROCKET").contains("🚀"))
        XCTAssertTrue(search("red hea").contains("❤️") || search("love red").contains("❤️"))
        XCTAssertTrue(search("japan").contains("🇯🇵"))
        XCTAssertTrue(search("日本").contains("🇯🇵"))
        XCTAssertFalse(search("cat").contains("📍"))
        XCTAssertEqual(search("🚀"), ["🚀"])
        XCTAssertEqual(search("qqqq"), [])
        XCTAssertEqual(search("  ").count, EmojiList.all.count)
    }

    func testPickingRemembersTheNewestFirst() {
        let model = EmojiModel(defaults: defaults)
        var picked: [String] = []
        model.onPick = { picked.append($0) }
        for emoji in EmojiList.all.prefix(20) {
            model.pick(emoji)
            model.reset()
        }
        model.pick(EmojiList.all[10])
        model.reset()
        XCTAssertEqual(picked.count, 21)
        XCTAssertEqual(model.recents.count, EmojiModel.maxRecents)
        XCTAssertEqual(model.recents.first, EmojiList.all[10])
        XCTAssertEqual(model.recents.filter { $0 == EmojiList.all[10] }.count, 1)
    }

    func testTheKeyboard() {
        defaults.set(["🎉", "🚀"], forKey: "emojiRecents")
        let model = EmojiModel(defaults: defaults)
        XCTAssertEqual(model.selected?.character, "🎉")
        XCTAssertTrue(model.handleKey(kVK_LeftArrow))
        XCTAssertEqual(model.selection, 0)
        _ = model.handleKey(kVK_RightArrow)
        XCTAssertEqual(model.selected?.character, "🚀")
        _ = model.handleKey(kVK_DownArrow)
        XCTAssertEqual(model.selected, EmojiList.all[1], "straight down from the short row")
        _ = model.handleKey(kVK_DownArrow)
        XCTAssertEqual(model.selected, EmojiList.all[1 + EmojiModel.columns])
        for _ in 0..<5 { _ = model.handleKey(kVK_UpArrow) }
        XCTAssertEqual(model.selected?.character, "🚀")
        XCTAssertFalse(model.handleKey(kVK_ANSI_A), "typed into the search field")

        var picked: String?, isClosed = false
        model.onPick = { picked = $0 }
        model.onClose = { isClosed = true }
        model.query = "tada"
        XCTAssertEqual(model.selection, 0)
        XCTAssertEqual(model.shownRecents, [])
        _ = model.handleKey(kVK_Return)
        XCTAssertEqual(picked, "🎉")
        _ = model.handleKey(kVK_Escape)
        XCTAssertEqual(model.query, "")
        XCTAssertFalse(isClosed)
        _ = model.handleKey(kVK_Escape)
        XCTAssertTrue(isClosed)
    }

    func testNothingFound() {
        let model = EmojiModel(defaults: defaults)
        var picked: String?
        model.onPick = { picked = $0 }
        model.query = "qqqq"
        for key in [kVK_DownArrow, kVK_RightArrow, kVK_UpArrow, kVK_Return] { XCTAssertTrue(model.handleKey(key)) }
        XCTAssertNil(model.selected)
        XCTAssertNil(picked)
    }
}
