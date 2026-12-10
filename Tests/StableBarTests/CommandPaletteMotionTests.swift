import AppKit
import Foundation
@testable import StableBar
import SwiftUI
import Testing

private let testScreen = CGRect(x: 0, y: 0, width: 1512, height: 944)

private func sampleCommand(_ id: String, _ title: String, enabled: Bool = true) -> RankedPaletteCommand {
    RankedPaletteCommand(command: PaletteCommand(id: id, title: title, kind: .menu, isEnabled: enabled),
                         score: 100, titleMatches: [])
}

// MARK: Card layout and hit testing

@Test @MainActor func windowAndCardFramesRoundTripAcrossOvershootPadding() {
    let cardFrame = CGRect(x: 436, y: 380, width: PaletteCardLayout.width, height: PaletteCardLayout.maxHeight)
    let windowFrame = PaletteCardLayout.windowFrame(for: cardFrame)
    #expect(windowFrame.size == PaletteCardLayout.panelSize)
    #expect(PaletteCardLayout.cardFrame(for: windowFrame) == cardFrame)
    let panelSize = CommandPalettePanel.size
    #expect(PaletteCardLayout.cardRectInWindow.size == panelSize)
}

@Test func listPointMapsToItsRowAndNilOutside() {
    let first = PaletteCardLayout.rowFrame(at: 0)
    let third = PaletteCardLayout.rowFrame(at: 2)
    #expect(PaletteCardLayout.rowIndex(at: CGPoint(x: 100, y: (first.top + first.bottom) / 2), rowCount: 4) == 0)
    #expect(PaletteCardLayout.rowIndex(at: CGPoint(x: 100, y: (third.top + third.bottom) / 2), rowCount: 4) == 2)
    #expect(PaletteCardLayout.rowIndex(at: CGPoint(x: -4, y: first.top + 10), rowCount: 4) == nil)
    #expect(PaletteCardLayout.rowIndex(at: CGPoint(x: PaletteCardLayout.width + 4, y: first.top + 10), rowCount: 4) == nil)
    #expect(PaletteCardLayout.rowIndex(at: CGPoint(x: 100, y: 2), rowCount: 4) == nil)
    #expect(PaletteCardLayout.rowIndex(at: CGPoint(x: 100, y: 500), rowCount: 4) == nil)
    #expect(PaletteCardLayout.rowIndex(at: CGPoint(x: 100, y: 20), rowCount: 0) == nil)

    // The gap between two rows runs nothing on release, but keeps a scrub on the row above while it crosses.
    let gap = CGPoint(x: 100, y: first.bottom + PaletteCardLayout.rowSpacing / 2)
    #expect(PaletteCardLayout.rowIndex(at: gap, rowCount: 4) == nil)
    #expect(PaletteCardLayout.rowIndex(at: gap, rowCount: 4, acceptsGaps: true) == 0)
}

@Test func centerMagnetHandsTheCardBackToThePointerWithoutAJump() {
    let bounds = PaletteDragBounds(visible: testScreen)
    let radius = PaletteDragBounds.magnetRadius
    let y = (bounds.minY + bounds.maxY) / 2
    func mapped(_ dx: Double) -> Double { Double(bounds.dragged(raw: CGPoint(x: bounds.centerX + dx, y: y)).x) - bounds.centerX }
    #expect(abs(mapped(radius - 0.01) - mapped(radius + 0.01)) < 0.1)
    #expect(abs(mapped(2)) < 2)
    var previous = mapped(0)
    for step in 1...60 {
        let next = mapped(Double(step) * radius / 40)
        #expect(next >= previous)
        previous = next
    }
}

// MARK: Floating selection sled and Newton recoil

