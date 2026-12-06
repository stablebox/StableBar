import CoreGraphics
@testable import StableBar
import Testing

@Test func aCriticallyDampedSpringSettlesWithoutOvershooting() {
    var spring = SpringValue(value: 0, target: 400)
    var peak = 0.0
    for _ in 0..<60 {
        spring.step(by: 1 / 120, motion: .switchMorph)
        peak = max(peak, spring.value)
    }
    // The integration may round past the target, never visibly.
    #expect(peak < 400.5)
    #expect(spring.isSettled(within: 0.5))
}

@Test func retargetingKeepsWhereTheSpringIsAndHowFastItMoves() {
    var spring = SpringValue(value: 0, target: 400)
    for _ in 0..<12 { spring.step(by: 1 / 120, motion: .switchMorph) }
    let (value, velocity) = (spring.value, spring.velocity)
    spring.target = 0
    #expect(spring.value == value && spring.velocity == velocity)
    spring.step(by: 1 / 120, motion: .switchMorph)
    // Its speed still carries it forward on the first frame.
    #expect(spring.value > value)
}

@Test func aStallCountsAsOneFrame() {
    let frame = 1.0 / 60
    #expect(SpringValue.stepDuration(elapsed: 0.3, frame: frame) == frame)
    #expect(SpringValue.stepDuration(elapsed: 0.02, frame: frame) == 0.02)
}

@Test func aLongStepStaysStable() {
    var spring = SpringValue(value: 0, target: 100)
    spring.step(by: 1 / 60 * 3, motion: .switchMorph)
    #expect(spring.value > 0 && spring.value <= 100)
}

@Test func aFrameSpringMovesAndResizesTogether() {
    var spring = FrameSpring(from: CGRect(x: 0, y: 0, width: 900, height: 600), to: CGRect(x: 300, y: 100, width: 700, height: 500))
    for _ in 0..<60 { spring.step(by: 1 / 120, motion: .switchMorph) }
    #expect(spring.isSettled)
    #expect(abs(spring.frame.minX - 300) < 0.5 && abs(spring.frame.width - 700) < 0.5)
}

@Test func anOpacityIsSettledOnlyOnceItHasStoppedMoving() {
    var spring = SpringValue(value: 0, target: 1)
    while abs(spring.value - 1) >= 0.01 { spring.step(by: 1 / 120, motion: .switchMorph) }
    // Within the tolerance, but still moving at about a fifth of an opacity a second.
    #expect(!spring.isSettled(within: 0.01))
    for _ in 0..<120 { spring.step(by: 1 / 120, motion: .switchMorph) }
    #expect(spring.isSettled(within: 0.01))
}
