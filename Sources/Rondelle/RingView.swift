import SwiftUI
import UniformTypeIdentifiers

/// Where each icon sits, relative to the ring's center (SwiftUI coordinates, y grows downward).
struct RingLayout {
    static let iconSize: CGFloat = 60
    static let spacing: CGFloat = 18
    static let innerCapacity = 10
    static let outerCapacity = 14

    /// Closer to the center than this, a flick points at nothing.
    static let deadZone: CGFloat = 40
    /// How close to an icon's center the pointer counts as on it.
    static let hitRadius: CGFloat = iconSize * 0.62

    /// The size of everything, 1 being normal.
    let scale: CGFloat
    let positions: [CGPoint]
    let innerRadius: CGFloat
    let outerRadius: CGFloat
    private let innerCount: Int
    /// How many places the outer ring has, taken or not.
    private let outerPlaces: Int

    /// - Parameters:
    ///   - fixed: how many icons, from the first, are always there. They keep their places in the inner ring
    ///     however many others there are, and the outer ring has a fixed number of places for the rest. nil spreads all
    ///     the icons evenly instead.
    ///   - spacing: the gaps between icons, 1 being normal.
    init(count: Int, fixed: Int? = nil, scale: CGFloat = 1, spacing: CGFloat = 1) {
        self.scale = scale
        let step = (Self.iconSize + Self.spacing * spacing) * scale
        let innerCount = min(count, fixed.map { $0 > 0 ? min($0, Self.innerCapacity) : Self.innerCapacity } ?? Self.innerCapacity)
        let outerCount = max(0, count - innerCount)
        let outerPlaces = fixed == nil ? outerCount : max(outerCount, Self.outerCapacity)

        let r1 = max(92 * scale, CGFloat(innerCount) * step / (2 * .pi))
        var points: [CGPoint] = []
        for i in 0..<innerCount {
            let angle = -CGFloat.pi / 2 + 2 * .pi * CGFloat(i) / CGFloat(innerCount)
            points.append(CGPoint(x: r1 * cos(angle), y: r1 * sin(angle)))
        }

        var r = r1
        if outerCount > 0 {
            let r2 = max(r1 + step, CGFloat(outerPlaces) * step / (2 * .pi))
            for i in 0..<outerCount {
                let angle = -CGFloat.pi / 2 + 2 * .pi * (CGFloat(i) + 0.5) / CGFloat(outerPlaces)
                points.append(CGPoint(x: r2 * cos(angle), y: r2 * sin(angle)))
            }
            r = r2
        }

        positions = points
        innerRadius = r1
        outerRadius = r
        self.innerCount = innerCount
        self.outerPlaces = outerPlaces
    }

    private var outerCount: Int { positions.count - innerCount }
    /// Distance from the center where aiming switches from the inner ring to the outer one.
    private var ringBoundary: CGFloat { (innerRadius + outerRadius) / 2 }

    /// The size of an icon, how near it the pointer counts as on it, and how near the middle it points at nothing.
    var icon: CGFloat { Self.iconSize * scale }
    var reach: CGFloat { Self.hitRadius * scale }
    var middle: CGFloat { Self.deadZone * scale }

    /// Diameter of the frosted disc behind the icons.
    var discDiameter: CGFloat { 2 * (outerRadius + icon / 2 + 22 * scale) }

    /// How wide the name in the middle can be without reaching the icons beside it.
    var labelWidth: CGFloat {
        let half = icon / 2
        // Icons well above or below the middle leave the label room to pass between them.
        let beside = positions.filter { abs($0.y) - half < 14 }.map { 2 * (abs($0.x) - half) }
        return min(beside.min() ?? .infinity, 170 * max(scale, 1))
    }

    /// Index of the icon under `point` (relative to the ring center), if any.
    func index(at point: CGPoint) -> Int? {
        var best: (index: Int, distance: CGFloat)?
        for (i, p) in positions.enumerated() {
            let d = hypot(point.x - p.x, point.y - p.y)
            if d <= reach, d < (best?.distance ?? .infinity) { best = (i, d) }
        }
        return best?.index
    }

