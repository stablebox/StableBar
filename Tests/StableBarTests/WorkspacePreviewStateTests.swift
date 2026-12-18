import CoreGraphics
import Testing
@testable import StableBar

private func machine(after events: [WorkspacePreviewState.Event]) -> WorkspacePreviewState {
    var state = WorkspacePreviewState()
    for event in events { _ = state.handle(event) }
    return state
}

private let opened: [WorkspacePreviewState.Event] = [.entered("1", aiming: false), .restEnded, .delayEnded]

@Test func restingOnACellCapturesItsWindowsThenOpensItsPreview() {
    var state = WorkspacePreviewState()
    #expect(state.handle(.entered("1", aiming: false)) == [.startRest])
    #expect(state.workspace == "1")
    #expect(state.handle(.restEnded) == [.capture("1"), .startDelay])
    #expect(state.handle(.delayEnded) == [.show("1")])
    #expect(state.mode == .open("1", .onCell))
    #expect(state.handle(.entered("1", aiming: false)) == [])
}

@Test func leavingBeforeThePreviewOpensDropsItsCaptures() {
    var state = machine(after: [.entered("1", aiming: false), .restEnded])
    #expect(state.handle(.exited("1")) == [.cancelTimer, .end])
    #expect(state.handle(.delayEnded) == [])
    #expect(state.mode == .closed)
}

@Test func reachingAnotherCellBeforeThePreviewOpensWaitsForThatOne() {
    var state = machine(after: [.entered("1", aiming: false), .restEnded])
    #expect(state.handle(.entered("2", aiming: false)) == [.end, .startRest])
    #expect(state.handle(.exited("1")) == [])
    #expect(state.mode == .waiting("2", capturing: false))
}

@Test func aClickADragOrAnEmptyWorkspaceStopsTheWait() {
    for event in [WorkspacePreviewState.Event.clicked, .emptied, .dragBegan(fromPreview: false)] {
        var state = machine(after: [.entered("1", aiming: false)])
        #expect(state.handle(event) == [.cancelTimer, .end])
        #expect(state.mode == .closed)
    }
}

@Test func theOpenPreviewMovesAtOnceToTheNextCellWhicheverEventComesFirst() {
    var leftFirst = machine(after: opened)
    #expect(leftFirst.handle(.exited("1")) == [.startGrace])
    #expect(leftFirst.handle(.entered("2", aiming: false)) == [.cancelTimer, .show("2")])
    #expect(leftFirst.mode == .open("2", .onCell))

    var enteredFirst = machine(after: opened)
    #expect(enteredFirst.handle(.entered("2", aiming: false)) == [.show("2")])
    #expect(enteredFirst.handle(.exited("1")) == [])
    #expect(enteredFirst.mode == .open("2", .onCell))
}

@Test func aCellCrossedOnTheWayIntoThePreviewLeavesItWhereItIs() {
    var leftFirst = machine(after: opened + [.exited("1")])
    #expect(leftFirst.handle(.entered("2", aiming: true)) == [.startAimCheck])
    #expect(leftFirst.mode == .open("1", .passing("2")))
    #expect(leftFirst.handle(.aimChecked(aiming: true)) == [.startAimCheck])
    #expect(leftFirst.handle(.entered("3", aiming: true)) == [.startAimCheck])
    #expect(leftFirst.handle(.exited("3")) == [.startGrace])
    #expect(leftFirst.mode == .open("1", .away(fromCell: true)))
    #expect(leftFirst.handle(.enteredPreview) == [.cancelTimer])
    #expect(leftFirst.mode == .open("1", .inPreview))

    var enteredFirst = machine(after: opened)
    #expect(enteredFirst.handle(.entered("2", aiming: true)) == [.startAimCheck])
    #expect(enteredFirst.handle(.exited("1")) == [])
    #expect(enteredFirst.mode == .open("1", .passing("2")))
}

