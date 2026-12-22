import SwiftUI

/// Where the list of an app's windows sits: as close to its icon as possible without covering any icon.
/// All coordinates are the panel's (top-left origin).
///
/// The windows are either rows of text or, with pictures, a grid read from left to right. Both count as "rows" to
/// the controller: a number for each window, from the first one showing.
struct WindowCardLayout: Equatable {
    static let width: CGFloat = 290
    static let rowHeight: CGFloat = 32
    static let padding: CGFloat = 6
    static let noteHeight: CGFloat = 42
    static let maxRows = 10

    static let previewCell = CGSize(width: 188, height: 146)
    /// The picture's share of a cell; the title goes below.
    static let previewHeight: CGFloat = 108
    static let maxPreviewLines = 3

    let frame: CGRect
    /// How many windows show at once.
    let rowCount: Int
    let columns: Int
    let cell: CGSize

    var showsPreviews: Bool { columns > 1 || cell == Self.previewCell }

    /// - Parameters:
    ///   - index: the app whose windows are listed.
    ///   - icons: centers of all the icons in the ring.
    ///   - bounds: the usable part of the screen.
    ///   - reach: how near an icon's center the pointer counts as on it.
    ///   - previews: pictures instead of rows of text, where there is room for them.
    /// nil when there is no free spot, which takes a very small screen.
    init?(windowCount: Int, hasNote: Bool, index: Int, icons: [CGPoint], bounds: CGRect, previews: Bool = false, reach: CGFloat = RingLayout.hitRadius) {
        guard icons.indices.contains(index) else { return nil }
        if previews {
            // The widest sensible grid first. Beside a ring near the edge of a small screen, a narrower one may still fit.
            let widest = windowCount == 4 ? 2 : min(max(windowCount, 1), 3)
            for columns in stride(from: widest, through: 1, by: -1) {
                let lines = min((windowCount + columns - 1) / columns, Self.maxPreviewLines)
                if let frame = Self.place(Self.size(lines: lines, columns: columns, cell: Self.previewCell, hasNote: hasNote), icon: icons[index], icons: icons, bounds: bounds, reach: reach) {
                    self.init(frame: frame, rowCount: lines * columns, columns: columns, cell: Self.previewCell)
                    return
                }
            }
        }
        let rows = min(windowCount, Self.maxRows)
        let cell = CGSize(width: Self.width - 2 * Self.padding, height: Self.rowHeight)
        guard let frame = Self.place(Self.size(lines: rows, columns: 1, cell: cell, hasNote: hasNote), icon: icons[index], icons: icons, bounds: bounds, reach: reach) else { return nil }
        self.init(frame: frame, rowCount: rows, columns: 1, cell: cell)
    }

    private init(frame: CGRect, rowCount: Int, columns: Int, cell: CGSize) {
        self.frame = frame
        self.rowCount = rowCount
        self.columns = columns
        self.cell = cell
    }

    private static func size(lines: Int, columns: Int, cell: CGSize, hasNote: Bool) -> CGSize {
        CGSize(width: CGFloat(columns) * cell.width + 2 * padding,
               height: CGFloat(lines) * cell.height + 2 * padding + (hasNote ? noteHeight : 0))
    }

