import SwiftUI

/// An item on the Store's wall: its picture, and what the picture is drawn from.
struct StoreWallEntry: Identifiable {
    let item: StoreItem
    let picture: StorePictures.Picture
    let content: StoreStage.Content
    /// The version of `content`, for the picture.
    let version: String
    /// Whether `content` stands in for a package that didn't load.
    var isStandIn = false
    var id: String { item.id }

    /// Whether its picture is the same the next time.
    var keepsPicture: Bool { !isStandIn && !item.changesInPlace }

    /// Whether what it's drawn from has loaded.
    var isDrawable: Bool {
        switch content {
        case .widgets, .theme: true
        case .loading, .unavailable: false
        }
    }

    var isLoading: Bool { if case .loading = content { true } else { false } }

    /// What stands for an item that didn't load.
    var fallbackSymbol: String? { if case let .unavailable(symbol) = content { symbol } else { nil } }
}

/// How the Store shows its items: on a wall of cards, or in a list by category.
enum StoreLayout: String, Decodable {
    case grid, list

    /// The middle of the top edge of an item's picture, and its scale, on the card or the row at `frame`.
    func home(of size: StorePictureSize, in frame: CGRect) -> (top: CGPoint, scale: StorePictureScale) {
        switch self {
        case .grid:
            return (CGPoint(x: frame.midX, y: frame.minY + size.inset.height), .wall(size, width: frame.width - 2 * size.inset.width))
        case .list:
            let scale = StorePictureScale.row(size)
            return (CGPoint(x: frame.minX + StoreRowPlate.margin + StoreRowPlate.size(size).width / 2,
                            y: frame.midY - scale.shown(size).height / 2), scale)
        }
    }
}

/// What the wall shows, with a scroll position of its own.
struct StoreWallPage: Hashable {
    let tab: PackageFilter
    /// What the Widgets tab is narrowed to.
    var group = StoreGroup.everything
    let layout: StoreLayout
}

/// The order the wall shows its entries in: those with a popup, then the others, which are lower and fill the columns' ends, the
/// basics last. The list keeps the order it's given. Each waits for the ones before it to have a size, so none moves when a
/// picture arrives.
@MainActor
struct StoreWallArrangement {
    struct Section {
        let title: String?
        var entries: [StoreWallEntry]
    }

    let layout: StoreLayout
    private(set) var sections: [Section] = []
    /// Whether more are to come.
    let waits: Bool

    /// `loading` while more entries may come before the ones there are. With `waiting` over, the wall shows what it has.
    init(_ entries: [StoreWallEntry], layout: StoreLayout = .grid, loading: Bool, waiting: Bool) {
        self.layout = layout
        let known = waiting ? Array(loading ? [] : entries.prefix { $0.picture.size != nil }) : entries.filter { $0.picture.size != nil }
        waits = loading || known.count < entries.count
        switch layout {
        case .grid:
            let pictures = known.filter { $0.picture.size!.popup != nil }
            let others = waits && waiting ? [] : known.filter { $0.picture.size!.popup == nil }
            let basics = others.filter { $0.item.category == .custom }
            sections = [Section(title: nil, entries: pictures + others.filter { $0.item.category != .custom })]
            if !basics.isEmpty { sections.append(Section(title: WidgetCategory.custom.title, entries: basics)) }
        case .list:
            let hasTitles = Set(entries.map(\.item.category)).count > 1
            for entry in known {
                let title = hasTitles ? entry.item.category?.title ?? "Themes" : nil
                if sections.last?.title != title || sections.isEmpty { sections.append(Section(title: title, entries: [])) }
                sections[sections.count - 1].entries.append(entry)
            }
        }
    }

    /// Those the wall shows, in its order.
    var placed: [StoreWallEntry] { sections.flatMap(\.entries) }

    /// The item an arrow key moves to from `entry`, or with none the first in sight.
    func neighbor(of entry: StoreWallEntry?, towards key: KeyEquivalent, visible: CGRect) -> StoreWallEntry? {
        let entries = placed.filter { $0.picture.place != nil }
        guard let place = entry?.picture.place else { return entries.first { $0.picture.place!.intersects(visible) } }
        return StoreColumns.neighbor(of: place, towards: key, among: entries.map { $0.picture.place! }).map { entries[$0] }
    }
}

