import Foundation
import Testing
@testable import StableBar

private let pairAndC = #"""
{"groups":{"pair":{}},"widgets":[
  {"id":"a","type":"text","text":"A","position":"right","group":"pair"},
  {"id":"b","type":"text","text":"B","position":"right","group":"pair"},
  {"id":"c","type":"text","text":"C","position":"right"},
  {"id":"e","type":"text","text":"E","position":"left"}
]}
"""#

private let glassClocks = #"""
{"theme":{"id":"glass"},"widgets":[
  {"id":"time","type":"clock","position":"right"},
  {"id":"note","type":"text","text":"Note","position":"right"},
  {"id":"date","type":"clock","position":"right"}
],
 "profiles":[{"name":"Glass edits","when":{"theme":"glass"},"configuration":{"bar":{"height":30}}}]}
"""#

@MainActor private func ids(_ bar: GroupingFixture, in position: WidgetPosition) -> [String] {
    bar.widgets.filter { $0.position == position }.map(\.id)
}

@MainActor private func glassEdits(_ bar: GroupingFixture) throws -> ConfigurationValue? {
    try bar.fixture.document()["profiles"]?.decoded([[String: ConfigurationValue]].self)
        .first { $0["name"] == .string("Glass edits") }?["configuration"]
}

// MARK: - Resetting a theme's grouping

@MainActor @Test func resettingTheThemesGroupingTakesBackOnlyItsGroupingEdits() throws {
    let bar = try GroupingFixture(glassClocks)
    defer { bar.close() }
    let editor = ConfigurationEditor(store: bar.store)
    editor.breakOut("time")
    editor.add("note", to: "time")
    #expect(bar.groups() == ["time": "-", "note": "time", "date": "time"])
    #expect(GroupProvenance(store: bar.store).summary.customizations == 2)

    editor.resetThemeGrouping()
    #expect(editor.error == nil)
    #expect(bar.groups() == ["time": "time", "note": "-", "date": "time"])
    #expect(try glassEdits(bar) == .object(["bar": .object(["height": .number(30)])]))
    #expect(GroupProvenance(store: bar.store).summary.customizations == 0)
    #expect(bar.store.customizationHistory.undoSteps.count == 3)
    try bar.store.customizationHistory.undo()
    #expect(bar.groups() == ["time": "-", "note": "time", "date": "time"])
}

@MainActor @Test func resettingOneThemeGroupLeavesTheThemesOtherGroupingEdits() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"glass"},"widgets":[
      {"id":"time","type":"clock","position":"right"},
      {"id":"date","type":"clock","position":"right"},
      {"id":"note","type":"text","text":"Note","position":"right"},
      {"id":"ws","type":"workspaces","position":"left"},
      {"id":"cpu","type":"text","text":"CPU","position":"left"}
    ],
     "profiles":[{"name":"Glass edits","when":{"theme":"glass"},"configuration":{"bar":{"height":30}}}]}
    """#)
    defer { bar.close() }
    let editor = ConfigurationEditor(store: bar.store)
    editor.breakOut("time")
    editor.add("note", to: "time")
    editor.add("cpu", to: "spaces")
    editor.updateMembers(of: "spaces", to: [WidgetGroupMember(type: "workspaces", role: nil, id: nil),
                                            WidgetGroupMember(type: nil, role: nil, id: "cpu")])
    #expect(editor.error == nil)
    #expect(bar.groups() == ["time": "-", "date": "time", "note": "time", "ws": "spaces", "cpu": "spaces"])
    #expect(GroupProvenance(store: bar.store).regrouped == ["time", "spaces"])

    editor.resetThemeGrouping(group: "time")
    #expect(editor.error == nil)
    #expect(bar.groups() == ["time": "time", "date": "time", "note": "-", "ws": "spaces", "cpu": "spaces"])
    let provenance = GroupProvenance(store: bar.store)
    #expect(provenance.regrouped == ["spaces"])
    #expect(provenance.summary.customizations == 2)
    let edits = try #require(try glassEdits(bar)?.decoded([String: ConfigurationValue].self))
    #expect(edits["bar"] == .object(["height": .number(30)]))
    #expect(edits["widgetOverrides"] == .object(["cpu": .object(["group": .string("spaces")])]))
    #expect(edits["groups"] == .object(["spaces": .object(["members": .array([.object(["type": .string("workspaces")]),
                                                                            .object(["id": .string("cpu")])])])]))
    try bar.store.customizationHistory.undo()
    #expect(bar.groups() == ["time": "-", "date": "time", "note": "time", "ws": "spaces", "cpu": "spaces"])
}

