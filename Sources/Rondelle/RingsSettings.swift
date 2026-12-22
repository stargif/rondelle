import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The rings as shown and edited in Settings: the main one and the user's own.
final class RingsStore: ObservableObject {
    /// nil: the main ring.
    @Published var selection: UUID?
    @Published private(set) var rings: [RingDefinition] = []
    @Published private(set) var mainSlots: [Slot] = []
    @Published private(set) var followsDock = true
    private var observers: [NSObjectProtocol] = []

    init() {
        reload()
        // The ring's right-click menu can change the list while Settings is open.
        observers = [Settings.ringAppsChanged, RingStore.changed].map {
            NotificationCenter.default.addObserver(forName: $0, object: nil, queue: .main) { [weak self] _ in self?.reload() }
        }
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    func reload() {
        rings = RingStore.shared.rings
        mainSlots = AppProvider.pinnedSlots()
        followsDock = Settings.shared.mainSlots == nil
        if let selection, !rings.contains(where: { $0.id == selection }) { self.selection = nil }
    }

    var ring: RingDefinition? { rings.first { $0.id == selection } }

    var slots: [Slot] {
        get { ring?.slots ?? mainSlots }
        set {
            if var ring {
                ring.slots = newValue
                RingStore.shared.update(ring)
            } else {
                Settings.shared.mainSlots = newValue
            }
        }
    }

    func change(_ edit: (inout RingDefinition) -> Void) {
        guard var ring else { return }
        edit(&ring)
        RingStore.shared.update(ring)
    }

    func put(_ slot: Slot) {
        // The ring shows an app once, so a second one would just be missing.
        if case .app = slot.action, slots.contains(where: { $0.id != slot.id && AppProvider.id(of: $0) == AppProvider.id(of: slot) }) {
            return Toast.shared.show(Loc.t("“\(slot.title)” is already in this ring.", "“\(slot.title)”已经在这个圆环里了。"), isError: true)
        }
        if let i = slots.firstIndex(where: { $0.id == slot.id }) { slots[i] = slot } else { slots.append(slot) }
    }

    func add(_ ring: RingDefinition) {
        RingStore.shared.update(ring)
        selection = ring.id
    }

    func addApps() {
        let panel = NSOpenPanel()
        panel.title = Loc.t("Add Apps to Rondelle", "添加应用到 Rondelle")
        panel.prompt = Loc.t("Add", "添加")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK else { return }
        if ring == nil { AppProvider.pin(panel.urls) } else {
            var ids = Set(slots.map(AppProvider.id(of:)))
            slots += panel.urls.map { Slot(action: .app(path: $0.path)) }.filter { ids.insert(AppProvider.id(of: $0)).inserted }
        }
    }

    /// The main ring's slots of apps that aren't there right now, e.g. on a disconnected drive.
    func isMissing(_ slot: Slot) -> Bool {
        if case .app(let path) = slot.action { return !FileManager.default.fileExists(atPath: path) }
        return false
    }
}

struct RingsSettings: View {
    @ObservedObject var store: RingsStore
    let onHotKeysChanged: () -> Void
    @State private var editing: Slot?
    @State private var showRunning = Settings.shared.showRunning
    @State private var keepsPositions = Settings.shared.keepsPositions
    @State private var showRecent = Settings.shared.showRecent
    @State private var hidden = Settings.shared.hiddenApps
    @State private var isConfirmingRemoval = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker(Loc.t("Ring", "圆环"), selection: $store.selection) {
                    Text(Loc.t("Main Ring", "主圆环")).tag(UUID?.none)
                    ForEach(store.rings) { Text($0.name).tag(UUID?.some($0.id)) }
                }
                .frame(maxWidth: 260, alignment: .leading)
                Menu(Loc.t("New Ring", "新建圆环")) {
                    Button(Loc.t("Empty", "空白")) { store.add(RingDefinition(name: Loc.t("New Ring", "新圆环"))) }
                    Divider()
                    ForEach(RingTemplate.all) { template in
                        Button("\(template.name) — \(template.detail)") { store.add(template.make()) }
                    }
                    Divider()
                    Button(Loc.t("From a File…", "从文件导入…")) { importRing() }
                }
                .fixedSize()
                Spacer()
            }
            if store.ring != nil { ringOptions }
            slotList
            HStack {
                Button(Loc.t("Add Apps…", "添加应用…")) { store.addApps() }
                Menu(Loc.t("Add Other", "添加其他")) {
                    ForEach(ActionKind.allCases.filter { $0 != .app && $0 != .wait }) { kind in
                        Button(kind.title) { if let action = kind.starting { editing = Slot(action: action) } }
                            .disabled(kind.starting == nil)
                    }
                }
                .fixedSize()
                if store.ring == nil {
                    Button(Loc.t("Use Dock Apps", "恢复为程序坞应用")) { Settings.shared.mainSlots = nil }.disabled(store.followsDock)
                }
                Spacer()
            }
            if store.ring == nil { mainOptions }
        }
        .sheet(item: $editing) { slot in SlotEditor(slot: slot, onSave: store.put) }
    }

    private var slotList: some View {
        List {
            ForEach(store.slots) { slot in
                HStack(spacing: 10) {
                    Image(nsImage: slot.image).resizable().frame(width: 22, height: 22).opacity(store.isMissing(slot) ? 0.4 : 1)
                    Text(slot.title).lineLimit(1).foregroundStyle(store.isMissing(slot) ? .secondary : .primary)
                    if store.isMissing(slot) { Text(Loc.t("not found", "找不到")).font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Button { editing = slot } label: { Image(systemName: "pencil") }.help(Loc.t("Edit", "编辑"))
                    Button { store.slots.removeAll { $0.id == slot.id } } label: { Image(systemName: "minus.circle.fill") }
                        .help(Loc.t("Remove from the ring", "从圆环中移除"))
                }
                .buttonStyle(.borderless)
                .padding(.vertical, 2)
            }
            .onMove { store.slots.move(fromOffsets: $0, toOffset: $1) }
        }
        .frame(minHeight: 170)
        .overlay {
            if store.slots.isEmpty { Text(Loc.t("Nothing here yet.", "这里还是空的。")).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private var ringOptions: some View {
        if let ring = store.ring {
            Grid(alignment: .leading, verticalSpacing: 8) {
                GridRow {
                    Text(Loc.t("Name", "名称"))
                    TextField("", text: Binding(get: { ring.name }, set: { name in store.change { $0.name = name } })).textFieldStyle(.roundedBorder).frame(width: 200)
                }
                GridRow {
                    Text(Loc.t("Shortcut", "快捷键"))
                    KeyRecorder(combo: Binding(get: { ring.hotKey }, set: { combo in
                        store.change { $0.hotKey = combo }
                        onHotKeysChanged()
                    }), requiresSystemWide: true, owner: { ShortcutOwner.name(of: $0, except: ring.id) })
                }
                GridRow {
                    Text(Loc.t("Opens first in", "在这些应用里优先打开"))
                    HStack {
                        ForEach(ring.apps, id: \.self) { id in
                            Button { store.change { $0.apps.removeAll { $0 == id } } } label: { Image(nsImage: Self.icon(ofApp: id)).resizable().frame(width: 20, height: 20) }
                                .buttonStyle(.borderless)
                                .help(Loc.t("Click to remove", "点击移除"))
                        }
                        Button(Loc.t("Add…", "添加…")) { addApps() }
                    }
                }
            }
            HStack {
                Toggle(Loc.t("Reach it by scrolling", "滚动时可以切换到它"), isOn: Binding(get: { ring.isInRotation }, set: { on in store.change { $0.isInRotation = on } }))
                Spacer()
                Button(Loc.t("Share…", "导出…")) { export(ring) }
                Button(Loc.t("Delete Ring", "删除圆环"), role: .destructive) { isConfirmingRemoval = true }
                    .confirmationDialog(Loc.t("Delete “\(ring.name)”?", "删除“\(ring.name)”？"), isPresented: $isConfirmingRemoval) {
                        Button(Loc.t("Delete", "删除"), role: .destructive) {
                            RingStore.shared.remove(ring.id)
                            onHotKeysChanged()
                        }
                    }
            }
        }
    }

    @ViewBuilder private var mainOptions: some View {
        Toggle(Loc.t("Also show other running apps", "同时显示其他正在运行的应用"), isOn: $showRunning)
            .onChange(of: showRunning) { Settings.shared.showRunning = $0 }
        if showRunning {
            Toggle(Loc.t("My apps keep their places; running ones go in the outer ring", "我的应用位置固定，运行中的应用只出现在外圈"), isOn: $keepsPositions)
                .onChange(of: keepsPositions) { Settings.shared.keepsPositions = $0 }
        }
        Toggle(Loc.t("Fill free places with recently used apps", "用最近使用的应用填满空位"), isOn: $showRecent)
            .onChange(of: showRecent) { on in
                Settings.shared.showRecent = on
                if !on { Settings.shared.recentApps = [] }
            }
        if !hidden.isEmpty {
            HStack {
                Text(Loc.t("Never shown:", "不显示：")).foregroundStyle(.secondary)
                ForEach(hidden, id: \.self) { id in
                    Button {
                        Settings.shared.hiddenApps.removeAll { $0 == id }
                        hidden = Settings.shared.hiddenApps
                    } label: { Image(nsImage: Self.icon(ofApp: id)).resizable().frame(width: 20, height: 20) }
                        .buttonStyle(.borderless)
                        .help(Loc.t("Click to show again", "点击恢复显示"))
                }
            }
        }
    }

    static func icon(ofApp id: String) -> NSImage {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .application)
    }

    private func addApps() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK else { return }
        let ids = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
        store.change { ring in ring.apps += ids.filter { !ring.apps.contains($0) } }
    }

    private func export(_ ring: RingDefinition) {
        SettingsFiles.save(name: ring.name) { try SettingsTransfer.export(ring) }
    }

    private func importRing() {
        SettingsFiles.open { data in
            let ring = try SettingsTransfer.readRing(data)
            guard SettingsFiles.confirmScripts(ring.slots.flatMap { SettingsTransfer.scripts(in: $0.action) }) else { return }
            store.add(ring)
        }
    }
}

/// Which ring a shortcut already opens. macOS lets an app register one twice, and only one of them then works.
enum ShortcutOwner {
    /// - Parameter except: the ring being edited; nil for the main one.
    static func name(of combo: KeyCombo, except ring: UUID?) -> String? {
        func isSame(_ other: KeyCombo?) -> Bool { other?.keyCode == combo.keyCode && other?.modifiers == combo.modifiers }
        if ring != nil, isSame(Settings.shared.hotKey) { return Loc.t("Main Ring", "主圆环") }
        return RingStore.shared.rings.first { $0.id != ring && isSame($0.hotKey) }?.name
    }
}

/// The panels for saving and opening settings files.
enum SettingsFiles {
    static func save(name: String, _ make: () throws -> Data) {
        do {
            let data = try make()
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = name.replacingOccurrences(of: "/", with: "-") + ".json"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try data.write(to: url, options: .atomic)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    static func open(_ use: (Data) throws -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try use(Data(contentsOf: url)) } catch { NSAlert(error: error).runModal() }
    }

    /// With characters that hide, or turn the text around, spelled out.
    static func visible(_ script: String) -> String {
        script.unicodeScalars.map { scalar in
            switch scalar.properties.generalCategory {
            case .control where scalar != "\n" && scalar != "\t", .format, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator:
                return "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
            default: return String(scalar)
            }
        }.joined()
    }

    /// All of them, in full: leaving some out would be a place to hide.
    private static func scriptList(_ scripts: [String]) -> NSView {
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 420, height: 200)
        scroll.borderType = .bezelBorder
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            text.string = scripts.enumerated().map { "\($0 + 1). \(visible($1))" }.joined(separator: "\n\n")
        }
        return scroll
    }

    /// Scripts from someone else can do anything the user can, so show them before taking them in.
    static func confirmScripts(_ scripts: [String]) -> Bool {
        guard !scripts.isEmpty else { return true }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = Loc.t("This contains \(scripts.count) action(s) that can run code or send your text", "其中有 \(scripts.count) 个动作会运行代码或发送你的文字")
        alert.informativeText = Loc.t("They only run when chosen. Read them, and continue only if you trust where they came from.", "它们只在选中时运行。请先看一遍，只有信任来源时才继续。")
        alert.accessoryView = scriptList(scripts)
        alert.addButton(withTitle: Loc.t("Cancel", "取消"))
        alert.addButton(withTitle: Loc.t("Add Anyway", "仍然添加"))
        return alert.runModal() == .alertSecondButtonReturn
    }
}