/// The Store's wall: a card or a row for every item, with its real picture.
struct StoreWall<Header: View, Marks: View, Offer: View, Empty: View>: View {
    let arrangement: StoreWallArrangement
    let pictures: StorePictures
    /// Keeps its scroll position; nil for a search, which starts at the top.
    let page: StoreWallPage?
    let search: String
    /// The item in front of the wall, which left its place.
    let away: String?
    let highlighted: String?
    /// The item to scroll into sight, which the wall clears once it has.
    @Binding var revealed: String?
    let open: (StoreItem) -> Void
    @ViewBuilder let header: Header
    /// An item's status, beside its name.
    @ViewBuilder let marks: (StoreItem) -> Marks
    /// What you can do with an item; shown in full while the pointer is on it.
    @ViewBuilder let offer: (StoreItem, Bool) -> Offer
    /// An item's status and actions, for VoiceOver.
    let describe: (StoreItem) -> (status: String, actions: [(title: String, run: () -> Void)])
    /// What it shows when it has no items.
    @ViewBuilder let empty: Empty
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static var margin: CGFloat { 20 }
    private static var content: String { "content" }

    var body: some View {
        GeometryReader { proxy in
            let room = proxy.size.width - NSScroller.room
            let width = min(room - 2 * Self.margin, StoreColumns.maxWidth)
            let column = StoreColumns.width(in: width)
            ScrollViewReader { scroller in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        header
                        ForEach(arrangement.sections, id: \.title) { section in
                            if let title = section.title {
                                Text(title).font(.system(size: 13.5, weight: .semibold))
                                    .padding(.top, title == arrangement.sections[0].title ? 0 : arrangement.layout == .grid ? 32 : 22)
                                    .padding(.bottom, arrangement.layout == .grid ? 12 : 8)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            switch arrangement.layout {
                            case .grid:
                                StoreColumns { ForEach(section.entries) { item($0, width: column) } }
                            case .list:
                                VStack(spacing: 0) {
                                    ForEach(section.entries) { entry in
                                        item(entry, width: width)
                                            .overlay(alignment: .top) {
                                                if entry.id != section.entries[0].id { SettingsPalette.separator.frame(height: 1) }
                                            }
                                    }
                                }
                                .settingsCard()
                            }
                        }
                        if arrangement.placed.isEmpty {
                            if arrangement.waits {
                                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.top, 40)
                            } else {
                                empty.frame(maxWidth: .infinity).padding(.top, 60)
                            }
                        }
                    }
                    .frame(width: width)
                    .padding(.top, 14)
                    .padding(.bottom, 40)
                    .frame(width: room)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id(Self.content)
                    .coordinateSpace(.named("wall"))
                    .onGeometryChange(for: CGRect.self) { $0.bounds(of: .scrollView) ?? .zero } action: { visible in
                        pictures.visible = visible
                        if let page { pictures.offsets[page] = visible.minY }
                    }
                    .background { StartingOffset(y: page.flatMap { pictures.offsets[$0] } ?? 0) }
                    .animation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.3), value: arrangement.placed.map(\.id))
                }
                .id(page)
                .onChange(of: search) { scroller.scrollTo(Self.content, anchor: .top) }
                .onChange(of: revealed) { _, id in
                    guard let id else { return }
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { scroller.scrollTo(id) }
                    revealed = nil
                }
            }
        }
    }

    private func item(_ entry: StoreWallEntry, width: CGFloat) -> some View {
        StoreWallItem(entry: entry, layout: arrangement.layout, width: width, isAway: entry.id == away, isHighlighted: entry.id == highlighted,
                      open: { open(entry.item) }, marks: marks, offer: offer, describe: describe)
            .equatable()
            .id(entry.id)
            .transition(.opacity.animation(.easeOut(duration: 0.15)))
    }
}

/// One item on the wall. Only its own changes draw it again: a picture arrives or an item comes forward beside dozens of others.
private struct StoreWallItem<Marks: View, Offer: View>: View, Equatable {
    let entry: StoreWallEntry
    let layout: StoreLayout
    let width: CGFloat
    let isAway: Bool
    let isHighlighted: Bool
    let open: () -> Void
    let marks: (StoreItem) -> Marks
    let offer: (StoreItem, Bool) -> Offer
    let describe: (StoreItem) -> (status: String, actions: [(title: String, run: () -> Void)])
    @State private var hovering = false

    nonisolated static func == (one: Self, other: Self) -> Bool {
        one.entry.picture === other.entry.picture && one.entry.version == other.entry.version
            && one.entry.fallbackSymbol == other.entry.fallbackSymbol && one.width == other.width
            && one.isAway == other.isAway && one.isHighlighted == other.isHighlighted
    }

