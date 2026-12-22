import AppKit
import Carbon.HIToolbox
import IOKit.hidsystem

/// Why an action didn't work, as one plain sentence for the user.
struct ActionError: LocalizedError, Equatable {
    let message: String
    /// Everything a command had to say about it, for those who want to know more.
    var detail = ""

    var errorDescription: String? { message }

    /// The user stopped it, so there is nothing to tell them.
    static let cancelled = ActionError(message: Loc.t("Stopped.", "已停止。"))
}

/// An action on its way. Only needed to stop it.
final class ActionRun {
    private let lock = NSLock()
    private var cancelled = false
    /// Stops the step in progress. Only used on the main thread.
    fileprivate var stop: (() -> Void)?
    fileprivate var finish: ((Result<Void, Error>) -> Void)?

    fileprivate init() {}

    /// Also read while copying files, away from the main thread.
    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        lock.withLock { cancelled = true }
        stop?()
        stop = nil
        finish?(.failure(ActionError.cancelled))
    }
}

/// Does what the places in a ring say. To be used on the main thread, which is also where it reports back.
final class ActionRunner {
    static let shared = ActionRunner()

    /// What the action has to work with.
    struct Context {
        /// Files dropped on the slot.
        var files: [URL] = []
        /// Text that is selected or was dropped.
        var text: String?
        /// The app that was in front when the ring opened. nil: whichever is in front now.
        var targetApp: NSRunningApplication?
    }

    // Done by other parts of Rondelle.
    var openRing: ((UUID) -> Void)?
    var snap: ((SnapPosition) -> Void)?
    var restoreLayout: ((UUID) -> Void)?
    /// Reports when the files are done, so that the next step finds them.
    var runFileCommand: ((String, [URL], @escaping (Result<Void, Error>) -> Void) -> Void)?
    var showShelf: (() -> Void)?
    var showSwitcher: (() -> Void)?
    var showEmoji: (() -> Void)?
    var showMedia: (() -> Void)?

    /// How long a shell command or script may take, in seconds. nil: as long as it likes.
    var scriptTimeLimit: TimeInterval?

    static let maxDepth = 5
    static let maxWait: TimeInterval = 3600

    typealias Done = (Result<Void, Error>) -> Void

    private let services: Services
    private var runs: [ActionRun] = []
    /// Two texts pasted at once would each restore the other's as "what was on the clipboard before".
    private var isPasting = false

    init(services: Services = .live) {
        self.services = services
    }

    /// The completion is called once, on the main thread.
    @discardableResult
    func run(_ action: SlotAction, context: Context, completion: ((Result<Void, Error>) -> Void)? = nil) -> ActionRun {
        start(completion) { run, done in self.perform(action, context, run, depth: 0, done: done) }
    }

    /// Pastes text as it is, such as an emoji the user picked. Placeholders are left alone.
    @discardableResult
    func insert(_ text: String, into app: NSRunningApplication? = nil, completion: ((Result<Void, Error>) -> Void)? = nil) -> ActionRun {
        start(completion) { run, done in self.paste(FilledText(text: text), into: app, run, done: done) }
    }

    /// Stops everything still running.
    func cancelAll() { runs.forEach { $0.cancel() } }

    private func start(_ completion: Done?, _ work: @escaping (ActionRun, @escaping Done) -> Void) -> ActionRun {
        let run = ActionRun()
        runs.append(run)
        run.finish = { [weak self, weak run] result in
            run?.finish = nil
            run?.stop = nil
            self?.runs.removeAll { $0 === run }
            completion?(result)
        }
        // Whatever still reports back after the run was cancelled finds `finish` gone.
        work(run) { result in Self.onMain { run.finish?(result) } }
        return run
    }

    private static func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    // MARK: - The actions

    private func perform(_ action: SlotAction, _ context: Context, _ run: ActionRun, depth: Int, done: @escaping Done) {
        switch action {
        case .app(let path): openApp(path, files: context.files, done: done)
        case .file(let path): openFile(path, files: context.files, run, done: done)
        case .website(let address):
            func open(_ query: String?) {
                do {
                    let url = try Self.webAddress(address, query: query, opensScheme: services.opensScheme)
                    services.open([url], nil) { Self.report($0, Loc.t("The address couldn't be opened.", "无法打开这个地址。"), to: done) }
                } catch {
                    done(.failure(error))
                }
            }
            guard address.contains("{query}") else { return open(nil) }
            if Self.lacksText(context) { return done(.failure(Self.needsText())) }
            withText(context, run, then: open)
        case .text(let template):
            paste(FilledText(template: template, date: services.now(), clipboard: { self.services.pasteboard.string(forType: .string) ?? "" }),
                  into: context.targetApp, run, done: done)
        case .keys(let combo): press(combo, run, done: done)
        case .shell(let command):
            // The word after the command is what the shell calls itself in messages; $1 is the first file.
            launch("/bin/zsh", ["-lc", command, "zsh"] + context.files.map(\.path), run, done: done) { output in
                Self.commandError(output)
            }
        case .appleScript(let source): runScript(source, arguments: context.files.map(\.path), run, done: done)
        case .shortcut(let name):
            // The name comes last, after "--", because it may start with a dash.
            launch("/usr/bin/shortcuts", ["run"] + context.files.flatMap { ["--input-path", $0.path] } + ["--", name], run, done: done) { output in
                Self.shortcutError(output, name: name)
            }
        case .system(let system): perform(system, context, run, done: done)
        case .snap(let position): hand(snap.map { snap in { snap(position) } }, done)
        case .layout(let id): hand(restoreLayout.map { restore in { restore(id) } }, done)
        case .ring(let id): hand(openRing.map { open in { open(id) } }, done)
        case .files(let command):
            guard let runFileCommand else { return hand(nil, done) }
            runFileCommand(command, context.files) { result in Self.onMain { done(result) } }
        case .ai(let prompt): askClaude(prompt, context, run, done: done)
        case .emoji: hand(showEmoji, done)
        case .shelf: hand(showShelf, done)
        case .switcher: hand(showSwitcher, done)
        case .media: hand(showMedia, done)
        case .wait(let seconds):
            guard seconds.isFinite, seconds > 0 else { return done(.success(())) }
            services.after(min(seconds, Self.maxWait)) { done(.success(())) }
        case .steps(let steps):
            guard depth < Self.maxDepth else {
                return done(.failure(ActionError(message: Loc.t("There are too many steps inside other steps.", "步骤里嵌套的步骤太多了。"))))
            }
            perform(steps[...], context, run, depth: depth + 1, done: done)
        }
    }