    /// Index of the icon in the direction of `point` (relative to the ring center). Overshooting is fine:
    /// only the direction matters, plus, with two rings, how far out the pointer is.
    func index(toward point: CGPoint) -> Int? {
        let distance = hypot(point.x, point.y)
        guard !positions.isEmpty, distance >= middle else { return nil }
        // Clockwise turns from the top, 0..<1.
        let turn = (atan2(point.y, point.x) + .pi / 2) / (2 * .pi)
        if outerCount > 0, distance > ringBoundary {
            let index = innerCount + Self.slot(turn: turn, count: outerPlaces, offset: 0.5)
            // A sparse outer ring has gaps. Pointing into one means the inner icon in that direction,
            // never an outer icon on some other side.
            if positions.indices.contains(index) {
                let p = positions[index]
                let miss = abs(remainder(atan2(point.y, point.x) - atan2(p.y, p.x), 2 * .pi))
                if miss <= outerHalfWidth { return index }
            }
        }
        return Self.slot(turn: turn, count: innerCount, offset: 0)
    }

    /// The icon an arrow key leads to: the nearest one roughly in `direction` (y downward) from the current icon,
    /// or, with none selected, the one on that side of the inner ring. Stays put when there is nothing that way.
    func index(from current: Int?, direction: CGVector) -> Int? {
        guard let current, positions.indices.contains(current) else {
            return positions.isEmpty ? nil : index(toward: CGPoint(x: direction.dx * innerRadius, y: direction.dy * innerRadius))
        }
        let from = positions[current]
        var best: (index: Int, score: CGFloat)?
        for (i, p) in positions.enumerated() where i != current {
            let dx = p.x - from.x, dy = p.y - from.y
            let ahead = dx * direction.dx + dy * direction.dy
            let aside = abs(dx * direction.dy - dy * direction.dx)
            guard ahead > 1, aside <= ahead * 2 else { continue }
            let score = ahead + 2 * aside
            if score < (best?.score ?? .infinity) { best = (i, score) }
        }
        return best?.index ?? current
    }

    /// Half the angle an outer icon answers to: its share of the ring, but never wider than an inner icon's.
    private var outerHalfWidth: CGFloat { .pi / CGFloat(max(innerCount, outerPlaces)) }

    private static func slot(turn: CGFloat, count: Int, offset: CGFloat) -> Int {
        let slot = Int((turn * CGFloat(count) - offset).rounded()) % count
        return slot < 0 ? slot + count : slot
    }

