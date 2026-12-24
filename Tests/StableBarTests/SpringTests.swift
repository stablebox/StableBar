import AppKit
import Testing
@testable import StableBar

@MainActor
struct SpringTests {
    @Test func smoothAndSnappyRollChangedDigits() {
        #expect(BarMotion.smooth.transition == .numeric)
        #expect(BarMotion.snappy.transition == .numeric)
        #expect(BarMotion.bouncy.transition == .roll)
        #expect(BarMotion.subtle.transition == WidgetTransition.none)
        #expect(BarMotion.none.transition == WidgetTransition.none)
    }

    @Test func springSettlesOnItsTarget() {
        let clock = SpringClock(manual: true)
        let spring = Spring(0, clock: clock)
        spring.to(100)
        clock.advance(2)
        #expect(spring.value == 100)
        #expect(spring.velocity == 0)
        #expect(!spring.isMoving)
    }

    @Test func retargetingKeepsVelocity() {
        let clock = SpringClock(manual: true)
        let spring = Spring(0, clock: clock)
        spring.to(100)
        clock.advance(0.05)
        let before = spring.velocity
        #expect(before > 0)
        spring.to(-50)
        #expect(spring.velocity == before)
    }

    @Test func clockSleepsWhenEverySpringSettles() {
        let clock = SpringClock(manual: true)
        let a = Spring(0, clock: clock), b = Spring(0, role: .press, clock: clock)
        a.to(10)
        b.to(-10)
        #expect(clock.isRunning)
        clock.advance(3)
        #expect(!clock.isRunning)
    }

    @Test func aLiveClockHoldsADisplayLinkOnlyWhileSomethingMovesAndRebuildsItWhenScreensChange() throws {
        try #require(NSScreen.main ?? NSScreen.screens.first)
        let clock = SpringClock(manual: false)
        // A live clock reads Reduce Motion from the system, which jumps any spring but a fade.
        let spring = Spring(0, clock: clock, fades: true)
        #expect(clock.link == nil)
        spring.to(10)
        let first = try #require(clock.link)
        clock.screensChanged()
        let second = try #require(clock.link, "A moving spring goes on, on a link of the screens there are now")
        #expect(second !== first)
        spring.jump(10)
        clock.screensChanged()
        #expect(clock.link == nil, "Nothing moves, so no link waits on a screen that may go away")
        #expect(!clock.isRunning)
    }

    @Test func screensChangingLeavesAManualClockOnItsOwnTime() {
        let clock = SpringClock(manual: true)
        let spring = Spring(0, clock: clock)
        spring.to(10)
        clock.screensChanged()
        #expect(clock.link == nil && clock.isRunning)
        clock.advance(2)
        #expect(spring.value == 10 && !clock.isRunning)
    }

    @Test func aValueThatIsNotFiniteNeverKeepsTheClockRunning() {
        let clock = SpringClock(manual: true)
        let spring = Spring(5, clock: clock)
        for bad in [Double.nan, .infinity, -.infinity] {
            spring.to(bad)
            spring.jump(bad)
            spring.kick(bad)
            #expect(spring.value == 5 && spring.velocity == 0)
            #expect(!clock.isRunning)
        }
        spring.to(10, velocity: .nan)
        clock.advance(2)
        #expect(spring.value == 10 && spring.velocity == 0)
        #expect(!clock.isRunning)
    }

    @Test func onSettleRunsOnceAfterTheLastStep() {
        let clock = SpringClock(manual: true)
        let spring = Spring(0, clock: clock)
        var settled = 0
        spring.onSettle = { settled += 1 }
        spring.to(1)
        clock.advance(3)
        #expect(settled == 1)
    }

    @Test func reducedFeelHasNoStretchAndCriticalDamping() {
        for feel in [SpringFeel.of(.smooth, reduceMotion: true), .of(.none, reduceMotion: false)] {
            #expect(feel.reduced)
            #expect(feel.stretch == 0)
            #expect(feel.travel == 0)
            #expect(feel.damping == 1)
        }
        let clock = SpringClock(manual: true)
        clock.reduceMotion = true
        let spring = Spring(0, clock: clock)
        var settled = 0
        spring.onSettle = { settled += 1 }
        spring.to(40)
        #expect(spring.value == 40)
        #expect(!spring.isMoving)
        #expect(settled == 1)
    }

    @Test func aSetReduceMotionReplacesTheMacsOwn() {
        let clock = SpringClock(manual: false)
        for reduced in [true, false] {
            clock.reduceMotion = reduced
            #expect(clock.feel.reduced == reduced)
        }
    }