    private static func place(_ size: CGSize, icon: CGPoint, icons: [CGPoint], bounds: CGRect, reach: CGFloat) -> CGRect? {
        let clearance = reach + 3

        func distance(_ point: CGPoint, _ rect: CGRect) -> CGFloat {
            hypot(max(rect.minX - point.x, 0, point.x - rect.maxX), max(rect.minY - point.y, 0, point.y - rect.maxY))
        }

        // Slide the card away from the icon in each direction, at a few alignments, until it is clear of every
        // icon. Keep the spot nearest to the icon.
        var best: (frame: CGRect, distance: CGFloat)?
        for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] as [(CGFloat, CGFloat)] {
            for align in [0, -0.25, 0.25, -0.5, 0.5] as [CGFloat] {
                var push = clearance
                while push < best?.distance ?? .infinity {
                    var frame = CGRect(
                        x: icon.x + dx * (push + size.width / 2) + (dx == 0 ? align * size.width : 0) - size.width / 2,
                        y: icon.y + dy * (push + size.height / 2) + (dy == 0 ? align * size.height : 0) - size.height / 2,
                        width: size.width, height: size.height
                    )
                    // Along the edge facing the icon the card may shift to stay on screen; outward it must fit.
                    if dx == 0 { frame.origin.x = min(max(frame.minX, bounds.minX), bounds.maxX - size.width) }
                    if dy == 0 { frame.origin.y = min(max(frame.minY, bounds.minY), bounds.maxY - size.height) }
                    guard bounds.contains(frame) else { break }
                    if icons.allSatisfy({ distance($0, frame) >= clearance }) {
                        let d = distance(icon, frame)
                        if d < best?.distance ?? .infinity { best = (frame, d) }
                        break
                    }
                    push += 4
                }
            }
        }
        return best?.frame
    }

    /// The same card for a list that got shorter. The rows stay where they are, so the next one is under the pointer.
    func shortened(to windowCount: Int, hasNote: Bool) -> WindowCardLayout {
        let lines = min((windowCount + columns - 1) / columns, rowCount / columns)
        let height = Self.size(lines: lines, columns: columns, cell: cell, hasNote: hasNote).height
        return WindowCardLayout(frame: CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: min(height, frame.height)),
                                rowCount: lines * columns, columns: columns, cell: cell)
    }

    /// The largest number the first window showing can have, so that the last line is full of what there is.
    func lastFirstRow(of windowCount: Int) -> Int {
        max((windowCount - rowCount + columns - 1) / columns * columns, 0)
    }

    /// Whether a point is where a row has its close button.
    func isOnCloseButton(_ point: CGPoint) -> Bool {
        guard let row = row(at: point) else { return false }
        guard showsPreviews else { return point.x > frame.maxX - Self.padding - Self.rowHeight }
        // At the picture's top left, like a window's own.
        let corner = CGPoint(x: frame.minX + Self.padding + CGFloat(row % columns) * cell.width,
                             y: frame.minY + Self.padding + CGFloat(row / columns) * cell.height)
        return point.x - corner.x < 32 && point.y - corner.y < 32
    }

    /// How far a point is from the card; 0 inside it.
    func distance(from point: CGPoint) -> CGFloat {
        hypot(max(frame.minX - point.x, 0, point.x - frame.maxX), max(frame.minY - point.y, 0, point.y - frame.maxY))
    }

    func contains(_ point: CGPoint) -> Bool { frame.contains(point) }

    /// The row under a point, if any, counted from the first one showing.
    func row(at point: CGPoint) -> Int? {
        guard frame.contains(point) else { return nil }
        let y = point.y - frame.minY - Self.padding
        guard y >= 0 else { return nil }
        let column = min(max(Int((point.x - frame.minX - Self.padding) / cell.width), 0), columns - 1)
        let row = Int(y / cell.height) * columns + column
        return row < rowCount ? row : nil
    }
}

/// The hovered app's windows. Drawing only: the controller tracks the pointer, clicks and scrolling.
struct WindowCard: View {
    @ObservedObject var model: RingModel
    let layout: WindowCardLayout