    /// The slice of the disc that aims at icon `index`: center angle, half its width, and its radii.
    func sector(for index: Int) -> (angle: CGFloat, halfWidth: CGFloat, inner: CGFloat, outer: CGFloat)? {
        guard positions.indices.contains(index) else { return nil }
        let isInner = index < innerCount
        let p = positions[index]
        let edge = outerRadius + icon / 2 + 14 * scale
        return (
            angle: atan2(p.y, p.x),
            halfWidth: isInner ? .pi / CGFloat(innerCount) : outerHalfWidth,
            inner: isInner ? innerRadius - icon / 2 - 12 * scale : ringBoundary,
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
    @Published var appearance = Appearance()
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
    /// The window under the pointer, and the first one showing when the list is scrolled (both count from the
    /// start of the list).
    @Published var hoveredRow: Int?
    @Published var firstRow = 0
    /// Pictures of the windows in the list, as far as they have arrived.
    @Published var previews: [CGWindowID: CGImage] = [:]
    /// The rings to choose from, shown as a bar below the ring when there is more than one, and which one is showing.
    @Published var pages: [RingPageLabel] = []
    @Published var pageBar: CGRect?
    @Published var hoveredPage: Int?
    /// The name of the submenu showing; nil outside of one. The middle of the ring then leads back.
    @Published var submenu: String?
    /// What has been typed to search. Empty: not searching.
    @Published var query = ""
    /// The pointer is on the middle of the ring with something in hand, which would put it on the shelf.
    @Published var isOverShelf = false
    /// The pointer is on the close button of the hovered row.
    @Published var isOnCloseButton = false
    /// Windows (by entry id) told to close, until they have.
    @Published var closing: Set<Int> = []
    /// What is about to open because the pointer rests on it.
    @Published var opening: Opening?

    struct Opening: Equatable {
        enum Target: Equatable { case app(Int), window(Int) }
        let target: Target
        let delay: TimeInterval
    }

    /// While flicking, letting go only ever opens.
    func showsCloseButton(_ row: Int) -> Bool {
        !isFlicking && hoveredRow == row && row < windows.count && windows[row].window != nil && windows[row].isClosable && !closing.contains(windows[row].id)
    }

    var onTap: (() -> Void)?
    /// A drop began; the files are still loading.
    var onDropBegan: (() -> Void)?
    var onDrop: ((DropTarget, DroppedContent) -> Void)?

    enum DropTarget {
        case item(AppItem)
        /// The middle of the ring.
        case shelf
        case outside
    }

    func dropTarget(at point: CGPoint) -> DropTarget {
        if let item = item(at: point)?.item { return .item(item) }
        return hypot(point.x - center.x, point.y - center.y) < layout.middle ? .shelf : .outside
    }

    /// The app under a point given in the panel's coordinates.
    func item(at point: CGPoint) -> (index: Int, item: AppItem)? {
        let local = CGPoint(x: point.x - center.x, y: point.y - center.y)
        guard let index = layout.index(at: local), index < items.count else { return nil }
        return (index, items[index])
    }
}

/// What was dropped on the ring.
struct DroppedContent {
    var files: [URL] = []
    var links: [URL] = []
    var text: String?

    var isEmpty: Bool { files.isEmpty && links.isEmpty && (text ?? "").isEmpty }
    /// As text, for things that take only that.
    var plainText: String? { text ?? (links.isEmpty ? nil : links.map(\.absoluteString).joined(separator: "\n")) }
}

struct RingPageLabel: Equatable {
    let name: String
    let isCurrent: Bool
}

/// Accepts files, links and text dragged onto the ring; the icon under the pointer takes them.
struct RingDropDelegate: DropDelegate {
    static let types: [UTType] = [.fileURL, .url, .plainText]

    let model: RingModel

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: Self.types)
    }

    func dropEntered(info: DropInfo) { model.isDropTargeting = true }

    func dropExited(info: DropInfo) { model.isDropTargeting = false }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        // Only an icon or the middle accepts it; elsewhere the cursor shows that dropping won't work.
        if case .outside = model.dropTarget(at: info.location) { return DropProposal(operation: .forbidden) }
        return DropProposal(operation: .copy)
    }

    func performDrop(info: DropInfo) -> Bool {
        let model = self.model
        // Decide the target from the drop point itself, not from the last hover poll.
        let target = model.dropTarget(at: info.location)
        model.isDropTargeting = false
        let providers = info.itemProviders(for: Self.types)
        if case .outside = target {
            model.onDrop?(.outside, DroppedContent())
            return false
        }
        guard !providers.isEmpty else {
            model.onDrop?(.outside, DroppedContent())
            return false
        }
        model.onDropBegan?()

        let group = DispatchGroup()
        let lock = NSLock()
        // In the order they were dragged in, whichever loads first: pages of a PDF, for one, depend on it.
        var urls = [URL?](repeating: nil, count: providers.count), texts = [String?](repeating: nil, count: providers.count)
        for (i, provider) in providers.enumerated() {
            group.enter()
            if provider.canLoadObject(ofClass: URL.self) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    lock.lock()
                    urls[i] = url
                    lock.unlock()
                    group.leave()
                }
            } else {
                _ = provider.loadObject(ofClass: String.self) { text, _ in
                    lock.lock()
                    texts[i] = text
                    lock.unlock()
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            var content = DroppedContent()
            for url in urls.compactMap({ $0 }) {
                // Finder may hand over file reference URLs (file:///.file/id=…); turn them into paths.
                if url.isFileURL { content.files.append((url as NSURL).filePathURL ?? url) } else { content.links.append(url) }
            }
            let text = texts.compactMap { $0 }.joined(separator: "\n")
            if !text.isEmpty { content.text = text }
            model.onDrop?(target, content)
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
            .onDrop(of: RingDropDelegate.types, delegate: RingDropDelegate(model: model))
    }
}

