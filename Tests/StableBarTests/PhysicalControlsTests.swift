import AppKit
import SwiftUI
import Testing
@testable import StableBar

private let track = PopupStepTrack(width: 200, steps: SliderSteps(range: 0...10, step: 1))

@Test func magnetPullsTowardTheNearestStep() {
    #expect(abs(track.magnet(track.x(of: 3)) - track.x(of: 3)) < 1e-9)
    let gap = track.x(of: 4) - track.x(of: 3)
    let past = track.x(of: 3) + gap * 0.3
    #expect(abs(track.magnet(past) - track.x(of: 3)) < abs(past - track.x(of: 3)))
    let halfway = track.x(of: 3) + gap / 2
    #expect(abs(track.magnet(halfway) - halfway) < 1e-9)
}

@Test(arguments: [Double.leastNonzeroMagnitude, 0.001])
func stepsTooCloseToTellApartPullTheKnobNowhere(step: Double) {
    let dense = PopupStepTrack(width: 200, steps: SliderSteps(range: 0...1, step: step))
    for x in [10.0, 47.3, 160, 190] { #expect(dense.magnet(x) == x) }
    #expect(dense.drawn(dense.magnet(dense.x(of: 1) + 40)) < dense.x(of: 1) + 40, "It still resists past an end")
}

@Test func theKnobResistsPastTheEnds() {
    let past = track.drawn(track.magnet(track.x(of: 10) + 40))
    #expect(past > track.x(of: 10) && past <= track.x(of: 10) + PopupStepTrack.overdragLimit)
    let before = track.drawn(track.magnet(track.x(of: 0) - 40))
    #expect(before < track.x(of: 0) && before >= track.x(of: 0) - PopupStepTrack.overdragLimit)
    #expect(track.drawn(track.x(of: 4)) == track.x(of: 4))
}

@Test func aPointerPicksTheStepUnderIt() {
    #expect(track.value(at: track.x(of: 7) + 3) == 7)
    #expect(track.value(at: -50) == 0)
    #expect(track.value(at: 500) == 10)
}

@Test func arrowKeysStepWithinTheRange() {
    #expect(track.value(after: 10, forward: true) == 10)
    #expect(track.value(after: 0, forward: false) == 0)
    #expect(track.value(after: 4, forward: true) == 5)
}

@MainActor @Test func aStepTooSmallToCountInAnIntegerStillPlacesAndDragsTheKnob() {
    let tiny = PopupStepTrack(width: 200, steps: SliderSteps(range: 0...1, step: 1e-20))
    #expect(tiny.stepIndex(at: tiny.x(of: 0)) == 0)
    #expect(tiny.stepIndex(at: tiny.x(of: 1)) > 0)
    #expect(tiny.stepIndex(at: tiny.x(of: 1) + 50) == tiny.stepIndex(at: tiny.x(of: 1)))
    let clock = SpringClock(manual: true)
    let model = PhysicalStepModel(clock: clock)
    model.track = tiny
    model.place(tiny.x(of: 0.5))
    model.drag(x: tiny.x(of: 0.8))
    clock.advance(0.3)
    #expect(abs(model.knobX - tiny.x(of: 0.8)) < 1)
}

private let segments = SegmentGeometry(frames: (0..<3).map { CGRect(x: Double($0) * 60, y: 0, width: 60, height: 24) })

@Test func thePillLeadsWithItsFrontEdge() {
    let pill = segments.pill(from: 0, to: 2, progress: 0.5, trail: 0.2)
    #expect(pill.width > 60)
    #expect(pill.maxX > segments.frames[1].midX)
}

@Test func thePillRestsOnItsSegment() {
    #expect(segments.pill(from: 1, to: 1, progress: 1, trail: 1) == segments.frames[1])
}

@Test func aPillOverSegmentsWhoseMiddlesCoincideStaysFinite() {
    let stacked = SegmentGeometry(frames: [CGRect(x: 0, y: 0, width: 60, height: 24), CGRect(x: 0, y: 0, width: 60, height: 24)])
    for center in [-20.0, 30, 80] {
        let pill = stacked.pill(centeredAt: center)
        let edges = [pill.minX, pill.minY, pill.width, pill.height]
        #expect(edges.allSatisfy { $0.isFinite })
    }
    let unlaid = SegmentGeometry(frames: [.zero, .zero, .zero])
    #expect(unlaid.pill(centeredAt: 0) == .zero)
}

@Test func thePillTrailsWithItsBackEdgeWhenGoingBackward() {
    let pill = segments.pill(from: 2, to: 0, progress: 0.5, trail: 0.2)
    #expect(pill.minX < segments.frames[1].midX)
    #expect(pill.maxX > segments.frames[2].minX)
}

@MainActor
private func steppedModel(_ clock: SpringClock) -> PhysicalStepModel {
    let model = PhysicalStepModel(clock: clock)
    model.track = track
    model.place(track.x(of: 0))
    return model
}

@MainActor @Test func draggingAcrossAStepPopsItsDotAndLettingGoSettlesTheClock() {
    let clock = SpringClock(manual: true)
    let model = steppedModel(clock)
    #expect(model.popIndex == nil)
    model.drag(x: track.x(of: 5))
    clock.advance(0.3)
    model.drag(x: track.x(of: 5))
    #expect(model.popIndex == 5)
    #expect(abs(model.motion.spring.value - track.x(of: 5)) < 1e-6)
    #expect(model.release() == 5)
    clock.advance(3)
    #expect(!clock.isRunning)
}

@MainActor @Test func aCancelledDragGoesBackWithoutATickOrAPop() {
    let clock = SpringClock(manual: true)
    let model = steppedModel(clock)
    model.drag(x: track.x(of: 5))
    clock.advance(0.3)
    model.drag(x: track.x(of: 5))
    let played = clock.played
    #expect(model.popIndex == 5)
    model.cancel()
    clock.advance(3)
    #expect(model.knobX == track.x(of: 0))
    #expect(clock.played == played && model.popIndex == 5, "The way back isn't the user's change")
}

@MainActor @Test func aPressCancelledAfterADragReturnsTheKnobToWhereTheDragLanded() {
    let clock = SpringClock(manual: true)
    let model = steppedModel(clock)
    model.drag(x: track.x(of: 5))
    clock.advance(0.3)
    model.drag(x: track.x(of: 5))
    #expect(model.release() == 5)
    clock.advance(3)
    model.drag(x: track.x(of: 5))
    model.cancel()
    clock.advance(3)
    #expect(model.knobX == track.x(of: 5))
}

@MainActor @Test func aValueFromOutsideMovesTheKnobWithoutATickOrAPop() {
    let clock = SpringClock(manual: true)
    let model = steppedModel(clock)
    model.place(track.x(of: 5))
    clock.advance(3)
    #expect(model.knobX == track.x(of: 5))
    #expect(clock.played.isEmpty && model.popIndex == nil, "A script's value or a resized track isn't the user's change")
    model.drag(x: track.x(of: 5))
    clock.advance(0.3)
    model.drag(x: track.x(of: 6))
    model.drag(x: track.x(of: 7))
    #expect(clock.played == [.alignment, .alignment] && model.popIndex == 7)
    _ = model.release()
    clock.advance(3)
    model.place(track.x(of: 2))
    clock.advance(3)
    #expect(clock.played.count == 2 && model.popIndex == 7, "Once settled, a new value from outside is quiet again")
}

@MainActor @Test func aStepFromTheKeyboardTicksAsTheKnobCrosses() {
    let clock = SpringClock(manual: true)
    let model = steppedModel(clock)
    model.step(to: 1)
    model.place(track.x(of: 1))
    clock.advance(3)
    #expect(clock.played == [.alignment] && model.popIndex == 1)
    model.bump(forward: false)
    #expect(clock.played == [.alignment, .levelChange])
}

@MainActor @Test func aSegmentChosenFromOutsideMovesThePillWithoutATick() {
    let clock = SpringClock(manual: true)
    let model = segmentModel(clock)
    model.select(2, haptic: false)
    clock.advance(3)
    #expect(model.pill == segments.frames[2] && clock.played.isEmpty)
    model.begin(30)
    #expect(model.end() == 0)
    #expect(clock.played == [.alignment], "A click is the user's change")
}

@MainActor @Test func underReducedMotionTheDotDoesNotPopButTheKnobStillFollows() {
    let clock = SpringClock(manual: true)
    clock.reduceMotion = true
    let model = steppedModel(clock)
    model.drag(x: track.x(of: 4))
    #expect(model.pop.value == 0)
    #expect(abs(model.motion.spring.value - track.x(of: 4)) < 1e-6)
}

@MainActor @Test func thePillSetsOffWithItsFrontEdgeAheadAndLandsOnTheSegment() {
    let clock = SpringClock(manual: true)
    let model = PhysicalSegmentModel(selected: 0, clock: clock)
    model.measured(segments)
    model.select(2)
    clock.advance(0.1)
    #expect(model.right.value - segments.frames[0].maxX > model.left.value - segments.frames[0].minX)
    clock.advance(3)
    #expect(model.pill == segments.frames[2])
    #expect(!clock.isRunning)
}

@MainActor @Test func theCheckboxTickDrawsOnAndPressSettlesBack() {
    let clock = SpringClock(manual: true)
    let model = PhysicalCheckboxModel(on: false, clock: clock)
    model.press.to(1)
    model.on.to(1)
    clock.advance(0.05)
    #expect(model.on.value > 0 && model.on.value < 1)
    model.press.to(0)
    clock.advance(3)
    #expect(model.on.value == 1 && model.press.value == 0)
    #expect(!clock.isRunning)
}

@Test func aLevelBarsFillEndsAtItsLevelOfTheLevelsItHasNow() {
    let three = LevelBarFill(index: 1, count: 3, width: 300)
    let four = LevelBarFill(index: 1, count: 4, width: 300)
    #expect(three.end == 200 && four.end == 150)
    #expect(four != three, "Another number of levels moves the edge")
    #expect(!four.springs(from: three), "It jumps there, as for another width")
    #expect(!LevelBarFill(index: 1, count: 3, width: 240).springs(from: three))
    #expect(LevelBarFill(index: 2, count: 3, width: 300).springs(from: three), "Another level springs there")
}

@Test func underReducedMotionTheTickFadesInWholeInsteadOfDrawing() {
    let smooth = PhysicalCheckboxModel.look(on: 0.3, feel: .of(.smooth, reduceMotion: false))
    #expect(smooth.tick == 0.3 && smooth.fillScale < 1)
    for reduced in [SpringFeel.of(.smooth, reduceMotion: true), .of(.none, reduceMotion: false)] {
        let look = PhysicalCheckboxModel.look(on: 0.3, feel: reduced)
        #expect(look.tick == 1 && look.fillScale == 1, "Nothing draws or grows")
        #expect(look.tickOpacity > 0 && look.tickOpacity < 1 && look.fillOpacity == look.tickOpacity, "Both fade")
        #expect(PhysicalCheckboxModel.look(on: 0, feel: reduced).tickOpacity == 0)
        #expect(PhysicalCheckboxModel.look(on: 1, feel: reduced).tickOpacity == 1)
    }
}

@MainActor @Test func togglingTheCheckboxSendsTheValueItNowShows() {
    let model = PhysicalCheckboxModel(on: false, clock: SpringClock(manual: true))
    #expect(model.toggle(from: false) == true)
    #expect(model.shown(false) == true)
    #expect(model.toggle(from: false) == false)
    #expect(model.shown(false) == false)
    model.reset()
    #expect(model.shown(true) == true, "A value from outside replaces the user's")
    #expect(model.toggle(from: true) == false)
    #expect(model.shown(true) == false)
}

@MainActor
private func segmentModel(_ clock: SpringClock, selected: Int = 0) -> PhysicalSegmentModel {
    let model = PhysicalSegmentModel(selected: selected, clock: clock)
    model.measured(segments)
    return model
}

@MainActor @Test func clickingAnotherSegmentSelectsItAndThePillSettlesOnIt() {
    let clock = SpringClock(manual: true)
    let model = segmentModel(clock)
    model.begin(150)
    #expect(model.end() == 2)
    #expect(model.selected == 2)
    clock.advance(3)
    #expect(model.pill == segments.frames[2])
    #expect(!clock.isRunning)
}

@MainActor @Test func draggingThePillAcrossSegmentsSelectsTheOneUnderThePointerOnRelease() {
    let clock = SpringClock(manual: true)
    let model = segmentModel(clock)
    model.begin(30)
    for x in stride(from: 40.0, through: 100, by: 10) {
        clock.advance(0.1)
        model.move(x)
    }
    #expect(model.dragging)
    #expect(model.pill?.midX == 100)
    #expect(model.end() == 1)
    clock.advance(3)
    #expect(model.selected == 1)
    #expect(model.pill == segments.frames[1])
}

@MainActor @Test func aMoveOfThreePointsOrLessIsAClick() {
    let clock = SpringClock(manual: true)
    let model = segmentModel(clock, selected: 1)
    model.begin(90)
    model.move(93)
    #expect(!model.dragging)
    model.move(94)
    #expect(model.dragging)
    model.cancel()

    model.begin(150)
    model.move(152)
    #expect(!model.dragging)
    #expect(model.end() == 2)
}

@MainActor @Test func draggingPastEitherEndStretchesThePillOnlyALittleAndItSettlesBack() {
    let clock = SpringClock(manual: true)
    let model = segmentModel(clock)
    model.begin(30)
    model.move(-300)
    let low = model.pill!
    #expect(low.minX < segments.frames[0].minX)
    #expect(low.minX >= segments.frames[0].minX - SegmentGeometry.overdragLimit)
    #expect(model.end() == 0)
    clock.advance(3)
    #expect(model.pill == segments.frames[0])

    let high = segments.pill(centeredAt: 1000)
    #expect(high.maxX > segments.frames[2].maxX)
    #expect(high.maxX <= segments.frames[2].maxX + SegmentGeometry.overdragLimit)
}

@MainActor @Test func cancellingADragSendsThePillBackWithoutChangingTheSelection() {
    let clock = SpringClock(manual: true)
    let model = segmentModel(clock)
    model.begin(30)
    model.move(100)
    #expect(model.pill?.midX == 100)
    model.cancel()
    clock.advance(3)
    #expect(model.selected == 0)
    #expect(model.pill == segments.frames[0])
    #expect(!clock.isRunning)
}

@MainActor @Test func aHardFlickPastTheEndStretchesTheKnobOnlySoFar() {
    let clock = SpringClock(manual: true)
    let model = steppedModel(clock)
    model.drag(x: track.x(of: 6))
    clock.advance(0.3)
    for step in 0...6 {
        model.drag(x: track.x(of: 6) + Double(step) * 14)
        clock.advance(0.016)
    }
    #expect(model.release() == 10)
    var furthest = 0.0, carried = 0.0
    for _ in 0..<120 {
        clock.advance(1.0 / 60)
        furthest = max(furthest, model.knobX)
        carried = max(carried, model.motion.spring.value)
    }
    #expect(carried > track.x(of: 10), "The flick carries the knob on past the end")
    #expect(furthest > track.x(of: 10) && furthest < carried, "where it gives with resistance")
    #expect(furthest <= track.x(of: 10) + PopupStepTrack.overdragLimit)
    clock.advance(3)
    #expect(model.knobX == track.x(of: 10))
}

@MainActor @Test func placingTheKnobAtWhereAFlickIsHeadedLeavesTheFlickAlone() {
    let clock = SpringClock(manual: true)
    let model = steppedModel(clock)
    model.drag(x: track.x(of: 2))
    clock.advance(0.3)
    for step in 0...6 {
        model.drag(x: track.x(of: 2) + Double(step) * 12)
        clock.advance(0.016)
    }
    let landed = model.release()
    let rest = track.x(of: landed)
    let velocity = model.motion.spring.velocity
    model.place(rest)
    #expect(model.motion.spring.target == rest)
    #expect(model.motion.spring.velocity == velocity)
    clock.advance(3)
    #expect(model.knobX == rest)
}

@Test func aPressSinksByItsDepthOrDimsWhenMotionIsReduced() {
    let smooth = SpringFeel.of(.smooth, reduceMotion: false)
    #expect(PressSink.look(amount: 1, depth: 0.04, feel: smooth) == (0.96, 1))
    #expect(PressSink.look(amount: 1, depth: 0.08, feel: smooth) == (0.92, 1))
    #expect(PressSink.look(amount: 0.5, depth: 0.08, feel: smooth) == (0.96, 1))
    #expect(PressSink.look(amount: 0, depth: 0.04, feel: smooth) == (1, 1))
    for reduced in [SpringFeel.of(.smooth, reduceMotion: true), .of(.none, reduceMotion: false)] {
        #expect(PressSink.look(amount: 1, depth: 0.04, feel: reduced) == (1, 0.7), "It dims instead of sinking")
        #expect(PressSink.look(amount: 0, depth: 0.04, feel: reduced) == (1, 1))
    }
}

@MainActor @Test func underReducedMotionAPressFadesItsDimInAndOut() {
    let clock = SpringClock(manual: true)
    clock.reduceMotion = true
    let sink = PressSink(clock: clock)
    sink.set(pressed: true)
    #expect(sink.amount == 0 && clock.isRunning, "A fade, not a jump")
    clock.advance(0.05)
    #expect(sink.look(depth: 0.04).scale == 1 && sink.look(depth: 0.04).opacity < 1)
    clock.advance(1)
    #expect(sink.look(depth: 0.04) == (1, 0.7))
    sink.set(pressed: false)
    clock.advance(1)
    #expect(sink.look(depth: 0.04) == (1, 1))
    #expect(!clock.isRunning)
}

@MainActor @Test func aSinkingButtonSettlesBackAndStopsTheClock() {
    let clock = SpringClock(manual: true)
    let sink = PressSink(clock: clock)
    sink.set(pressed: true)
    clock.advance(0.5)
    #expect(abs(sink.amount - 1) < 0.01)
    sink.set(pressed: false)
    clock.advance(3)
    #expect(sink.amount == 0)
    #expect(!clock.isRunning)
}

@MainActor @Test func aHoverFillFadesInFasterThanOut() {
    #expect(HoverFillFade.duration(hovering: true) == 0.08)
    #expect(HoverFillFade.duration(hovering: false) == 0.15)
}

@MainActor @Test func aPillMeasuredWithItsSegmentChosenStartsThereAndStillMovesAfter() {
    let clock = SpringClock(manual: true)
    let model = PhysicalSegmentModel(selected: 0, clock: clock)
    model.measured(segments, selecting: 2)
    #expect(model.selected == 2)
    #expect(model.pill == segments.frames[2])
    #expect(!clock.isRunning)
    model.select(0)
    clock.advance(0.1)
    #expect(model.pill != segments.frames[2])
    clock.advance(3)
    #expect(model.pill == segments.frames[0])
}

@MainActor @Test func aCheckboxRowIsAsTallAsTheNativeOneAndTakesItsOwnWidth() {
    let appearance = WidgetAppearance(WidgetStyle(), defaults: WidgetStyle())
    let proposal = CGSize(width: 400, height: 400)
    let row = NSHostingController(rootView: PhysicalCheckbox(title: "Keep the screen awake", isOn: true, appearance: appearance) { _ in })
    let native = NSHostingController(rootView: Toggle("Keep the screen awake", isOn: .constant(true)))
    #expect(abs(row.sizeThatFits(in: proposal).height - native.sizeThatFits(in: proposal).height) < 0.5)
    #expect(row.sizeThatFits(in: proposal).width < 200, "It doesn't take the whole width offered")
}

@MainActor @Test func hoverLensJumpsInPlaceFirstThenGlidesAndStretchesBetweenRows() {
    let clock = SpringClock(manual: true)
    let lens = HoverLensModel(clock: clock)
    let row0 = CGRect(x: 0, y: 0, width: 240, height: 32)
    let row2 = CGRect(x: 0, y: 64, width: 240, height: 32)
    let id0 = UUID(), id2 = UUID()

    lens.hover(row0, row: id0)
    #expect(lens.frame == row0, "Appears in place when entering from hidden")
    clock.advance(0.3)
    #expect(lens.opacity.value > 0.9)

    lens.hover(row2, row: id2)
    lens.leave(row: id0)
    #expect(lens.opacity.target == 1, "Leaving an earlier row doesn't hide the newly hovered one")
    clock.advance(0.05)
    #expect(lens.frame.minY > 0 && lens.frame.minY < 64)
    #expect(lens.scale.y > 1 && lens.scale.x < 1, "Stretches vertically while gliding")

    clock.advance(3)
    #expect(lens.frame == row2 && lens.scale.y == 1 && !clock.isRunning)

    lens.hover(row0, row: id0, enabled: false)
    #expect(lens.opacity.target == 0, "Hovering a disabled row clears the lens")
    clock.advance(1)
    #expect(lens.opacity.value == 0 && !clock.isRunning)

    lens.hover(row2, row: id2)
    clock.advance(0.3)
    lens.leave(row: id2)
    clock.advance(1)
    #expect(lens.opacity.value == 0 && !clock.isRunning)

    clock.reduceMotion = true
    lens.hover(row0, row: id0)
    clock.advance(0.3)
    lens.hover(row2, row: id2)
    #expect(lens.frame == row2 && lens.scale.y == 1, "Reduced motion jumps without stretching")
}

@Test func drawnCheckmarkDrawsOnSmoothAndFadesWholeUnderReduceMotion() {
    let smooth = DrawnCheckmarkLook.look(value: 0.4, feel: .of(.smooth, reduceMotion: false))
    #expect(smooth.trim == 0.4 && smooth.opacity == 1)
    #expect(DrawnCheckmarkLook.look(value: 0, feel: .of(.smooth, reduceMotion: false)).opacity == 0)
    for reduced in [SpringFeel.of(.smooth, reduceMotion: true), .of(.none, reduceMotion: false)] {
        let look = DrawnCheckmarkLook.look(value: 0.4, feel: reduced)
        #expect(look.trim == 1 && look.opacity == 0.4)
    }
}

@MainActor @Test func physicalSwitchTogglesOnClickDragsAndSquashesAtEnds() {
    let clock = SpringClock(manual: true)
    let model = PhysicalSwitchModel(isOn: false, clock: clock)
    model.begin(10)
    clock.advance(0.2)
    #expect(model.press.value > 0.8)
    #expect(model.end(current: false) == true)
    #expect(clock.played == [.alignment])
    clock.advance(3)
    #expect(model.pos.value == 1 && model.press.value == 0 && !clock.isRunning)

    // Drag back past halfway flips it off.
    model.begin(26)
    model.move(10, travel: 14)
    clock.advance(0.05)
    #expect(model.end(current: true) == false)
    clock.advance(3)
    #expect(model.pos.value == 0 && !clock.isRunning)

    // Cancelled drag returns to the starting state.
    model.begin(6)
    model.move(22, travel: 14)
    model.cancel(current: false)
    clock.advance(3)
    #expect(model.pos.value == 0)

    // Releasing a click outside without dragging cancels without toggling.
    model.begin(6)
    #expect(model.end(current: false, inside: false) == false)
    clock.advance(3)
    #expect(model.pos.value == 0 && !clock.isRunning)

    // Under Reduce Motion, the thumb jumps while the track fill fades.
    clock.reduceMotion = true
    model.begin(6)
    #expect(model.end(current: false, inside: true) == true)
    #expect(model.pos.value == 1, "Thumb jumps under Reduce Motion")
    #expect(model.fill.value < 1 && clock.isRunning, "Track fill still fades")
    clock.advance(1)
    #expect(model.fill.value == 1 && !clock.isRunning)

    // Look widens on press and squashes on overshoot under smooth motion, and stays rigid under Reduce Motion.
    let smooth = SpringFeel.of(.smooth, reduceMotion: false)
    let resting = PhysicalSwitchModel.look(pos: 0, velocity: 0, press: 0, width: 34, height: 20, feel: smooth)
    let pressed = PhysicalSwitchModel.look(pos: 0, velocity: 0, press: 1, width: 34, height: 20, feel: smooth)
    let squashed = PhysicalSwitchModel.look(pos: 1.2, velocity: 0, press: 0, width: 34, height: 20, feel: smooth)
    #expect(pressed.thumbWidth > resting.thumbWidth)
    #expect(squashed.thumbWidth < resting.thumbWidth)

    let reduced = SpringFeel.of(.smooth, reduceMotion: true)
    let reducedPressed = PhysicalSwitchModel.look(pos: 0, velocity: 10, press: 1, width: 34, height: 20, feel: reduced)
    #expect(reducedPressed.thumbWidth == resting.thumbWidth)
}

@MainActor @Test func placingASegmentFromUnselectedJumpsInPlaceWithAConsistentTick() {
    let clock = SpringClock(manual: true)
    let model = segmentModel(clock, selected: 0)
    model.place(0, haptic: true)
    #expect(model.pill == segments.frames[0] && clock.played == [.alignment] && !clock.isRunning)
    model.place(2, haptic: true)
    #expect(model.pill == segments.frames[2] && clock.played == [.alignment, .alignment] && !clock.isRunning)
}

@Test func smoothAndSpringPopupLayerAnimationsHaveNoBounce() throws {
    for curve in [WidgetAnimation.Curve.smooth, .spring] {
        let spring = try #require(WidgetAnimation(curve: curve, duration: 0.25).layerAnimation(keyPath: "transform") as? CASpringAnimation)
        let critical = 2 * sqrt(spring.stiffness * spring.mass)
        #expect(spring.damping >= critical - 1e-4, "\(curve) should be critically damped")
    }
    for curve in [WidgetAnimation.Curve.snappy, .bouncy] {
        let spring = try #require(WidgetAnimation(curve: curve, duration: 0.35).layerAnimation(keyPath: "transform") as? CASpringAnimation)
        let critical = 2 * sqrt(spring.stiffness * spring.mass)
        #expect(spring.damping < critical, "\(curve) should overshoot")
    }
}

@Test func audioDeviceSymbolsAvoidFalseSubstringMatches() {
    #expect(SoundDetails.deviceSymbol(named: "Elgato Wave:3", input: false) == "hifispeaker.fill")
    #expect(SoundDetails.deviceSymbol(named: "Plugable USB Audio", input: false) == "hifispeaker.fill")
    #expect(SoundDetails.deviceSymbol(named: "Yamaha Studio Monitors", input: false) == "hifispeaker.fill")
    #expect(SoundDetails.deviceSymbol(named: "LG HDR 4K", input: false) == "display")
    #expect(SoundDetails.deviceSymbol(named: "Studio Display", input: false) == "display")
    #expect(SoundDetails.deviceSymbol(named: "MacBook Pro Speakers", input: false) == "laptopcomputer")
    #expect(SoundDetails.deviceSymbol(named: "AirPods Pro", input: false) == "airpodspro")
    #expect(SoundDetails.deviceSymbol(named: "MacBook Pro Microphone", input: true) == "mic.fill")
}

@Test func playPauseShapeBuildsPathsAcrossItsMorph() {
    let rect = CGRect(x: 0, y: 0, width: 18, height: 18)
    for morph in [-0.1, 0.0, 0.5, 1.0, 1.1] {
        #expect(!PlayPauseShape(morph: morph).path(in: rect).isEmpty)
    }
}

@MainActor @Test func nowPlayingArtworkCacheLoadsEachPathOnce() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "stablebar-artwork-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let first = dir.appending(path: "a.png")
    let second = dir.appending(path: "b.png")
    let png = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?
        .representation(using: .png, properties: [:]))
    try png.write(to: first)
    try png.write(to: second)

    let loaded = try #require(NowPlayingArtworkCache.image(at: first.path))
    try FileManager.default.removeItem(at: first)
    #expect(NowPlayingArtworkCache.image(at: first.path) === loaded, "Same path reuses the cached image without re-reading disk")
    let next = try #require(NowPlayingArtworkCache.image(at: second.path))
    #expect(next !== loaded)
    #expect(NowPlayingArtworkCache.image(at: nil) == nil)
}