    /// One after the other; the first one that fails ends it.
    private func perform(_ steps: ArraySlice<SlotAction>, _ context: Context, _ run: ActionRun, depth: Int, done: @escaping Done) {
        guard let first = steps.first else { return done(.success(())) }
        perform(first, context, run, depth: depth) { result in
            Self.onMain {
                guard !run.isCancelled else { return }
                run.stop = nil
                guard case .success = result else { return done(result) }
                self.perform(steps.dropFirst(), context, run, depth: depth, done: done)
            }
        }
    }

    private func hand(_ handler: (() -> Void)?, _ done: Done) {
        guard let handler else {
            return done(.failure(ActionError(message: Loc.t("This isn't available right now.", "这个功能暂时不可用。"))))
        }
        handler()
        done(.success(()))
    }

    private static func report(_ error: Error?, _ message: String, to done: @escaping Done) {
        onMain { done(error.map { .failure(ActionError(message: message, detail: $0.localizedDescription)) } ?? .success(())) }
    }

    /// Tries again and again until the condition holds or the time is up.
    private func wait(upTo seconds: TimeInterval, _ run: ActionRun, until condition: @escaping () -> Bool, then: @escaping (Bool) -> Void) {
        let pause = 0.02
        func check(_ triesLeft: Int) {
            guard !run.isCancelled else { return }
            if condition() { return then(true) }
            guard triesLeft > 0 else { return then(false) }
            services.after(pause) { check(triesLeft - 1) }
        }
        check(Int(seconds / pause))
    }

    // MARK: - Apps, files and websites

    private func openApp(_ path: String, files: [URL], done: @escaping Done) {
        let app = Self.url(path)
        guard FileManager.default.fileExists(atPath: app.path) else { return done(.failure(Self.missing(app))) }
        let message = Loc.t("\(AppProvider.displayName(for: app)) couldn't be opened.", "无法打开“\(AppProvider.displayName(for: app))”。")
        if files.isEmpty {
            services.openApp(app, []) { Self.report($0, message, to: done) }
        } else {
            services.open(files, app) { Self.report($0, message, to: done) }
        }
    }