/// Just the picture. Kept apart from `RingView` because ImageRenderer (used by `--snapshot`)
/// draws a yellow placeholder over anything that has a drop target.
struct RingScene: View {
    @ObservedObject var model: RingModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            // A light dim over the whole screen: focuses attention and catches clicks outside the ring.
            Color.black.opacity(model.appeared ? model.appearance.dim : 0)
                .animation(.easeOut(duration: 0.15), value: model.appeared)
            RingContent(model: model)
                .position(model.center)
            if let bar = model.pageBar, model.pages.count > 1, model.query.isEmpty {
                PageBar(model: model)
                    .frame(width: bar.width, height: bar.height)
                    .position(x: bar.midX, y: bar.midY)
                    .opacity(model.appeared ? 1 : 0)
                    .animation(.easeOut(duration: 0.15), value: model.appeared)
            }
            if let card = model.card {
                WindowCard(model: model, layout: card)
                    .position(x: card.frame.midX, y: card.frame.midY)
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .modifier(SchemeOverride(scheme: model.appearance.theme.colorScheme))
        .tint(model.appearance.theme.accentColor)
    }
}

/// Light or dark by the theme. Following the system must not pin the scheme, or it would stop following.
struct SchemeOverride: ViewModifier {
    let scheme: ColorScheme?

    func body(content: Content) -> some View {
        if let scheme { content.environment(\.colorScheme, scheme) } else { content }
    }
}

/// The names of the rings, one of them lit. Drawing only, like the window list.
private struct PageBar: View {
    @ObservedObject var model: RingModel

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(model.pages.enumerated()), id: \.offset) { index, page in
                Text(page.name)
                    .font(.system(size: 12, weight: page.isCurrent ? .semibold : .regular))
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Capsule().fill(Color.primary.opacity(page.isCurrent ? 0.16 : model.hoveredPage == index ? 0.08 : 0)))
                    .accessibilityAddTraits(page.isCurrent ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(3)
        .background(ThemedSurface(theme: model.appearance.theme, shape: Capsule(), isThick: true))
    }
}

private struct RingContent: View {
    @ObservedObject var model: RingModel

