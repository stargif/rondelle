import SwiftUI
import UniformTypeIdentifiers

/// Where each icon sits, relative to the ring's center (SwiftUI coordinates, y grows downward).
struct RingLayout {
    static let iconSize: CGFloat = 60
    static let spacing: CGFloat = 18
    static let innerCapacity = 10

    /// Closer to the center than this, a flick points at nothing.
    static let deadZone: CGFloat = 40
    /// How close to an icon's center the pointer counts as on it.
    static let hitRadius: CGFloat = iconSize * 0.62

    let positions: [CGPoint]
    let innerRadius: CGFloat
    let outerRadius: CGFloat
    private let innerCount: Int

    init(count: Int) {
        let step = Self.iconSize + Self.spacing
        let innerCount = min(count, Self.innerCapacity)
        let outerCount = max(0, count - innerCount)

        let r1 = max(92, CGFloat(innerCount) * step / (2 * .pi))
        var points: [CGPoint] = []
        for i in 0..<innerCount {
            let angle = -CGFloat.pi / 2 + 2 * .pi * CGFloat(i) / CGFloat(innerCount)
            points.append(CGPoint(x: r1 * cos(angle), y: r1 * sin(angle)))
        }

        var r = r1
        if outerCount > 0 {
            let r2 = max(r1 + step, CGFloat(outerCount) * step / (2 * .pi))
            for i in 0..<outerCount {
                let angle = -CGFloat.pi / 2 + 2 * .pi * (CGFloat(i) + 0.5) / CGFloat(outerCount)
                points.append(CGPoint(x: r2 * cos(angle), y: r2 * sin(angle)))
            }
            r = r2
        }

        positions = points
        innerRadius = r1
        outerRadius = r
        self.innerCount = innerCount
    }

    private var outerCount: Int { positions.count - innerCount }
    /// Distance from the center where aiming switches from the inner ring to the outer one.
    private var ringBoundary: CGFloat { (innerRadius + outerRadius) / 2 }

    /// Diameter of the frosted disc behind the icons.
    var discDiameter: CGFloat { 2 * (outerRadius + Self.iconSize / 2 + 22) }

    /// Index of the icon under `point` (relative to the ring center), if any.
    func index(at point: CGPoint) -> Int? {
        var best: (index: Int, distance: CGFloat)?
        for (i, p) in positions.enumerated() {
            let d = hypot(point.x - p.x, point.y - p.y)
            if d <= Self.hitRadius, d < (best?.distance ?? .infinity) { best = (i, d) }
        }
        return best?.index
    }

    /// Index of the icon in the direction of `point` (relative to the ring center). Overshooting is fine:
    /// only the direction matters, plus, with two rings, how far out the pointer is.
    func index(toward point: CGPoint) -> Int? {
        let distance = hypot(point.x, point.y)
        guard !positions.isEmpty, distance >= Self.deadZone else { return nil }
        // Clockwise turns from the top, 0..<1.
        let turn = (atan2(point.y, point.x) + .pi / 2) / (2 * .pi)
        if outerCount > 0, distance > ringBoundary {
            let index = innerCount + Self.slot(turn: turn, count: outerCount, offset: 0.5)
            // A sparse outer ring has gaps. Pointing into one means the inner icon in that direction,
            // never an outer icon on some other side.
            let p = positions[index]
            let miss = abs(remainder(atan2(point.y, point.x) - atan2(p.y, p.x), 2 * .pi))
            if miss <= outerHalfWidth { return index }
        }
        return Self.slot(turn: turn, count: innerCount, offset: 0)
    }

    /// Half the angle an outer icon answers to: its share of the ring, but never wider than an inner icon's.
    private var outerHalfWidth: CGFloat { .pi / CGFloat(max(innerCount, outerCount)) }

    private static func slot(turn: CGFloat, count: Int, offset: CGFloat) -> Int {
        let slot = Int((turn * CGFloat(count) - offset).rounded()) % count
        return slot < 0 ? slot + count : slot
    }

