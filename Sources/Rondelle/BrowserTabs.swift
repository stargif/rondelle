import AppKit
import Carbon.OpenScripting

/// A browser whose tabs can be listed and chosen through AppleScript.
enum Browser: String, CaseIterable {
    case safari = "com.apple.Safari"
    case chrome = "com.google.Chrome"
    case edge = "com.microsoft.edgemac"
    case brave = "com.brave.Browser"
    case arc = "company.thebrowser.Browser"
    case vivaldi = "com.vivaldi.Vivaldi"

    var bundleID: String { rawValue }
}

/// An open tab, and where it was when the tabs were listed.
struct BrowserTab: Equatable {
    let browser: Browser
    let pid: pid_t
    /// The browser's own name for the window.
    let window: String
    /// Counted from 1, the front window first.
    let windowPosition: Int
    /// Counted from 1, from the left.
    let position: Int
    let title: String
    let address: String
    /// The one its window is showing.
    let isCurrent: Bool
}

/// Lists the tabs open in the browsers that are running, and goes to one.
///
/// macOS asks the user's permission the first time for each browser, so nothing here runs unless `isEnabled` says that
/// the user wants tabs. Private windows are left out where the browser tells them apart; Safari doesn't.
///
/// Scripts run in a process of their own. AppleScript isn't safe off the main thread inside an app, and this way one
/// that hangs can simply be ended. Main queue only, except for the closures that say otherwise.
enum BrowserTabs {
    enum ScriptError: Error, Equatable {
        /// The user doesn't allow Rondelle to control this browser.
        case refused
        case timedOut
        case failed(String)
    }

    static var isEnabled: () -> Bool = { false }