    private func openFile(_ path: String, files: [URL], _ run: ActionRun, done: @escaping Done) {
        let url = Self.url(path)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return done(.failure(Self.missing(url))) }
        let isApp = url.pathExtension == "app"
        if isApp { return openApp(path, files: files, done: done) }
        // Documents such as Pages files can be folders too, but not ones to put things into.
        guard !files.isEmpty, isDirectory.boolValue, !NSWorkspace.shared.isFilePackage(atPath: url.path) else {
            let message = Loc.t("“\(url.lastPathComponent)” couldn't be opened.", "无法打开“\(url.lastPathComponent)”。")
            return services.open([url], nil) { Self.report($0, message, to: done) }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try Self.copy(files, into: url) { run.isCancelled } }
            DispatchQueue.main.async { done(result) }
        }
    }

    private static func url(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    private static func missing(_ url: URL) -> ActionError {
        ActionError(message: Loc.t("“\(url.lastPathComponent)” is no longer where it was.", "“\(url.lastPathComponent)”已经不在原来的位置了。"))
    }

    /// Copies files into a folder. What is already there is never replaced: a copy whose name is taken gets a number.
    static func copy(_ files: [URL], into folder: URL, isCancelled: () -> Bool = { false }) throws {
        let folderPath = folder.resolvingSymlinksInPath().path
        for file in files {
            guard !isCancelled() else { throw ActionError.cancelled }
            let source = file.resolvingSymlinksInPath().path
            guard folderPath != source, !folderPath.hasPrefix(source + "/") else {
                throw ActionError(message: Loc.t("A folder can't be copied into itself.", "文件夹不能拷贝到它自己里面。"))
            }
            let name = file.deletingPathExtension().lastPathComponent, ext = file.pathExtension
            var number = 1
            while true {
                let candidate = (number == 1 ? name : "\(name) \(number)") + (ext.isEmpty ? "" : ".\(ext)")
                do {
                    // Fails when the name is taken, so there is no moment between looking and copying.
                    try FileManager.default.copyItem(at: file, to: folder.appendingPathComponent(candidate))
                    break
                } catch CocoaError.fileWriteFileExists where number < 10_000 {
                    number += 1
                } catch {
                    throw ActionError(message: Loc.t("“\(file.lastPathComponent)” couldn't be copied to “\(folder.lastPathComponent)”.",
                                                     "无法把“\(file.lastPathComponent)”拷贝到“\(folder.lastPathComponent)”。"),
                                      detail: error.localizedDescription)
                }
            }
        }
    }

    /// What kind of address the user wrote, and the address with that kind in front. The check of settings from someone
    /// else asks here too, so that it can't be told something different from what opens.
    static func splitAddress(_ address: String) -> (scheme: String, address: String) {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = text.range(of: "^[A-Za-z][A-Za-z0-9+.-]*:", options: .regularExpression) else { return ("https", "https://" + text) }
        let found = text[range].dropLast().lowercased()
        // In "example.com:8080/start" the part before the colon is a host.
        let isHost = (found.contains(".") || found == "localhost")
            && text[range.upperBound...].range(of: "^[0-9]{1,5}([/?#]|$)", options: .regularExpression) != nil
        return isHost ? ("https", "https://" + text) : (found, text)
    }

    /// Turns what the user wrote into an address to open. Without a scheme it is a website, over https.
    static func webAddress(_ address: String, query: String?, opensScheme: (String) -> Bool) throws -> URL {
        let bad = ActionError(message: Loc.t("“\(address)” isn't an address that can be opened.", "“\(address)”不是可以打开的地址。"))
        // Everything but plain letters and digits is encoded, so the text can't add parts of its own to the address.
        let encoded = (query ?? "").addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
        let (scheme, whole) = splitAddress(address)
        let text = whole.replacingOccurrences(of: "{query}", with: encoded)
        guard text != "https://", text.rangeOfCharacter(from: .controlCharacters) == nil else { throw bad }
        guard !["file", "javascript", "data", "vbscript"].contains(scheme) else {
            throw ActionError(message: Loc.t("Addresses that start with “\(scheme):” aren't opened, to keep you safe.",
                                             "出于安全考虑，不会打开以“\(scheme):”开头的地址。"))
        }
        // macOS 13 refuses addresses with characters such as Chinese ones that newer versions encode by themselves.
        guard let url = URL(string: text) ?? text.addingPercentEncoding(withAllowedCharacters: addressCharacters).flatMap(URL.init(string:)) else { throw bad }
        if ["http", "https"].contains(scheme) {
            guard let host = url.host, !host.isEmpty else { throw bad }
        } else if scheme != "mailto", !opensScheme(scheme) {
            throw ActionError(message: Loc.t("No app on this Mac opens “\(scheme):” addresses.", "这台 Mac 上没有能打开“\(scheme):”地址的应用。"))
        }
        return url
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    private static let addressCharacters = unreserved.union(CharacterSet(charactersIn: ":/?#[]@!$&'()*+,;=%"))

    // MARK: - Text and keys

    /// Text ready to be pasted, and how far back from its end the insertion point goes.
    struct FilledText: Equatable {
        var text: String
        var stepsBack = 0

        init(text: String) { self.text = text }

        /// Goes through the template once, so that a "{date}" inside the clipboard's text stays as it is.
        init(template: String, date: Date, clipboard: () -> String) {
            var result = "", rest = template[...], cursor: Int?
            func formatted(_ dateStyle: DateFormatter.Style, _ timeStyle: DateFormatter.Style) -> String {
                DateFormatter.localizedString(from: date, dateStyle: dateStyle, timeStyle: timeStyle)
            }
            while let next = rest.first {
                if rest.hasPrefix("{date}") {
                    result += formatted(.medium, .none)
                    rest = rest.dropFirst(6)
                } else if rest.hasPrefix("{time}") {
                    result += formatted(.none, .short)
                    rest = rest.dropFirst(6)
                } else if rest.hasPrefix("{clipboard}") {
                    result += clipboard()
                    rest = rest.dropFirst(11)
                } else if rest.hasPrefix("{cursor}") {
                    cursor = cursor ?? result.count
                    rest = rest.dropFirst(8)
                } else {
                    result.append(next)
                    rest = rest.dropFirst()
                }
            }
            text = result
            stepsBack = cursor.map { result.count - $0 } ?? 0
        }
    }

    /// Clipboard managers leave items with this type out of their history.
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    /// How long an app gets to read the clipboard after ⌘V, before the user's own contents come back.
    private static let pasteTime: TimeInterval = 0.5

    /// Pasting works in every app and with every language, unlike typing the characters one by one.
    private func paste(_ filled: FilledText, into app: NSRunningApplication?, _ run: ActionRun, done: @escaping Done) {
        guard !filled.text.isEmpty else { return done(.success(())) }
        func leaveOnClipboard(_ message: String) {
            services.pasteboard.clearContents()
            services.pasteboard.setString(filled.text, forType: .string)
            done(.failure(ActionError(message: message)))
        }
        guard services.isTrusted() else {
            return leaveOnClipboard(Loc.t("To paste for you, Rondelle needs the Accessibility permission. The text is on the clipboard: press ⌘V.",
                                          "需要“辅助功能”权限才能替你粘贴。文字已放到剪贴板，按 ⌘V 即可粘贴。"))
        }
        let target = app ?? services.frontApp()
        wait(upTo: 3, run, until: { self.services.canPressKeys() && !self.isPasting }) { isClear in
            guard isClear else {
                return leaveOnClipboard(Loc.t("The text couldn't be pasted while keys were held down. It is on the clipboard: press ⌘V.",
                                              "有按键一直按着，没能粘贴。文字已放到剪贴板，按 ⌘V 即可粘贴。"))
            }
            if let target, !self.services.isInFront(target) { self.services.activate(target) }
            self.wait(upTo: 1.5, run, until: { target.map(self.services.isInFront) ?? true }) { isInFront in
                guard isInFront else {
                    return leaveOnClipboard(Loc.t("The app to paste into didn't come to the front. The text is on the clipboard: press ⌘V.",
                                                  "要粘贴的应用没有切到最前面。文字已放到剪贴板，按 ⌘V 即可粘贴。"))
                }
                self.pasteNow(filled, target: target, run, done: done)
            }
        }
    }

    /// Files were dropped on something that is about text. Whatever happens to be selected elsewhere isn't what was meant.
    private static func lacksText(_ context: Context) -> Bool { context.text == nil && !context.files.isEmpty }

    private static func needsText() -> ActionError {
        ActionError(message: Loc.t("This works on text, not on files. Drag in some text, or select it first.", "这个动作只处理文字，不处理文件。请拖入文字，或先选中文字。"))
    }

    /// The text the action is about: what was dropped on it, or else what is selected in the app underneath.
    private func withText(_ context: Context, _ run: ActionRun, then: @escaping (String?) -> Void) {
        if let text = context.text { return then(text) }
        guard services.isTrusted() else { return then(nil) }
        let target = context.targetApp ?? services.frontApp()
        if let text = services.selectedText(target), !text.isEmpty { return then(text) }
        // Many apps don't tell; they do copy.
        wait(upTo: 3, run, until: { self.services.canPressKeys() && !self.isPasting && target.map(self.services.isInFront) ?? true }) { isClear in
            guard isClear else { return then(nil) }
            let pasteboard = self.services.pasteboard
            let before = Self.contents(of: pasteboard), change = pasteboard.changeCount
            self.isPasting = true
            self.services.press(.copy)
            // Seen through even when cancelled, so that the user's clipboard comes back in any case.
            self.wait(upTo: 0.5, ActionRun(), until: { pasteboard.changeCount != change && pasteboard.types?.isEmpty == false }) { hasCopied in
                self.isPasting = false
                var text: String?
                if hasCopied {
                    text = pasteboard.string(forType: .string)
                    Self.restore(before, to: pasteboard)
                }
                guard !run.isCancelled else { return }
                then(text?.isEmpty == false ? text : nil)
            }
        }
    }

    private func pasteNow(_ filled: FilledText, target: NSRunningApplication?, _ run: ActionRun, done: @escaping Done) {
        let pasteboard = services.pasteboard
        let before = Self.contents(of: pasteboard)
        let item = NSPasteboardItem()
        item.setString(filled.text, forType: .string)
        item.setData(Data(), forType: Self.transientType)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        let change = pasteboard.changeCount
        isPasting = true
        services.press(.paste)
        // Not stopped by cancelling: the user's clipboard comes back in any case.
        services.after(Self.pasteTime) {
            self.isPasting = false
            // Something copied in the meantime is newer than what was there before.
            if pasteboard.changeCount == change { Self.restore(before, to: pasteboard) }
            guard !run.isCancelled else { return }
            if filled.stepsBack > 0, target.map(self.services.isInFront) ?? true {
                for _ in 0..<filled.stepsBack { self.services.press(.leftArrow) }
            }
            done(.success(()))
        }
    }

    private static func contents(of pasteboard: NSPasteboard) -> [[(NSPasteboard.PasteboardType, Data)]] {
        (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
    }

    private static func restore(_ contents: [[(NSPasteboard.PasteboardType, Data)]], to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        pasteboard.writeObjects(contents.filter { !$0.isEmpty }.map { types in
            let item = NSPasteboardItem()
            for (type, data) in types { item.setData(data, forType: type) }
            return item
        })
    }

    private static func needsAccessibility() -> ActionError {
        ActionError(message: Loc.t("To press keys for you, Rondelle needs the Accessibility permission in System Settings.",
                                   "需要在“系统设置”里打开“辅助功能”权限，才能替你按键。"))
    }

    private func press(_ combo: KeyCombo, _ run: ActionRun, done: @escaping Done) {
        guard services.isTrusted() else { return done(.failure(Self.needsAccessibility())) }
        // The ring holds the keyboard until it is gone, and a ⌥ still held from opening it would change the shortcut.
        wait(upTo: 3, run, until: services.canPressKeys) { isClear in
            guard isClear else {
                return done(.failure(ActionError(message: Loc.t("\(combo.display) wasn't pressed, because other keys were held down.",
                                                                "有其他按键一直按着，没有按下 \(combo.display)。"))))
            }
            self.services.press(combo)
            done(.success(()))
        }
    }

    // MARK: - Commands and scripts

    private func launch(_ path: String, _ arguments: [String], _ run: ActionRun, done: @escaping Done,
                        error: @escaping (ProcessOutput) -> ActionError) {
        var isOver = false
        let stop = services.launch(ProcessRequest(path: path, arguments: arguments)) { output in
            Self.onMain {
                guard !isOver else { return }
                isOver = true
                done(output.status == 0 ? .success(()) : .failure(error(output)))
            }
        }
        guard !isOver else { return }
        run.stop = stop
        guard let limit = scriptTimeLimit else { return }
        services.after(limit) {
            guard !isOver else { return }
            isOver = true
            stop()
            done(.failure(ActionError(message: Loc.t("It took too long and was stopped.", "运行时间太长，已停止。"))))
        }
    }

    private func runScript(_ source: String, arguments: [String] = [], _ run: ActionRun, done: @escaping Done) {
        // In a process of its own: NSAppleScript only works on the main thread, which a slow script would block.
        launch("/usr/bin/osascript", ["-e", source] + arguments, run, done: done, error: Self.scriptError)
    }

    private static func lastLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).last { !$0.allSatisfy(\.isWhitespace) }.map(String.init) ?? ""
        return line.count > 200 ? line.prefix(200) + "…" : line
    }

    static func commandError(_ output: ProcessOutput) -> ActionError {
        let line = lastLine(output.errors)
        return ActionError(message: line.isEmpty
            ? Loc.t("The command failed with code \(output.status).", "命令运行失败，代码 \(output.status)。")
            : Loc.t("The command failed: \(line)", "命令运行失败：\(line)"), detail: output.errors)
    }

    static func shortcutError(_ output: ProcessOutput, name: String) -> ActionError {
        var line = lastLine(output.errors)
        if line.hasPrefix("Error: ") { line.removeFirst(7) }
        return ActionError(message: line.isEmpty
            ? Loc.t("The shortcut “\(name)” failed.", "快捷指令“\(name)”运行失败。")
            : Loc.t("The shortcut “\(name)” failed: \(line)", "快捷指令“\(name)”运行失败：\(line)"), detail: output.errors)
    }

    /// From what `osascript` writes, such as "0:33: execution error: Finder got an error: … (-1743)".
    static func scriptError(_ output: ProcessOutput) -> ActionError {
        var line = lastLine(output.errors)
        // The user pressed Cancel in a window the script opened.
        if line.hasSuffix("(-128)") { return .cancelled }
        if line.hasSuffix("(-1743)") {
            return ActionError(message: Loc.t("Allow Rondelle to control this app in System Settings → Privacy & Security → Automation.",
                                              "请在“系统设置 → 隐私与安全性 → 自动化”里允许 Rondelle 控制这个应用。"), detail: output.errors)
        }
        line = line.replacingOccurrences(of: "^-?[0-9]+:-?[0-9]+: ((execution|syntax) error: )?", with: "", options: .regularExpression)
        line = line.replacingOccurrences(of: " \\(-?[0-9]+\\)$", with: "", options: .regularExpression)
        return ActionError(message: line.isEmpty ? Loc.t("The script failed.", "脚本运行失败。") : Loc.t("The script failed: \(line)", "脚本运行失败：\(line)"),
                           detail: output.errors)
    }

    /// The names of the user's shortcuts, to choose from.
    static func shortcutNames(completion: @escaping (Result<[String], Error>) -> Void) {
        shortcutNames(launch: ProcessRunner.start, completion: completion)
    }

    static func shortcutNames(launch: Services.Launch, completion: @escaping (Result<[String], Error>) -> Void) {
        _ = launch(ProcessRequest(path: "/usr/bin/shortcuts", arguments: ["list"], keepsOutput: true)) { output in
            onMain {
                guard output.status == 0 else {
                    return completion(.failure(ActionError(message: Loc.t("The list of shortcuts couldn't be read.", "无法读取快捷指令列表。"), detail: output.errors)))
                }
                completion(.success(output.text.split(whereSeparator: \.isNewline).map(String.init)))
            }
        }
    }

    // MARK: - Claude

    private func askClaude(_ prompt: String, _ context: Context, _ run: ActionRun, done: @escaping Done) {
        if Self.lacksText(context) { return done(.failure(Self.needsText())) }
        withText(context, run) { text in
            guard let text else {
                return done(.failure(ActionError(message: Loc.t("Select some text first, then choose this again.", "请先选中一些文字，再选择这个动作。"))))
            }
            self.askClaude(prompt, about: text, context, run, done: done)
        }
    }

    private func askClaude(_ prompt: String, about text: String, _ context: Context, _ run: ActionRun, done: @escaping Done) {
        let target = context.targetApp ?? services.frontApp()
        run.stop = services.askClaude(prompt, text) { result in
            Self.onMain {
                guard !run.isCancelled else { return }
                run.stop = nil
                switch result {
                case .failure(let error): done(.failure(error))
                case .success(let answer):
                    // The answer takes a while. Whoever went on to something else shouldn't be pulled back, or find it
                    // pasted into the wrong place.
                    guard target.map(self.services.isInFront) ?? true else {
                        self.services.pasteboard.clearContents()
                        self.services.pasteboard.setString(answer, forType: .string)
                        return done(.failure(ActionError(message: Loc.t("Claude's answer is on the clipboard, because you switched to another app.",
                                                                        "你已切换到其他应用，Claude 的回答放在剪贴板里了。"))))
                    }
                    self.paste(FilledText(text: answer), into: target, run, done: done)
                }
            }
        }
    }

    // MARK: - macOS

    private func perform(_ system: SystemAction, _ context: Context, _ run: ActionRun, done: @escaping Done) {
        switch system {
        case .volumeUp: pressMediaKey(NX_KEYTYPE_SOUND_UP, done)
        case .volumeDown: pressMediaKey(NX_KEYTYPE_SOUND_DOWN, done)
        case .mute: pressMediaKey(NX_KEYTYPE_MUTE, done)
        case .brightnessUp: pressMediaKey(NX_KEYTYPE_BRIGHTNESS_UP, done)
        case .brightnessDown: pressMediaKey(NX_KEYTYPE_BRIGHTNESS_DOWN, done)
        case .playPause: pressMediaKey(NX_KEYTYPE_PLAY, done)
        case .nextTrack: pressMediaKey(NX_KEYTYPE_NEXT, done)
        case .previousTrack: pressMediaKey(NX_KEYTYPE_PREVIOUS, done)
        // -p saves where the user has their other screenshots.
        case .screenshotArea: takeScreenshot(["-i", "-p"], run, done)
        case .screenshotScreen: takeScreenshot(["-p"], run, done)
        case .screenshotTools: takeScreenshot(["-i", "-U", "-p"], run, done)
        case .lockScreen:
            if services.lockScreen() { return done(.success(())) }
            press(.lockScreen, run, done: done)
        case .sleepDisplay:
            launch("/usr/bin/pmset", ["displaysleepnow"], run, done: done, error: Self.commandError)
        case .darkMode:
            runScript("tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode", run, done: done)
        case .missionControl:
            if services.notifyDock("com.apple.expose.awake") { return done(.success(())) }
            openSystemApp(["Mission Control"], done)
        case .showDesktop:
            if services.notifyDock("com.apple.showdesktop.awake") { return done(.success(())) }
            openSystemApp(["Mission Control"], arguments: ["1"], done)
        // Launchpad became Apps in macOS 26.
        case .launchpad: openSystemApp(["Apps", "Launchpad"], done)
        case .emptyTrash:
            guard services.confirm(Confirmation(
                title: Loc.t("Empty the Trash?", "清倒废纸篓？"),
                detail: Loc.t("Everything in it is deleted for good. This can't be undone.", "里面的所有项目都会被永久删除，无法恢复。"),
                button: Loc.t("Empty Trash", "清倒废纸篓")
            )) else { return done(.failure(ActionError.cancelled)) }
            runScript("tell application \"Finder\" to empty trash", run, done: done)
        case .quitOthers:
            let others = otherApps(than: context.targetApp)
            guard !others.isEmpty else { return done(.success(())) }
            guard services.confirm(Confirmation(
                title: others.count == 1 ? Loc.t("Quit \(others[0].name)?", "退出“\(others[0].name)”？") : Loc.t("Quit \(others.count) apps?", "退出 \(others.count) 个应用？"),
                detail: Loc.t("Apps with unsaved changes ask you first: ", "有未存储内容的应用会先询问你：") + others.map(\.name).joined(separator: Loc.t(", ", "、")),
                button: Loc.t("Quit", "退出")
            )) else { return done(.failure(ActionError.cancelled)) }
            others.forEach { $0.quit() }
            done(.success(()))
        case .hideOthers:
            // Not NSWorkspace's own "hide others": to macOS that means all but Rondelle.
            otherApps(than: context.targetApp).forEach { $0.hide() }
            done(.success(()))
        }
    }

    private func otherApps(than app: NSRunningApplication?) -> [OtherApp] {
        let kept = (app ?? services.frontApp())?.processIdentifier
        return services.apps().filter { $0.pid != kept }
    }

    private func pressMediaKey(_ key: Int32, _ done: Done) {
        guard services.isTrusted() else { return done(.failure(Self.needsAccessibility())) }
        services.pressMediaKey(key)
        done(.success(()))
    }

    private func takeScreenshot(_ arguments: [String], _ run: ActionRun, _ done: @escaping Done) {
        // Not before the ring is gone, or it would be in the picture. Held keys don't matter here.
        wait(upTo: 1, run, until: services.isRingClosed) { _ in
            self.launch("/usr/sbin/screencapture", arguments, run, done: { result in
                // Pressing Escape also counts as a failure, one without a message.
                if case .failure(let error as ActionError) = result, error.detail.isEmpty { return done(.failure(ActionError.cancelled)) }
                done(result)
            }, error: { output in
                ActionError(message: Loc.t("The screenshot couldn't be taken. Check Screen Recording in System Settings → Privacy & Security.",
                                           "截图失败。请检查“系统设置 → 隐私与安全性 → 屏幕录制”。"), detail: output.errors)
            })
        }
    }

    private func openSystemApp(_ names: [String], arguments: [String] = [], _ done: @escaping Done) {
        let url = names.map { URL(fileURLWithPath: "/System/Applications/\($0).app") }.first { FileManager.default.fileExists(atPath: $0.path) }
        guard let url else { return hand(nil, done) }
        services.openApp(url, arguments) { Self.report($0, Loc.t("\(names[0]) couldn't be opened.", "无法打开“\(names[0])”。"), to: done) }
    }
}

