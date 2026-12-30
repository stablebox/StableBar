import Foundation

/// Shared by Customize and editing directly on the bar. The insertion anchor is in the
/// original list; dropping on a group inserts before the whole group.
enum WidgetPlacement {
    static let destinations = WidgetPosition.allCases

    static func positions(widgets: [WidgetConfiguration], hasNotchedDisplay: Bool) -> [WidgetPosition] {
        let usesNotch = hasNotchedDisplay || widgets.contains { [.notchLeft, .notchRight].contains($0.position) }
        return WidgetPosition.allCases.filter { position in
            usesNotch || ![.notchLeft, .notchRight].contains(position)
        }
    }

    /// Where a widget dropped at `x` lands among `frames`; the dragged widget is never an anchor.
    static func dropTarget(_ id: String, on displayID: Int, position: WidgetPosition, x: CGFloat,
                           frames: [String: CGRect], widgets: [WidgetConfiguration],
                           groups: [String: WidgetGroupConfiguration]) -> BarEditInsertion? {
        guard let moving = widgets.first(where: { $0.id == id }) else { return nil }
        let remaining = widgets.filter {
            $0.position == position && !moving.movesWith($0)
        }
        let units = BarUnit.make(widgets: remaining, groups: groups)
        var index = 0
        var end: CGFloat = 8
        for unit in units {
            let bounds = unit.widgets.compactMap { frames[$0.id] }.reduce(CGRect.null) { $0.union($1) }
            guard !bounds.isNull else { index += unit.widgets.count; continue }
            if x < bounds.midX {
                return BarEditInsertion(displayID: displayID, position: position, before: unit.widgets[0].id,
                                        index: index, x: bounds.minX - 3)
            }
            end = bounds.maxX + 3
            index += unit.widgets.count
        }
        return BarEditInsertion(displayID: displayID, position: position, before: nil, index: remaining.count, x: end)
    }

    /// The position whose span on the bar is nearest to `x`, the first of two as near: in a dictionary's order, a drag
    /// resting between them could swing from one to the other.
    static func position(at x: CGFloat, in spans: [WidgetPosition: ClosedRange<CGFloat>]) -> WidgetPosition? {
        WidgetPosition.allCases.filter { spans[$0] != nil }
            .min { distance(from: x, to: spans[$0]!) < distance(from: x, to: spans[$1]!) }
    }

    private static func distance(from x: CGFloat, to span: ClosedRange<CGFloat>) -> CGFloat {
        max(span.lowerBound - x, x - span.upperBound, 0)
    }

    static func destination(selectedID: String?, widgets: [WidgetConfiguration]) -> WidgetPosition {
        widgets.first { $0.id == selectedID }?.position ?? .right
    }

    static func addAnchor(at position: WidgetPosition, widgets: [WidgetConfiguration]) -> String? {
        [.right, .notchLeft].contains(position) ? widgets.first { $0.position == position }?.id : nil
    }

    static func insertionIndex(at position: WidgetPosition, before anchor: String?, widgets: [WidgetConfiguration]) -> Int {
        if let target = widgets.first(where: { $0.id == anchor && $0.position == position }) {
            return widgets.firstIndex(where: target.movesWith)!
        }
        return widgets.lastIndex { $0.position == position }.map { $0 + 1 } ?? widgets.endIndex
    }

    static func move(_ id: String, by offset: Int, widgets: [WidgetConfiguration],
                     listed: (WidgetConfiguration) -> Bool = { _ in true }) throws -> [ConfigurationEdit] {
        edits(from: widgets, to: try arrangement(moving: id, by: offset, widgets: widgets, listed: listed))
    }

    static func move(_ id: String, to position: WidgetPosition, before anchor: String? = nil,
                     widgets: [WidgetConfiguration]) throws -> [ConfigurationEdit] {
        edits(from: widgets, to: try arrangement(moving: id, to: position, before: anchor, widgets: widgets))
    }