    // Replaceable so the tests never touch a real browser.
    static var runningPID: (Browser) -> pid_t? = { browser in
        NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleID).first { !$0.isTerminated }?.processIdentifier
    }
    /// Asks macOS, and through it the user, whether the browser may be controlled. Called in the background, where it
    /// waits for the answer.
    static var askPermission: (Browser) -> Result<Void, ScriptError> = BrowserTabs.askSystem
    /// Runs a script and returns the result written as AppleScript would write it. Called in the background.
    static var run: (_ script: String, _ limit: TimeInterval) -> Result<String, ScriptError> = BrowserTabs.runInOwnProcess

    /// Browsers the user said no to. Not asked again until the next launch.
    private(set) static var refused: Set<Browser> = []
    /// One that takes longer has more pressing matters than telling its tabs.
    static let limit: TimeInterval = 3

    static func forgetRefusals() { refused = [] }

    /// Reports the tabs of each running browser, one browser at a time, on the main queue.
    @discardableResult
    static func load(report: @escaping ([BrowserTab]) -> Void) -> AppWindows.Lookup {
        let lookup = AppWindows.Lookup()
        guard isEnabled() else { return lookup }
        for browser in Browser.allCases where !refused.contains(browser) {
            guard let pid = runningPID(browser) else { continue }
            perform(listScript(for: browser), in: browser, lookup: lookup) { result in
                guard !lookup.isCancelled, case .success(let text) = result else { return }
                report(tabs(in: text, browser: browser, pid: pid))
            }
        }
        return lookup
    }

    /// Shows the tab and brings its window forward. Reports on the main queue whether that worked.
    static func open(_ tab: BrowserTab, report: @escaping (Bool) -> Void = { _ in }) {
        guard isEnabled(), !refused.contains(tab.browser), runningPID(tab.browser) != nil else { return report(false) }
        perform(openScript(for: tab), in: tab.browser, lookup: AppWindows.Lookup()) { result in
            report((try? result.get()).flatMap(ScriptValue.parse) == .word("true"))
        }
    }

    private static func perform(_ script: String, in browser: Browser, lookup: AppWindows.Lookup, report: @escaping (Result<String, ScriptError>) -> Void) {
        let askPermission = askPermission, run = run
        // Not one after the other: a browser that hangs shouldn't hold up the rest.
        DispatchQueue.global(qos: .userInitiated).async {
            guard !lookup.isCancelled else { return }
            let result = askPermission(browser).flatMap { run(script, limit) }
            DispatchQueue.main.async {
                if case .failure(let error) = result {
                    debugLog("tabs: \(browser), \(error)")
                    if error == .refused { refused.insert(browser) }
                }
                report(result)
            }
        }
    }

    // MARK: - Scripts

    /// Text as it is written in a script. Without this, a page could end the text early with a quote in its address
    /// and have the rest run as a script.
    static func quoted(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": result += "\\\\"
            case "\"": result += "\\\""
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result + "\""
    }

    /// Yields a list for each window: its name, the number of the tab showing, all titles, all addresses.
    static func listScript(for browser: Browser) -> String {
        let current: String, title: String
        switch browser {
        case .safari: (current, title) = ("index of current tab", "name")
        case .arc: (current, title) = ("0", "title")
        default: (current, title) = ("active tab index", "title")
        }
        // Each in a `try`, as not every browser knows every word.
        var isPrivate = ""
        if browser != .safari { isPrivate += "\n            try\n                if (mode of w) is not \"normal\" then set isPrivate to true\n            end try" }
        if browser == .arc { isPrivate += "\n            try\n                if (incognito of w) is true then set isPrivate to true\n            end try" }
        return inBrowser(browser, """
            set found to {}
            repeat with w in windows
                set isPrivate to false\(isPrivate)
                if not isPrivate then
                    try
                        set end of found to {(id of w) as text, \(browser == .arc ? current : current + " of w"), \(title) of tabs of w, URL of tabs of w}
                    end try
                end if
            end repeat
            return found
        """, otherwise: "{}")
    }

    /// Yields true when it found the window. Tabs may have moved since they were listed, so the address decides.
    static func openScript(for tab: BrowserTab) -> String {
        let choose: String, restore: String
        switch tab.browser {
        case .safari: (choose, restore) = ("set current tab of w to tab wanted of w", "set miniaturized of w to false")
        case .arc: (choose, restore) = ("tell tab wanted of w to select", "set minimized of w to false")
        default: (choose, restore) = ("set active tab index of w to wanted", "set minimized of w to false")
        }
        return inBrowser(tab.browser, """
            repeat with w in windows
                if ((id of w) as text) is \(quoted(tab.window)) then
                    set wanted to \(tab.position)
                    set addresses to URL of tabs of w
                    set isThere to false
                    if (count of addresses) ≥ wanted then set isThere to (item wanted of addresses) is \(quoted(tab.address))
                    if not isThere then
                        repeat with i from 1 to count of addresses
                            if (item i of addresses) is \(quoted(tab.address)) then
                                set wanted to i
                                exit repeat
                            end if
                        end repeat
                    end if
                    if (count of addresses) < wanted then return false
                    \(choose)
                    try
                        \(restore)
                    end try
                    try
                        set index of w to 1
                    end try
                    activate
                    return true
                end if
            end repeat
            return false
        """, otherwise: "false")
    }

    /// Only if it is running: talking to an app would otherwise start it.
    private static func inBrowser(_ browser: Browser, _ body: String, otherwise: String) -> String {
        """
        if application id \(quoted(browser.bundleID)) is running then
            with timeout of \(Int(limit)) seconds
                tell application id \(quoted(browser.bundleID))
                \(body)
                end tell
            end timeout
        end if
        return \(otherwise)
        """
    }

    /// Reads what `listScript` yields.
    static func tabs(in text: String, browser: Browser, pid: pid_t) -> [BrowserTab] {
        guard case .list(let windows)? = ScriptValue.parse(text) else { return [] }
        return windows.enumerated().flatMap { offset, window -> [BrowserTab] in
            guard case .list(let parts) = window, parts.count == 4, case .text(let id) = parts[0],
                  case .list(let titles) = parts[2], case .list(let addresses) = parts[3], titles.count == addresses.count
            else { return [] }
            return zip(titles, addresses).enumerated().map { i, tab in
                BrowserTab(browser: browser, pid: pid, window: id, windowPosition: offset + 1, position: i + 1,
                           title: tab.0.text, address: tab.1.text, isCurrent: parts[1] == .word(String(i + 1)))
            }
        }
    }

    // MARK: - Asking and running

    private static func askSystem(_ browser: Browser) -> Result<Void, ScriptError> {
        let target = NSAppleEventDescriptor(bundleIdentifier: browser.bundleID)
        guard let address = target.aeDesc else { return .failure(.failed("no address")) }
        let status = AEDeterminePermissionToAutomateTarget(address, typeWildCard, typeWildCard, true)
        switch Int(status) {
        case Int(noErr): return .success(())
        case errAEEventNotPermitted: return .failure(.refused)
        default: return .failure(.failed("permission: \(status)"))
        }
    }

    private static func runInOwnProcess(_ script: String, limit: TimeInterval) -> Result<String, ScriptError> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        // Results as AppleScript writes them, so that no title can be mistaken for the end of one. The script goes in
        // through a pipe, since other programs can see the arguments.
        process.arguments = ["-s", "s", "-"]
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        // If the process is gone by then, writing should fail and not end Rondelle.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        let lock = NSLock()
        var timedOut = false
        let stop = DispatchWorkItem {
            lock.lock(); timedOut = true; lock.unlock()
            process.terminate()
        }
        do {
            try process.run()
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + limit, execute: stop)
            try input.fileHandleForWriting.write(contentsOf: Data(script.utf8))
            try input.fileHandleForWriting.close()
        } catch {
            stop.cancel()
            if process.isRunning { process.terminate() }
            return .failure(.failed(error.localizedDescription))
        }
        let result = output.fileHandleForReading.readDataToEndOfFile()
        let complaint = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        stop.cancel()
        lock.lock(); defer { lock.unlock() }
        if timedOut { return .failure(.timedOut) }
        guard process.terminationStatus == 0 else { return .failure(error(in: complaint)) }
        return .success(String(decoding: result, as: UTF8.self))
    }

    /// What osascript complains about ends in the error's number, whatever the language.
    static func error(in complaint: String) -> ScriptError {
        let complaint = complaint.trimmingCharacters(in: .whitespacesAndNewlines)
        if complaint.hasSuffix("(\(errAEEventNotPermitted))") { return .refused }
        if complaint.hasSuffix("(\(errAETimeout))") { return .timedOut }
        return .failed(complaint)
    }
}

