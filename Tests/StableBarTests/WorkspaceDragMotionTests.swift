import CoreGraphics
@testable import StableBar
import Testing

private let home = CGRect(x: 100, y: 900, width: 20, height: 20)
private let grab = CGPoint(x: 110, y: 910)
/// The bar's 20-point icon lifts to a docked app's 34 points.
private let lifted = 34.0 / 20
private let cells = [
    WorkspaceDragMotion.Cell(workspace: "1", frame: CGRect(x: 90, y: 895, width: 60, height: 30), accepts: false),
    WorkspaceDragMotion.Cell(workspace: "2", frame: CGRect(x: 160, y: 895, width: 40, height: 30), accepts: true),
    WorkspaceDragMotion.Cell(workspace: "3", frame: CGRect(x: 210, y: 895, width: 40, height: 30), accepts: true),
]

/// A preview's tile under cell 2, taken hold of 100 points below it.
private let tile = CGRect(x: 100, y: 700, width: 160, height: 100)
private let tileGrab = CGPoint(x: 180, y: 795)

private func carried(reduceMotion: Bool = false) -> WorkspaceDragMotion {
    var motion = WorkspaceDragMotion(reduceMotion: reduceMotion)
    _ = motion.handle(.began(home: home, pointer: grab, crisp: true))
    _ = motion.handle(.moved(pointer: CGPoint(x: grab.x, y: grab.y - 40), cells: cells))
    return motion
}

private func center(_ effects: [WorkspaceDragMotion.Effect]) -> CGPoint? {
    for case let .move(center, _) in effects { return center }
    return nil
}

@Test func pickingUpAnIconLiftsItOverItsSlotAndLeavesTheSlotEmpty() {
    var motion = WorkspaceDragMotion()
    #expect(!motion.hidesHome)
    #expect(motion.handle(.began(home: home, pointer: grab, crisp: true)) == [.lift(home: home, scale: lifted)])
    #expect(motion.phase == .held(.init(home: home, grab: grab)))
    #expect(motion.hidesHome)
    #expect(!motion.acceptsDrops)
}

@Test func anAppIconLiftsToADockedAppsSizeAndASnapshotOnlyALittle() {
    var motion = WorkspaceDragMotion()
    #expect(motion.handle(.began(home: home, pointer: grab, crisp: false))
            == [.lift(home: home, scale: WorkspaceDragMotion.snapshotLift)])
    // A window's icon and title lift from the icon's square; an icon already that big doesn't shrink.
    let large = CGRect(x: 0, y: 0, width: 120, height: 40)
    #expect(motion.handle(.began(home: large, pointer: grab, crisp: true)) == [.lift(home: large, scale: 1)])
}

@Test func aHeldIconStretchesLessThanThePullThenTearsFreeWithATick() throws {
    var motion = WorkspaceDragMotion()
    _ = motion.handle(.began(home: home, pointer: grab, crisp: true))
    var last = 0.0
    for pull in stride(from: 2.0, to: WorkspaceDragMotion.tear, by: 2) {
        let effects = motion.handle(.moved(pointer: CGPoint(x: grab.x + pull, y: grab.y), cells: cells))
        let moved = try #require(center(effects)).x - home.midX
        #expect(moved > last && moved < pull && moved < WorkspaceDragMotion.give)
        #expect(!effects.contains(.tick))
        last = moved
    }
    #expect(motion.nearness.isEmpty)
    let effects = motion.handle(.moved(pointer: CGPoint(x: grab.x + WorkspaceDragMotion.tear, y: grab.y), cells: cells))
    #expect(effects.first == .tick)
    // It snaps to where the pointer holds it, starting from where it had stretched to.
    guard case let .move(center, lag?) = effects.last else { Issue.record("no snap"); return }
    #expect(center == CGPoint(x: home.midX + WorkspaceDragMotion.tear, y: home.midY))
    #expect(lag.dx < 0 && lag.dx > -WorkspaceDragMotion.tear && lag.dy == 0)
    #expect(motion.acceptsDrops)
    #expect(motion.handle(.moved(pointer: CGPoint(x: grab.x + 30, y: grab.y), cells: cells))
            == [.move(center: CGPoint(x: home.midX + 30, y: home.midY), lag: nil)])
}

