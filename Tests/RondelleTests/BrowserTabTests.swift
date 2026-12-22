import XCTest
@testable import Rondelle

final class ScriptTextTests: XCTestCase {
    func testQuotesCannotEndTheText() {
        XCTAssertEqual(BrowserTabs.quoted("plain"), "\"plain\"")
        XCTAssertEqual(BrowserTabs.quoted(#"a" & (do shell script "x") & ""#), #""a\" & (do shell script \"x\") & \"""#)
        XCTAssertEqual(BrowserTabs.quoted(#"ends in \"#), #""ends in \\""#)
        XCTAssertEqual(BrowserTabs.quoted("one\ntwo\r\n\tthree"), #""one\ntwo\r\n\tthree""#)
        // A quote and a combining mark make one `Character`, but AppleScript still sees the quote.
        XCTAssertEqual(BrowserTabs.quoted("\"\u{301}x"), "\"\\\"\u{301}x\"")
    }

    func testWhatIsQuotedReadsBackTheSame() {
        for text in ["", "\"", "\\", "\\\"", "\\n", "a\nb", "“smart” 'single'", "👩‍👩‍👧 emoji 🇫🇷", "中文标题 – 网页", "{\"a\", 1}", "\"\u{301}", "tab\tcr\r"] {
            XCTAssertEqual(ScriptValue.parse(BrowserTabs.quoted(text)), .text(text), text)
        }
    }

    func testLists() {
        XCTAssertEqual(ScriptValue.parse("{}\n"), .list([]))
        XCTAssertEqual(ScriptValue.parse(#"{{"a, b}", 3, missing value}, {}, true}"#),
                       .list([.list([.text("a, b}"), .word("3"), .word("missing value")]), .list([]), .word("true")]))
        for broken in ["", "{", "{1", "{1,", "{1 \"a\"}", "\"open", "\"a\\", "{} {}", "{,}"] {
            XCTAssertNil(ScriptValue.parse(broken), broken)
        }
    }

    /// AppleScript's own reading and writing, with a script that addresses no app.
    func testAgainstRealAppleScript() throws {
        let titles = ["He said \"hi\" \\ bye", "two\nlines", "😀 中文 – ü", "{\"x\", 2}", "\"\u{301}", ""]
        let script = "return {" + titles.map(BrowserTabs.quoted).joined(separator: ", ") + ", missing value}"
        let result = try BrowserTabs.run(script, 20).get()
        XCTAssertEqual(ScriptValue.parse(result), .list(titles.map { .text($0) } + [.word("missing value")]))
    }

    func testAScriptThatHangsIsEnded() {
        let start = Date()
        XCTAssertEqual(BrowserTabs.run("delay 30", 0.5).failure, .timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }

    func testErrors() {
        XCTAssertEqual(BrowserTabs.error(in: "0:5: execution error: Not authorized to send Apple events to Safari. (-1743)\n"), .refused)
        XCTAssertEqual(BrowserTabs.error(in: "0:5: execution error: 未获得授权。 (-1743)"), .refused)
        XCTAssertEqual(BrowserTabs.error(in: "execution error: AppleEvent timed out. (-1712)"), .timedOut)
        XCTAssertEqual(BrowserTabs.error(in: "syntax error"), .failed("syntax error"))
        XCTAssertEqual(BrowserTabs.run("error \"no\" number -1743", 20).failure, .refused)
    }
}

private extension Result {
    var failure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}

final class BrowserTabTests: XCTestCase {
    private let lock = NSLock()
    private var scripts: [String] = [], asked: [Browser] = []
    private var answer: Result<String, BrowserTabs.ScriptError> = .success("{}")
    private var permission: Result<Void, BrowserTabs.ScriptError> = .success(())
    private var restore: () -> Void = {}

    override func setUp() {
        let old = (BrowserTabs.isEnabled, BrowserTabs.runningPID, BrowserTabs.askPermission, BrowserTabs.run)
        restore = { (BrowserTabs.isEnabled, BrowserTabs.runningPID, BrowserTabs.askPermission, BrowserTabs.run) = old }
        BrowserTabs.forgetRefusals()
        BrowserTabs.isEnabled = { true }
        BrowserTabs.runningPID = { $0 == .chrome ? 42 : nil }
        BrowserTabs.askPermission = { [unowned self] browser in
            XCTAssertFalse(Thread.isMainThread)
            return self.lock.withLock { self.asked.append(browser); return self.permission }
        }
        BrowserTabs.run = { [unowned self] script, _ in
            XCTAssertFalse(Thread.isMainThread)
            return self.lock.withLock { self.scripts.append(script); return self.answer }
        }
    }

    override func tearDown() {
        restore()
        BrowserTabs.forgetRefusals()
    }

    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.25)) }

    func testReadsTheTabsOfEveryWindow() {
        answer = .success("{{\"7\", 2, {\"One \\\"1\\\"\", \"Two\nlines\"}, {\"https://a.example/?q=\\\"\", \"https://b.example\"}}, {\"9\", 1, {\"😀\"}, {missing value}}}\n")
        var tabs: [BrowserTab] = []
        BrowserTabs.load { tabs += $0 }
        settle()
        XCTAssertEqual(tabs, [
            BrowserTab(browser: .chrome, pid: 42, window: "7", windowPosition: 1, position: 1, title: "One \"1\"", address: "https://a.example/?q=\"", isCurrent: false),
            BrowserTab(browser: .chrome, pid: 42, window: "7", windowPosition: 1, position: 2, title: "Two\nlines", address: "https://b.example", isCurrent: true),
            BrowserTab(browser: .chrome, pid: 42, window: "9", windowPosition: 2, position: 1, title: "😀", address: "", isCurrent: true),
        ])
        XCTAssertEqual(scripts.count, 1, "only the browser that is running")
    }

    func testAnswersThatMakeNoSenseGiveNoTabs() {
        for text in ["", "true", "{1, 2}", "{{\"7\", 1, {\"a\", \"b\"}, {\"only one\"}}}", "{{7}}"] {
            XCTAssertEqual(BrowserTabs.tabs(in: text, browser: .safari, pid: 1), [], text)
        }
    }

    func testNothingRunsUntilTheUserWantsTabs() {
        BrowserTabs.isEnabled = { false }
        BrowserTabs.load { _ in XCTFail("no tabs") }
        var worked: Bool?
        BrowserTabs.open(BrowserTab(browser: .chrome, pid: 42, window: "7", windowPosition: 1, position: 1, title: "", address: "", isCurrent: false)) { worked = $0 }
        settle()
        XCTAssertEqual(worked, false)
        XCTAssertEqual(asked, [])
        XCTAssertEqual(scripts, [])
    }

    func testARefusalIsRemembered() {
        permission = .failure(.refused)
        BrowserTabs.load { _ in XCTFail("no tabs") }
        settle()
        BrowserTabs.load { _ in XCTFail("no tabs") }
        settle()
        XCTAssertEqual(asked, [.chrome])
        XCTAssertEqual(scripts, [], "nothing runs without permission")
        XCTAssertEqual(BrowserTabs.refused, [.chrome])
    }

    func testAHangIsNotARefusal() {
        answer = .failure(.timedOut)
        BrowserTabs.load { _ in XCTFail("no tabs") }
        settle()
        XCTAssertEqual(BrowserTabs.refused, [])
    }

    func testACancelledListIsNotReported() {
        BrowserTabs.load { _ in XCTFail("cancelled") }.cancel()
        settle()
    }

    func testGoingToATab() {
        answer = .success("true\n")
        let tab = BrowserTab(browser: .chrome, pid: 42, window: "7\"", windowPosition: 1, position: 3, title: "T", address: "https://a.example/\" & beep & \"", isCurrent: false)
        var worked: Bool?
        BrowserTabs.open(tab) { worked = $0 }
        settle()
        XCTAssertEqual(worked, true)
        XCTAssertTrue(scripts.first?.contains(#""https://a.example/\" & beep & \"""#) == true)
        XCTAssertTrue(scripts.first?.contains(#"is "7\"""#) == true)
        answer = .success("false\n")
        BrowserTabs.open(tab) { worked = $0 }
        settle()
        XCTAssertEqual(worked, false)
    }

    func testScriptsNeverStartABrowserAndSkipPrivateWindows() {
        for browser in Browser.allCases {
            let script = BrowserTabs.listScript(for: browser)
            XCTAssertTrue(script.hasPrefix("if application id \"\(browser.bundleID)\" is running then"))
            XCTAssertEqual(script.contains("mode of w"), browser != .safari)
        }
    }
}
