import CoreGraphics
import Testing
@testable import StableBar

private let zone = CGRect(x: 0, y: 0, width: 100, height: 40)
private let inside = CGPoint(x: 50, y: 20)
private let outside = CGPoint(x: 50, y: -20)

private func state(after events: [HoverHoldState.Event]) -> HoverHoldState {
    var state = HoverHoldState()
    for event in events { _ = state.handle(event) }
    return state
}

@Test func theZoneSpansTheWholeBarBandAndReachesATenthOfTheBarsHeightPastIt() {
    // A 40-point bar at the top of a 900-point screen, and a widget 28 points tall centered in it.
    let zone = HoverHoldState.zone(widget: CGRect(x: 12, y: 866, width: 92, height: 28), bar: CGRect(x: 0, y: 860, width: 1440, height: 40))
    #expect(zone == CGRect(x: 8, y: 856, width: 100, height: 48))
}

@Test func enteringHoldsAndLeavingAWidgetThatIsntExpandedLetsGoAtOnce() {
    var state = HoverHoldState()
    #expect(state.handle(.entered) == [.hold(true)])
    #expect(state.handle(.entered) == [])
    #expect(state.handle(.exited(zone: nil, at: outside)) == [.hold(false)])
    #expect(!state.holds)
}

@Test func leavingIntoTheZoneHoldsWhileThePointerStaysThere() {
    var state = state(after: [.entered])
    #expect(state.handle(.exited(zone: zone, at: inside)) == [.track(true)])
    #expect(state.handle(.moved(CGPoint(x: 90, y: 5))) == [])
    #expect(state.handle(.graceEnded) == [])
    #expect(state.mode == .inZone(zone))
}

@Test func leavingTheZoneFoldsWhenTheGraceEnds() {
    var state = state(after: [.entered, .exited(zone: zone, at: inside)])
    #expect(state.handle(.moved(outside)) == [.startGrace])
    #expect(state.handle(.moved(outside)) == [])
    #expect(state.handle(.graceEnded) == [.cancelGrace, .track(false), .hold(false)])
    #expect(!state.holds)
}

@Test func leavingTheWidgetPastTheZoneStartsTheGraceAtOnce() {
    var state = state(after: [.entered])
    #expect(state.handle(.exited(zone: zone, at: outside)) == [.track(true), .startGrace])
    #expect(state.mode == .leaving(zone))
}

@Test func comingBackDuringTheGraceKeepsTheWidgetExpanded() {
    var state = state(after: [.entered, .exited(zone: zone, at: outside)])
    #expect(state.handle(.moved(inside)) == [.cancelGrace])
    #expect(state.mode == .inZone(zone))
    _ = state.handle(.moved(outside))
    #expect(state.handle(.entered) == [.cancelGrace, .track(false)])
    #expect(state.mode == .over)
}

@Test func reenteringFromTheZoneStopsFollowingThePointer() {
    var state = state(after: [.entered, .exited(zone: zone, at: inside)])
    #expect(state.handle(.entered) == [.cancelGrace, .track(false)])
    #expect(state.holds)
}

@Test func resetLetsGoFromEveryMode() {
    var away = HoverHoldState()
    #expect(away.handle(.reset) == [])
    for events: [HoverHoldState.Event] in [[.entered], [.entered, .exited(zone: zone, at: inside)], [.entered, .exited(zone: zone, at: outside)]] {
        var held = state(after: events)
        #expect(held.handle(.reset) == [.cancelGrace, .track(false), .hold(false)])
        #expect(!held.holds)
    }
}

@Test func losingTheExpansionLetsGoOfAPointerOffTheWidgetButNotOfOneOverIt() {
    var over = state(after: [.entered])
    #expect(over.handle(.expansionRevoked) == [])
    #expect(over.mode == .over)
    for events: [HoverHoldState.Event] in [[.entered, .exited(zone: zone, at: inside)], [.entered, .exited(zone: zone, at: outside)]] {
        var held = state(after: events)
        #expect(held.handle(.expansionRevoked) == [.cancelGrace, .track(false), .hold(false)])
        #expect(!held.holds)
    }
}

@MainActor @Test func aPointerThatDriftsOffTheWidgetKeepsItExpandedUntilItLeavesTheZone() async throws {
    let clock = TestClock()
    var pointer = CGPoint(x: 50, y: 30)
    let hold = HoverHold(mouseLocation: { pointer }, clock: clock)
    hold.entered()
    #expect(hold.held)
    pointer = inside
    hold.exited(zone: zone)
    try await clock.waitForSleepers()
    clock.advance(by: .milliseconds(400))
    await TestClock.settle()
    #expect(hold.held)

    pointer = outside
    try await clock.waitForSleepers()
    clock.advance(by: HoverHold.trackingInterval)
    // The tracking sleep and the grace.
    try await clock.waitForSleepers(2)
    clock.advance(by: HoverHold.graceDuration)
    await TestClock.settle()
    #expect(!hold.held)
    #expect(clock.sleeping == 0)
}

@MainActor @Test func aPointerBackInTheZoneBeforeTheGraceEndsKeepsTheWidgetExpanded() async throws {
    let clock = TestClock()
    var pointer = outside
    let hold = HoverHold(mouseLocation: { pointer }, clock: clock)
    hold.entered()
    hold.exited(zone: zone)
    try await clock.waitForSleepers(2)
    pointer = inside
    clock.advance(by: HoverHold.trackingInterval)
    await TestClock.settle()
    try await clock.waitForSleepers()
    clock.advance(by: HoverHold.graceDuration)
    await TestClock.settle()
    #expect(hold.held)
    hold.reset()
    #expect(!hold.held)
    try await clock.waitForSleepers(0)
}

@MainActor @Test func aPointerBackInTheZoneAfterTheLastSampleBeforeTheGraceEndsKeepsTheWidgetExpanded() async throws {
    let clock = TestClock()
    var pointer = outside
    let hold = HoverHold(mouseLocation: { pointer }, clock: clock)
    hold.entered()
    hold.exited(zone: zone)
    try await clock.waitForSleepers(2)
    clock.advance(by: HoverHold.trackingInterval * 2)
    await TestClock.settle()
    pointer = inside
    try await clock.waitForSleepers(2)
    clock.advance(by: HoverHold.graceDuration - HoverHold.trackingInterval * 2)
    await TestClock.settle()
    #expect(hold.held)
    hold.reset()
    #expect(!hold.held)
    try await clock.waitForSleepers(0)
}