    /// `listed` picks the widgets the surface shows. A move steps over the others and leaves them in place.
    static func arrangement(moving id: String, by offset: Int, widgets: [WidgetConfiguration],
                            listed: (WidgetConfiguration) -> Bool = { _ in true }) throws -> [WidgetConfiguration] {
        guard let widget = widgets.first(where: { $0.id == id }) else {
            throw CommandFailure(message: "This widget is no longer available.")
        }
        let moves = widget.movesWith
        let section = widgets.filter { $0.position == widget.position && (moves($0) || listed($0)) }
        guard let start = section.firstIndex(where: moves) else { return widgets }
        // A pill draws at its first member, and one that takes others can have a spacer between its members.
        if offset < 0, let previous = section.indices[..<start].last(where: { section.firstIndex(where: section[$0].movesWith) == $0 }) {
            return try arrangement(moving: id, to: widget.position, before: section[previous].id, widgets: widgets)
        }
        let after = { (other: WidgetConfiguration) in !moves(other) && section.firstIndex(where: other.movesWith)! > start }
        if offset > 0, let nextIndex = section[start...].firstIndex(where: after) {
            let next = section[nextIndex]
            let following = section[(nextIndex + 1)...].first { after($0) && (next.group == nil || $0.group != next.group) }
            return try arrangement(moving: id, to: widget.position, before: following?.id, widgets: widgets)
        }
        return widgets
    }

    static func arrangement(moving id: String, to position: WidgetPosition, before anchor: String? = nil,
                            widgets: [WidgetConfiguration]) throws -> [WidgetConfiguration] {
        guard let widget = widgets.first(where: { $0.id == id }) else {
            throw CommandFailure(message: "This widget is no longer available.")
        }
        let moving = widgets.filter(widget.movesWith)
        let movingIDs = Set(moving.map(\.id))
        if let anchor, movingIDs.contains(anchor), moving.allSatisfy({ $0.position == position }) { return widgets }
        var remaining = widgets.filter { !movingIDs.contains($0.id) }
        let insertion = insertionIndex(at: position, before: anchor, widgets: remaining)
        remaining.insert(contentsOf: moving.map { widget in
            var widget = widget
            widget.position = position
            return widget
        }, at: insertion)
        return remaining
    }

    /// Moves `id` before `anchor` among the members of `group`, or after the last of them. The members trade the places in
    /// the list they already take, so nothing outside the group moves; a group with a pill in each position reorders only
    /// the pill in `id`'s position.
    static func reordering(_ id: String, inGroup group: String, before anchor: String?, widgets: [WidgetConfiguration],
                           groups: [String: WidgetGroupConfiguration]) throws -> [ConfigurationEdit] {
        edits(from: widgets, to: try arrangement(reordering: id, inGroup: group, before: anchor, widgets: widgets, groups: groups))
    }

    /// Moves `id` `delta` places among the members of `group`, stopping at the pill's ends.
    static func movingInGroup(_ id: String, by delta: Int, widgets: [WidgetConfiguration],
                              groups: [String: WidgetGroupConfiguration]) throws -> [ConfigurationEdit] {
        edits(from: widgets, to: try arrangement(movingInGroup: id, by: delta, widgets: widgets, groups: groups))
    }

    static func arrangement(reordering id: String, inGroup group: String, before anchor: String?, widgets: [WidgetConfiguration],
                            groups: [String: WidgetGroupConfiguration]) throws -> [WidgetConfiguration] {
        let (slots, widget) = try memberSlots(of: id, inGroup: group, widgets: widgets, groups: groups)
        var members = slots.map { widgets[$0] }.filter { $0.id != id }
        members.insert(widget, at: anchor.flatMap { anchor in members.firstIndex { $0.id == anchor } } ?? members.endIndex)
        return filling(slots, with: members, in: widgets)
    }

    static func arrangement(movingInGroup id: String, by delta: Int, widgets: [WidgetConfiguration],
                            groups: [String: WidgetGroupConfiguration]) throws -> [WidgetConfiguration] {
        guard let group = widgets.first(where: { $0.id == id })?.group else {
            throw CommandFailure(message: "This widget isn’t in a group.")
        }
        let (slots, widget) = try memberSlots(of: id, inGroup: group, widgets: widgets, groups: groups)
        var members = slots.map { widgets[$0] }
        let index = members.firstIndex { $0.id == id }!
        members.remove(at: index)
        members.insert(widget, at: min(max(index + delta, 0), members.endIndex))
        return filling(slots, with: members, in: widgets)
    }