@Test @MainActor func selectionSledStretchesWithVolumePreservationAndRecoilsTheCard() {
    let clock = SpringClock(manual: true)
    let motion = PaletteMotion(clock: clock)
    let sled = motion.selection

    // First selection jumps into place without flying in from y = 0 or playing a detent.
    sled.move(to: 0, rowCount: 6, userDriven: false)
    let row0 = PaletteCardLayout.rowFrame(at: 0)
    #expect(sled.top.value == Double(row0.top))
    #expect(sled.bottom.value == Double(row0.bottom))
    #expect(clock.played.isEmpty)

    // User moves down three rows: bottom leads, top trails, stretching taller and narrowing subtly to preserve volume.
    sled.move(to: 3, rowCount: 6, userDriven: true)
    #expect(clock.played == [.alignment])
    clock.advance(0.04)
    #expect(sled.pillHeight > PaletteCardLayout.rowHeight + 4)
    #expect(sled.pillScaleX < 1)
    // Newton's third law: sled launching downward nudges card upward.
    #expect(motion.recoilY.value < 0)

    clock.advance(1.5)
    let row3 = PaletteCardLayout.rowFrame(at: 3)
    #expect(abs(sled.top.value - Double(row3.top)) < 0.2)
    #expect(abs(sled.bottom.value - Double(row3.bottom)) < 0.2)
    #expect(abs(motion.recoilY.value) < 0.05)
}

@Test @MainActor func wrappingAndSingleItemBoundariesThunkInsteadOfStreaking() {
    let clock = SpringClock(manual: true)
    let motion = PaletteMotion(clock: clock)
    let sled = motion.selection

    sled.move(to: 9, rowCount: 10, userDriven: false)
    sled.move(to: 0, rowCount: 10, userDriven: true, wrapped: true)
    // Wraps cleanly near row 0 instead of stretching across all 10 rows.
    #expect(sled.top.value < Double(PaletteCardLayout.rowFrame(at: 0).top))
    #expect(clock.played.last == .levelChange)
    clock.advance(1.0)
    #expect(abs(sled.top.value - Double(PaletteCardLayout.rowFrame(at: 0).top)) < 0.2)

    clock.advance(0.1)
    sled.bumpBoundary(down: true)
    #expect(clock.played.last == .levelChange)
    clock.advance(0.03)
    #expect(sled.bump.value > 0)
    clock.advance(1.0)
    #expect(abs(sled.bump.value) < 0.05)
}

// MARK: Arrival, departure snapshot, refusal and scope flip

@Test @MainActor func arrivalDropsFromTopOrBottomAndInterruptedHideNeverFiresStaleHidden() {
    let clock = SpringClock(manual: true)
    let motion = PaletteMotion(clock: clock)
    let home = PalettePlacement.frame(size: CommandPalettePanel.size, visible: testScreen, saved: nil)
    var hiddenCount = 0
    motion.onHidden = { hiddenCount += 1 }

    motion.show(cardFrame: home, visible: testScreen, fromBottom: false)
    clock.advance(0.02)
    #expect(motion.cardPose.offsetY < 0)
    #expect(motion.cardPose.scaleAnchor == .top)
    clock.advance(1.0)
    #expect(abs(motion.reveal.value - 1) < 0.01)
    #expect(abs(motion.cardPose.offsetY) < 0.05)

    // Hide with departing snapshot, then reopen mid-flight: stale hide must not fire onHidden.
    let snapshot = PaletteDepartingSnapshot(scope: .everything, query: "exp",
                                            results: [sampleCommand("export", "Export…")],
                                            selection: 0, chosenID: "export")
    motion.selection.move(to: 0, rowCount: 1, userDriven: false)
    motion.hide(forCommand: true, snapshot: snapshot)
    #expect(motion.departing == snapshot)
    clock.advance(0.03)
    motion.show(cardFrame: home, visible: testScreen, fromBottom: true)
    #expect(motion.departing == nil)
    #expect(motion.selection.visibleIndex == nil && motion.selection.opacity.target == 0)
    clock.advance(0.02)
    #expect(motion.cardPose.offsetY > 0)
    #expect(motion.cardPose.scaleAnchor == .bottom)
    clock.advance(1.0)
    #expect(hiddenCount == 0)

    // A full hide settles and invokes onHidden once, clearing departing snapshot.
    motion.hide(forCommand: false, snapshot: snapshot)
    clock.advance(1.0)
    #expect(hiddenCount == 1)
    #expect(motion.departing == nil)
}