// MARK: - What the outside world is asked to do

/// A question before something that can't be undone.
struct Confirmation: Equatable {
    let title: String
    let detail: String
    let button: String
}

/// A running app that can be asked to quit or hide.
struct OtherApp {
    let name: String
    let pid: pid_t
    let quit: () -> Void
    let hide: () -> Void
}

extension ActionRunner {
    /// Everything with an effect outside Rondelle, so that tests can put something harmless in its place.
    struct Services {
        typealias Launch = (ProcessRequest, @escaping (ProcessOutput) -> Void) -> () -> Void

        /// Whether the user gave the Accessibility permission, which pressing keys needs.
        var isTrusted: () -> Bool
        var isRingClosed: () -> Bool
        /// Whether keys would arrive as meant: the ring is gone and no modifier is held.
        var canPressKeys: () -> Bool
        var frontApp: () -> NSRunningApplication?
        var isInFront: (NSRunningApplication) -> Bool
        var activate: (NSRunningApplication) -> Void
        var press: (KeyCombo) -> Void
        /// What is selected in an app, if the app tells.
        var selectedText: (NSRunningApplication?) -> String?
        /// Volume, brightness and playback, by `NX_KEYTYPE_…`.
        var pressMediaKey: (Int32) -> Void
        /// Returns what stops the process. May report back on any thread.
        var launch: Launch
        /// Files or addresses, in the given app or the one macOS uses for them.
        var open: ([URL], URL?, @escaping (Error?) -> Void) -> Void
        var openApp: (URL, [String], @escaping (Error?) -> Void) -> Void
        var opensScheme: (String) -> Bool
        var confirm: (Confirmation) -> Bool
        /// Both return false when this version of macOS doesn't offer it.
        var lockScreen: () -> Bool
        var notifyDock: (String) -> Bool
        /// The apps with a Dock icon, without Finder and Rondelle.
        var apps: () -> [OtherApp]
        /// Instruction and text to Claude. Returns what stops the request.
        var askClaude: (String, String?, @escaping (Result<String, Error>) -> Void) -> () -> Void
        var now: () -> Date
        var after: (TimeInterval, @escaping () -> Void) -> Void
        var pasteboard: NSPasteboard
    }
}

