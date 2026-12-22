import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Rondelle

/// Nothing here reaches the Mac it runs on: every effect ends up in `log`, and the pasteboard is a private one.
final class ActionRunnerTests: XCTestCase {
    private var log: [String] = []
    private var launched: [ProcessRequest] = []
    private var exit = ProcessOutput(status: 0)
    private var trusted = true, clear = true, inFront = true, confirms = true
    private var pasteboard = NSPasteboard.withUniqueName()
    private var pasted: String?
    /// What the app underneath tells is selected, and what it copies.
    private var selected: String?, copied: String?
    private var pastedTypes: [NSPasteboard.PasteboardType] = []
    private var answer: Result<String, Error> = .success("answer")
    private var folder = URL(fileURLWithPath: NSTemporaryDirectory())

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ActionRunnerTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
        pasteboard.releaseGlobally()
    }

    private func runner(launch: ActionRunner.Services.Launch? = nil) -> ActionRunner {
        let app = { [unowned self] (name: String, pid: pid_t) in
            OtherApp(name: name, pid: pid, quit: { [unowned self] in log.append("quit \(name)") }, hide: { [unowned self] in log.append("hide \(name)") })
        }
        return ActionRunner(services: .init(
            isTrusted: { [unowned self] in trusted },
            isRingClosed: { true },
            canPressKeys: { [unowned self] in clear },
            frontApp: { .current },
            isInFront: { [unowned self] _ in inFront },
            activate: { [unowned self] _ in log.append("activate") },
            press: { [unowned self] combo in
                log.append("press \(combo.display)")
                if combo.display == "⌘C", let copied {
                    pasteboard.clearContents()
                    pasteboard.setString(copied, forType: .string)
                }
                guard combo.display == "⌘V" else { return }
                pasted = pasteboard.string(forType: .string)
                pastedTypes = pasteboard.types ?? []
            },
            selectedText: { [unowned self] _ in selected },
            pressMediaKey: { [unowned self] in log.append("media \($0)") },
            launch: launch ?? { [unowned self] request, done in
                launched.append(request)
                done(exit)
                return {}
            },
            open: { [unowned self] urls, app, done in
                log.append("open " + urls.map { $0.isFileURL ? $0.lastPathComponent : $0.absoluteString }.joined(separator: ",") + (app.map { " in \($0.lastPathComponent)" } ?? ""))
                done(nil)
            },
            openApp: { [unowned self] url, arguments, done in
                log.append((["app \(url.lastPathComponent)"] + arguments).joined(separator: " "))
                done(nil)
            },
            opensScheme: { $0 == "things" },
            confirm: { [unowned self] question in
                log.append("confirm \(question.button)")
                return confirms
            },
            lockScreen: { [unowned self] in log.append("lock"); return true },
            notifyDock: { [unowned self] in log.append("dock \($0)"); return true },
            apps: { [app("Mail", 1), app("Me", NSRunningApplication.current.processIdentifier), app("Notes", 2)] },
            askClaude: { [unowned self] prompt, text, done in
                log.append("ask \(prompt): \(text ?? "nil")")
                done(answer)
                return {}
            },
            now: { Date(timeIntervalSince1970: 1_000_000_000) },
            after: { _, work in DispatchQueue.main.async(execute: work) },
            pasteboard: pasteboard
        ))
    }

    @discardableResult
    private func run(_ action: SlotAction, _ context: ActionRunner.Context = .init(), with runner: ActionRunner? = nil) -> ActionError? {
        let runner = runner ?? self.runner()
        let done = expectation(description: "done")
        var error: ActionError?
        runner.run(action, context: context) { result in
            XCTAssertTrue(Thread.isMainThread)
            if case .failure(let failure) = result { error = failure as? ActionError ?? ActionError(message: failure.localizedDescription) }
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        return error
    }

    @discardableResult
    private func file(_ name: String, _ text: String = "x", in parent: URL? = nil) throws -> URL {
        let url = (parent ?? folder).appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    // MARK: - Apps, files and websites

    func testAnAppOpensWithTheFilesDroppedOnIt() throws {
        let app = AppProvider.finderPath
        XCTAssertNil(run(.app(path: app)))
        XCTAssertNil(run(.app(path: app), .init(files: [try file("a.txt"), try file("b.txt")])))
        XCTAssertEqual(log, ["app Finder.app", "open a.txt,b.txt in Finder.app"])
    }

    func testSomethingThatIsGoneIsReported() {
        XCTAssertNotNil(run(.app(path: "/Applications/No Such App 9.app")))
        XCTAssertNotNil(run(.file(path: "/no/such/file")))
        XCTAssertEqual(log, [])
    }

    func testFilesAreCopiedIntoAFolderUnderAFreeName() throws {
        let target = folder.appendingPathComponent("Target")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let new = try file("a.txt", "new")
        try file("a.txt", "old", in: target)
        try file("a 2.txt", "older", in: target)
        XCTAssertNil(run(.file(path: target.path), .init(files: [new])))
        let read = { (name: String) in try String(contentsOf: target.appendingPathComponent(name), encoding: .utf8) }
        XCTAssertEqual(try read("a.txt"), "old")
        XCTAssertEqual(try read("a 2.txt"), "older")
        XCTAssertEqual(try read("a 3.txt"), "new")
        XCTAssertTrue(FileManager.default.fileExists(atPath: new.path), "copied, not moved")
        XCTAssertEqual(log, [])
    }

    func testAFolderIsNotCopiedIntoItself() throws {
        let inner = folder.appendingPathComponent("Outer/Inner")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        XCTAssertNotNil(run(.file(path: inner.path), .init(files: [folder.appendingPathComponent("Outer")])))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: inner.path), [])
    }

    func testAddresses() throws {
        func open(_ address: String, _ query: String? = nil) -> String? {
            try? ActionRunner.webAddress(address, query: query, opensScheme: { $0 == "things" }).absoluteString
        }
        XCTAssertEqual(open("example.com/start"), "https://example.com/start")
        XCTAssertEqual(open("example.com:8080/start"), "https://example.com:8080/start")
        XCTAssertEqual(open("http://example.com"), "http://example.com")
        XCTAssertEqual(open("https://example.com/?q={query}", "a&b=c 中"), "https://example.com/?q=a%26b%3Dc%20%E4%B8%AD")
        XCTAssertEqual(open("https://example.com/?q={query}"), "https://example.com/?q=")
        XCTAssertEqual(open("mailto:someone@example.com"), "mailto:someone@example.com")
        XCTAssertEqual(open("things:///add"), "things:///add")
        for refused in ["file:///etc/hosts", "FILE:///etc/hosts", "javascript:alert(1)", " JavaScript:alert(1)", "java\nscript:alert(1)",
                        "data:text/html,x", "unknown:thing", "", "   ", "https://"] {
            XCTAssertNil(open(refused), refused)
        }
    }

    // MARK: - Text and keys

    func testTextIsPastedAndTheClipboardComesBackWithAllItsTypes() {
        let custom = NSPasteboard.PasteboardType("app.rondelle.test")
        let item = NSPasteboardItem()
        item.setString("before", forType: .string)
        item.setData(Data([1, 2, 3]), forType: custom)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        XCTAssertNil(run(.text("Hello")))
        XCTAssertEqual(pasted, "Hello")
        XCTAssertTrue(pastedTypes.contains(ActionRunner.transientType))
        XCTAssertEqual(pasteboard.string(forType: .string), "before")
        XCTAssertEqual(pasteboard.data(forType: custom), Data([1, 2, 3]))
        XCTAssertFalse(pasteboard.types?.contains(ActionRunner.transientType) ?? true)
    }

    func testPlaceholdersAreFilledInOnceAndTheCursorGoesBack() {
        pasteboard.clearContents()
        pasteboard.setString("{date}", forType: .string)
        XCTAssertNil(run(.text("<{clipboard}{cursor}>é👍🏽")))
        XCTAssertEqual(pasted, "<{date}>é👍🏽")
        XCTAssertEqual(log, ["press ⌘V", "press ←", "press ←", "press ←"])

        let filled = ActionRunner.FilledText(template: "{date} {time} {other}", date: Date(timeIntervalSince1970: 0), clipboard: { "" })
        XCTAssertFalse(filled.text.contains("{date}") || filled.text.contains("{time}"))
        XCTAssertTrue(filled.text.hasSuffix(" {other}"))
        XCTAssertEqual(filled.stepsBack, 0)
    }

    func testWithoutPermissionTheTextStaysOnTheClipboard() {
        trusted = false
        XCTAssertNotNil(run(.text("Hello")))
        XCTAssertEqual(pasteboard.string(forType: .string), "Hello")
        XCTAssertFalse(pasteboard.types?.contains(ActionRunner.transientType) ?? true)
        XCTAssertNotNil(run(.keys(.paste)))
        XCTAssertNotNil(run(.system(.mute)))
        XCTAssertEqual(log, [])
    }

    func testNothingIsPressedWhileKeysAreHeldOrAnotherAppIsInFront() {
        clear = false
        XCTAssertNotNil(run(.keys(.paste)))
        XCTAssertNotNil(run(.text("Hello")))
        clear = true
        inFront = false
        XCTAssertNotNil(run(.text("Hello")))
        XCTAssertEqual(log, ["activate"])
        XCTAssertEqual(pasteboard.string(forType: .string), "Hello")
    }

    func testCancellingWhilePastingStillRestoresTheClipboard() {
        pasteboard.clearContents()
        pasteboard.setString("before", forType: .string)
        let runner = runner()
        var results = 0
        let run = runner.run(.text("Hello"), context: .init()) { _ in results += 1 }
        XCTAssertEqual(pasteboard.string(forType: .string), "Hello")
        run.cancel()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(pasteboard.string(forType: .string), "before")
        XCTAssertEqual(results, 1)
    }

    func testKeyEventsCarryTheirModifiers() throws {
        let events = KeyPress.events(for: KeyCombo(keyCode: UInt32(kVK_LeftArrow), modifiers: UInt32(controlKey), key: "←"))
        XCTAssertEqual(events.map(\.type), [.keyDown, .keyUp])
        let flags = try XCTUnwrap(events.first).flags
        XCTAssertTrue(flags.contains([.maskControl, .maskSecondaryFn]))
        XCTAssertFalse(flags.contains(.maskCommand))
        let media = KeyPress.mediaKeyEvents(for: 7)
        XCTAssertEqual(media.map(\.data1), [7 << 16 | 0xA00, 7 << 16 | 0xB00])
        XCTAssertEqual(media.map(\.subtype.rawValue), [8, 8])
    }

    // MARK: - Commands and scripts

    func testCommandsGetFilesAsArgumentsNotAsText() throws {
        let odd = URL(fileURLWithPath: "/tmp/a b; $(x).txt")
        run(.shell("cat \"$1\""), .init(files: [odd]))
        run(.appleScript("beep"), .init(files: [odd]))
        run(.shortcut(name: "-My Shortcut"), .init(files: [odd]))
        XCTAssertEqual(launched, [
            ProcessRequest(path: "/bin/zsh", arguments: ["-lc", "cat \"$1\"", "zsh", odd.path]),
            ProcessRequest(path: "/usr/bin/osascript", arguments: ["-e", "beep", odd.path]),
            ProcessRequest(path: "/usr/bin/shortcuts", arguments: ["run", "--input-path", odd.path, "--", "-My Shortcut"]),
        ])
    }

    func testAFailedCommandSaysWhy() {
        exit = ProcessOutput(status: 2, errors: "first\nzsh: no such thing\n")
        let error = run(.shell("x"))
        XCTAssertTrue(error?.message.contains("no such thing") ?? false)
        XCTAssertEqual(error?.detail, exit.errors)
        exit = ProcessOutput(status: 7)
        XCTAssertTrue(run(.shell("x"))?.message.contains("7") ?? false)
    }

    func testScriptErrorsInPlainWords() {
        let message = { (text: String) in ActionRunner.scriptError(ProcessOutput(status: 1, errors: text)).message }
        XCTAssertTrue(message("0:33: execution error: Finder got an error: No disk. (-37)\n").hasSuffix("Finder got an error: No disk."))
        XCTAssertTrue(message("6:17: execution error: Not authorized. (-1743)").contains("Rondelle"))
        XCTAssertEqual(ActionRunner.scriptError(ProcessOutput(status: 1, errors: "0:1: execution error: User canceled. (-128)")), .cancelled)
    }

    func testTheTimeLimitStopsACommand() {
        var stopped = 0
        let runner = runner(launch: { _, _ in { stopped += 1 } })
        runner.scriptTimeLimit = 5
        XCTAssertNotNil(run(.shell("sleep 100"), with: runner))
        XCTAssertEqual(stopped, 1)
    }

    func testShortcutNames() {
        var names: [String]?
        ActionRunner.shortcutNames(launch: { request, done in
            XCTAssertEqual(request.arguments, ["list"])
            done(ProcessOutput(status: 0, output: Data("One\nTwo words\n".utf8)))
            return {}
        }) { names = try? $0.get() }
        XCTAssertEqual(names, ["One", "Two words"])
    }

    // Harmless programs, to see that running them really works.

    private func output(_ script: String, stopAfter seconds: TimeInterval? = nil) -> ProcessOutput? {
        let done = expectation(description: "exit")
        var result: ProcessOutput?
        let stop = ProcessRunner.start(ProcessRequest(path: "/bin/sh", arguments: ["-c", script], keepsOutput: true)) {
            result = $0
            done.fulfill()
        }
        if let seconds { DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: stop) }
        wait(for: [done], timeout: 10)
        return result
    }

    func testAProgramThatPrintsALotDoesNotGetStuck() {
        let result = output("head -c 3000000 /dev/zero; head -c 300000 /dev/zero >&2; echo end >&2; exit 3")
        XCTAssertEqual(result?.status, 3)
        XCTAssertEqual(result?.output.count, 3_000_000)
        XCTAssertTrue(result?.errors.hasSuffix("end\n") ?? false)
    }

    func testStoppingAProgramStopsWhatItStarted() {
        let started = Date()
        XCTAssertNotEqual(output("sleep 30; echo late", stopAfter: 0.3)?.status, 0)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testSomethingLeftInTheBackgroundDoesNotHoldUpTheCommand() {
        let started = Date()
        XCTAssertEqual(output("sleep 4 & echo ok")?.text, "ok\n")
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    }

    func testAMissingProgramIsAnError() {
        let done = expectation(description: "exit")
        _ = ProcessRunner.start(ProcessRequest(path: "/no/such/program", arguments: [])) {
            XCTAssertNotEqual($0.status, 0)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
    }

    // MARK: - Claude

    func testClaudesAnswerIsPastedAsItIs() {
        answer = .success("{date} stays")
        XCTAssertNil(run(.ai(prompt: "Fix"), .init(text: "txet")))
        XCTAssertEqual(pasted, "{date} stays")
        XCTAssertEqual(log, ["ask Fix: txet", "press ⌘V"])
    }

    func testTheSelectedTextIsUsed() {
        pasteboard.clearContents()
        pasteboard.setString("mine", forType: .string)
        selected = "from the app"
        XCTAssertNil(run(.ai(prompt: "Fix")))
        XCTAssertEqual(log, ["ask Fix: from the app", "press ⌘V"])

        (selected, copied, log) = (nil, "copied", [])
        XCTAssertNil(run(.website(address: "https://example.com/?q={query}")))
        XCTAssertEqual(log, ["press ⌘C", "open https://example.com/?q=copied"])
        XCTAssertEqual(pasteboard.string(forType: .string), "mine", "the user's clipboard comes back")

        log = []
        XCTAssertNil(run(.website(address: "https://example.com")))
        XCTAssertEqual(log, ["open https://example.com"], "nothing is copied when it isn't needed")
    }

    func testNothingSelectedAsksNobody() {
        pasteboard.clearContents()
        pasteboard.setString("mine", forType: .string)
        XCTAssertNotNil(run(.ai(prompt: "Fix")))
        XCTAssertEqual(log, ["press ⌘C"])
        XCTAssertEqual(pasteboard.string(forType: .string), "mine")
        trusted = false
        log = []
        XCTAssertNotNil(run(.ai(prompt: "Fix")))
        XCTAssertEqual(log, [])
    }

    func testClaudesAnswerWaitsOnTheClipboardWhenTheUserMovedOn() {
        inFront = false
        XCTAssertNotNil(run(.ai(prompt: "Fix"), .init(text: "txet")))
        XCTAssertEqual(pasteboard.string(forType: .string), "answer")
        XCTAssertEqual(log, ["ask Fix: txet"])
    }

    // MARK: - macOS

    func testSystemActions() {
        for action in [SystemAction.volumeUp, .volumeDown, .mute, .brightnessUp, .brightnessDown, .playPause, .nextTrack, .previousTrack,
                       .lockScreen, .missionControl, .showDesktop] {
            XCTAssertNil(run(.system(action)), action.rawValue)
        }
        XCTAssertEqual(log, ["media 0", "media 1", "media 7", "media 2", "media 3", "media 16", "media 17", "media 18",
                             "lock", "dock com.apple.expose.awake", "dock com.apple.showdesktop.awake"])
        for action in [SystemAction.screenshotArea, .screenshotScreen, .screenshotTools, .sleepDisplay, .darkMode] { run(.system(action)) }
        XCTAssertEqual(launched.map(\.path), Array(repeating: "/usr/sbin/screencapture", count: 3) + ["/usr/bin/pmset", "/usr/bin/osascript"])
    }

    func testLeavingAScreenshotWithEscapeIsNotAnError() {
        exit = ProcessOutput(status: 1)
        XCTAssertEqual(run(.system(.screenshotArea)), .cancelled)
        exit = ProcessOutput(status: 1, errors: "could not create image")
        XCTAssertNotEqual(run(.system(.screenshotArea)), .cancelled)
    }

    func testQuittingAndEmptyingAskFirst() {
        confirms = false
        XCTAssertEqual(run(.system(.quitOthers)), .cancelled)
        XCTAssertEqual(run(.system(.emptyTrash)), .cancelled)
        XCTAssertEqual(log.filter { !$0.hasPrefix("confirm") }, [])
        XCTAssertEqual(launched, [])
        log = []
        confirms = true
        XCTAssertNil(run(.system(.quitOthers)))
        XCTAssertEqual(log.dropFirst(), ["quit Mail", "quit Notes"], "not the app in front")
        XCTAssertNil(run(.system(.emptyTrash)))
        XCTAssertEqual(launched.count, 1)
    }

    func testHidingOthersKeepsTheAppInFront() {
        XCTAssertNil(run(.system(.hideOthers)))
        XCTAssertEqual(log, ["hide Mail", "hide Notes"])
    }

    // MARK: - Steps

    func testStepsRunInOrderAndStopAtTheFirstFailure() {
        let runner = runner()
        runner.showShelf = { [unowned self] in log.append("shelf") }
        XCTAssertNil(run(.steps([.system(.mute), .wait(seconds: 1), .steps([.shelf]), .website(address: "example.com")]), with: runner))
        XCTAssertEqual(log, ["media 7", "shelf", "open https://example.com"])
        log = []
        XCTAssertNotNil(run(.steps([.shelf, .website(address: "file:///x"), .shelf]), with: runner))
        XCTAssertEqual(log, ["shelf"])
    }

    func testStepsInsideStepsHaveALimit() {
        func nested(_ depth: Int) -> SlotAction { (1..<depth).reduce(.steps([.system(.mute)])) { inner, _ in .steps([inner]) } }
        XCTAssertNil(run(nested(ActionRunner.maxDepth)))
        XCTAssertNotNil(run(nested(ActionRunner.maxDepth + 1)))
        XCTAssertEqual(log, ["media 7"])
    }

    func testCancellingStopsTheStepAndTheRest() {
        var stopped = false
        let runner = runner(launch: { _, _ in { stopped = true } })
        var results: [Result<Void, Error>] = []
        let run = runner.run(.steps([.shell("sleep 100"), .system(.mute)]), context: .init()) { results.append($0) }
        run.cancel()
        run.cancel()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(stopped)
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(log, [])
    }

    func testOtherPartsOfRondelleAreAsked() {
        let runner = runner(), id = UUID()
        XCTAssertNotNil(run(.ring(id: id), with: runner), "nobody there yet")
        runner.openRing = { [unowned self] in log.append("ring \($0 == id)") }
        runner.snap = { [unowned self] in log.append("snap \($0)") }
        runner.restoreLayout = { [unowned self] in log.append("layout \($0 == id)") }
        runner.runFileCommand = { [unowned self] in log.append("files \($0) \($1.count)"); $2(.success(())) }
        runner.showEmoji = { [unowned self] in log.append("emoji") }
        runner.showSwitcher = { [unowned self] in log.append("switcher") }
        for action in [SlotAction.ring(id: id), .snap(.left), .layout(id: id), .files(command: "zip"), .emoji, .switcher] {
            XCTAssertNil(run(action, .init(files: [folder]), with: runner))
        }
        XCTAssertEqual(log, ["ring true", "snap left", "layout true", "files zip 1", "emoji", "switcher"])
    }
}
