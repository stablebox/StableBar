import Testing
@testable import StableBar

private typealias Machine = GroupDragStateMachine

private let note = Machine.Subject.widget(id: "note", sourceGroup: nil, position: .right)
private let member = Machine.Subject.widget(id: "time", sourceGroup: "clock", position: .right)
private let status = Machine.Subject.group(id: "status", position: .right)

private func dragging(_ subject: Machine.Subject, over targets: [Machine.Target] = []) -> Machine {
    var machine = Machine()
    _ = machine.handle(.began(subject))
    for target in targets { _ = machine.handle(.hovered(target)) }
    return machine
}

@Test func aDragStartsOffTheBarAndDroppingThereGoesBack() {
    var machine = Machine()
    #expect(machine.handle(.hovered(.outside)) == [])
    #expect(machine.handle(.dropped) == [])
    #expect(machine.handle(.began(note)) == [])
    #expect(machine.phase == .dragging(note, hover: .outside, slot: nil, dwell: .none))
    #expect(machine.pendingAction == nil)
    #expect(machine.handle(.dropped) == [.returnToOrigin])
    #expect(machine.phase == .idle)
}

@Test func restingOnAStandaloneWidgetArmsAFusionAfterTheDwell() {
    var machine = dragging(note, over: [.positionSlot(position: .right, before: "song")])
    #expect(machine.handle(.hovered(.widgetCenter(id: "song", standalone: true, group: nil))) == [.startDwell(token: 1)])
    // Until the dwell runs out, a drop places the widget in the last gap it crossed.
    #expect(machine.pendingAction == .moveStandalone(id: "note", position: .right, before: "song"))
    #expect(machine.handle(.dwellFired(token: 1)) == [.hapticTick])
    #expect(machine.pendingAction == .fuseNewGroup(id: "note", with: "song"))
    #expect(machine.handle(.dropped) == [.commit(.fuseNewGroup(id: "note", with: "song"))])
    #expect(machine.phase == .idle)
}

@Test func droppingBeforeTheDwellCancelsItAndPlacesTheWidget() {
    var machine = dragging(note, over: [.positionSlot(position: .right, before: "song"),
                                        .widgetCenter(id: "song", standalone: true, group: nil)])
    #expect(machine.handle(.dropped) == [.cancelDwell, .commit(.moveStandalone(id: "note", position: .right, before: "song"))])
}

@Test func movingOffBeforeTheDwellCancelsItAndALateTimerDoesNothing() {
    var machine = dragging(note, over: [.widgetCenter(id: "song", standalone: true, group: nil)])
    #expect(machine.handle(.hovered(.positionSlot(position: .right, before: "song"))) == [.cancelDwell])
    #expect(machine.handle(.dwellFired(token: 1)) == [])
    #expect(machine.pendingAction == .moveStandalone(id: "note", position: .right, before: "song"))
}

@Test func aStaleDwellTokenIsIgnored() {
    var machine = dragging(note, over: [.widgetCenter(id: "song", standalone: true, group: nil)])
    #expect(machine.handle(.hovered(.widgetCenter(id: "task", standalone: true, group: nil))) == [.cancelDwell, .startDwell(token: 2)])
    #expect(machine.handle(.dwellFired(token: 1)) == [])
    #expect(machine.phase == .dragging(note, hover: .widgetCenter(id: "task", standalone: true, group: nil), slot: nil,
                                       dwell: .pending(token: 2)))
    #expect(machine.handle(.dwellFired(token: 2)) == [.hapticTick])
    #expect(machine.handle(.dwellFired(token: 2)) == [])
    #expect(machine.pendingAction == .fuseNewGroup(id: "note", with: "task"))
}

@Test func hoveringTheSameTargetAgainChangesNothing() {
    var machine = dragging(note, over: [.widgetCenter(id: "song", standalone: true, group: nil)])
    let before = machine
    #expect(machine.handle(.hovered(.widgetCenter(id: "song", standalone: true, group: nil))) == [])
    #expect(machine == before)
}

@Test func aReadyFusionLapsesWhenThePointerMovesOn() {
    var machine = dragging(note, over: [.widgetCenter(id: "song", standalone: true, group: nil)])
    _ = machine.handle(.dwellFired(token: 1))
    #expect(machine.handle(.hovered(.positionSlot(position: .left, before: nil))) == [])
    #expect(machine.pendingAction == .moveStandalone(id: "note", position: .left, before: nil))
}

@Test func aWidgetDoesNotFuseWithItself() {
    var machine = dragging(note, over: [.positionSlot(position: .right, before: "note")])
    #expect(machine.handle(.hovered(.widgetCenter(id: "note", standalone: true, group: nil))) == [])
    #expect(machine.pendingAction == .moveStandalone(id: "note", position: .right, before: "note"))
}

@Test func aMemberOverItsGroupsPillInAnotherPositionMovesThere() {
    var machine = dragging(member, over: [.groupSlot(groupID: "clock", position: .left, before: "date")])
    #expect(machine.pendingAction == .moveStandalone(id: "time", position: .left, before: "date"))
    #expect(machine.handle(.dropped) == [.commit(.moveStandalone(id: "time", position: .left, before: "date"))])
}