@Test @MainActor func refusalShakesAndFlashesWhileScopeFlipSqueezesAndKeycapsPress() {
    let clock = SpringClock(manual: true)
    let motion = PaletteMotion(clock: clock)

    motion.refuse()
    #expect(clock.played.last == .levelChange)
    #expect(motion.refusalGlow.value == 1)
    clock.advance(0.025)
    #expect(abs(motion.shake.value) > 1)
    clock.advance(1.5)
    #expect(abs(motion.shake.value) < 0.1)
    #expect(motion.refusalGlow.value == 0)

    motion.flipScope(toClipboard: true)
    #expect(clock.played.last == .generic)
    clock.advance(0.03)
    #expect(motion.flipSqueeze.value > 0.5)

    motion.keyPulse(.submit)
    #expect(motion.keyReturn.value == 1)
    clock.advance(0.8)
    #expect(motion.keyReturn.value == 0)
}

// MARK: Drag, pendulum banking, center magnet, throw and wall impact

@Test @MainActor func draggingLiftsBanksMagnetizesCenterAndLevelsWhenPaused() {
    let clock = SpringClock(manual: true)
    let motion = PaletteMotion(clock: clock)
    let start = CGPoint(x: 300, y: 400)
    let bounds = PaletteDragBounds(visible: testScreen)

    motion.show(cardFrame: CGRect(origin: start, size: CommandPalettePanel.size), visible: testScreen)
    motion.beginDrag(mouse: CGPoint(x: 500, y: 500), cardOrigin: start, visible: testScreen, grabOffsetX: 180)
    clock.advance(0.05)
    #expect(motion.isDragging && motion.lift.value > 0.3)

    // Move right toward screen center: banking responds to pointer velocity.
    let deltaToCenter = CGFloat(bounds.centerX) - start.x
    motion.drag(mouse: CGPoint(x: 500 + deltaToCenter * 0.5, y: 500), visible: testScreen)
    clock.advance(0.02)
    motion.drag(mouse: CGPoint(x: 500 + deltaToCenter, y: 500), visible: testScreen)
    #expect(motion.snappedToCenter)
    #expect(clock.played.contains(.alignment))
    clock.advance(0.02)
    #expect(abs(motion.bankZ.value) > 0.1)

    // Holding still decays the pendulum swing smoothly back to level.
    clock.advance(0.5)
    #expect(abs(motion.bankZ.value) < 0.05)

    // Slow release while snapped lands dead-center.
    var settled: CGPoint?
    motion.onPositionSettle = { settled = $0 }
    motion.endDrag(visible: testScreen)
    clock.advance(1.5)
    #expect(settled != nil)
    #expect(abs(Double(settled!.x) - bounds.centerX) < 0.5)
}

@Test @MainActor func throwingIntoScreenWallSquashesGlowsThunksAndSettlesInsideBounds() {
    let clock = SpringClock(manual: true)
    let motion = PaletteMotion(clock: clock)
    let bounds = PaletteDragBounds(visible: testScreen)
    let nearRight = CGPoint(x: bounds.maxX - 40, y: 400)

    motion.show(cardFrame: CGRect(origin: nearRight, size: CommandPalettePanel.size), visible: testScreen)
    motion.beginDrag(mouse: CGPoint(x: 1000, y: 500), cardOrigin: nearRight, visible: testScreen)
    clock.advance(0.016)
    motion.drag(mouse: CGPoint(x: 1030, y: 500), visible: testScreen)
    clock.advance(0.016)
    motion.drag(mouse: CGPoint(x: 1065, y: 500), visible: testScreen)

    var settled: CGPoint?
    motion.onPositionSettle = { settled = $0 }
    motion.endDrag(visible: testScreen)

    var sawImpact = false
    var sawAnchorTrailing = false
    for _ in 0..<25 {
        clock.advance(1.0 / 60)
        if motion.impactEdge == .trailing && motion.impactGlow.value > 0.1 && motion.squashX.value > 0.005 {
            sawImpact = true
            if motion.cardPose.scaleAnchor == .trailing { sawAnchorTrailing = true }
        }
    }
    #expect(sawImpact)
    #expect(sawAnchorTrailing)
    #expect(clock.played.contains(.levelChange))

    clock.advance(1.5)
    #expect(settled != nil)
    #expect(Double(settled!.x) <= bounds.maxX + 0.5)
}

