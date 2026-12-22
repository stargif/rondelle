import SwiftUI

/// Where the list of an app's windows sits: as close to its icon as possible without covering any icon.
/// All coordinates are the panel's (top-left origin).
struct WindowCardLayout: Equatable {
    static let width: CGFloat = 290
    static let rowHeight: CGFloat = 32
    static let padding: CGFloat = 6
    static let noteHeight: CGFloat = 42
    static let maxRows = 10

    let frame: CGRect
    let rowCount: Int

    /// - Parameters:
    ///   - index: the app whose windows are listed.
    ///   - icons: centers of all the icons in the ring.
    ///   - bounds: the usable part of the screen.
    /// nil when there is no free spot, which takes a very small screen.
    init?(windowCount: Int, hasNote: Bool, index: Int, icons: [CGPoint], bounds: CGRect) {
        guard icons.indices.contains(index) else { return nil }
        rowCount = min(windowCount, Self.maxRows)
        let size = CGSize(width: Self.width,
                          height: CGFloat(rowCount) * Self.rowHeight + 2 * Self.padding + (hasNote ? Self.noteHeight : 0))
        let icon = icons[index]
        let clearance = RingLayout.hitRadius + 3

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
        guard let best else { return nil }
        frame = best.frame
    }

    /// How far a point is from the card; 0 inside it.
    func distance(from point: CGPoint) -> CGFloat {
        hypot(max(frame.minX - point.x, 0, point.x - frame.maxX), max(frame.minY - point.y, 0, point.y - frame.maxY))
    }

    func contains(_ point: CGPoint) -> Bool { frame.contains(point) }

    /// The window row under a point, if any.
    func row(at point: CGPoint) -> Int? {
        guard frame.contains(point) else { return nil }
        let y = point.y - frame.minY - Self.padding
        guard y >= 0 else { return nil }
        let row = Int(y / Self.rowHeight)
        return row < rowCount ? row : nil
    }
}

/// The hovered app's windows, one per row. Drawing only: the controller tracks the pointer and the clicks.
struct WindowCard: View {
    @ObservedObject var model: RingModel
    let layout: WindowCardLayout

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(model.windows.prefix(layout.rowCount).enumerated()), id: \.element.id) { row, window in
                HStack(spacing: 8) {
                    if let label = Self.label(for: window.place) {
                        Text(label)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                    Text(window.title.isEmpty ? Loc.t("Window \(row + 1)", "窗口 \(row + 1)") : window.title)
                        .font(.system(size: 13))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    if window.isOnScreen {
                        Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: WindowCardLayout.rowHeight)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(model.hoveredRow == row ? 0.14 : 0)))
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
            }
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
        .frame(width: layout.frame.width, height: layout.frame.height)
        .background(RoundedRectangle(cornerRadius: 13).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
        .shadow(color: .black.opacity(0.3), radius: 16, y: 6)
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