extension ActionRunner.Services {
    static var live: Self {
        let isRingClosed = { !NSApplication.shared.windows.contains { $0 is RingPanel && $0.isVisible } }
        return Self(
            isTrusted: { AXIsProcessTrusted() },
            isRingClosed: isRingClosed,
            canPressKeys: { isRingClosed() && NSEvent.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) },
            frontApp: { NSWorkspace.shared.frontmostApplication },
            isInFront: { NSWorkspace.shared.frontmostApplication?.processIdentifier == $0.processIdentifier },
            activate: { app in
                if !app.activate(options: []), let url = app.bundleURL { openApp(url, []) { _ in } }
            },
            press: KeyPress.send,
            selectedText: { app in
                guard let app else { return nil }
                let element = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(element, 0.5)
                var focused: CFTypeRef?, text: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
                      let focused, CFGetTypeID(focused) == AXUIElementGetTypeID(),
                      AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXSelectedTextAttribute as CFString, &text) == .success
                else { return nil }
                return text as? String
            },
            pressMediaKey: KeyPress.sendMediaKey,
            launch: ProcessRunner.start,
            open: { urls, app, done in
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                if let app {
                    NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: configuration) { _, error in done(error) }
                } else if let url = urls.first {
                    NSWorkspace.shared.open(url, configuration: configuration) { _, error in done(error) }
                }
            },
            openApp: openApp,
            opensScheme: { scheme in URL(string: scheme + ":").flatMap(NSWorkspace.shared.urlForApplication(toOpen:)) != nil },
            confirm: { question in
                let alert = NSAlert()
                alert.messageText = question.title
                alert.informativeText = question.detail
                alert.alertStyle = .warning
                alert.addButton(withTitle: question.button).hasDestructiveAction = true
                alert.addButton(withTitle: Loc.t("Cancel", "取消"))
                NSApplication.shared.activate(ignoringOtherApps: true)
                return alert.runModal() == .alertFirstButtonReturn
            },
            lockScreen: {
                typealias Lock = @convention(c) () -> Int32
                guard let library = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
                      let symbol = dlsym(library, "SACLockScreenImmediate")
                else { return false }
                return unsafeBitCast(symbol, to: Lock.self)() == 0
            },
            notifyDock: { name in
                // The function behind the Dock's own gestures; -2 is RTLD_DEFAULT, meaning "in any loaded library".
                typealias Notify = @convention(c) (CFString, Int32) -> Int32
                guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CoreDockSendNotification") else { return false }
                return unsafeBitCast(symbol, to: Notify.self)(name as CFString, 0) == 0
            },
            apps: {
                NSWorkspace.shared.runningApplications
                    .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != "com.apple.finder" && $0.processIdentifier != getpid() }
                    .map { app in
                        OtherApp(name: app.localizedName ?? Loc.t("an app", "某个应用"), pid: app.processIdentifier,
                                 quit: { app.terminate() }, hide: { app.hide() })
                    }
            },
            askClaude: { prompt, text, done in
                guard Settings.shared.aiEnabled else {
                    done(.failure(ActionError(message: Loc.t("Turn Claude on in Rondelle Settings first.", "请先在 Rondelle 设置里打开 Claude。"))))
                    return {}
                }
                let request = ClaudeClient.shared.ask(prompt, about: text, completion: done)
                return { request.cancel() }
            },
            now: { Date() },
            after: { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) },
            pasteboard: .general
        )
    }

    private static func openApp(_ url: URL, _ arguments: [String], _ done: @escaping (Error?) -> Void) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.arguments = arguments
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in done(error) }
    }
}