@MainActor @Test func resettingAPausedThemesGroupingResumesIt() throws {
    let bar = try GroupingFixture(glassClocks)
    defer { bar.close() }
    let editor = ConfigurationEditor(store: bar.store)
    editor.setThemeGrouping(false)
    #expect(bar.groups() == ["time": "-", "note": "-", "date": "-"])
    editor.resetThemeGrouping()
    #expect(bar.groups() == ["time": "time", "note": "-", "date": "time"])
    #expect(try glassEdits(bar) == .object(["bar": .object(["height": .number(30)])]))
}

@MainActor @Test func resettingAThemesGroupingWithNothingChangedOrWhileEditingAProfileChangesNothing() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"glass"},"profiles":[{"name":"night","configuration":{}}],"widgets":[{"id":"time","type":"clock","position":"right"}]}
    """#)
    defer { bar.close() }
    #expect(try bar.grouping.resettingThemeGrouping().isEmpty)
    ConfigurationEditor(store: bar.store).editBar(for: "night")
    #expect(throws: CommandFailure.self) { try bar.grouping.resettingThemeGrouping() }
}

// MARK: - Breaking out and joining in one step

@MainActor @Test func breakingOutAndMovingIsOneUndoStepThatPlacesTheWidget() throws {
    let bar = try GroupingFixture(pairAndC)
    defer { bar.close() }
    let editor = ConfigurationEditor(store: bar.store)
    editor.breakOutAndMove("b", to: .left, before: "e")
    #expect(editor.error == nil)
    #expect(bar.groups() == ["a": "pair", "b": "-", "c": "-", "e": "-"])
    #expect(ids(bar, in: .left) == ["b", "e"])
    #expect(ids(bar, in: .right) == ["a", "c"])
    #expect(bar.store.customizationHistory.undoSteps.count == 1)
    try bar.store.customizationHistory.undo()
    #expect(bar.groups() == ["a": "pair", "b": "pair", "c": "-", "e": "-"])
    #expect(ids(bar, in: .right) == ["a", "b", "c"])
}

@MainActor @Test func breakingOutOfAThemesRuleAndMovingKeepsThePillWhereItWas() throws {
    let bar = try GroupingFixture(glassClocks)
    defer { bar.close() }
    let editor = ConfigurationEditor(store: bar.store)
    editor.breakOutAndMove("time", to: .right, before: nil)
    #expect(editor.error == nil)
    #expect(bar.groups() == ["time": "-", "note": "-", "date": "time"])
    // The pill was drawn where `time` was, so `date` takes its place and `time` goes last.
    #expect(ids(bar, in: .right) == ["date", "note", "time"])
    #expect(bar.store.customizationHistory.undoSteps.count == 1)
}

@MainActor @Test func joiningAndPlacingPutsTheWidgetBeforeItsAnchorOrLastInOneUndoStep() throws {
    let bar = try GroupingFixture(pairAndC)
    defer { bar.close() }
    let editor = ConfigurationEditor(store: bar.store)
    editor.joinAndPlace("c", group: "pair", before: "b")
    #expect(editor.error == nil)
    #expect(bar.groups()["c"] == "pair")
    #expect(ids(bar, in: .right) == ["a", "c", "b"])
    #expect(bar.store.customizationHistory.undoSteps.count == 1)

    // A widget from another position moves to the group's and goes after its last member.
    editor.joinAndPlace("e", group: "pair", before: nil)
    #expect(bar.groups()["e"] == "pair")
    #expect(ids(bar, in: .left).isEmpty)
    #expect(ids(bar, in: .right) == ["a", "c", "b", "e"])
    #expect(bar.store.customizationHistory.undoSteps.count == 2)
}

// MARK: - What the editor shows after a change

@MainActor @Test func makingAGroupMineAndFusingShowTheGroupTheyMake() throws {
    let tonal = try GroupingFixture(#"""
    {"theme":{"id":"tonal"},"widgets":[{"id":"time","type":"clock","position":"right"},{"id":"note","type":"text","text":"Note","position":"left"}]}
    """#)
    defer { tonal.close() }
    let editor = ConfigurationEditor(store: tonal.store)
    editor.adopt("clock")
    #expect(editor.barItem == .group)
    #expect(editor.selectedGroup == "group")
    #expect(editor.groupTab == .members)

    let bar = try GroupingFixture(pairAndC)
    defer { bar.close() }
    let fusing = ConfigurationEditor(store: bar.store)
    fusing.groupTab = .style
    fusing.perform(.fuseNewGroup(id: "e", with: "c"), subject: .widget(id: "e", sourceGroup: nil, position: .left), on: .laptop)
    let group = try #require(bar.groups()["c"])
    #expect(group != "-" && bar.groups()["e"] == group)
    #expect(fusing.barItem == .group)
    #expect(fusing.selectedGroup == group)
    #expect(fusing.groupTab == .members)
}

@MainActor @Test func mergingShowsTheGroupThatTookTheOthersWidgets() throws {
    let bar = try GroupingFixture(#"""
    {"groups":{"p":{},"q":{}},"widgets":[
      {"id":"a","type":"text","text":"A","position":"right","group":"p"},
      {"id":"b","type":"text","text":"B","position":"right","group":"q"}
    ]}
    """#)
    defer { bar.close() }
    let editor = ConfigurationEditor(store: bar.store)
    editor.perform(.mergeGroups(source: "p", from: .right, into: "q", position: .right), subject: .group(id: "p", position: .right), on: .laptop)
    #expect(editor.error == nil)
    #expect(bar.groups() == ["a": "q", "b": "q"])
    #expect(editor.selectedGroup == "q")
    #expect(bar.store.customizationHistory.undoSteps.count == 1)
}

@MainActor @Test func mergingOnAScreenWithItsOwnLayoutMovesThePillDraggedThere() throws {
    let bar = try GroupingFixture(#"""
    {"groups":{"rest":{"members":[{"others":true}]},"mine":{}},
     "screens":{"monitor":{"layout":{"left":["b","m"],"right":["a"]}}},"widgets":[
      {"id":"a","type":"text","text":"A","position":"left"},
      {"id":"m","type":"text","text":"M","position":"left","group":"mine"},
      {"id":"b","type":"text","text":"B","position":"right"}
    ]}
    """#)
    defer { bar.close() }
    #expect(bar.groups() == ["a": "rest", "m": "mine", "b": "rest"])
    let editor = ConfigurationEditor(store: bar.store)
    editor.perform(.mergeGroups(source: "rest", from: .right, into: "mine", position: .left), subject: .group(id: "rest", position: .right), on: .monitor)
    #expect(editor.error == nil)
    // The monitor's right pill holds A, though the shared layout has B on the right.
    #expect(bar.groups() == ["a": "mine", "m": "mine", "b": "rest"])
}

@MainActor @Test func aSelectedGroupStaysSelectedWhileOneOfItsWidgetsShows() throws {
    let bar = try GroupingFixture(pairAndC)
    defer { bar.close() }
    let editor = ConfigurationEditor(store: bar.store)
    editor.showGroup("missing")
    #expect(editor.barItem != .group)
    editor.showGroup("pair")
    #expect(editor.selectedGroup == "pair")
    editor.groupTab = .behavior
    editor.showGroup("pair")
    #expect(editor.groupTab == .behavior)
}

// MARK: - Dropping on the list

@Test func droppingOnTheListsRowsMeansWhatTheRowSays() {
    let a = GroupDragStateMachine.Subject.widget(id: "a", sourceGroup: "pair", position: .right)
    let c = GroupDragStateMachine.Subject.widget(id: "c", sourceGroup: nil, position: .right)
    let pair = GroupDragStateMachine.Subject.group(id: "pair", position: .right)
    let header = ListDrop.Row.group("pair", position: .right, first: "a")
    let other = ListDrop.Row.group("other", position: .left, first: "x")

    // A member reorders inside its pill, and leaves it between units.
    #expect(ListDrop.action(for: a, on: .member("b", group: "pair", position: .right), onto: false)
        == .reorderInside(id: "a", group: "pair", before: "b"))
    #expect(ListDrop.action(for: a, on: .member("a", group: "pair", position: .right), onto: false) == nil)
    // A member dropped in its group's pill in another position moves there and stays in the group as it was.
    #expect(ListDrop.action(for: a, on: .member("l", group: "pair", position: .left), onto: false)
        == .moveStandalone(id: "a", position: .left, before: "l"))
    #expect(ListDrop.action(for: a, on: .standalone("c", position: .right), onto: false)
        == .breakOut(id: "a", fromGroup: "pair", position: .right, before: "c"))
    #expect(ListDrop.action(for: a, on: .end(.left), onto: false) == .breakOut(id: "a", fromGroup: "pair", position: .left, before: nil))
    #expect(ListDrop.action(for: a, on: header, onto: true) == nil)
    #expect(ListDrop.action(for: a, on: other, onto: true) == .joinGroup(id: "a", group: "other", position: .left, before: nil))

    // A standalone widget joins a pill, starts one with another widget, or moves.
    #expect(ListDrop.action(for: c, on: header, onto: true) == .joinGroup(id: "c", group: "pair", position: .right, before: nil))
    #expect(ListDrop.action(for: c, on: header, onto: false) == .moveStandalone(id: "c", position: .right, before: "a"))
    #expect(ListDrop.action(for: c, on: .member("b", group: "pair", position: .right), onto: false)
        == .joinGroup(id: "c", group: "pair", position: .right, before: "b"))
    #expect(ListDrop.action(for: c, on: .standalone("e", position: .left), onto: true) == .fuseNewGroup(id: "c", with: "e"))
    #expect(ListDrop.action(for: c, on: .standalone("c", position: .right), onto: true) == nil)

    // A whole pill moves, or merges into another, never into itself or between its own members.
    #expect(ListDrop.action(for: pair, on: other, onto: true) == .mergeGroups(source: "pair", from: .right, into: "other", position: .left))
    #expect(ListDrop.action(for: pair, on: other, onto: false) == .moveGroup(id: "pair", position: .left, before: "x"))
    #expect(ListDrop.action(for: pair, on: header, onto: true) == nil)
    #expect(ListDrop.action(for: pair, on: .member("b", group: "pair", position: .right), onto: false) == nil)
    #expect(ListDrop.action(for: pair, on: .end(.center), onto: false) == .moveGroup(id: "pair", position: .center, before: nil))
}

@MainActor @Test func aDragsPayloadNamesAWidgetOrItsWholePill() throws {
    let bar = try GroupingFixture(pairAndC)
    defer { bar.close() }
    let widgets = bar.widgets
    let session = WidgetDragSession()
    #expect(GroupDragStateMachine.Subject(session.begin("a"), widgets: widgets) == .widget(id: "a", sourceGroup: "pair", position: .right))
    #expect(GroupDragStateMachine.Subject(session.begin("a", group: "pair"), widgets: widgets) == .group(id: "pair", position: .right))
    #expect(GroupDragStateMachine.Subject(session.begin("gone"), widgets: widgets) == nil)
}

// MARK: - The stage's drag

@MainActor @Test func restingOnAWidgetArmsAFusionThatADropCommits() async throws {
    let drag = GroupDragController()
    let session = WidgetDragSession()
    let payload = session.begin("a")
    let subject = GroupDragStateMachine.Subject.widget(id: "a", sourceGroup: nil, position: .right)
    drag.hovered(.widgetCenter(id: "b", standalone: true, group: nil), payload: payload, subject: { subject })
    #expect(drag.subject == subject)
    #expect(drag.dwellState != .ready)
    try await awaitCondition { drag.dwellState == .ready }
    let drop = try #require(drag.drop(payload))
    #expect(drop.action == .fuseNewGroup(id: "a", with: "b"))
    #expect(drop.subject == subject)
    #expect(drag.subject == nil)
}

@MainActor @Test func movingOnBeforeTheDwellPlacesInsteadOfFusing() throws {
    let drag = GroupDragController()
    let session = WidgetDragSession()
    let payload = session.begin("a")
    let subject = GroupDragStateMachine.Subject.widget(id: "a", sourceGroup: nil, position: .right)
    drag.hovered(.widgetCenter(id: "b", standalone: true, group: nil), payload: payload, subject: { subject })
    drag.hovered(.positionSlot(position: .left, before: nil), payload: payload, subject: { subject })
    #expect(drag.dwellState == .none)
    // A drop from another drag changes nothing.
    #expect(drag.drop(session.begin("c")) == nil)
    #expect(drag.drop(payload)?.action == .moveStandalone(id: "a", position: .left, before: nil))
}

@MainActor @Test func aCancelledDragForgetsItsSubject() throws {
    let drag = GroupDragController()
    let payload = WidgetDragSession().begin("a")
    drag.hovered(.positionSlot(position: .left, before: nil), payload: payload, subject: { .group(id: "pair", position: .right) })
    #expect(drag.subject == .group(id: "pair", position: .right))
    drag.cancel()
    #expect(drag.subject == nil)
    #expect(drag.drop(payload) == nil)
}