@Test @MainActor func springHomeBoomerangsToHomeAndIsInterruptible() {
    let clock = SpringClock(manual: true)
    let motion = PaletteMotion(clock: clock)
    let start = CGPoint(x: 80, y: 200)
    let home = PalettePlacement.frame(size: CommandPalettePanel.size, visible: testScreen, saved: nil)

    motion.show(cardFrame: CGRect(origin: start, size: CommandPalettePanel.size), visible: testScreen)
    motion.springHome(to: home.origin, visible: testScreen)
    #expect(clock.played.last == .alignment)
    clock.advance(0.06)
    #expect(motion.x.value > Double(start.x) && motion.x.value < Double(home.origin.x))

    // Grabbing mid-flight stops the return right where the card is.
    let caught = CGPoint(x: motion.x.value, y: motion.y.value)
    motion.beginDrag(mouse: CGPoint(x: 300, y: 300), cardOrigin: caught, visible: testScreen)
    #expect(!motion.x.isMoving && !motion.y.isMoving)
}

@Test @MainActor func draggingAcrossAnInteriorMonitorSeamGlidesWithoutHittingAWall() {
    let main = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    let left = CGRect(x: -1512, y: 458, width: 1512, height: 982)
    let openMain = PaletteOpenEdges.of(main, among: [main, left])
    let openLeft = PaletteOpenEdges.of(left, among: [main, left])
    #expect(openMain == [.leading])
    #expect(openLeft == [.trailing])

    let bounds = PaletteDragBounds(visible: main, openEdges: openMain)
    // Crossing the shared left seam at x = 0 moves freely into the neighboring display instead of rubber-banding.
    let crossed = bounds.dragged(raw: CGPoint(x: -240, y: 600))
    #expect(crossed.x == -240)
    // The outer right wall still resists elastically.
    let outerRight = bounds.dragged(raw: CGPoint(x: bounds.maxX + 100, y: 600))
    #expect(outerRight.x > bounds.maxX && outerRight.x < bounds.maxX + PaletteDragBounds.edgeResistanceLimit)
}

// MARK: Reduce Motion and still draws

@Test @MainActor func reduceMotionSwapsSpatialMotionForCleanFadesAndGlows() {
    let clock = SpringClock(manual: true)
    clock.reduceMotion = true
    let motion = PaletteMotion(clock: clock)
    let home = PalettePlacement.frame(size: CommandPalettePanel.size, visible: testScreen, saved: nil)

    motion.show(cardFrame: home, visible: testScreen)
    clock.advance(0.04)
    let pose = motion.cardPose
    #expect(pose.opacity > 0 && pose.opacity < 1)
    #expect(pose.scaleX == 1 && pose.scaleY == 1)
    #expect(pose.offsetX == 0 && pose.offsetY == 0)
    #expect(pose.bankZ == 0)

    motion.refuse()
    #expect(motion.refusalGlow.value == 1)
    #expect(motion.shake.value == 0)
    #expect(clock.played.last == .levelChange)
}

