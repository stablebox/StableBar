import Foundation
import Testing
@testable import StableBar

/// A bar laid out as `PlacedUnits` does, from made-up widths, to follow a drag without a window.
private struct LaidOutBar {
    let widgets: [WidgetConfiguration]
    let widths: [String: CGFloat]
    let notch: ClosedRange<CGFloat>?
    let moving: String
    var width: CGFloat = 1200
    /// How narrow each App menus widget gets.
    var minimums: [String: CGFloat] = [:]

    func layout(_ insertion: BarEditInsertion?) throws -> BarMoveLayout {
        let arranged = try insertion.map {
            try WidgetPlacement.arrangement(moving: moving, to: $0.position, before: $0.before, widgets: widgets)
        } ?? widgets
        let units = BarUnit.make(widgets: arranged, groups: [:])
        let items = units.map { BarLayoutItem(id: $0.id, position: $0.position, width: widths[$0.widgets[0].id]!,
                                                     minimumWidth: minimums[$0.widgets[0].id]) }
        let planner = AdaptiveBarPlanner(inset: 8, spacing: 8, notchSpacing: 16, notch: notch)
        return BarMoveLayout(units: units, items: items, resting: planner.plan(width: width, items: items), planner: planner, width: width,
                             margin: 0, scale: 1)
    }

    func target(at x: CGFloat, over insertion: BarEditInsertion?) throws -> BarEditInsertion {
        let layout = try layout(insertion)
        let position = try #require(WidgetPlacement.position(at: x, in: layout.spans))
        return try #require(WidgetPlacement.dropTarget(moving, on: 1, position: position, x: x, frames: layout.frames, widgets: widgets, groups: [:]))
    }
}

private func widgets(_ positions: KeyValuePairs<String, String>) throws -> [WidgetConfiguration] {
    try positions.map { id, position in
        try ConfigurationValue.object(["id": .string(id), "type": .string("text"), "text": .string(id), "position": .string(position)])
            .decoded(WidgetConfiguration.self)
    }
}

/// AppKit reports a drag again and again while the pointer rests, each time over the bar as the last report left it.
@Test(arguments: [nil, 500...700, 330...530] as [ClosedRange<CGFloat>?], ["a", "b", "d"])
func aRestingDragNeverSwingsBetweenTwoPlaces(notch: ClosedRange<CGFloat>?, moving: String) throws {
    let bar = LaidOutBar(widgets: try widgets(["a": "left", "b": "left", "c": "center", "d": "right", "e": "right"]),
                         widths: ["a": 40, "b": 180, "c": 90, "d": 25, "e": 120], notch: notch, moving: moving)
    let rightward = (0...240).map { CGFloat($0) * 5 }
    for sweep in [rightward, rightward.reversed()] {
        var insertion: BarEditInsertion?
        for x in sweep {
            let target = try bar.target(at: x, over: insertion)
            let again = try bar.target(at: x, over: target)
            #expect(target.position == again.position && target.before == again.before, "at \(x)")
            insertion = target
        }
    }
}