@Test func cellsThatTakeTheWindowsReactAsTheIconNearsAndTheNearestMakesRoom() throws {
    var motion = carried()
    #expect(motion.nearness.isEmpty)
    // Halfway through reach before cell 2, which isn't under the pointer yet.
    _ = motion.handle(.moved(pointer: CGPoint(x: 160 - WorkspaceDragMotion.reach / 2, y: 910), cells: cells))
    #expect(motion.nearness == ["2": 0.5])
    #expect(motion.room?.workspace == "2")
    #expect(motion.room?.amount == 0.5)
    // Over cell 2, near cell 3; the origin cell, which doesn't take them, never reacts.
    _ = motion.handle(.moved(pointer: CGPoint(x: 199, y: 910), cells: cells))
    #expect(motion.nearness["2"] == 1)
    #expect(try #require(motion.nearness["3"]) > 0.7)
    #expect(motion.nearness["1"] == nil)
    #expect(motion.room?.workspace == "2")
    // An icon from the bar never minimizes.
    #expect(motion.minimized == 0)
    _ = motion.handle(.moved(pointer: CGPoint(x: 400, y: 910), cells: cells))
    #expect(motion.nearness.isEmpty)
    #expect(motion.room == nil)
}

@Test func aTileMinimizesIntoItsIconAsThePointerNearsTheCellsAndGrowsBackAsItLeaves() {
    var motion = WorkspaceDragMotion()
    _ = motion.handle(.began(home: tile, pointer: tileGrab, crisp: false, minimizes: true))
    // Still held in the preview, it keeps its size.
    _ = motion.handle(.moved(pointer: CGPoint(x: 180, y: 805), cells: cells))
    #expect(motion.minimized == 0)
    _ = motion.handle(.moved(pointer: CGPoint(x: 180, y: 845), cells: cells))
    #expect(motion.minimized == 0.5)
    // Over a cell, even one that doesn't take its window, it's all icon.
    _ = motion.handle(.moved(pointer: CGPoint(x: 120, y: 910), cells: cells))
    #expect(motion.minimized == 1)
    _ = motion.handle(.moved(pointer: CGPoint(x: 180, y: 870), cells: cells))
    #expect(motion.minimized == 0.75)
    // Back where the pointer took hold of it, and farther, it's its still again.
    _ = motion.handle(.moved(pointer: tileGrab, cells: cells))
    #expect(motion.minimized == 0)
    _ = motion.handle(.moved(pointer: CGPoint(x: 180, y: 600), cells: cells))
    #expect(motion.minimized == 0)
}

@Test func aDroppedTileLandsAsItsIconAndOneThatGoesBackGrowsIntoItsStill() {
    var motion = WorkspaceDragMotion()
    _ = motion.handle(.began(home: tile, pointer: tileGrab, crisp: false, minimizes: true))
    _ = motion.handle(.moved(pointer: CGPoint(x: 180, y: 870), cells: cells))
    var cancelled = motion
    let slot = CGRect(x: 180, y: 900, width: 14, height: 14)
    #expect(motion.handle(.dropped(workspace: "2", slot: slot)) == [.settle(slot)])
    #expect(motion.minimized == 1)
    #expect(motion.handle(.moveFinished(landed: false, home: tile)) == [.settle(tile)])
    #expect(motion.minimized == 0)
    #expect(cancelled.handle(.ended(home: tile)) == [.settle(tile)])
    #expect(cancelled.minimized == 0)
}

@Test func withReduceMotionATileSwapsForItsIconJustBeforeItsStillWouldReachACell() {
    var motion = WorkspaceDragMotion(reduceMotion: true)
    _ = motion.handle(.began(home: tile, pointer: tileGrab, crisp: false, minimizes: true))
    // Lifted, the still's top edge is 5.75 points above the pointer.
    let swap = 895 - WorkspaceDragMotion.clearance - 5 * WorkspaceDragMotion.snapshotLift
    _ = motion.handle(.moved(pointer: CGPoint(x: 180, y: swap - 2), cells: cells))
    #expect(motion.minimized == 0)
    _ = motion.handle(.moved(pointer: CGPoint(x: 180, y: swap + 2), cells: cells))
    #expect(motion.minimized == 1)
    _ = motion.handle(.moved(pointer: CGPoint(x: 180, y: swap - 2), cells: cells))
    #expect(motion.minimized == 0)
}

@Test func withReduceMotionCellsOnlyLightUp() {
    var reduced = carried(reduceMotion: true)
    _ = reduced.handle(.moved(pointer: CGPoint(x: 180, y: 910), cells: cells))
    #expect(reduced.nearness["2"] == 1)
    #expect(reduced.room == nil)
}

@Test func aDropGlidesIntoTheSlotAndWaitsForTheWindowManager() {
    var motion = carried()
    let slot = CGRect(x: 180, y: 900, width: 14, height: 14)
    #expect(motion.handle(.dropped(workspace: "2", slot: slot)) == [.settle(slot)])
    #expect(motion.phase == .landing(.init(home: home, grab: grab), workspace: "2", settled: false, moved: false))
    #expect(motion.nearness == ["2": 1])
    #expect(motion.hidesHome)
    // The session ends after the drop, and the pointer stops counting.
    #expect(motion.handle(.ended(home: home)).isEmpty)
    #expect(motion.handle(.moved(pointer: .zero, cells: cells)).isEmpty)
    #expect(motion.handle(.settled).isEmpty)
    #expect(motion.handle(.moveFinished(landed: true, home: nil)) == [.hide])
    #expect(motion.phase == .idle)
    #expect(motion.nearness.isEmpty)
    #expect(!motion.hidesHome)
}