// MARK: - Pressing keys

extension KeyCombo {
    /// ⌘V, on whichever key the current layout has its V.
    static var paste: KeyCombo {
        KeyCombo(keyCode: KeyPress.keyCode(typing: "v", with: UInt32(cmdKey)) ?? UInt32(kVK_ANSI_V), modifiers: UInt32(cmdKey), key: "V")
    }

    static let leftArrow = KeyCombo(keyCode: UInt32(kVK_LeftArrow), modifiers: 0, key: "←")

    /// ⌘C, likewise.
    static var copy: KeyCombo {
        KeyCombo(keyCode: KeyPress.keyCode(typing: "c", with: UInt32(cmdKey)) ?? UInt32(kVK_ANSI_C), modifiers: UInt32(cmdKey), key: "C")
    }

    static var lockScreen: KeyCombo {
        let modifiers = UInt32(cmdKey | controlKey)
        return KeyCombo(keyCode: KeyPress.keyCode(typing: "q", with: UInt32(cmdKey)) ?? UInt32(kVK_ANSI_Q), modifiers: modifiers, key: "Q")
    }
}

/// Presses keys on behalf of the user. Needs the Accessibility permission.
enum KeyPress {
    static func send(_ combo: KeyCombo) {
        for event in events(for: combo) { event.post(tap: .cghidEventTap) }
    }

