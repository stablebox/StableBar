import Foundation

/// A display's bar while a widget is moved on it without edit mode, laid out as edit mode does: every position is a zone
/// a drop can go to, with the room edit mode's + takes at its inner end.
struct BarMoveLayout: Equatable {
    /// How wide a +'s slot is, and the room between two zones.
    static let slotWidth: CGFloat = 22
    static let zoneSpacing: CGFloat = 10
    /// The room between the lines that stand for empty zones on a crowded bar.
    private static let lineSpacing: CGFloat = 12

    let plan: AdaptiveBarPlan
    /// Each position's zone, in the planner's coordinates.
    private(set) var zones: [WidgetPosition: ClosedRange<CGFloat>] = [:]
    /// The zones across the bar's window, which drags aim at.
    private(set) var spans: [WidgetPosition: ClosedRange<CGFloat>] = [:]
    /// The unit each widget on the bar is in, across the bar's window, by the widget's ID.
    private(set) var frames: [String: CGRect] = [:]

    /// `resting` is the bar's plan without zones. `margin` and `scale` take the planner's coordinates to the window's.
    init(units: [BarUnit], items: [BarLayoutItem], resting: AdaptiveBarPlan, planner: AdaptiveBarPlanner, width: CGFloat,
         margin: CGFloat, scale: CGFloat) {
        let filled = Self.extents(of: items, in: resting)
        let empty = WidgetPosition.allCases.filter { position in filled[position].map { $0.upperBound - $0.lowerBound < Self.slotWidth } ?? true }
        var roomy = planner
        roomy.positionSpacing = Self.zoneSpacing
        // No widget shrinks or moves to More widgets for the slots: a crowded bar has them only in its empty positions.
        let open = [WidgetPosition.allCases, empty].lazy.map { positions in
            let items = Self.adding(slotsIn: positions, to: items)
            return (items, roomy.plan(width: width, items: items))
        }.first { _, plan in
            items.allSatisfy { item in
                guard let before = resting.placements[item.id], !item.isSpacer, item.minimumWidth == nil else { return true }
                return plan.placements[item.id].map { $0.width > min(before.width, item.width) - 0.5 } ?? false
            }
        }
        if var (items, plan) = open {
            // Edit mode draws no dividers between its zones either.
            plan.dividers = [:]
            self.plan = plan
            zones = Self.extents(of: items, in: plan)
        } else {
            // Without room for those either, an empty zone is only a line.
            plan = resting
            let lines = Self.adding(slotsIn: WidgetPosition.allCases, width: 0, to: [])
            let places = Self.extents(of: lines, in: planner.plan(width: width, items: lines)).mapValues(\.lowerBound)
            zones = filled
            for segment in resting.segments { Self.addLines(to: &zones, in: segment, near: places) }
        }
        spans = zones.mapValues { margin + $0.lowerBound * scale...margin + $0.upperBound * scale }
        for unit in units {
            guard let placement = plan.placements[unit.id] else { continue }
            let frame = CGRect(x: margin + placement.x * scale, y: 0, width: placement.width * scale, height: 1)
            for widget in unit.widgets { frames[widget.id] = frame }
        }
    }

    static func slotID(_ position: WidgetPosition) -> String { "slot:\(position.rawValue)" }

    /// `items` with a slot at the inner end of each of `positions`: first on the right and left of the notch, last elsewhere.
    static func adding(slotsIn positions: [WidgetPosition], width: CGFloat = slotWidth, to items: [BarLayoutItem]) -> [BarLayoutItem] {
        WidgetPosition.allCases.flatMap { position in
            let widgets = items.filter { $0.position == position }
            guard positions.contains(position) else { return widgets }
            let slot = BarLayoutItem(id: slotID(position), position: position, width: width, canOverflow: false)
            return [.right, .notchLeft].contains(position) ? [slot] + widgets : widgets + [slot]
        }
    }

    /// Adds a line to `zones` for each empty position in `segment`, as near its place on an empty bar as the filled zones
    /// around it allow. Those give up their ends when there's too little between them to tell the lines apart.
    private static func addLines(to zones: inout [WidgetPosition: ClosedRange<CGFloat>], in segment: BarSegment, near places: [WidgetPosition: CGFloat]) {
        for run in segment.positions.split(whereSeparator: { zones[$0] != nil }) {
            let previous = segment.positions[..<run.startIndex].last, next = segment.positions[run.endIndex...].first
            let before = previous.flatMap { zones[$0] }, after = next.flatMap { zones[$0] }
            var start = before?.upperBound ?? segment.span.lowerBound, end = after?.lowerBound ?? segment.span.upperBound
            let missing = max(lineSpacing * CGFloat(run.count) - (end - start), 0) / (before == nil || after == nil ? 1 : 2)
            if let before { start = max(start - missing, (before.lowerBound + before.upperBound) / 2) }
            if let after { end = min(end + missing, (after.lowerBound + after.upperBound) / 2) }
            let spacing = min(lineSpacing, (end - start) / CGFloat(run.count))
            var line = start - spacing / 2
            for (index, position) in run.enumerated() {
                let last = end - spacing * (CGFloat(run.count - 1 - index) + 0.5)
                line = min(max(places[position] ?? line, line + spacing), last)
                zones[position] = line...line
            }
            if let previous, let before { zones[previous] = before.lowerBound...start }
            if let next, let after { zones[next] = end...after.upperBound }
        }
    }

    /// From the first to the last of `items` that `plan` places in each position.
    private static func extents(of items: [BarLayoutItem], in plan: AdaptiveBarPlan) -> [WidgetPosition: ClosedRange<CGFloat>] {
        items.reduce(into: [:]) { extents, item in
            guard let placement = plan.placements[item.id] else { return }
            let extent = extents[item.position] ?? placement.x...placement.x + placement.width
            extents[item.position] = min(extent.lowerBound, placement.x)...max(extent.upperBound, placement.x + placement.width)
        }
    }
}

/// Steadies where a drag would drop. Each place it goes over lays the bar out anew, which on a crowded bar can put another
/// place under a pointer that didn't move, so the next change waits until the pointer moves on.
struct BarMoveAim {
    static let travel: CGFloat = 4

    private var last: (target: BarEditInsertion, x: CGFloat)?

    /// Where a drag at `x` drops, when the bar as it's laid out now has `target` there.
    mutating func steady(_ target: BarEditInsertion, at x: CGFloat) -> BarEditInsertion {
        if let last, last.target.displayID == target.displayID, abs(x - last.x) < Self.travel { return last.target }
        if last?.target != target { last = (target, x) }
        return target
    }
}