    /// The slice of the disc that aims at icon `index`: center angle, half its width, and its radii.
    func sector(for index: Int) -> (angle: CGFloat, halfWidth: CGFloat, inner: CGFloat, outer: CGFloat)? {
        guard positions.indices.contains(index) else { return nil }
        let isInner = index < innerCount
        let p = positions[index]
        let edge = outerRadius + Self.iconSize / 2 + 14
        return (
            angle: atan2(p.y, p.x),
            halfWidth: isInner ? .pi / CGFloat(innerCount) : outerHalfWidth,
            inner: isInner ? innerRadius - Self.iconSize / 2 - 12 : ringBoundary,
            outer: isInner && outerCount > 0 ? ringBoundary : edge
        )
    }
}

final class RingModel: ObservableObject {
    @Published var items: [AppItem] = []
    @Published var layout = RingLayout(count: 0)
    /// Ring center in the panel's coordinates (top-left origin).
    @Published var center: CGPoint = .zero
    @Published var hoveredIndex: Int?
    @Published var appeared = false
    @Published var hint = ""
    /// A file is being dragged over the ring.
    @Published var isDropTargeting = false
    /// The shortcut is held and the pointer is aiming at an app; letting go opens it.
    @Published var isFlicking = false
    /// How many windows the hovered app has open; 0 when unknown.
    @Published var windowCount = 0
    /// The list beside the hovered app, its rows, and the one under the pointer.
    @Published var card: WindowCardLayout?
    @Published var windows: [WindowEntry] = []
    @Published var windowNote: String?
    @Published var hoveredRow: Int?

    var onTap: (() -> Void)?
    /// A drop began; the files are still loading.
    var onDropBegan: (() -> Void)?
    /// Files dropped on an app (nil: dropped outside the icons).
    var onDropFiles: ((AppItem?, [URL]) -> Void)?

    /// The app under a point given in the panel's coordinates.
    func item(at point: CGPoint) -> (index: Int, item: AppItem)? {
        let local = CGPoint(x: point.x - center.x, y: point.y - center.y)
        guard let index = layout.index(at: local), index < items.count else { return nil }
        return (index, items[index])
    }
}

/// Accepts files dragged onto the ring; the icon under the pointer opens them.
struct RingDropDelegate: DropDelegate {
    let model: RingModel

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.fileURL])
    }

    func dropEntered(info: DropInfo) { model.isDropTargeting = true }

    func dropExited(info: DropInfo) { model.isDropTargeting = false }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        // Only an icon accepts the file; elsewhere the cursor shows that dropping won't work.
        DropProposal(operation: model.item(at: info.location) != nil ? .copy : .forbidden)
    }

    func performDrop(info: DropInfo) -> Bool {
        let model = self.model
        // Decide the target from the drop point itself, not from the last hover poll.
        let target = model.item(at: info.location)?.item
        model.isDropTargeting = false
        let providers = info.itemProviders(for: [.fileURL])
        guard let target, !providers.isEmpty else {
            model.onDropFiles?(nil, [])
            return false
        }
        model.onDropBegan?()

        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    // Finder may hand over file reference URLs (file:///.file/id=…); turn them into paths.
                    let fileURL = (url as NSURL).filePathURL ?? url
                    lock.lock()
                    urls.append(fileURL)
                    lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            model.onDropFiles?(target, urls)
        }
        return true
    }
}

/// The interactive ring: the picture plus clicks and file drops.
struct RingView: View {
    @ObservedObject var model: RingModel

    var body: some View {
        RingScene(model: model)
            .contentShape(Rectangle())
            .onTapGesture { model.onTap?() }
            .onDrop(of: [.fileURL], delegate: RingDropDelegate(model: model))
    }
}

/// Just the picture. Kept apart from `RingView` because ImageRenderer (used by `--snapshot`)
/// draws a yellow placeholder over anything that has a drop target.
struct RingScene: View {
    @ObservedObject var model: RingModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            // A light dim over the whole screen: focuses attention and catches clicks outside the ring.
            Color.black.opacity(model.appeared ? 0.14 : 0)
                .animation(.easeOut(duration: 0.15), value: model.appeared)
            RingContent(model: model)
                .position(model.center)
            if let card = model.card {
                WindowCard(model: model, layout: card)
                    .position(x: card.frame.midX, y: card.frame.midY)
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea()
    }
}

private struct RingContent: View {
    @ObservedObject var model: RingModel