    var body: some View {
        let description = describe(entry.item)
        Group {
            switch layout {
            case .grid:
                StoreCard(picture: entry.picture, name: entry.item.name, detail: entry.item.tagline, width: width,
                          fallbackSymbol: entry.fallbackSymbol, isAway: isAway, isSelected: isHighlighted, hovering: hovering) {
                    marks(entry.item)
                    Spacer(minLength: 0)
                    offer(entry.item, hovering)
                }
                .contentShape(RoundedRectangle(cornerRadius: StoreCard<Marks>.radius))
            case .list:
                StoreRow(picture: entry.picture, name: entry.item.name, detail: entry.item.tagline, fallbackSymbol: entry.fallbackSymbol,
                         isAway: isAway, isSelected: isHighlighted, hovering: hovering) {
                    marks(entry.item)
                } offer: {
                    offer(entry.item, hovering)
                }
                .contentShape(Rectangle())
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("wall")) } action: { entry.picture.place = $0 }
        .onHover { hovering = $0 }
        .onTapGesture(perform: open)
        .help(layout == .list || entry.picture.size!.popup == nil ? entry.item.description ?? "" : "")
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(entry.item.name)
        .accessibilityValue([description.status, entry.item.tagline ?? ""].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAction(.default, open)
        .accessibilityActions {
            ForEach(description.actions, id: \.title) { Button($0.title, action: $0.run) }
        }
    }
}

/// Columns of equal width. An item goes in the shortest one, so each keeps its own height.
struct StoreColumns: Layout {
    struct Cache {
        var width: CGFloat?
        var frames: [CGRect] = []
    }

    static let gap: CGFloat = 14
    /// Wider, four columns would show pictures larger than they are.
    static let maxWidth: CGFloat = 1432

    /// The width of a column in `width`: four from 1042 points, three from 778, and so on.
    static func width(in width: CGFloat) -> CGFloat {
        let count = CGFloat(columns(in: width))
        return max(0, ((width - gap * (count - 1)) / count).rounded(.down))
    }

    static func columns(in width: CGFloat) -> Int { min(4, max(1, Int((width + gap) / (250 + gap)))) }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        arrange(subviews, in: width, cache: &cache)
        return CGSize(width: width, height: cache.frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        arrange(subviews, in: bounds.width, cache: &cache)
        for (subview, frame) in zip(subviews, cache.frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(_ subviews: Subviews, in width: CGFloat, cache: inout Cache) {
        guard cache.width != width else { return }
        let column = Self.width(in: width)
        cache.width = width
        cache.frames = Self.frames(subviews.map { $0.sizeThatFits(ProposedViewSize(width: column, height: nil)).height }, in: width)
    }

    /// Where items of these heights go in `width`.
    static func frames(_ heights: [CGFloat], in width: CGFloat) -> [CGRect] {
        let column = Self.width(in: width)
        var bottoms = Array(repeating: CGFloat(0), count: columns(in: width))
        return heights.map { height in
            let index = bottoms.firstIndex(of: bottoms.min()!)!
            defer { bottoms[index] += height + gap }
            return CGRect(x: CGFloat(index) * (column + gap), y: bottoms[index], width: column, height: height)
        }
    }
}

extension StoreColumns {
    /// The item an arrow key moves to from `place`: the next one up or down its column, or beside it the nearest in height.
    static func neighbor(of place: CGRect, towards key: KeyEquivalent, among places: [CGRect]) -> Int? {
        func nearest(_ distance: (CGRect) -> (CGFloat, CGFloat)?) -> Int? {
            places.indices.filter { distance(places[$0]) != nil }.min { distance(places[$0])! < distance(places[$1])! }
        }
        return switch key {
        case .leftArrow: nearest { $0.minX < place.minX ? (place.minX - $0.minX, abs($0.midY - place.midY)) : nil }
        case .rightArrow: nearest { $0.minX > place.minX ? ($0.minX - place.minX, abs($0.midY - place.midY)) : nil }
        case .upArrow: nearest { $0.maxY <= place.minY ? (abs($0.minX - place.minX), place.minY - $0.maxY) : nil }
        default: nearest { $0.minY >= place.maxY ? (abs($0.minX - place.minX), $0.minY - place.maxY) : nil }
        }
    }
}

/// Scrolls the scroll view around it to `y` once, before the wall is first seen, or to the end of a wall that got shorter.
private struct StartingOffset: NSViewRepresentable {
    let y: CGFloat

    func makeNSView(context: Context) -> OffsetView { OffsetView(y: y) }
    func updateNSView(_ view: OffsetView, context: Context) {}

    final class OffsetView: NSView {
        private var y: CGFloat?

        init(y: CGFloat) {
            self.y = y
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("OffsetView is created programmatically.") }

        override func layout() {
            super.layout()
            guard let y, bounds.height > 0, let scrollView = enclosingScrollView else { return }
            self.y = nil
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: min(y, max(0, bounds.height - scrollView.contentView.bounds.height))))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }
}