    /// The list indices of the pill `id` is in, the members of `group` that share its position when the group has a pill
    /// in each.
    private static func memberSlots(of id: String, inGroup group: String, widgets: [WidgetConfiguration],
                                    groups: [String: WidgetGroupConfiguration]) throws -> (slots: [Int], widget: WidgetConfiguration) {
        guard let widget = widgets.first(where: { $0.id == id }), widget.group == group else {
            throw CommandFailure(message: "This widget is no longer in the group.")
        }
        let perPosition = groups[group]?.hasPillPerPosition == true
        return (widgets.indices.filter { widgets[$0].group == group && (!perPosition || widgets[$0].position == widget.position) }, widget)
    }

    private static func filling(_ slots: [Int], with members: [WidgetConfiguration], in widgets: [WidgetConfiguration]) -> [WidgetConfiguration] {
        var arranged = widgets
        for (slot, member) in zip(slots, members) { arranged[slot] = member }
        return arranged
    }

    /// `widgets` with `id` in `group`, or in none, in `position` before `anchor`, as a drop that also takes it into or out
    /// of a group places it. Joining puts it beside the pill's members, before `anchor` when that's one of them, else
    /// after the last, so the pill keeps its place.
    static func arrangement(placing id: String, inGroup group: String?, at position: WidgetPosition, before anchor: String?,
                            widgets: [WidgetConfiguration], groups: [String: WidgetGroupConfiguration]) throws -> [WidgetConfiguration] {
        guard var widget = widgets.first(where: { $0.id == id }) else {
            throw CommandFailure(message: "This widget is no longer available.")
        }
        widget.ownGroup = group
        widget.joinedGroup = nil
        widget.position = position
        var placed = widgets.map { $0.id == id ? widget : $0 }
        guard let group else { return try arrangement(moving: id, to: position, before: anchor, widgets: placed) }
        placed.removeAll { $0.id == id }
        let perPosition = groups[group]?.hasPillPerPosition == true
        let members = placed.indices.filter { placed[$0].group == group && (!perPosition || placed[$0].position == position) }
        let index = members.first { placed[$0].id == anchor } ?? members.last.map { $0 + 1 }
            ?? insertionIndex(at: position, before: anchor, widgets: placed)
        placed.insert(widget, at: index)
        return placed
    }

    /// When `id` leaves `group` as the first member of its pill, the reorder that brings the next member up beside it, so
    /// the pill keeps its place on the bar and `id` sits just before it.
    static func keepingPillAnchor(leaving id: String, group: String, widgets: [WidgetConfiguration],
                                  groups: [String: WidgetGroupConfiguration]) -> [ConfigurationEdit] {
        guard let widget = widgets.first(where: { $0.id == id }) else { return [] }
        let perPosition = groups[group]?.hasPillPerPosition == true
        let members = widgets.filter { $0.group == group && (!perPosition || $0.position == widget.position) }
        guard members.first?.id == id, members.count > 1 else { return [] }
        return placing([members[1].id], after: id, widgets: widgets)
    }

    /// The reorder that puts `ids`, in their order, right after `anchor`, or nothing when they're already there.
    static func placing(_ ids: [String], after anchor: String, widgets: [WidgetConfiguration]) -> [ConfigurationEdit] {
        var order = widgets.map(\.id).filter { !ids.contains($0) }
        guard let index = order.firstIndex(of: anchor) else { return [] }
        order.insert(contentsOf: ids.filter { id in widgets.contains { $0.id == id } }, at: index + 1)
        return order == widgets.map(\.id) ? [] : [ConfigurationEdit(action: .reorder, ids: order)]
    }

    /// The edits that turn `widgets` into `arrangement`: the positions that change, and the order when it does.
    static func edits(from widgets: [WidgetConfiguration], to arrangement: [WidgetConfiguration]) -> [ConfigurationEdit] {
        var edits = arrangement.filter { widget in widgets.first { $0.id == widget.id }!.position != widget.position }.map {
            ConfigurationEdit(action: .set, id: $0.id, properties: ["position": .string($0.position.rawValue)])
        }
        let ids = arrangement.map(\.id)
        if ids != widgets.map(\.id) { edits.append(ConfigurationEdit(action: .reorder, ids: ids)) }
        return edits
    }
}
