import CoreGraphics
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

@Test func theMagnetResistsPastTheEnds() {
    #expect(track.magnet(track.x(of: 10) + 40) > track.x(of: 10))
    #expect(track.magnet(track.x(of: 10) + 40) < track.x(of: 10) + 40)
    #expect(track.magnet(track.x(of: 0) - 40) < track.x(of: 0))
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

private let segments = SegmentGeometry(frames: (0..<3).map { CGRect(x: Double($0) * 60, y: 0, width: 60, height: 24) })

@Test func thePillLeadsWithItsFrontEdge() {
    let pill = segments.pill(from: 0, to: 2, progress: 0.5, trail: 0.2)
    #expect(pill.width > 60)
    #expect(pill.maxX > segments.frames[1].midX)
}

@Test func thePillRestsOnItsSegment() {
    #expect(segments.pill(from: 1, to: 1, progress: 1, trail: 1) == segments.frames[1])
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