@Test @MainActor func drawsStillsJumpsEveryPaletteSpringStraightToRest() {
    let clock = SpringClock(manual: true)
    clock.drawsStills = true
    let motion = PaletteMotion(clock: clock)
    let home = PalettePlacement.frame(size: CommandPalettePanel.size, visible: testScreen, saved: nil)

    motion.show(cardFrame: home, visible: testScreen)
    #expect(motion.reveal.value == 1)
    #expect(!motion.reveal.isMoving)
    motion.selection.move(to: 0, rowCount: 4, userDriven: false)
    motion.selection.move(to: 2, rowCount: 4, userDriven: true)
    #expect(!motion.selection.top.isMoving && !motion.selection.bottom.isMoving)
    #expect(motion.selection.top.value == Double(PaletteCardLayout.rowFrame(at: 2).top))
}

// MARK: Press-and-slide scrubbing

@Test func scrubPressesAndSelectsRowsItCrossesAndRunsTheOneLetGoOn() {
    var scrub = PaletteScrub()
    let visible: ClosedRange<CGFloat> = 0...308
    let second = PaletteCardLayout.rowFrame(at: 1)
    let middle = CGPoint(x: 100, y: (second.top + second.bottom) / 2)
    #expect(scrub.handle(.moved(middle, visible: visible, enabled: [true, false, true])) == [.press(false), .select(1)])
    #expect(scrub.pressedRow == 1)
    let first = PaletteCardLayout.rowFrame(at: 0)
    #expect(scrub.handle(.moved(CGPoint(x: 100, y: first.top + 4), visible: visible, enabled: [true, false, true]))
        == [.press(true), .select(0)])
    #expect(scrub.handle(.released(CGPoint(x: 100, y: first.top + 4), visible: visible, rowCount: 3)) == [.press(false), .choose(0)])
    #expect(scrub.mode == .idle)
    // The gesture ending after a release changes nothing more.
    #expect(scrub.handle(.cancelled) == [])
}

@Test func scrubRunsNothingLetGoOffTheRowsTheListShows() {
    var scrub = PaletteScrub()
    let visible: ClosedRange<CGFloat> = 0...308
    let eighth = PaletteCardLayout.rowFrame(at: 7)
    let hidden = CGPoint(x: 100, y: (eighth.top + eighth.bottom) / 2)
    #expect(hidden.y > visible.upperBound)
    let enabled = Array(repeating: true, count: 10)
    #expect(scrub.handle(.moved(hidden, visible: visible, enabled: enabled)) == [.press(false)])
    #expect(scrub.pressedRow == nil)
    #expect(scrub.handle(.released(hidden, visible: visible, rowCount: 10)) == [.press(false)])

    // Scrolled down, the same row is on screen and runs.
    _ = scrub.handle(.moved(hidden, visible: 200...508, enabled: enabled))
    #expect(scrub.handle(.released(hidden, visible: 200...508, rowCount: 10)) == [.press(false), .choose(7)])

    // A gesture that ends without a release lets go of the row and runs nothing.
    _ = scrub.handle(.moved(hidden, visible: 200...508, enabled: enabled))
    #expect(scrub.handle(.cancelled) == [.press(false)])
    #expect(scrub.mode == .idle)
}

@Test @MainActor func rowPressStaysBoundUntilReleaseSpringSettles() {
    let clock = SpringClock(manual: true)
    let selection = PaletteSelectionMotion(clock: clock)

    selection.setPressed(true, rowID: "menu:export")
    clock.advance(0.25)
    #expect(selection.pressedRowID == "menu:export")
    #expect(selection.rowPress.value > 0.9)

    // Releasing starts the return spring; the row stays bound while it glides back.
    selection.setPressed(false)
    clock.advance(0.03)
    #expect(selection.pressedRowID == "menu:export")
    #expect(selection.rowPress.value > 0.05 && selection.rowPress.value < 0.95)

    // Once the spring settles at zero, the row unbinds.
    clock.advance(0.8)
    #expect(selection.rowPress.value == 0)
    #expect(selection.pressedRowID == nil)
}