@Test func aMemberOverItsGroupReordersInsideAndOverAnotherGroupJoinsIt() {
    var machine = dragging(member, over: [.groupSlot(groupID: "clock", position: .right, before: "date")])
    #expect(machine.pendingAction == .reorderInside(id: "time", group: "clock", before: "date"))
    _ = machine.handle(.hovered(.widgetCenter(id: "date", standalone: false, group: "clock")))
    #expect(machine.pendingAction == .reorderInside(id: "time", group: "clock", before: "date"))
    // A widget in a group stands for that group: no dwell, no fusion.
    #expect(machine.handle(.hovered(.widgetCenter(id: "wifi", standalone: false, group: "status"))) == [])
    #expect(machine.pendingAction == .joinGroup(id: "time", group: "status", position: nil, before: "wifi"))
    _ = machine.handle(.hovered(.groupSlot(groupID: "status", position: .left, before: nil)))
    #expect(machine.handle(.dropped) == [.commit(.joinGroup(id: "time", group: "status", position: .left, before: nil))])
}

@Test func aWidgetOverAGroupAsAWholeJoinsItInItsPosition() {
    let machine = dragging(note, over: [.groupMergeTarget(groupID: "status", position: .left)])
    #expect(machine.pendingAction == .joinGroup(id: "note", group: "status", position: .left, before: nil))
    #expect(machine.phase == .dragging(note, hover: .groupMergeTarget(groupID: "status", position: .left), slot: nil, dwell: .none))
}

@Test func aMemberDroppedInAGapOfThePositionBreaksOut() {
    var machine = dragging(member, over: [.positionSlot(position: .left, before: "apple")])
    #expect(machine.handle(.dropped) == [.commit(.breakOut(id: "time", fromGroup: "clock", position: .left, before: "apple"))])
}

@Test func aStandaloneWidgetDroppedInAGroupsGapJoinsIt() {
    var machine = dragging(note, over: [.groupSlot(groupID: "status", position: .right, before: nil)])
    #expect(machine.handle(.dropped) == [.commit(.joinGroup(id: "note", group: "status", position: .right, before: nil))])
}

@Test func aGroupMovesToTheGapItCrossedAndIgnoresGroupGaps() {
    var machine = dragging(status, over: [.positionSlot(position: .center, before: "song"),
                                          .groupSlot(groupID: "clock", position: .right, before: "date")])
    // A group can't land between another group's members, so the earlier gap stands.
    #expect(machine.pendingAction == .moveGroup(id: "status", position: .center, before: "song"))
    #expect(machine.handle(.dropped) == [.commit(.moveGroup(id: "status", position: .center, before: "song"))])
}

@Test func restingOnAnotherGroupMergesAfterTheDwell() {
    var machine = dragging(status, over: [.positionSlot(position: .right, before: "clock")])
    #expect(machine.handle(.hovered(.groupMergeTarget(groupID: "clock", position: .right))) == [.startDwell(token: 1)])
    #expect(machine.pendingAction == .moveGroup(id: "status", position: .right, before: "clock"))
    #expect(machine.handle(.dwellFired(token: 1)) == [.hapticTick])
    #expect(machine.handle(.dropped) == [.commit(.mergeGroups(source: "status", from: .right, into: "clock", position: .right))])
}

@Test func aGroupDoesNotMergeIntoItself() {
    var machine = dragging(status)
    #expect(machine.handle(.hovered(.groupMergeTarget(groupID: "status", position: .right))) == [])
    #expect(machine.handle(.dropped) == [.returnToOrigin])
}

@Test func aGroupOverAWidgetCentreDropsInTheLastGap() {
    var machine = dragging(status, over: [.positionSlot(position: .left, before: nil)])
    #expect(machine.handle(.hovered(.widgetCenter(id: "song", standalone: true, group: nil))) == [])
    #expect(machine.pendingAction == .moveGroup(id: "status", position: .left, before: nil))
}

@Test func leavingTheBarForgetsTheGapSoADropThereGoesBack() {
    var machine = dragging(note, over: [.positionSlot(position: .right, before: nil), .outside])
    #expect(machine.phase == .dragging(note, hover: .outside, slot: nil, dwell: .none))
    #expect(machine.handle(.dropped) == [.returnToOrigin])
    machine = dragging(note, over: [.positionSlot(position: .right, before: nil), .outside,
                                    .widgetCenter(id: "date", standalone: false, group: "clock")])
    #expect(machine.pendingAction == .joinGroup(id: "note", group: "clock", position: nil, before: "date"))
    machine = dragging(note, over: [.outside, .widgetCenter(id: "note", standalone: true, group: nil)])
    #expect(machine.handle(.dropped) == [.returnToOrigin])
}

@Test func cancellingStopsThePendingDwellAndGoesBack() {
    var machine = dragging(note, over: [.widgetCenter(id: "song", standalone: true, group: nil)])
    #expect(machine.handle(.cancelled) == [.cancelDwell, .returnToOrigin])
    #expect(machine.phase == .idle)
    #expect(machine.handle(.cancelled) == [])
    #expect(machine.handle(.dwellFired(token: 1)) == [])
    machine = dragging(note, over: [.positionSlot(position: .right, before: nil)])
    #expect(machine.handle(.cancelled) == [.returnToOrigin])
}

@Test func anotherDragStartingCancelsTheDwellOfTheFirst() {
    var machine = dragging(note, over: [.widgetCenter(id: "song", standalone: true, group: nil)])
    #expect(machine.handle(.began(member)) == [.cancelDwell])
    #expect(machine.phase == .dragging(member, hover: .outside, slot: nil, dwell: .none))
    // Tokens keep counting, so the first drag's timer can't fire into the second.
    #expect(machine.handle(.hovered(.widgetCenter(id: "song", standalone: true, group: nil))) == [.startDwell(token: 2)])
    #expect(machine.handle(.dwellFired(token: 1)) == [])
}

@Test func theDwellIsAQuarterSecond() {
    #expect(Machine.dwell == .milliseconds(250))
}