@Test(arguments: [false, true])
func everyPositionIsAZoneWithRoomToDropIn(notched: Bool) throws {
    let notch: ClosedRange<CGFloat>? = notched ? 500...700 : nil
    let layout = try LaidOutBar(widgets: try widgets(["a": "right", "b": "right"]), widths: ["a": 100, "b": 60], notch: notch, moving: "a").layout(nil)
    #expect(Set(layout.zones.keys) == Set(WidgetPosition.allCases))
    let zones = layout.zones.values.sorted { $0.lowerBound < $1.lowerBound }
    for (zone, next) in zip(zones, zones.dropFirst()) {
        #expect(next.lowerBound - zone.upperBound >= BarMoveLayout.zoneSpacing, "They stand apart")
    }
    #expect(zones.dropLast().allSatisfy { abs($0.upperBound - $0.lowerBound - BarMoveLayout.slotWidth) < 0.001 })
    #expect(layout.zones[.right] == 994...1192, "Room at its inner end, then its widgets where they were")
    if let notch { #expect(!zones.contains { $0.overlaps(notch) }) }
    // The pointer in a zone drops there.
    for (position, span) in layout.spans {
        #expect(WidgetPlacement.position(at: (span.lowerBound + span.upperBound) / 2, in: layout.spans) == position)
    }
}

/// A wide widget held over a crowded side moves others to More widgets, which puts another place under the pointer.
@Test(arguments: [nil, 560...640] as [ClosedRange<CGFloat>?], ["a", "b", "c"])
func aRestingDragStaysPutOnACrowdedBar(notch: ClosedRange<CGFloat>?, moving: String) throws {
    let bar = LaidOutBar(widgets: try widgets(["a": "left", "b": "left", "c": "right"]),
                         widths: notch == nil ? ["a": 500, "b": 300, "c": 360] : ["a": 300, "b": 225, "c": 520], notch: notch, moving: moving)
    var aim = BarMoveAim(), insertion: BarEditInsertion?, places: Set<String> = []
    for x in (0...240).map({ CGFloat($0) * 5 }) {
        let target = aim.steady(try bar.target(at: x, over: insertion), at: x)
        let again = aim.steady(try bar.target(at: x, over: target), at: x)
        #expect(target.position == again.position && target.before == again.before, "at \(x)")
        insertion = target
        places.insert(target.position.rawValue)
    }
    #expect(places.count == 5, "It still goes everywhere")
}

@Test func anAimChangesOnlyOnceThePointerMovesOn() {
    func place(_ position: WidgetPosition, on displayID: Int = 1) -> BarEditInsertion {
        BarEditInsertion(displayID: displayID, position: position, before: nil, index: 0, x: 0)
    }
    var aim = BarMoveAim()
    #expect(aim.steady(place(.left), at: 100) == place(.left))
    #expect(aim.steady(place(.center), at: 102) == place(.left))
    #expect(aim.steady(place(.center), at: 104) == place(.center))
    #expect(aim.steady(place(.left), at: 104) == place(.center))
    #expect(aim.steady(place(.right, on: 2), at: 104) == place(.right, on: 2), "Another display's bar is another place")
}

@Test(arguments: [nil, 560...640, 700...800] as [ClosedRange<CGFloat>?])
func everyZoneOnACrowdedBarCanBeReached(notch: ClosedRange<CGFloat>?) throws {
    for places in [["a": "left", "b": "left", "c": "right"], ["a": "left", "b": "center", "c": "right"], ["a": "notchLeft", "b": "notchRight", "c": "right"]] {
        let bar = LaidOutBar(widgets: try ["a", "b", "c"].flatMap { try widgets([$0: places[$0]!]) }, widths: ["a": 500, "b": 300, "c": 360],
                             notch: notch, moving: "c")
        let layout = try bar.layout(nil)
        #expect(Set(layout.spans.keys) == Set(WidgetPosition.allCases))
        for (position, span) in layout.spans {
            let middle = (span.lowerBound + span.upperBound) / 2
            #expect((0...1200).contains(middle))
            #expect(WidgetPlacement.position(at: middle, in: layout.spans) == position, "\(places)")
        }
    }
}

/// The left zone gives up its room before the empty center does.
@Test(arguments: [(1400, 838, 22), (1330, 808, 22), (1200, 798, 0)] as [(CGFloat, CGFloat, CGFloat)])
func zonesHideNoWidgetOnACrowdedBar(width: CGFloat, left: CGFloat, center: CGFloat) throws {
    let bar = LaidOutBar(widgets: try widgets(["a": "left", "b": "left", "c": "right"]), widths: ["a": 500, "b": 300, "c": 360], notch: nil,
                         moving: "c", width: width)
    let layout = try bar.layout(nil)
    for (position, expected) in [(WidgetPosition.left, left), (.center, center)] {
        let zone = try #require(layout.zones[position])
        #expect(abs(zone.upperBound - zone.lowerBound - expected) < 0.001)
    }
    #expect(layout.plan.overflow.isEmpty)
    #expect(layout.frames.count == 3)
    #expect(Set(layout.zones.keys) == Set(WidgetPosition.allCases))
}

/// App menus give up their last menus to widgets that need the room, but not to the zones.
@Test(arguments: [(400, 400), (500, 500), (700, 536)] as [(CGFloat, CGFloat)])
func zonesShrinkNoAppMenus(menus: CGFloat, resting: CGFloat) throws {
    let bar = LaidOutBar(widgets: try widgets(["menus": "left", "b": "right"]), widths: ["menus": menus, "b": 100], notch: 560...640, moving: "b",
                         minimums: ["menus": 200])
    let layout = try bar.layout(nil)
    #expect(layout.frames["menus"]?.width == resting)
    #expect(Set(layout.zones.keys) == Set(WidgetPosition.allCases))
    for (position, span) in layout.spans {
        #expect(WidgetPlacement.position(at: (span.lowerBound + span.upperBound) / 2, in: layout.spans) == position)
    }
}