@Test func aMoveFasterThanTheGlideWaitsForTheIconToSettle() {
    var motion = carried()
    _ = motion.handle(.dropped(workspace: "2", slot: .zero))
    #expect(motion.handle(.moveFinished(landed: true, home: nil)).isEmpty)
    #expect(motion.phase == .landing(.init(home: home, grab: grab), workspace: "2", settled: false, moved: true))
    // The bar keeps the moved icon hidden, and the destination lit, until the carried one is over it.
    #expect(motion.hidesHome)
    #expect(motion.nearness == ["2": 1])
    #expect(motion.handle(.moveFinished(landed: true, home: nil)).isEmpty)
    #expect(motion.handle(.settled) == [.hide])
    #expect(motion.phase == .idle)
    #expect(!motion.hidesHome)
}

@Test func aMoveThatFailsTakesTheIconBackToWhereItsSlotIsNow() {
    var motion = carried()
    _ = motion.handle(.dropped(workspace: "2", slot: .zero))
    let moved = home.offsetBy(dx: -8, dy: 0)
    #expect(motion.handle(.moveFinished(landed: false, home: moved)) == [.settle(moved)])
    #expect(motion.hidesHome)
    #expect(motion.handle(.settled) == [.hide])
    #expect(motion.phase == .idle)
}

@Test func aGapBeforeTheSlotStaysOpenUntilTheIconIsHome() {
    // An icon from cell 3, dragged over cell 2, which opens a gap before it.
    let right = CGRect(x: 230, y: 900, width: 20, height: 20)
    let start = { () -> WorkspaceDragMotion in
        var motion = WorkspaceDragMotion()
        _ = motion.handle(.began(home: right, pointer: CGPoint(x: 240, y: 910), crisp: true))
        _ = motion.handle(.moved(pointer: CGPoint(x: 180, y: 910), cells: cells))
        return motion
    }
    var cancelled = start()
    #expect(cancelled.handle(.ended(home: right)) == [.settle(right)])
    #expect(cancelled.room == .init(workspace: "2", amount: 1))
    #expect(cancelled.nearness.isEmpty)
    #expect(cancelled.handle(.settled) == [.hide])
    #expect(cancelled.room == nil)

    var failed = start()
    _ = failed.handle(.dropped(workspace: "2", slot: .zero))
    #expect(failed.handle(.moveFinished(landed: false, home: right)) == [.settle(right)])
    #expect(failed.room == .init(workspace: "2", amount: 1))
    #expect(failed.handle(.settled) == [.hide])
    #expect(failed.room == nil)

    // Another widget shows workspace 2 on another bar; the gap before the slot on this bar still stays open.
    var twice = WorkspaceDragMotion()
    _ = twice.handle(.began(home: right, pointer: CGPoint(x: 240, y: 910), crisp: true))
    let other = WorkspaceDragMotion.Cell(workspace: "2", frame: CGRect(x: 400, y: 0, width: 40, height: 30), accepts: true)
    _ = twice.handle(.moved(pointer: CGPoint(x: 180, y: 910), cells: [other] + cells))
    _ = twice.handle(.ended(home: right))
    #expect(twice.room == .init(workspace: "2", amount: 1))

    // A gap after the slot doesn't move it, so it closes at once.
    var motion = carried()
    _ = motion.handle(.moved(pointer: CGPoint(x: 180, y: 910), cells: cells))
    _ = motion.handle(.ended(home: home))
    #expect(motion.room == nil)
}

@Test(arguments: [false, true])
func cancellingGlidesTheIconHomeWhetherItWasHeldOrCarried(torn: Bool) {
    var motion = WorkspaceDragMotion()
    _ = motion.handle(.began(home: home, pointer: grab, crisp: true))
    if torn { _ = motion.handle(.moved(pointer: CGPoint(x: 300, y: 600), cells: cells)) }
    #expect(motion.handle(.ended(home: nil)) == [.settle(home)])
    #expect(motion.phase == .returning(.init(home: home, grab: grab)))
    #expect(motion.nearness.isEmpty)
    #expect(motion.handle(.moved(pointer: .zero, cells: cells)).isEmpty)
    #expect(motion.handle(.dropped(workspace: "2", slot: .zero)).isEmpty)
    #expect(motion.handle(.moveFinished(landed: true, home: nil)).isEmpty)
    #expect(motion.handle(.settled) == [.hide])
    #expect(!motion.hidesHome)
    #expect(motion.handle(.settled).isEmpty)
}