    var body: some View {
        let layout = model.layout
        let diameter = layout.discDiameter
        let still = model.appearance.isStill
        ZStack {
            ThemedSurface(theme: model.appearance.theme, shape: Circle(), shadow: 28)
                .frame(width: diameter, height: diameter)
                .scaleEffect(model.appeared || still ? 1 : 0.35)
                .opacity(model.appeared ? 1 : 0)
                .animation(still ? .easeOut(duration: 0.12) : .spring(response: 0.32, dampingFraction: 0.82), value: model.appeared)

            if model.isFlicking, let index = model.hoveredIndex, let sector = layout.sector(for: index) {
                SectorShape(angle: sector.angle, halfWidth: sector.halfWidth, inner: sector.inner, outer: sector.outer)
                    .fill(Color.white.opacity(0.28))
                    .frame(width: diameter, height: diameter)
            }

            ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                let p = index < layout.positions.count ? layout.positions[index] : .zero
                AppIconView(item: item, isHovered: model.hoveredIndex == index,
                            openingDelay: model.opening?.target == .app(index) ? model.opening?.delay : nil,
                            scale: layout.scale, appearance: model.appearance)
                    .offset(x: model.appeared || still ? p.x : 0, y: model.appeared || still ? p.y : 0)
                    .scaleEffect(model.appeared || still ? 1 : 0.2)
                    .opacity(model.appeared ? 1 : 0)
                    .animation(
                        still ? .easeOut(duration: 0.12)
                            : .spring(response: 0.38, dampingFraction: 0.72).delay(model.appeared ? Double(index) * 0.012 : 0),
                        value: model.appeared
                    )
            }

            // Above the icons, so a long name is never hidden behind one.
            CenterLabel(model: model)

            if !model.hint.isEmpty {
                Text(model.hint)
                    .font(.system(size: 14, weight: .medium))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(.regularMaterial))
                    .fixedSize()
                    .offset(y: diameter / 2 + (model.pageBar == nil ? 26 : 64))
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
            if model.isOverShelf { return Loc.t("Keep on Shelf", "放到暂存架") }
            if model.isDropTargeting { return Loc.t("Drop on an app", "拖到应用上打开") }
            if !model.query.isEmpty { return Loc.t("Nothing found", "没有找到") }
            return model.submenu.map { "‹ " + $0 } ?? ""
        }
        return model.items[i].name
    }

    private var detail: String? {
        if model.isDropTargeting {
            guard let i = model.hoveredIndex, i < model.items.count else { return nil }
            return model.items[i].slot == nil ? Loc.t("Drop to open", "松手打开") : Loc.t("Drop to use", "松手执行")
        }
        guard model.windowCount > 0 else { return nil }
        return model.windowCount == 1 ? Loc.t("1 window", "1 个窗口") : Loc.t("\(model.windowCount) windows", "\(model.windowCount) 个窗口")
    }

    var body: some View {
        VStack(spacing: 1) {
            if !model.query.isEmpty {
                HStack(spacing: 3) {
                    Image(systemName: "magnifyingglass")
                    Text(model.query)
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            }
            Text(name)
                .font(.system(size: 13, weight: .semibold))
                .minimumScaleFactor(0.8)
            if let detail {
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(ThemedSurface(theme: model.appearance.theme, shape: RoundedRectangle(cornerRadius: 14), isThick: true))
            .frame(maxWidth: model.layout.labelWidth)
            .opacity(name.isEmpty || !model.appeared ? 0 : 1)
            .animation(.easeOut(duration: 0.12), value: name)
    }
}

/// Runs from 0 to 1 while the pointer rests on something that will open by itself, so there is time to move away.
struct OpeningProgress<Content: View>: View {
    let delay: TimeInterval
    @ViewBuilder let content: (CGFloat) -> Content
    @State private var progress: CGFloat = 0

    /// Nothing shows at first, so merely passing over an app doesn't flicker.
    private static var quiet: TimeInterval { 0.12 }

    var body: some View {
        content(progress)
            .opacity(progress > 0 ? 1 : 0)
            .onAppear {
                withAnimation(.linear(duration: max(delay - Self.quiet, 0.1)).delay(Self.quiet)) { progress = 1 }
            }
    }
}

private struct AppIconView: View {
    let item: AppItem
    let isHovered: Bool
    /// Set while the pointer rests here and the app is about to open.
    let openingDelay: TimeInterval?
    let scale: CGFloat
    let appearance: Appearance

    var body: some View {
        ZStack(alignment: .bottom) {
            Image(nsImage: item.icon)
                .resizable()
                .interpolation(.high)
                .frame(width: RingLayout.iconSize * scale, height: RingLayout.iconSize * scale)
                .shadow(color: .black.opacity(isHovered ? 0.35 : 0.18), radius: isHovered ? 10 : 4, y: isHovered ? 5 : 2)
            if item.isRunning {
                Circle()
                    .fill(Color.primary.opacity(0.7))
                    .frame(width: 4, height: 4)
                    .offset(y: 7)
            } else if item.submenu != nil {
                Image(systemName: "ellipsis")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.primary.opacity(0.7))
                    .offset(y: 9)
            }
        }
        .overlay {
            if let openingDelay {
                OpeningProgress(delay: openingDelay) { progress in
                    RoundedRectangle(cornerRadius: 17 * scale)
                        .trim(from: 0, to: progress)
                        .stroke(appearance.theme.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .padding(-3)
                }
            }
        }
        .overlay(alignment: .bottom) {
            if appearance.showsNames, !isHovered {
                Text(item.name)
                    .font(.system(size: 10 * scale))
                    .lineLimit(1)
                    .frame(width: (RingLayout.iconSize + 14) * scale)
                    .offset(y: 16 * scale)
            }
        }
        .scaleEffect(isHovered ? (appearance.isStill ? 1.1 : 1.22) : 1)
        .animation(appearance.isStill ? nil : .spring(response: 0.22, dampingFraction: 0.6), value: isHovered)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.name)
        .accessibilityAddTraits(.isButton)
    }
}