    @Test func aClockDrawingStillsJumpsEverySpringFadesIncluded() {
        let clock = SpringClock(manual: true)
        clock.drawsStills = true
        let spring = Spring(0, clock: clock), fade = Spring(0, role: .press, clock: clock, fades: true)
        var settled = 0
        fade.onSettle = { settled += 1 }
        spring.to(40)
        fade.to(1)
        spring.kick(300)
        #expect(spring.value == 40 && fade.value == 1 && settled == 1)
        #expect(!clock.isRunning)
    }

    @Test func aFadingSpringStillFadesWhenReduced() {
        let clock = SpringClock(manual: true)
        clock.reduceMotion = true
        let fade = Spring(0, role: .press, clock: clock, fades: true)
        var peak = 0.0
        fade.onUpdate = { peak = max(peak, fade.value) }
        fade.to(1)
        #expect(fade.value < 1)
        #expect(fade.isMoving)
        clock.advance(1)
        #expect(fade.value == 1)
        #expect(peak <= 1)
    }

    /// Reduce Motion, or motion `none`, coming on while springs move puts them on their targets on the next frame;
    /// a fade goes on fading.
    @Test(arguments: [true, false])
    func reducingMotionMidFlightSettlesMovingSpringsButNotFades(byReduceMotion: Bool) {
        let clock = SpringClock(manual: true)
        let spring = Spring(0, clock: clock), fade = Spring(0, role: .press, clock: clock, fades: true)
        let frame = EdgeFrame(clock: clock)
        let end = CGRect(x: 0, y: 0, width: 300, height: 40)
        var settled = 0, frameSettled = 0
        spring.onSettle = { settled += 1 }
        frame.onSettle = { frameSettled += 1 }
        spring.to(100)
        fade.to(1)
        frame.to(end, from: .zero)
        clock.advance(0.05)
        #expect(spring.value > 0 && spring.value < 100 && frame.isMoving)
        if byReduceMotion { clock.reduceMotion = true } else { clock.motion = .none }
        clock.advance(1.0 / 60)
        #expect(spring.value == 100 && spring.velocity == 0 && !spring.isMoving && settled == 1)
        #expect(frame.rect == end && !frame.isMoving && frameSettled == 1)
        #expect(fade.isMoving && fade.value < 1)
        clock.advance(1)
        #expect(fade.value == 1 && settled == 1 && frameSettled == 1)
        #expect(!clock.isRunning)
    }

    /// Pointer speed comes from the last 80 ms, so a move after the pointer held still isn't spread over the pause.
    @Test func pointerSpeedLeavesOutAPauseBeforeTheLatestMove() {
        let clock = SpringClock(manual: true)
        var pointer = PointerVelocity(clock: clock)
        pointer.reset(0)
        clock.advance(0.02)
        pointer.push(10)
        #expect(abs(pointer.value - 500) < 1)
        clock.advance(0.5)
        pointer.push(30)
        #expect(abs(pointer.value - 20 / 0.08) < 1, "20 points in 80 ms, not in the half second it held still")
        clock.advance(0.01)
        pointer.push(50)
        #expect(abs(pointer.value - 2000) < 1)
    }

    /// A slider flicked after a pause in its drag squashes and lets go at the flick's speed.
    @Test func aSliderFlickedAfterAPauseKeepsItsSpeed() {
        let clock = SpringClock(manual: true)
        let motion = SliderMotion(epsilon: 0.05, clock: clock)
        motion.place(0)
        motion.drag(x: 0, target: 0, transition: false)
        clock.advance(0.5)
        motion.drag(x: 20, target: 20, transition: false)
        #expect(abs(motion.squash.target - 250.0 / 4000) < 0.001)
        #expect(abs(motion.end() - 250) < 1)
    }

    @Test func smoothMatchesTheDemoLivelyPreset() {
        let feel = SpringFeel.of(.smooth, reduceMotion: false)
        #expect(feel.response == 0.34)
        #expect(feel.damping == 0.64)
        #expect(feel.stretch == 1)
    }

    @Test func rubberBandApproachesItsLimit() {
        #expect(rubberBand(0, limit: 16) == 0)
        #expect(rubberBand(1000, limit: 16) < 16)
        #expect(rubberBand(-40, limit: 16) == -rubberBand(40, limit: 16))
        var last = 0.0
        for x in stride(from: 0.0, through: 200, by: 5) {
            let y = rubberBand(x, limit: 16)
            #expect(y >= last)
            last = y
        }
    }