@Test func aNewDragTakesOverFromAGlideStillOnItsWay() {
    var motion = carried()
    _ = motion.handle(.ended(home: nil))
    let other = home.offsetBy(dx: 40, dy: 0)
    #expect(motion.handle(.began(home: other, pointer: grab, crisp: true)) == [.lift(home: other, scale: lifted)])
    // The first glide's end no longer applies.
    #expect(motion.handle(.settled).isEmpty)
    #expect(motion.phase == .held(.init(home: other, grab: grab)))
}

@Test func withReduceMotionTheIconFollowsWithoutGiveAndFadesInsteadOfGliding() {
    var motion = WorkspaceDragMotion(reduceMotion: true)
    // It still lifts to a docked app's size, fading in rather than growing.
    #expect(motion.handle(.began(home: home, pointer: grab, crisp: true)) == [.lift(home: home, scale: lifted)])
    #expect(motion.handle(.moved(pointer: CGPoint(x: grab.x + 4, y: grab.y), cells: cells))
            == [.move(center: CGPoint(x: home.midX + 4, y: home.midY), lag: nil)])
    // Tearing free still ticks, without a catch-up.
    #expect(motion.handle(.moved(pointer: CGPoint(x: grab.x + 30, y: grab.y), cells: cells))
            == [.tick, .move(center: CGPoint(x: home.midX + 30, y: home.midY), lag: nil)])
    #expect(motion.handle(.dropped(workspace: "2", slot: .zero)) == [.fadeOut])
    #expect(motion.hidesHome)
    #expect(motion.handle(.moveFinished(landed: false, home: nil)).isEmpty)
    #expect(!motion.hidesHome)

    var cancelled = carried(reduceMotion: true)
    #expect(cancelled.handle(.ended(home: nil)) == [.fadeOut])
    #expect(cancelled.phase == .idle)
}

@Test func onlyACarriedIconCanBeDropped() {
    var motion = WorkspaceDragMotion()
    #expect(motion.handle(.dropped(workspace: "2", slot: .zero)).isEmpty)
    #expect(motion.acceptsDrops)
    _ = motion.handle(.began(home: home, pointer: grab, crisp: true))
    #expect(motion.handle(.dropped(workspace: "2", slot: .zero)).isEmpty)
    #expect(motion.phase == .held(.init(home: home, grab: grab)))
}

@Test func aCellMakesRoomWhereItWillListTheDroppedApp() {
    let app = { (name: String) in WorkspaceApp(workspace: "2", name: name, bundleID: "id.\(name)") }
    let cell = Workspace(name: "2", isFocused: false, isVisible: false, monitor: 1, apps: [app("Dictionary"), app("Safari")])
    #expect(WorkspaceDropPlace(app("Chess"), in: cell, byWindow: false) == .before(bundleID: "id.Dictionary"))
    #expect(WorkspaceDropPlace(app("Notes"), in: cell, byWindow: false) == .before(bundleID: "id.Safari"))
    #expect(WorkspaceDropPlace(app("TextEdit"), in: cell, byWindow: false) == .end)
    #expect(WorkspaceDropPlace(app("Safari"), in: cell, byWindow: false) == .join(bundleID: "id.Safari"))
    #expect(WorkspaceDropPlace(app("Chess"), in: cell, byWindow: true) == .end)
    #expect(WorkspaceDropPlace(app("Chess"), in: Workspace(name: "3", isFocused: false, isVisible: false, monitor: 1),
                               byWindow: false) == .end)
}

@Test func windowsLandOnlyWhenNoneIsLeftInAnotherWorkspace() {
    let app = WorkspaceApp(workspace: "1", name: "Chess", bundleID: "com.apple.Chess")
    let window = { (id: Int) in WorkspaceWindow(id: id, title: "Game \(id)", app: app) }
    let cell = { (name: String, ids: [Int]) in
        Workspace(name: name, isFocused: false, isVisible: false, monitor: 1, windows: ids.map(window))
    }
    #expect(WorkspaceDragMotion.landed([7, 8], on: "2", in: [cell("1", []), cell("2", [7, 8])]))
    #expect(!WorkspaceDragMotion.landed([7, 8], on: "2", in: [cell("1", [8]), cell("2", [7])]))
    #expect(!WorkspaceDragMotion.landed([7, 8], on: "2", in: [cell("1", [7, 8]), cell("2", [])]))
    // A window that closed meanwhile is in no workspace.
    #expect(WorkspaceDragMotion.landed([7, 8], on: "2", in: [cell("1", []), cell("2", [7])]))
}
