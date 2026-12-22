import AppKit
import SwiftUI

/// Themes and sizes, with a small ring that shows them.
struct AppearanceSettings: View {
    @Setting(\.appearance) private var appearance

    private var custom: Binding<Theme>? {
        guard let i = appearance.customThemes.firstIndex(where: { $0.id == appearance.themeID }) else { return nil }
        return Binding(get: { appearance.customThemes.indices.contains(i) ? appearance.customThemes[i] : .standard },
                       set: { if appearance.customThemes.indices.contains(i) { appearance.customThemes[i] = $0 } })
    }

    var body: some View {
        sample
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 10)], spacing: 10) {
            ForEach(appearance.themes) { theme in
                Button { appearance.themeID = theme.id } label: {
                    VStack(spacing: 5) {
                        swatch(theme).frame(width: 44, height: 44)
                        Text(theme.name).font(.caption).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(theme.id == appearance.themeID ? 0.2 : 0)))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(theme.id == appearance.themeID ? .isSelected : [])
            }
        }
        HStack {
            Button(Loc.t("New Theme from This", "以此新建主题")) {
                var theme = appearance.theme
                theme.id = UUID().uuidString
                theme.name = Loc.t("My Theme", "我的主题")
                add(theme)
            }
            Button(Loc.t("Open Theme…", "导入主题…")) { SettingsFiles.open { add(try SettingsTransfer.readTheme($0)) } }
            Button(Loc.t("Share Theme…", "导出主题…")) { SettingsFiles.save(name: appearance.theme.name) { try SettingsTransfer.export(appearance.theme) } }
        }
        if let custom { editor(custom) }

        Divider()

        Grid(alignment: .leading, verticalSpacing: 10) {
            slider(Loc.t("Size", "大小"), $appearance.scale, Appearance.scales)
            slider(Loc.t("Spacing", "间距"), $appearance.spacing, Appearance.spacings)
            slider(Loc.t("Darken the screen", "背景变暗"), $appearance.dim, 0...0.6)
        }
        Toggle(Loc.t("Show names under the icons", "在图标下方显示名称"), isOn: $appearance.showsNames)
        Toggle(Loc.t("Reduce motion", "减少动画"), isOn: $appearance.reducesMotion)
        Button(Loc.t("Back to Normal Size", "恢复默认尺寸")) {
            let normal = Appearance()
            (appearance.scale, appearance.spacing, appearance.dim) = (normal.scale, normal.spacing, normal.dim)
        }
    }

    private func add(_ theme: Theme) {
        appearance.customThemes.append(theme)
        appearance.themeID = theme.id
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        GridRow {
            Text(title)
            Slider(value: value, in: range) { Text(title) }.labelsHidden()
            Text(value.wrappedValue.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit().foregroundStyle(.secondary).frame(width: 46, alignment: .trailing)
        }
    }

    @ViewBuilder private func editor(_ theme: Binding<Theme>) -> some View {
        Grid(alignment: .leading, verticalSpacing: 8) {
            GridRow {
                Text(Loc.t("Name", "名称"))
                TextField("", text: theme.name).textFieldStyle(.roundedBorder).frame(width: 200)
            }
            GridRow {
                Text(Loc.t("Background", "背景"))
                Picker("", selection: theme.background) {
                    Text(Loc.t("Liquid Glass", "液态玻璃")).tag(Theme.Background.glass)
                    Text(Loc.t("Frosted", "毛玻璃")).tag(Theme.Background.frosted)
                    Text(Loc.t("Solid", "纯色")).tag(Theme.Background.solid)
                    Text(Loc.t("None", "无")).tag(Theme.Background.none)
                }.labelsHidden().frame(width: 200)
            }
            GridRow {
                Text(Loc.t("Light or dark", "深浅"))
                Picker("", selection: theme.scheme) {
                    Text(Loc.t("Like the system", "跟随系统")).tag(Theme.Scheme.system)
                    Text(Loc.t("Light", "浅色")).tag(Theme.Scheme.light)
                    Text(Loc.t("Dark", "深色")).tag(Theme.Scheme.dark)
                }.labelsHidden().frame(width: 200)
            }
            GridRow {
                Text(Loc.t("Color", "颜色"))
                color(theme.tint, fallback: .gray)
            }
            GridRow {
                Text(Loc.t("Highlight", "高亮色"))
                color(theme.accent, fallback: .controlAccentColor)
            }
        }
        Button(Loc.t("Delete This Theme", "删除这个主题"), role: .destructive) {
            let id = theme.wrappedValue.id
            appearance.themeID = Theme.standard.id
            appearance.customThemes.removeAll { $0.id == id }
        }
    }

    private func color(_ value: Binding<HexColor?>, fallback: NSColor) -> some View {
        HStack {
            ColorPicker("", selection: Binding(get: { value.wrappedValue?.color ?? Color(nsColor: fallback) }, set: { value.wrappedValue = HexColor(NSColor($0)) }), supportsOpacity: false)
                .labelsHidden()
            if value.wrappedValue != nil { Button(Loc.t("Clear", "清除")) { value.wrappedValue = nil } }
        }
    }

    private func swatch(_ theme: Theme) -> some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [.blue, .pink], startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle().fill((theme.tint?.color ?? (theme.scheme == .dark ? .black : .white)).opacity(theme.background == .solid ? 1 : theme.background == .none ? 0 : 0.6)).padding(5)
            Circle().fill(theme.accentColor).frame(width: 10, height: 10)
        }
    }

    private var sample: some View {
        let layout = RingLayout(count: 6, scale: appearance.scale * 0.55, spacing: appearance.spacing)
        let icons = ["safari", "envelope.fill", "calendar", "music.note", "photo", "folder.fill"]
        return ZStack {
            LinearGradient(colors: [Color(red: 0.36, green: 0.42, blue: 0.78), Color(red: 0.80, green: 0.55, blue: 0.72)], startPoint: .topLeading, endPoint: .bottomTrailing)
            Color.black.opacity(appearance.dim)
            ThemedSurface(theme: appearance.theme, shape: Circle(), shadow: 14).frame(width: layout.discDiameter, height: layout.discDiameter)
            ForEach(icons.indices, id: \.self) { i in
                Image(systemName: icons[i])
                    .font(.system(size: layout.icon * 0.5))
                    .frame(width: layout.icon, height: layout.icon)
                    .background(RoundedRectangle(cornerRadius: layout.icon * 0.24).fill(i == 1 ? appearance.theme.accentColor : Color.primary.opacity(0.18)))
                    .offset(x: layout.positions[i].x, y: layout.positions[i].y)
            }
        }
        .modifier(SchemeOverride(scheme: appearance.theme.colorScheme))
        .frame(height: 230)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
    }
}