    @Test func afterRunsOnAnimationTime() {
        let clock = SpringClock(manual: true)
        var ran = 0
        clock.after(0.1) { ran += 1 }
        clock.advance(0.09)
        #expect(ran == 0)
        clock.advance(0.02)
        #expect(ran == 1)
        let id = clock.after(0.1) { ran += 1 }
        clock.cancel(id)
        clock.advance(1)
        #expect(ran == 1)
    }

    @Test func edgeFrameTrailsItsFarEdge() {
        let clock = SpringClock(manual: true)
        let start = CGRect(x: 0, y: 0, width: 40, height: 40)
        let end = CGRect(x: 0, y: 0, width: 300, height: 40)
        let frame = EdgeFrame(clock: clock)
        frame.jump(start)
        frame.to(end, from: start)
        let reference = Spring(40, role: .morph, clock: clock)
        reference.to(300)
        clock.advance(0.05)
        #expect(frame.rect.maxX < reference.value)
        #expect(frame.isMoving)
        clock.advance(2)
        #expect(frame.rect == end)
        #expect(!frame.isMoving)
    }

    private func settleCounter(_ frame: EdgeFrame) -> () -> Int {
        var count = 0
        frame.onSettle = { count += 1 }
        return { count }
    }

    @Test func edgeFrameSettlesOnceAfterTo() {
        let clock = SpringClock(manual: true)
        let frame = EdgeFrame(clock: clock)
        let settled = settleCounter(frame)
        frame.to(CGRect(x: 0, y: 0, width: 300, height: 40), from: .zero)
        clock.advance(0.05)
        #expect(settled() == 0)
        clock.advance(3)
        #expect(settled() == 1)
    }

    @Test func edgeFrameSettlesOnceWhenRetargetedMidFlight() {
        let clock = SpringClock(manual: true)
        let frame = EdgeFrame(clock: clock)
        let settled = settleCounter(frame)
        frame.to(CGRect(x: 0, y: 0, width: 300, height: 40), from: .zero)
        clock.advance(0.1)
        frame.to(CGRect(x: 10, y: 0, width: 100, height: 80))
        clock.advance(3)
        #expect(settled() == 1)
        #expect(frame.rect == CGRect(x: 10, y: 0, width: 100, height: 80))
    }

    @Test func edgeFrameSettlesOnceWhenMotionIsReduced() {
        let clock = SpringClock(manual: true)
        clock.reduceMotion = true
        let frame = EdgeFrame(clock: clock)
        let settled = settleCounter(frame)
        frame.to(CGRect(x: 0, y: 0, width: 300, height: 40))
        #expect(settled() == 1)
        #expect(frame.rect == CGRect(x: 0, y: 0, width: 300, height: 40))
    }

    @Test func edgeFrameDoesNotSettleAfterJump() {
        let clock = SpringClock(manual: true)
        let frame = EdgeFrame(clock: clock)
        let settled = settleCounter(frame)
        frame.jump(CGRect(x: 0, y: 0, width: 50, height: 50))
        clock.advance(1)
        #expect(settled() == 0)
        frame.to(CGRect(x: 0, y: 0, width: 300, height: 40))
        clock.advance(0.05)
        frame.jump(CGRect(x: 0, y: 0, width: 80, height: 80))
        clock.advance(1)
        #expect(settled() == 0)
    }

    @Test func edgeFrameUpdatesOncePerFrameAfterEveryEdgeHasMoved() {
        let clock = SpringClock(manual: true)
        let frame = EdgeFrame(clock: clock)
        var seen: [CGRect] = []
        frame.onUpdate = { seen.append(frame.rect) }
        let start = CGRect(x: 0, y: 0, width: 40, height: 40)
        frame.jump(start)
        #expect(seen == [start])
        frame.to(CGRect(x: -100, y: -60, width: 300, height: 200), from: start)
        #expect(seen.count == 1)
        for count in 2...4 {
            clock.advance(1.0 / 60)
            #expect(seen.count == count)
            #expect(seen.last == frame.rect)
        }
    }

    @Test func edgeFrameUpdatesBeforeItSettlesWhenMotionIsReduced() {
        let clock = SpringClock(manual: true)
        clock.reduceMotion = true
        let frame = EdgeFrame(clock: clock)
        let end = CGRect(x: 0, y: 0, width: 300, height: 40)
        var events: [String] = []
        frame.onUpdate = { events.append(frame.rect == end ? "update at end" : "update") }
        frame.onSettle = { events.append("settle") }
        frame.to(end)
        #expect(events == ["update at end", "settle"])
    }
}