    /// The rows showing now, with their place in the whole list.
    private var rows: [(row: Int, window: WindowEntry)] {
        Array(model.windows.enumerated().dropFirst(model.firstRow).prefix(layout.rowCount)).map { ($0.offset, $0.element) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if layout.showsPreviews { grid } else { list }
            if let note = model.windowNote {
                Text(note)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity)
                    .frame(height: WindowCardLayout.noteHeight)
            }
        }
        .padding(WindowCardLayout.padding)
        .frame(width: layout.frame.width, height: layout.frame.height, alignment: .top)
        .background(ThemedSurface(theme: model.appearance.theme, shape: RoundedRectangle(cornerRadius: 13), isThick: true, shadow: 16))
    }

    private var list: some View {
        // Every label in the list, so titles line up and stay put while scrolling.
        let labels = Set(model.windows.compactMap(Self.label)).sorted()
        return ForEach(rows, id: \.window.id) { row, window in
            HStack(spacing: 8) {
                if !labels.isEmpty {
                    ZStack(alignment: .leading) {
                        ForEach(labels, id: \.self) { Text($0).hidden() }
                        Text(Self.label(for: window) ?? "")
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                }
                Text(Self.title(of: window, row: row))
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if model.showsCloseButton(row) {
                    closeButton.padding(.trailing, -1)
                } else if window.isOnScreen {
                    Circle().fill(model.appearance.theme.accentColor).frame(width: 6, height: 6)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: WindowCardLayout.rowHeight)
            .modifier(RowBackground(model: model, row: row, window: window, radius: 7))
        }
    }

    private var grid: some View {
        let lines = Dictionary(grouping: rows, by: { ($0.row - model.firstRow) / layout.columns }).sorted { $0.key < $1.key }
        return ForEach(lines, id: \.key) { _, line in
            HStack(spacing: 0) {
                ForEach(line, id: \.window.id) { row, window in preview(of: window, row: row) }
                Spacer(minLength: 0)
            }
        }
    }

    private func preview(of window: WindowEntry, row: Int) -> some View {
        VStack(spacing: 4) {
            ZStack {
                if let image = window.windowID.flatMap({ model.previews[$0] }) {
                    Image(decorative: image, scale: 2)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                } else {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.primary.opacity(0.07))
                        .overlay(Image(systemName: "macwindow").font(.system(size: 24)).foregroundStyle(.tertiary))
                }
            }
            .frame(width: WindowCardLayout.previewCell.width - 16, height: WindowCardLayout.previewHeight - 8)
            .opacity(window.isMinimized ? 0.75 : 1)
            HStack(spacing: 5) {
                if window.isOnScreen { Circle().fill(model.appearance.theme.accentColor).frame(width: 6, height: 6) }
                Text(Self.title(of: window, row: row))
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let label = Self.label(for: window), !window.isOnScreen {
                    Text(label)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
        }
        .padding(8)
        .frame(width: layout.cell.width, height: layout.cell.height)
        .modifier(RowBackground(model: model, row: row, window: window, radius: 9))
        .overlay(alignment: .topLeading) {
            if model.showsCloseButton(row) {
                closeButton
                    .font(.system(size: 18))
                    .background(Circle().fill(.regularMaterial))
                    .padding(5)
            }
        }
    }

    private var closeButton: some View {
        Image(systemName: "xmark.circle.fill")
            .font(.system(size: layout.showsPreviews ? 18 : 14))
            .foregroundStyle(model.isOnCloseButton ? Color.primary : Color.secondary)
    }

    private static func title(of window: WindowEntry, row: Int) -> String {
        window.title.isEmpty ? Loc.t("Window \(row + 1)", "窗口 \(row + 1)") : window.title
    }

    static func label(for window: WindowEntry) -> String? {
        window.isMinimized ? Loc.t("Minimized", "已最小化") : label(for: window.place)
    }

    static func label(for place: WindowEntry.Place) -> String? {
        switch place {
        case .desktop(let desktop):
            return desktop.isFullScreen ? Loc.t("Full screen", "全屏") : Loc.t("Desktop \(desktop.number)", "桌面 \(desktop.number)")
        case .allDesktops:
            return Loc.t("All desktops", "所有桌面")
        case .elsewhere:
            return Loc.t("Other desktop", "其他桌面")
        case .unknown:
            return nil
        }
    }
}

/// The highlight of the row under the pointer, and the bar that fills up when resting there opens it.
private struct RowBackground: ViewModifier {
    @ObservedObject var model: RingModel
    let row: Int
    let window: WindowEntry
    let radius: CGFloat

    func body(content: Content) -> some View {
        content
            .opacity(model.closing.contains(window.id) ? 0.4 : 1)
            .background {
                if let opening = model.opening, opening.target == .window(row) {
                    OpeningProgress(delay: opening.delay) { progress in
                        model.appearance.theme.accentColor.opacity(0.35).scaleEffect(x: progress, anchor: .leading)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: radius))
                }
            }
            .background(RoundedRectangle(cornerRadius: radius).fill(Color.primary.opacity(model.hoveredRow == row ? 0.14 : 0)))
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
    }
}
