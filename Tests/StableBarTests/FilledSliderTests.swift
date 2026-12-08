import Foundation
import Testing
@testable import StableBar

private func volume(_ slider: String) -> String {
    #"{"widgets":[{"id":"sound","type":"text","text":"S","position":"right","popup":{"style":{},"layout":{"type":"slider","title":"Volume","source":"volume","onChange":"set","#
        + slider + "}}}]}"
}

@Test func aFilledSliderDecodesWithItsIconRangeAndEndStop() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "filled-slider.json")
    var loader = ConfigurationLoader()
    let configuration = try loader.load(url, data: Data(volume(#""filled":true,"icon":"speaker.wave.2.fill","step":0.05"#).utf8))
    guard case let .filledSlider(title, source, minimum, maximum, step, endStop, icon, .command(command)) = configuration.widgets.first?.popup?.layout.content else {
        Issue.record("Expected a filled slider")
        return
    }
    #expect([title, source, command] == ["Volume", "volume", "set"])
    #expect([minimum, maximum, step] == [0, 1, 0.05])
    #expect(endStop == nil)
    #expect(icon == "speaker.wave.2.fill")
    let timer = try loader.load(url, data: Data(volume(#""filled":true,"min":15,"max":240,"step":15,"endStop":{"value":0,"label":"∞"}"#).utf8))
    guard case let .filledSlider(_, _, _, _, _, stop, none, _) = timer.widgets.first?.popup?.layout.content else {
        Issue.record("Expected a filled slider with an end stop")
        return
    }
    #expect(stop == SliderEndStop(value: 0, label: "∞"))
    #expect(none == nil)
    let native = try loader.load(url, data: Data(volume(#""filled":false"#).utf8))
    guard case .slider = native.widgets.first?.popup?.layout.content else {
        Issue.record("Expected the native slider")
        return
    }
}

@Test func anIconOnAnExplicitNativeSliderNamesItsProblem() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "filled-slider.json")
    var loader = ConfigurationLoader()
    let error = #expect(throws: (any Error).self) { try loader.load(url, data: Data(volume(#""filled":false,"icon":"speaker.fill""#).utf8)) }
    #expect(error.map(errorMessage) == #"widgets.sound: popup.layout.icon: Only a filled slider shows an icon; remove "filled": false to follow the slider role, or set it to true."#)
    let automatic = try loader.load(url, data: Data(volume(#""icon":"speaker.fill""#).utf8))
    #expect(automatic.widgets.first?.popup?.layout.sliderIcon == "speaker.fill")
}

/// A 288-point bar, 40 points tall, over 0–1 in hundredths.
private let bar = FilledSliderTrack(width: 288, height: 40, minimum: 0, maximum: 1, step: 0.01)

@Test func aFilledSlidersFillStartsAsTallAsTheBarAndEndsAtItsWidth() {
    #expect(bar.fillWidth(for: .value(0)) == 40)
    #expect(bar.fillWidth(for: .value(1)) == 288)
    #expect(bar.fillWidth(for: .value(0.5)) == 164)
    #expect(bar.fillWidth(for: .value(-3)) == 40, "Values below the range sit at its start")
    #expect(bar.fillWidth(for: .value(7)) == 288, "Values past the range fill the bar")
    let narrow = FilledSliderTrack(width: 30, height: 40, minimum: 0, maximum: 1, step: 0.01)
    #expect(narrow.cap == 15, "A bar narrower than it is tall halves its width between the cap and the steps")
    #expect(narrow.fillWidth(for: .value(0)) == 15)
    #expect(narrow.fillWidth(for: .value(1)) == 30)
    #expect(FilledSliderTrack(width: 70, height: 40, minimum: 0, maximum: 1, step: 0.01).cap == 35,
            "Below twice its height the cap narrows too")
}

@Test func aPointerSetsTheValueWhoseFillEndsUnderIt() {
    #expect(bar.stop(at: 20, from: .value(0.5)) == .value(0), "The cap's center at the start is the minimum")
    #expect(bar.stop(at: 268, from: .value(0.5)) == .value(1))
    #expect(bar.stop(at: 144, from: .value(0)) == .value(0.5))
    #expect(bar.stop(at: -50, from: .value(0.5)) == .value(0))
    #expect(bar.stop(at: 400, from: .value(0.5)) == .value(1), "Without an end stop, nothing lies past the maximum")
    let tenths = FilledSliderTrack(width: 288, height: 40, minimum: 0, maximum: 100, step: 10)
    #expect(tenths.stop(at: 150, from: .value(0)) == .value(50), "Halfway is snapped to the nearest step")
}

@Test func arrowKeysMoveAFilledSliderOneStepWithinItsRange() {
    let tenths = FilledSliderTrack(width: 0, height: 0, minimum: 0, maximum: 100, step: 10)
    #expect(tenths.stop(after: .value(40), forward: true) == .value(50))
    #expect(tenths.stop(after: .value(43), forward: false) == .value(30), "A value between steps moves from its nearest step")
    #expect(tenths.stop(after: .value(100), forward: true) == .value(100))
    #expect(tenths.stop(after: .value(0), forward: false) == .value(0))
}

/// Amphetamine's 15–240 minutes and ∞ on a 288-point bar, 40 points tall: the end stop takes 46 points after an 8-point notch.
private let minutes = FilledSliderTrack(width: 288, height: 40, minimum: 15, maximum: 240, step: 15, endStop: true)

@Test func aFilledSlidersEndStopFollowsANotchAndFillsTheWholeBar() {
    #expect(minutes.rangeEnd == 234)
    #expect(minutes.notchCenter == 238)
    #expect(minutes.stopCenter == 265)
    #expect(minutes.fillWidth(for: .value(15)) == 40)
    #expect(minutes.fillWidth(for: .value(240)) == 234, "The steps fill up to the notch")
    #expect(minutes.fillWidth(for: .end) == 288)
}

@Test func aShortFilledSliderNarrowsItsCapSoItsStepsStillMove() {
    let short = FilledSliderTrack(width: 80, height: 40, minimum: 15, maximum: 240, step: 15, endStop: true)
    #expect(short.cap == 22, "An 8-point notch and a stop 6 points wider than the cap leave 80 − 14 = 66 points for three caps")
    #expect(short.fillWidth(for: .value(15)) == 22)
    #expect(short.fillWidth(for: .value(240)) == 44)
    #expect(short.fillWidth(for: .end) == 80)
    #expect(minutes.cap == 40, "A bar with room keeps a cap as wide as it is tall")
}

@Test func aFilledSliderAsksForRoomToKeepItsFillAsWideAsTheBarIsTall() {
    #expect(FilledSliderTrack.minimumWidth(height: 40, endStop: false) == 80)
    #expect(FilledSliderTrack.minimumWidth(height: 40, endStop: true) == 134)
    let narrowest = FilledSliderTrack(width: 134, height: 40, minimum: 15, maximum: 240, step: 15, endStop: true)
    #expect(narrowest.cap == 40)
    #expect(narrowest.fillWidth(for: .value(15)) == 40, "The fill starts as wide as the bar is tall, so an icon sits on it")
    #expect(narrowest.fillWidth(for: .value(240)) - narrowest.fillWidth(for: .value(15)) == 40, "The steps keep a cap's width of travel")
    let amphetamine = FilledSliderTrack(width: 104, height: 28, minimum: 15, maximum: 240, step: 15, endStop: true)
    #expect(amphetamine.cap == 28, "Amphetamine's 104-point hover slider at the default height keeps its full cap")
}

@Test func draggingAFilledSliderIntoItsNotchSnapsOntoTheEndStop() {
    #expect(minutes.stop(at: 214, from: .value(225)) == .value(240))
    #expect(minutes.stop(at: 239.9, from: .value(240)) == .value(240), "Most of the notch holds the maximum")
    #expect(minutes.stop(at: 240, from: .value(240)) == .end)
    #expect(minutes.stop(at: 236, from: .end) == .end, "Leaving takes most of the notch too")
    #expect(minutes.stop(at: 20, from: .end) == .value(15))
    #expect(minutes.stop(after: .value(240), forward: true) == .end)
    #expect(minutes.stop(after: .end, forward: false) == .value(240))
}

@Test func intoTheNotchTheFillRidesUpToItsHairlineThenPressesIt() {
    #expect(minutes.press(at: 214, from: .value(240), travel: 1) == nil, "On the last step's center the fill keeps to it")
    #expect(minutes.press(at: 216, from: .value(240), travel: 1)?.fill == 236)
    let touching = minutes.press(at: 218, from: .value(240), travel: 1)
    #expect(touching?.fill == minutes.notchCenter && touching?.bend == 0, "Its end reaches the hairline")
    let pressed = [224.0, 230, 239].compactMap { minutes.press(at: $0, from: .value(240), travel: 1) }
    #expect(pressed.count == 3 && pressed.allSatisfy { abs($0.fill - (minutes.notchCenter + $0.bend)) < 1e-9 })
    let bends = pressed.map(\.bend)
    #expect(bends[0] > 0 && bends == bends.sorted() && bends[2] < EndStopSliderTrack.notch, "It bows further, with resistance")
    let reduced = minutes.press(at: 230, from: .value(240), travel: 0)
    #expect(reduced?.fill == minutes.notchCenter && reduced?.bend == 0, "Under reduced motion it stops at the hairline")
    #expect(minutes.press(at: 260, from: .end, travel: 1) == nil)
    #expect(bar.press(at: 280, from: .value(1), travel: 1) == nil, "A slider without an end stop has no notch")
}

/// Drags `model` over `minutes` the way the slider does near its notch.
@MainActor private func push(_ model: FilledSliderModel, _ clock: SpringClock, _ stop: inout FilledSliderTrack.Stop,
                             along xs: [Double]) {
    for x in xs {
        let next = minutes.stop(at: x, from: stop)
        let crossing = (next == .end) != (stop == .end)
        let pressed = crossing ? nil : minutes.press(at: x, from: next, travel: model.travel)
        let target = pressed?.fill ?? minutes.fillWidth(for: next)
        if crossing { model.breakThrough(toEnd: next == .end) } else { model.press(notch: pressed?.bend ?? 0, fill: target) }
        model.drag(x: x, target: target, transition: crossing)
        stop = next
        clock.advance(0.02)
    }
}

@Test @MainActor func theFillBowsTheNotchThenTwangsItAsItBreaksThrough() {
    let clock = SpringClock(manual: true)
    let model = FilledSliderModel(clock: clock)
    var stop = FilledSliderTrack.Stop.value(240)
    model.place(minutes.fillWidth(for: stop))
    push(model, clock, &stop, along: [214])
    clock.advance(1)
    push(model, clock, &stop, along: [218])
    #expect(model.fill.value == minutes.notchCenter && model.bend == 0, "The fill rides up to the hairline")
    push(model, clock, &stop, along: [230])
    #expect(model.bend > 0 && abs(model.fill.value - (minutes.notchCenter + model.bend)) < 1e-9, "Then presses it")
    push(model, clock, &stop, along: [240])
    #expect(stop == .end)
    var swung = 0.0
    for _ in 0..<30 {
        clock.advance(1.0 / 60)
        swung = min(swung, model.bend)
    }
    #expect(swung < 0, "Let through, the hairline twangs back past straight")
    clock.advance(2)
    #expect(abs(model.fill.value - 288) < 0.1 && model.bend == 0 && !clock.isRunning)
}

@Test @MainActor func aPressLandingInTheNotchBowsItOnlyOnceTheFillGetsThere() {
    let clock = SpringClock(manual: true)
    let model = FilledSliderModel(clock: clock)
    var stop = FilledSliderTrack.Stop.value(15)
    model.place(minutes.fillWidth(for: stop))
    push(model, clock, &stop, along: [230])
    #expect(model.bend == 0, "The fill is still gliding over")
    for _ in 0..<60 {
        #expect(model.bend <= max(model.fill.value - minutes.notchCenter, 0) + 1e-9)
        clock.advance(1.0 / 60)
    }
    #expect(model.bend > 0 && abs(model.fill.value - (minutes.notchCenter + model.bend)) < 1e-6)
}

@Test @MainActor func draggedBackOutOfTheNotchTheFillLetsTheHairlineSpringBack() {
    let clock = SpringClock(manual: true)
    let model = FilledSliderModel(clock: clock)
    var stop = FilledSliderTrack.Stop.value(240)
    model.place(minutes.fillWidth(for: stop))
    push(model, clock, &stop, along: [214])
    clock.advance(1)
    push(model, clock, &stop, along: [230, 200])
    #expect(model.bend > 0, "It springs back from its bow rather than snapping straight")
    clock.advance(2)
    #expect(model.bend == 0)
}

@Test @MainActor func lettingGoInTheNotchSpringsTheHairlineAndTheFillBack() {
    let clock = SpringClock(manual: true)
    let model = FilledSliderModel(clock: clock)
    var stop = FilledSliderTrack.Stop.value(240)
    model.place(minutes.fillWidth(for: stop))
    push(model, clock, &stop, along: [214])
    clock.advance(1)
    push(model, clock, &stop, along: [230])
    #expect(model.bend > 0)
    #expect(model.release(track: minutes, from: stop, flick: false) == .value(240))
    clock.advance(2)
    #expect(abs(model.fill.value - 234) < 0.1 && model.bend == 0 && !clock.isRunning)
}

@Test @MainActor func underReduceMotionTheFillStopsAtTheHairlineAndBowsNothing() {
    let clock = SpringClock(manual: true)
    clock.reduceMotion = true
    let model = FilledSliderModel(clock: clock)
    var stop = FilledSliderTrack.Stop.value(240)
    model.place(minutes.fillWidth(for: stop))
    push(model, clock, &stop, along: [214, 230])
    #expect(model.fill.value == minutes.notchCenter && model.bend == 0)
    push(model, clock, &stop, along: [240])
    #expect(stop == .end && model.fill.value == 288 && model.bend == 0)
    clock.advance(1)
    #expect(!clock.isRunning)
}

@Test func aDetentCatchesANearbyDragAndHoldsItUntilItPullsFurther() {
    let detent = SliderDetent(value: 0.7)
    #expect(detent.apply(0.68, from: 0.5, range: 1) == 0.7)
    #expect(detent.apply(0.65, from: 0.5, range: 1) == 0.65)
    #expect(detent.apply(0.76, from: 0.7, range: 1) == 0.7, "Resting on it, a drag past capture but short of release stays.")
    #expect(detent.apply(0.79, from: 0.7, range: 1) == 0.79)
    #expect(detent.apply(0.71, from: 0.9, range: 1) == 0.7)
    #expect(detent.apply(0.95, from: 0, range: 1) == 0.95)
    #expect(detent.apply(0.95, from: 0, range: 10) == 0.7, "Capture scales with the range.")
}

@Test func aHeldDragPullsHarderUpToReleaseAndTheFillGivesALittle() {
    let detent = SliderDetent(value: 0.7)
    #expect(detent.pull(0.7, range: 1) == 0)
    #expect(abs(detent.pull(0.74, range: 1) - 0.5) < 1e-9)
    #expect(detent.pull(0.6, range: 1) == -1)
    #expect(SliderDetent.stretch(pull: 0) == 0)
    #expect(SliderDetent.stretch(pull: 1) == 4 && SliderDetent.stretch(pull: -1) == -4)
    #expect(SliderDetent.stretch(pull: 0.5) > 2, "It eases out: half the pull gives more than half the stretch.")
}

@Test func pastEitherEndTheFillStaysInTheBarAndTheSliderStretchesALittle() {
    #expect(bar.overreach(at: 100) == 0)
    #expect(bar.overreach(at: 288 - 20) == 0, "The cap's center at the end is the limit")
    #expect(bar.overreach(at: 288 + 200) == 220 && bar.overreach(at: -200) == -220)
    let limit = FilledSliderTrack.overdragLimit
    let past = bar.drawn(288 + bar.overreach(at: 288 + 200)), before = bar.drawn(40 + bar.overreach(at: -200))
    #expect(past.fill == 288 && past.stretch > 0 && past.stretch < limit)
    #expect(before.fill == 40 && before.stretch < 0 && before.stretch > -limit)
    #expect(bar.drawn(164) == (164, 0), "Within the bar nothing stretches")
    let pulls = [10.0, 40, 100, 400].map { bar.drawn(288 + bar.overreach(at: 268 + $0)).stretch }
    #expect(pulls == pulls.sorted() && Set(pulls).count == pulls.count, "It keeps growing, ever more slowly")
    #expect(limit <= 8, "A mute button 8 points beside the mixer's sliders stays clear")
}

@Test func aStretchedSliderGrowsByTheStretchAndThinsALittle() {
    #expect(FilledSliderTrack.stretchScale(0, width: 200) == (1, 1))
    let wider = FilledSliderTrack.stretchScale(5, width: 200)
    #expect(abs(wider.x * 200 - 205) < 1e-9 && wider.y < 1)
    #expect(FilledSliderTrack.stretchScale(-5, width: 200) == wider)
}

@Test func aFlickLandsWhereItsSpeedCarriesIt() {
    let landing = bar.release(from: .value(0.5), velocity: 500)
    #expect(landing.stop == .value(bar.stepped(0.5 + 500 * 0.16 / (288 - 40))))
    #expect(!landing.hitsWall)
    #expect(bar.release(from: .value(0.5), velocity: -500).stop == .value(bar.stepped(0.5 - 500 * 0.16 / (288 - 40))))
}

@Test func aHardFlickStopsAtTheWall() {
    let up = bar.release(from: .value(0.5), velocity: 6000)
    #expect(up.stop == .value(1) && up.hitsWall)
    let down = bar.release(from: .value(0.5), velocity: -6000)
    #expect(down.stop == .value(0) && down.hitsWall)
}

@Test func aFlickNeverReachesTheEndStop() {
    let landing = minutes.release(from: .value(225), velocity: 9000)
    #expect(landing.stop == .value(240))
    #expect(landing.hitsWall)
    #expect(minutes.release(from: .end, velocity: -9000).stop == .end, "Only a drag leaves the end stop")
}

@MainActor private func hand(_ model: FilledSliderModel, _ clock: SpringClock, along xs: [Double]) {
    for x in xs {
        model.drag(x: x, target: min(max(x + 20, 40), 288), transition: false)
        clock.advance(0.02)
    }
}

@Test @MainActor func theFillTracksThePointerWithoutLagAndSleepsWhenItLetsGo() {
    let clock = SpringClock(manual: true)
    let model = FilledSliderModel(clock: clock)
    model.place(164)
    model.drag(x: 144, target: 164, transition: false)
    model.drag(x: 200, target: 220, transition: false)
    clock.advance(1)
    model.drag(x: 210, target: 230, transition: false)
    model.drag(x: 220, target: 240, transition: false)
    #expect(model.fill.value == 240, "A drag event moves the fill at once")
    _ = model.release(track: bar, from: .value(0.7), flick: false)
    clock.advance(2)
    #expect(!clock.isRunning)
}

@Test @MainActor func aFlickCarriesTheFillToTheWallAndItBumps() {
    let clock = SpringClock(manual: true)
    let model = FilledSliderModel(clock: clock)
    model.place(164)
    hand(model, clock, along: [144, 164, 184, 204, 224])
    let landed = model.release(track: bar, from: .value(0.8), flick: true)
    #expect(landed == .value(1))
    var bumped = 0.0
    for _ in 0..<120 {
        clock.advance(1.0 / 60)
        bumped = max(bumped, abs(model.bump.value))
    }
    #expect(bumped > 0 && bumped <= 4, "The fill compresses by at most 4 points")
    #expect(clock.played == [.levelChange], "It thunks once at the wall")
    #expect(abs(model.fill.value - 288) < 0.1)
    #expect(!clock.isRunning)
}

@Test @MainActor func aFlickIntoTheWallStretchesTheSliderNoFurtherThanItsLimit() {
    let clock = SpringClock(manual: true)
    let model = FilledSliderModel(clock: clock)
    model.track = bar
    model.place(164)
    hand(model, clock, along: [144, 174, 204, 234, 264])
    #expect(model.release(track: bar, from: .value(0.9), flick: true) == .value(1))
    var widest = 0.0, overshot = 0.0
    for _ in 0..<120 {
        clock.advance(1.0 / 60)
        let drawn = bar.drawn(model.width(cap: bar.cap))
        #expect(drawn.fill <= 288 && drawn.stretch == model.stretch)
        widest = max(widest, model.stretch)
        overshot = max(overshot, model.width(cap: bar.cap) - 288)
    }
    #expect(overshot > FilledSliderTrack.overdragLimit, "The flick carries the fill well past the wall")
    #expect(widest > 0 && widest < FilledSliderTrack.overdragLimit, "The slider takes it as a stretch with resistance")
    #expect(model.stretch == 0 && !clock.isRunning)
}

@Test @MainActor func aSlowReleaseStaysWhereItLetGo() {
    let clock = SpringClock(manual: true)
    let model = FilledSliderModel(clock: clock)
    model.place(164)
    model.drag(x: 144, target: 164, transition: false)
    clock.advance(0.5)
    #expect(model.release(track: bar, from: .value(0.5), flick: true) == .value(0.5))
}

@Test @MainActor func pastTheEndTheFillStretchesAndSpringsBack() {
    let clock = SpringClock(manual: true)
    let model = FilledSliderModel(clock: clock)
    model.place(288)
    model.drag(x: 268, target: 288, transition: false)
    clock.advance(0.5)
    model.drag(x: 400, target: 288 + bar.overreach(at: 400), transition: false)
    #expect(model.fill.value > 288)
    _ = model.release(track: bar, from: .value(1), flick: false)
    clock.advance(2)
    #expect(abs(model.fill.value - 288) < 0.1)
}

@Test @MainActor func underReduceMotionTheFillJumpsWithNoStretchOrBump() {
    let clock = SpringClock(manual: true)
    clock.reduceMotion = true
    let model = FilledSliderModel(clock: clock)
    model.place(164)
    hand(model, clock, along: [144, 164, 184, 204, 224])
    #expect(model.squash.value == 0)
    #expect(model.release(track: bar, from: .value(0.8), flick: true) == .value(1))
    #expect(model.fill.value == 288 && model.bump.value == 0)
    #expect(!model.fill.isMoving && !model.bump.isMoving && !model.squash.isMoving)
    #expect(model.press.isMoving, "Press feedback still fades out under Reduce Motion")
    clock.advance(1)
    #expect(model.press.value == 0 && !clock.isRunning)
}

@Test @MainActor func aCancelledDragPastTheEndSpringsBackToRest() {
    let clock = SpringClock(manual: true)
    let model = FilledSliderModel(clock: clock)
    model.place(288)
    model.drag(x: 268, target: 288, transition: false)
    clock.advance(0.5)
    model.drag(x: 400, target: 288 + bar.overreach(at: 400), transition: false)
    #expect(model.fill.value > 288)
    model.cancel()
    clock.advance(2)
    #expect(abs(model.fill.value - 288) < 0.1)
    #expect(!clock.isRunning)
}

@Test @MainActor func aDetentCaptureKeepsGlidingWhileThePointerMoves() {
    let clock = SpringClock(manual: true)
    let model = FilledSliderModel(clock: clock)
    model.place(164)
    model.drag(x: 144, target: 164, transition: false)
    clock.advance(0.5)
    model.drag(x: 150, target: 200, transition: true)
    clock.advance(0.02)
    model.drag(x: 155, target: 200, transition: false)
    #expect(model.fill.value < 200 && model.fill.isMoving, "The next event doesn't cut the glide short")
    clock.advance(1)
    #expect(model.fill.value == 200)
}

@Test @MainActor func onceTheTransitionSettlesDragEventsJumpToThePointer() {
    let clock = SpringClock(manual: true)
    let model = FilledSliderModel(clock: clock)
    model.place(164)
    model.drag(x: 144, target: 164, transition: false)
    clock.advance(0.5)
    model.drag(x: 150, target: 200, transition: true)
    clock.advance(1)
    model.drag(x: 250, target: 270, transition: false)
    #expect(model.fill.value == 270, "Ordinary dragging doesn't lag")
}

@Test @MainActor func aGlideEndsAfterAMomentEvenWhileThePointerKeepsMoving() {
    let clock = SpringClock(manual: true)
    let model = FilledSliderModel(clock: clock)
    model.place(164)
    model.drag(x: 144, target: 164, transition: false)
    clock.advance(0.5)
    for i in 0..<24 {
        let target = 200 + 6 * Double(i)
        model.drag(x: target - 20, target: target, transition: i == 0)
        if i >= 13 { #expect(model.fill.value == target, "By 0.2 s the fill is on the pointer (event \(i))") }
        clock.advance(1.0 / 60)
    }
}

@Test @MainActor func aFlickAfterAGlideRunsOnTheSnapRole() {
    let clock = SpringClock(manual: true)
    let model = FilledSliderModel(clock: clock)
    model.place(164)
    model.drag(x: 144, target: 164, transition: false)
    clock.advance(0.5)
    model.drag(x: 150, target: 200, transition: true)
    #expect(model.fill.role == .quick)
    clock.advance(0.02)
    model.drag(x: 160, target: 210, transition: false)
    _ = model.release(track: bar, from: .value(0.7), flick: false)
    #expect(model.fill.role == .snap)
}

@Test @MainActor func cancellingAGlideReturnsToRestAndStopsItsTimer() {
    let clock = SpringClock(manual: true)
    let model = FilledSliderModel(clock: clock)
    model.place(164)
    model.drag(x: 144, target: 164, transition: false)
    clock.advance(0.5)
    model.drag(x: 150, target: 220, transition: true)
    clock.advance(0.02)
    model.cancel()
    #expect(model.fill.role == .snap)
    clock.advance(2)
    #expect(model.fill.value == 164)
    #expect(!clock.isRunning)
}

@Test @MainActor func aFilledSliderPressesWhileDraggedAndSettlesBack() {
    let clock = SpringClock(manual: true)
    let model = FilledSliderModel(clock: clock)
    model.place(164)
    model.drag(x: 144, target: 164, transition: false)
    clock.advance(0.2)
    #expect(model.press.value > 0.8)
    _ = model.release(track: bar, from: .value(0.5), flick: false)
    clock.advance(2)
    #expect(model.press.value == 0 && !clock.isRunning)
    model.drag(x: 144, target: 164, transition: false)
    clock.advance(0.1)
    model.cancel()
    clock.advance(2)
    #expect(model.press.value == 0 && !clock.isRunning)
}