@Test func stoppingOnACrossedCellMovesThePreviewThere() {
    var stopped = machine(after: opened + [.entered("2", aiming: true)])
    #expect(stopped.handle(.aimChecked(aiming: false)) == [.show("2")])
    #expect(stopped.mode == .open("2", .onCell))

    var turned = machine(after: opened + [.entered("2", aiming: true)])
    #expect(turned.handle(.entered("3", aiming: false)) == [.cancelTimer, .show("3")])
    #expect(turned.mode == .open("3", .onCell))
}

@Test func aCellReachedFromThePreviewShowsAtOnceWhereverThePointerHeads() {
    var fromInside = machine(after: opened + [.exited("1"), .enteredPreview])
    #expect(fromInside.handle(.entered("2", aiming: true)) == [.show("2")])
    #expect(fromInside.mode == .open("2", .onCell))

    var afterLeaving = machine(after: opened + [.exited("1"), .enteredPreview])
    #expect(afterLeaving.handle(.exitedPreview) == [.startGrace])
    #expect(afterLeaving.handle(.entered("2", aiming: true)) == [.cancelTimer, .show("2")])
}

@Test func thePreviewStaysOpenWhileThePointerIsInItAndShrinksAwayAfterTheGrace() {
    var state = machine(after: opened)
    #expect(state.handle(.enteredPreview) == [])
    #expect(state.handle(.exitedPreview) == [.startGrace])
    #expect(state.mode == .open("1", .away(fromCell: false)))
    #expect(state.handle(.graceEnded) == [.hide])
    #expect(state.mode == .closing("1"))
    #expect(state.handle(.hidden) == [.end])
    #expect(state.mode == .closed)
    #expect(state.handle(.entered("1", aiming: false)) == [.startRest])
}

@Test func comingBackWhileThePreviewShrinksGrowsItAgainFromWhereItIs() {
    let closing = opened + [.exited("1"), .graceEnded]
    var sameCell = machine(after: closing)
    #expect(sameCell.handle(.entered("1", aiming: false)) == [.show("1")])
    #expect(sameCell.mode == .open("1", .onCell))
    #expect(sameCell.handle(.hidden) == [])

    var otherCell = machine(after: closing)
    #expect(otherCell.handle(.entered("2", aiming: true)) == [.show("2")])
    #expect(otherCell.mode == .open("2", .onCell))

    var preview = machine(after: closing)
    #expect(preview.handle(.enteredPreview) == [.show("1")])
    #expect(preview.mode == .open("1", .inPreview))
}

@Test func aClickElsewhereOrADragFromTheBarClosesThePreview() {
    for event in [WorkspacePreviewState.Event.clicked, .dragBegan(fromPreview: false)] {
        var state = machine(after: opened + [.enteredPreview])
        #expect(state.handle(event) == [.cancelTimer, .hide])
        #expect(state.mode == .closing("1"))
    }
}

@Test func aPreviewWhoseLastWindowLeftShrinksAwayForGood() {
    var state = machine(after: opened + [.enteredPreview])
    #expect(state.handle(.emptied) == [.cancelTimer, .hide])
    #expect(state.mode == .emptying)
    #expect(state.workspace == nil)
    #expect(state.handle(.exitedPreview) == [])
    #expect(state.handle(.enteredPreview) == [])
    #expect(state.handle(.hidden) == [.end])
    #expect(state.mode == .closed)

    var closing = machine(after: opened + [.exited("1"), .graceEnded])
    #expect(closing.handle(.emptied) == [])
    #expect(closing.mode == .emptying)

    var anotherCell = machine(after: opened + [.emptied])
    #expect(anotherCell.handle(.entered("2", aiming: false)) == [.show("2")])
    #expect(anotherCell.mode == .open("2", .onCell))
}

@Test func aPreviewTheBarCantShowEndsAndTheNextRestTriesAgain() {
    var state = machine(after: opened)
    #expect(state.handle(.refused) == [.cancelTimer, .end])
    #expect(state.mode == .closed)
    #expect(state.handle(.entered("1", aiming: false)) == [.startRest])
}

@Test func clickingATileFocusesItsWindowAndClosesThePreview() {
    var state = machine(after: opened + [.enteredPreview])
    #expect(state.handle(.tileClicked(4)) == [.cancelTimer, .focus(4), .hide])
    #expect(state.mode == .closing("1"))
}