    /// Down and up.
    static func events(for combo: KeyCombo) -> [CGEvent] {
        let source = CGEventSource(stateID: .combinedSessionState)
        return [true, false].compactMap { isDown in
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(combo.keyCode), keyDown: isDown)
            event?.flags = flags(for: combo)
            return event
        }
    }

    private static func flags(for combo: KeyCombo) -> CGEventFlags {
        var flags: CGEventFlags = []
        if combo.flags.contains(.command) { flags.insert(.maskCommand) }
        if combo.flags.contains(.option) { flags.insert(.maskAlternate) }
        if combo.flags.contains(.control) { flags.insert(.maskControl) }
        if combo.flags.contains(.shift) { flags.insert(.maskShift) }
        // Real arrow and function keys carry this too, and system shortcuts such as ⌃→ only react to it.
        switch Int(combo.keyCode) {
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow: flags.formUnion([.maskSecondaryFn, .maskNumericPad])
        case kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_ForwardDelete, kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6,
             kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12: flags.insert(.maskSecondaryFn)
        default: break
        }
        return flags
    }

    static func sendMediaKey(_ key: Int32) {
        for event in mediaKeyEvents(for: key) { event.cgEvent?.post(tap: .cghidEventTap) }
    }

    /// The special keys aren't ordinary ones: macOS reports them as system events that say which key went down or up.
    static func mediaKeyEvents(for key: Int32) -> [NSEvent] {
        [0xA, 0xB].compactMap { state in
            NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                               subtype: Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS), data1: Int(key) << 16 | state << 8, data2: -1)
        }
    }

    /// The key that types a character on the current layout while these Carbon modifiers are held.
    static func keyCode(typing character: String, with modifiers: UInt32 = 0) -> UInt32? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            return (0..<UInt32(128)).first { code in
                var deadKeys: UInt32 = 0, length = 0
                var characters = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), modifiers >> 8, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys, characters.count, &length, &characters)
                return status == noErr && String(utf16CodeUnits: characters, count: length).lowercased() == character.lowercased()
            }
        }
    }
}

