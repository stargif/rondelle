import XCTest
@testable import Rondelle

final class SearchTests: XCTestCase {
    private func best(_ query: String, _ names: [String]) -> String? { AppSearch.rank(query, names) { $0 }.first }

    func testStartsOfWordsWin() {
        let names = ["System Settings", "Visual Studio Code", "Slack", "FaceTime", "Final Cut Pro", "Calculator", "Calendar"]
        XCTAssertEqual(best("vsc", names), "Visual Studio Code")
        XCTAssertEqual(best("code", names), "Visual Studio Code")
        XCTAssertEqual(best("ft", names), "FaceTime")
        XCTAssertEqual(best("sl", names), "Slack")
        XCTAssertEqual(best("cale", names), "Calendar")
        XCTAssertEqual(best("fcp", names), "Final Cut Pro")
        XCTAssertNil(best("xyz", names))
    }

    func testChineseByCharactersPinyinAndInitials() {
        let names = ["微信", "网易云音乐", "日历", "Safari浏览器"]
        XCTAssertEqual(best("微", names), "微信")
        XCTAssertEqual(best("weixin", names), "微信")
        XCTAssertEqual(best("wx", names), "微信")
        XCTAssertEqual(best("wyy", names), "网易云音乐")
        XCTAssertEqual(best("rl", names), "日历")
    }

    func testAccentsWidthAndCaseDoNotMatter() {
        XCTAssertNotNil(AppSearch.score("cafe", in: "Café"))
        XCTAssertNotNil(AppSearch.score("ＡＢ", in: "ab"))
        XCTAssertEqual(AppSearch.score("  ", in: "x"), 0)
        XCTAssertNil(AppSearch.score("a", in: ""))
    }

    func testEqualMatchesKeepTheirOrder() {
        XCTAssertEqual(AppSearch.rank("no", ["Notes", "Notes"].enumerated().map { ($0.offset, $0.element) }) { $0.1 }.map(\.0), [0, 1])
    }
}