@Test func closingOrMinimizingAWindowKeepsThePreviewOpen() {
    var state = machine(after: opened + [.enteredPreview])
    #expect(state.handle(.closeClicked(4)) == [.close(4)])
    #expect(state.handle(.minimizeClicked(5)) == [.minimize(5)])
    #expect(state.mode == .open("1", .inPreview))
}

@Test func aTileDraggedOutHoldsThePreviewUntilTheDragSettles() {
    let dragging = opened + [.enteredPreview, .dragBegan(fromPreview: true)]
    var backInside = machine(after: dragging)
    #expect(backInside.mode == .dragging("1"))
    #expect(backInside.handle(.exitedPreview) == [])
    #expect(backInside.handle(.entered("2", aiming: false)) == [])
    #expect(backInside.handle(.graceEnded) == [])
    #expect(backInside.handle(.dragSettled(inPreview: true, empty: false)) == [])
    #expect(backInside.mode == .open("1", .inPreview))

    var landedElsewhere = machine(after: dragging)
    #expect(landedElsewhere.handle(.dragSettled(inPreview: false, empty: false)) == [.startGrace])
    #expect(landedElsewhere.mode == .open("1", .away(fromCell: false)))

    var lastWindow = machine(after: dragging)
    #expect(lastWindow.handle(.dragSettled(inPreview: true, empty: true)) == [.hide])
    #expect(lastWindow.mode == .emptying)
}

@Test func theWidgetLeavingTheBarEndsThePreviewInAnyState() {
    let histories: [[WorkspacePreviewState.Event]] = [[.entered("1", aiming: false)], opened,
                                                      opened + [.dragBegan(fromPreview: true)], opened + [.clicked]]
    for events in histories {
        var state = machine(after: events)
        #expect(state.handle(.removed) == [.cancelTimer, .end])
        #expect(state.mode == .closed)
        #expect(state.handle(.removed) == [])
    }
}

@Test func thePointerAimsAtThePreviewWhenItMovesTowardItWithinItsWidth() {
    let below = CGRect(x: 300, y: 700, width: 400, height: 180)
    let previous = CGPoint(x: 500, y: 990)
    #expect(WorkspacePreviewState.aims(CGPoint(x: 500, y: 980), from: previous, at: below))
    #expect(WorkspacePreviewState.aims(CGPoint(x: 508, y: 980), from: previous, at: below))
    #expect(!WorkspacePreviewState.aims(CGPoint(x: 510, y: 990), from: previous, at: below))
    #expect(!WorkspacePreviewState.aims(CGPoint(x: 530, y: 989), from: previous, at: below))
    #expect(!WorkspacePreviewState.aims(CGPoint(x: 500, y: 995), from: previous, at: below))
    #expect(!WorkspacePreviewState.aims(previous, from: previous, at: below))

    let above = CGRect(x: 300, y: 40, width: 400, height: 180)
    #expect(WorkspacePreviewState.aims(CGPoint(x: 500, y: 20), from: CGPoint(x: 500, y: 10), at: above))
    #expect(!WorkspacePreviewState.aims(CGPoint(x: 500, y: 5), from: CGPoint(x: 500, y: 10), at: above))
}

@Test func tilesFollowTheirWindowsShapeWithinLimitsAndWrapAtTheScreensWidth() {
    #expect(WorkspacePreviewLayout.width(of: nil) == 160)
    #expect(WorkspacePreviewLayout.width(of: CGSize(width: 1200, height: 900)) == 133)
    #expect(WorkspacePreviewLayout.width(of: CGSize(width: 700, height: 1400)) == 75)
    #expect(WorkspacePreviewLayout.width(of: CGSize(width: 3440, height: 900)) == 200)

    #expect(WorkspacePreviewLayout.rows([160, 160, 160], maxWidth: 340) == [[0, 1], [2]])
    #expect(WorkspacePreviewLayout.rows([400, 100, 100], maxWidth: 300) == [[0], [1, 2]])
    #expect(WorkspacePreviewLayout.rows([], maxWidth: 300) == [])
}