// MARK: - Running programs

struct ProcessRequest: Equatable {
    let path: String
    let arguments: [String]
    /// Otherwise what the program prints is thrown away, apart from its error messages.
    var keepsOutput = false
}

struct ProcessOutput {
    /// 0 when all went well.
    var status: Int32
    var output = Data()
    var errors = ""

    var text: String { String(decoding: output, as: UTF8.self) }
}

/// Runs a program without blocking, however much it prints and however long it takes.
enum ProcessRunner {
    /// Returns what stops the program. Reports back on a background thread.
    static func start(_ request: ProcessRequest, done: @escaping (ProcessOutput) -> Void) -> () -> Void {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: request.path)
        process.arguments = request.arguments
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = FileHandle.nullDevice
        let output = request.keepsOutput ? Drain(limit: 64 << 20) : nil
        process.standardOutput = output?.pipe ?? FileHandle.nullDevice
        let errors = Drain(limit: 64 << 10)
        process.standardError = errors.pipe
        process.terminationHandler = { process in
            // Something the command left running in the background may keep the pipes open for good.
            let deadline = DispatchTime.now() + 0.5
            output?.wait(until: deadline)
            errors.wait(until: deadline)
            done(ProcessOutput(status: process.terminationStatus, output: output?.contents ?? Data(),
                               errors: String(decoding: errors.contents, as: UTF8.self)))
        }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            output?.close()
            errors.close()
            done(ProcessOutput(status: -1, errors: error.localizedDescription))
            return {}
        }
        return {
            guard process.isRunning else { return }
            let pid = process.processIdentifier
            // The whole group, so that what the shell started stops as well.
            if getpgid(pid) == pid { kill(-pid, SIGTERM) } else { process.terminate() }
        }
    }

    /// Reads a pipe as it fills, because a program whose pipe is full stops and waits. Keeps the end of what it read.
    private final class Drain {
        let pipe = Pipe()
        private let limit: Int
        private let lock = NSLock()
        private let isDone = DispatchGroup()
        private var data = Data()
        private var isOpen = true

        init(limit: Int) {
            self.limit = limit
            isDone.enter()
            // Keeps the pipe alive until the last program writing to it is gone, which could outlive the command.
            pipe.fileHandleForReading.readabilityHandler = { [self] handle in
                let new = handle.availableData
                if new.isEmpty { close() } else { append(new) }
            }
        }

        var contents: Data { lock.withLock { data } }

        func wait(until deadline: DispatchTime) { _ = isDone.wait(timeout: deadline) }

        func close() {
            lock.withLock {
                guard isOpen else { return }
                isOpen = false
                pipe.fileHandleForReading.readabilityHandler = nil
                isDone.leave()
            }
        }

        private func append(_ new: Data) {
            lock.withLock {
                data.append(new)
                if data.count > limit { data = Data(data.suffix(limit)) }
            }
        }
    }
}