/// A value the way AppleScript writes it: `{{"a \"title\"", 3, missing value}, {}}`.
enum ScriptValue: Equatable {
    case text(String)
    case list([ScriptValue])
    /// Anything without quotes: numbers, true, missing value.
    case word(String)

    /// Empty for whatever isn't text, such as the address of an empty tab.
    var text: String {
        if case .text(let text) = self { return text }
        return ""
    }

    /// nil when it doesn't follow the rules to the end.
    static func parse(_ source: String) -> ScriptValue? {
        var rest = Substring(source)
        guard let value = value(&rest) else { return nil }
        skipSpace(&rest)
        return rest.isEmpty ? value : nil
    }

    private static func skipSpace(_ rest: inout Substring) { rest = rest.drop { $0.isWhitespace } }

    private static func value(_ rest: inout Substring) -> ScriptValue? {
        skipSpace(&rest)
        switch rest.first {
        case "\"": return quotedText(&rest)
        case "{": return list(&rest)
        default:
            let word = rest.prefix { !",{}\"".contains($0) }
            rest = rest.dropFirst(word.count)
            let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : .word(trimmed)
        }
    }

    private static func list(_ rest: inout Substring) -> ScriptValue? {
        rest = rest.dropFirst()
        var items: [ScriptValue] = []
        skipSpace(&rest)
        if rest.first == "}" {
            rest = rest.dropFirst()
            return .list([])
        }
        while let item = value(&rest) {
            items.append(item)
            skipSpace(&rest)
            let next = rest.first
            rest = rest.dropFirst()
            if next == "}" { return .list(items) }
            guard next == "," else { return nil }
        }
        return nil
    }

    /// By code point: a quote followed by a combining mark is one `Character`, but still the end of the text.
    private static func quotedText(_ rest: inout Substring) -> ScriptValue? {
        var scalars = rest.unicodeScalars.dropFirst()
        var text = String.UnicodeScalarView()
        while let scalar = scalars.popFirst() {
            switch scalar {
            case "\"":
                rest = Substring(scalars)
                return .text(String(text))
            case "\\":
                guard let escaped = scalars.popFirst() else { return nil }
                switch escaped {
                case "n": text.append("\n")
                case "r": text.append("\r")
                case "t": text.append("\t")
                default: text.append(escaped)
                }
            default: text.append(scalar)
            }
        }
        return nil
    }
}