    var body: some View {
        let layout = model.layout
        let diameter = layout.discDiameter
        ZStack {
            Circle()
                .fill(.ultraThinMaterial)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
                .shadow(color: .black.opacity(0.28), radius: 28, y: 12)
                .frame(width: diameter, height: diameter)
                .scaleEffect(model.appeared ? 1 : 0.35)
                .opacity(model.appeared ? 1 : 0)
                .animation(.spring(response: 0.32, dampingFraction: 0.82), value: model.appeared)

            if model.isFlicking, let index = model.hoveredIndex, let sector = layout.sector(for: index) {
                SectorShape(angle: sector.angle, halfWidth: sector.halfWidth, inner: sector.inner, outer: sector.outer)
                    .fill(Color.white.opacity(0.28))
                    .frame(width: diameter, height: diameter)
            }

            CenterLabel(model: model)

            ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                let p = index < layout.positions.count ? layout.positions[index] : .zero
                AppIconView(item: item, isHovered: model.hoveredIndex == index)
                    .offset(x: model.appeared ? p.x : 0, y: model.appeared ? p.y : 0)
                    .scaleEffect(model.appeared ? 1 : 0.2)
                    .opacity(model.appeared ? 1 : 0)
                    .animation(
                        .spring(response: 0.38, dampingFraction: 0.72).delay(model.appeared ? Double(index) * 0.012 : 0),
                        value: model.appeared
                    )
            }

            if !model.hint.isEmpty {
                Text(model.hint)
                    .font(.system(size: 14, weight: .medium))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(.regularMaterial))
                    .fixedSize()
                    .offset(y: diameter / 2 + 26)
                    .opacity(model.appeared ? 1 : 0)
                    .animation(.easeOut(duration: 0.25).delay(model.appeared ? 0.25 : 0), value: model.appeared)
            }
        }
        .frame(width: diameter, height: diameter)
    }
}

/// A slice of a ring around the center of its frame.
private struct SectorShape: Shape {
    let angle: CGFloat
    let halfWidth: CGFloat
    let inner: CGFloat
    let outer: CGFloat

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        // A full turn (only one app) would make both arc ends meet and draw nothing.
        let half = min(halfWidth, .pi * 0.999)
        let start = Angle(radians: angle - half)
        let end = Angle(radians: angle + half)
        var path = Path()
        path.addArc(center: center, radius: outer, startAngle: start, endAngle: end, clockwise: false)
        path.addArc(center: center, radius: inner, startAngle: end, endAngle: start, clockwise: true)
        path.closeSubpath()
        return path
    }
}

/// Shows the hovered app's name in the middle of the ring.
private struct CenterLabel: View {
    @ObservedObject var model: RingModel

    private var name: String {
        guard let i = model.hoveredIndex, i < model.items.count else {
            return model.isDropTargeting ? Loc.t("Drop on an app to open", "拖到应用上打开") : ""
        }
        let full = model.items[i].name
        let short = full.count > 22 ? String(full.prefix(21)) + "…" : full
        return model.isDropTargeting ? Loc.t("Open with \(short)", "用 \(short) 打开") : short
    }

    var body: some View {
        VStack(spacing: 1) {
            Text(name)
                .font(.system(size: 13, weight: .semibold))
            if model.windowCount > 0 {
                Text(model.windowCount == 1 ? Loc.t("1 window", "1 个窗口") : Loc.t("\(model.windowCount) windows", "\(model.windowCount) 个窗口"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 14).fill(.regularMaterial))
            .opacity(name.isEmpty || !model.appeared ? 0 : 1)
            .animation(.easeOut(duration: 0.12), value: name)
    }
}

private struct AppIconView: View {
    let item: AppItem
    let isHovered: Bool

    var body: some View {
        ZStack(alignment: .bottom) {
            Image(nsImage: item.icon)
                .resizable()
                .interpolation(.high)
                .frame(width: RingLayout.iconSize, height: RingLayout.iconSize)
                .shadow(color: .black.opacity(isHovered ? 0.35 : 0.18), radius: isHovered ? 10 : 4, y: isHovered ? 5 : 2)
            if item.isRunning {
                Circle()
                    .fill(Color.primary.opacity(0.7))
                    .frame(width: 4, height: 4)
                    .offset(y: 7)
            }
        }
        .scaleEffect(isHovered ? 1.22 : 1)
        .animation(.spring(response: 0.22, dampingFraction: 0.6), value: isHovered)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.name)
        .accessibilityAddTraits(.isButton)
    }
}
