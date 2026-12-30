import AppKit
import Foundation
import PDFKit
import SwiftUI
import Testing
@testable import StableBar

// MARK: - ContinuousScrubMachine

@Test func continuousScrubTracksVerticalDeltasAndIgnoresHorizontal() {
    var machine = ContinuousScrubMachine(configuration: .init(sensitivity: 100))

    // Horizontal gesture locks out vertical scrubbing.
    let horiz = machine.handle(.scroll(deltaX: 20, deltaY: 2, precise: true, phase: .began, momentum: .none, currentValue: 0.5))
    #expect(horiz.isEmpty)
    let horizFollow = machine.handle(.scroll(deltaX: 10, deltaY: 30, precise: true, phase: .changed, momentum: .none, currentValue: 0.5))
    #expect(horizFollow.isEmpty)
    _ = machine.handle(.scroll(deltaX: 0, deltaY: 0, precise: true, phase: .ended, momentum: .none, currentValue: 0.5))

    // Vertical gesture scrubs continuously from currentValue.
    let began = machine.handle(.scroll(deltaX: 0, deltaY: 25, precise: true, phase: .began, momentum: .none, currentValue: 0.5))
    #expect(began == [.update(value: 0.75, overdrag: 0)])
    let changed = machine.handle(.scroll(deltaX: 0, deltaY: -10, precise: true, phase: .changed, momentum: .none, currentValue: 0.75))
    #expect(changed == [.update(value: 0.65, overdrag: 0)])
}

@Test func continuousScrubStickyDetentCatchesCrossingStopsMomentumAndBreaksThrough() {
    var machine = ContinuousScrubMachine(configuration: .init(sensitivity: 100, detent: 0.5, detentStickDistance: 20))

    // Crossing from below snaps onto detent with a tick.
    let cross = machine.handle(.scroll(deltaX: 0, deltaY: 20, precise: true, phase: .began, momentum: .none, currentValue: 0.4))
    #expect(cross == [.detentTick, .update(value: 0.5, overdrag: 0)])

    // Small active pushes hold on the detent without breaking through.
    let resist1 = machine.handle(.scroll(deltaX: 0, deltaY: 12, precise: true, phase: .changed, momentum: .none, currentValue: 0.5))
    #expect(resist1.isEmpty)

    // Pushing past detentStickDistance breaks free with another detent tick and carries the overshoot.
    let breakFree = machine.handle(.scroll(deltaX: 0, deltaY: 18, precise: true, phase: .changed, momentum: .none, currentValue: 0.5))
    #expect(breakFree == [.detentTick, .update(value: 0.6, overdrag: 0)])

    // Momentum coasting back toward the detent stops cleanly on the notch and never crosses it.
    _ = machine.handle(.scroll(deltaX: 0, deltaY: 0, precise: true, phase: .ended, momentum: .none, currentValue: 0.6))
    let coastCatch = machine.handle(.scroll(deltaX: 0, deltaY: -15, precise: true, phase: .none, momentum: .began, currentValue: 0.6))
    #expect(coastCatch == [.detentTick, .update(value: 0.5, overdrag: 0)])
    let coastHeld = machine.handle(.scroll(deltaX: 0, deltaY: -50, precise: true, phase: .none, momentum: .changed, currentValue: 0.5))
    #expect(coastHeld.isEmpty)
}

@Test func continuousScrubReportsEndStopThunkOnceAndResetsOverdragOnRelease() {
    var machine = ContinuousScrubMachine(configuration: .init(sensitivity: 100))

    let hitTop = machine.handle(.scroll(deltaX: 0, deltaY: 30, precise: true, phase: .began, momentum: .none, currentValue: 0.85))
    #expect(hitTop.count == 2)
    #expect(hitTop[0] == .endStopThunk(atMax: true))
    if case let .update(value, overdrag) = hitTop[1] {
        #expect(value == 1.0)
        #expect(overdrag > 0)
    } else {
        Issue.record("Expected update with positive overdrag")
    }

    // Continuing to push against the top does not re-fire thunk.
    let pushMore = machine.handle(.scroll(deltaX: 0, deltaY: 10, precise: true, phase: .changed, momentum: .none, currentValue: 1.0))
    #expect(!pushMore.contains(.endStopThunk(atMax: true)))

    // Lifting fingers clears overdrag and ends gesture.
    let released = machine.handle(.scroll(deltaX: 0, deltaY: 0, precise: true, phase: .ended, momentum: .none, currentValue: 1.0))
    #expect(released == [.update(value: 1.0, overdrag: 0), .ended])
}

@Test func continuousScrubDiscreteWheelStepsAndStopsAtDetent() {
    var machine = ContinuousScrubMachine(configuration: .init(discreteStep: 0.1, detent: 0.5))

    let stepToDetent = machine.handle(.scroll(deltaX: 0, deltaY: 1, precise: false, phase: .none, momentum: .none, currentValue: 0.45))
    #expect(stepToDetent == [.detentTick, .update(value: 0.5, overdrag: 0), .ended])

    let stepPast = machine.handle(.scroll(deltaX: 0, deltaY: 1, precise: false, phase: .none, momentum: .none, currentValue: 0.5))
    #expect(stepPast == [.update(value: 0.6, overdrag: 0), .ended])
}

/// A display can report a brightness that isn't a number, which stays one through clamping and traps when it's rounded.
@Test func continuousScrubIgnoresALevelThatIsNotANumber() {
    var machine = ContinuousScrubMachine()
    for level in [Double.nan, .infinity] {
        #expect(machine.handle(.scroll(deltaX: 0, deltaY: 10, precise: true, phase: .began, momentum: .none, currentValue: level)).isEmpty)
        #expect(machine.handle(.scroll(deltaX: 0, deltaY: 1, precise: false, phase: .none, momentum: .none, currentValue: level)).isEmpty)
    }
    #expect(machine.mode == .idle)
}

/// A slider moves the way the fingers set off in, whichever it is, until they lift, and loses nothing they did before that
/// was clear.
@Test func aScrubKeepsToTheWayTheFingersSetOff() {
    func travels(_ moves: [(right: Double, up: Double)]) -> [Double] {
        var axis = TrackpadScrubAxis()
        _ = axis.travel(right: 0, up: 9, phase: .began, momentum: .none)
        return moves.enumerated().map { axis.travel(right: $1.right, up: $1.up, phase: $0 == 0 ? .began : .changed, momentum: .none) }
    }
    #expect(travels([(0, 1), (2, 0), (3, 0), (4, -9), (-6, 0)]) == [0, 0, 5, 4, -6])
    #expect(travels([(1, 0), (0, -2), (0, -3), (9, -4)]) == [0, 0, -5, -4])

    var axis = TrackpadScrubAxis()
    #expect(axis.travel(right: 0, up: 1, phase: .none, momentum: .none) == 1)
    #expect(axis.travel(right: -1, up: 0, phase: .none, momentum: .none) == -1)
}

// MARK: - SteppedScrollMachine

@Test func steppedScrollAccumulatesDistanceAndIgnoresMomentum() {
    var machine = SteppedScrollMachine(configuration: .init(axis: .horizontal, stepDistance: 40, ignoreMomentum: true))

    #expect(machine.handle(.scroll(deltaX: 20, deltaY: 0, precise: true, phase: .began, momentum: .none)).isEmpty)
    #expect(machine.handle(.scroll(deltaX: 25, deltaY: 0, precise: true, phase: .changed, momentum: .none)) == [.step(1)])
    // Remaining 5pt + 80pt triggers two more steps.
    #expect(machine.handle(.scroll(deltaX: 80, deltaY: 0, precise: true, phase: .changed, momentum: .none)) == [.step(1), .step(1)])
    #expect(machine.handle(.scroll(deltaX: 0, deltaY: 0, precise: true, phase: .ended, momentum: .none)) == [.ended])

    // Post-release momentum never steps workspaces.
    #expect(machine.handle(.scroll(deltaX: 120, deltaY: 0, precise: true, phase: .none, momentum: .began)).isEmpty)
    #expect(machine.handle(.scroll(deltaX: 120, deltaY: 0, precise: true, phase: .none, momentum: .changed)).isEmpty)
}

@Test func steppedScrollRejectsCrossAxisAndSupportsDiscreteWheelFallback() {
    var machine = SteppedScrollMachine(configuration: .init(axis: .horizontal, stepDistance: 40, allowDiscreteVerticalFallback: true))

    #expect(machine.handle(.scroll(deltaX: 2, deltaY: 50, precise: true, phase: .began, momentum: .none)).isEmpty)
    #expect(machine.handle(.scroll(deltaX: 100, deltaY: 0, precise: true, phase: .changed, momentum: .none)).isEmpty)
    _ = machine.handle(.cancel)

    // Discrete vertical wheel falls back cleanly to horizontal steps.
    #expect(machine.handle(.scroll(deltaX: 0, deltaY: -1, precise: false, phase: .none, momentum: .none)) == [.step(-1), .ended])
}

// MARK: - Scrub tooltip

/// An offscreen bar with a Sound widget and a clock, whose popup runs on clocks the test moves.
@MainActor private final class ScrubBar {
    let clock = TestClock()
    let springs = SpringClock(manual: true)
    let configuration: Configuration
    let popup: WidgetPopup
    let store: BarStore
    let bar: OffscreenBar
    private let windows: Windows

    /// The windows the popup presented, in order.
    @MainActor private final class Windows { var presented: [PopupPanel] = [] }

    init(defaults: String = "{}") async throws {
        configuration = try JSONDecoder().decode(Configuration.self, from: Data(#"""
        {"defaults":\#(defaults),"widgets":[
          {"id":"sound","type":"text","text":"Sound","position":"left","popup":{"style":{},"layout":{"type":"text","text":"Output"}}},
          {"id":"clock","type":"text","text":"Clock","position":"right"}]}
        """#.utf8))
        let windows = Windows()
        self.windows = windows
        popup = WidgetPopup(present: { panel, _ in windows.presented.append(panel) }, clock: clock, springClock: springs)
        store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), popup: popup)
        store.configuration = configuration
        store.barPresentation.preparePresentations()
        bar = OffscreenBar(configuration: configuration, display: BarDisplay(id: 1, isBuiltIn: false, isMain: true, notch: nil),
                           width: 1000, sharedStore: store)
        await bar.settle()
    }

    var presented: [PopupPanel] { windows.presented }

    func widget(_ id: String) throws -> StableBar.WidgetConfiguration { try #require(configuration.widgets.first { $0.id == id }) }
    func anchor(_ id: String) throws -> NSView { try #require(bar.anchors(id).first) }

    func scrub(_ reading: TrackpadScrubReading = volume, on id: String = "sound", value: Double = 0.4, coasting: Bool = false) throws {
        popup.showScrub(reading, value: value, overdrag: 0, coasting: coasting, widget: try widget(id), defaults: configuration.defaults,
                        store: store, anchor: try anchor(id))
    }

    func close() {
        popup.close()
        store.stop()
        bar.close()
    }

    static let volume = TrackpadScrubReading(icon: .symbol("speaker.wave.2.fill"), readout: "40%")
    static let boost = TrackpadScrubReading(icon: .symbol("bolt.fill"), readout: "180%", detent: 0.7)
}

@Test @MainActor func aScrubUpdatesItsTooltipInPlaceAndClosesItOnceTheFingersLetGo() async throws {
    let fixture = try await ScrubBar()
    defer { fixture.close() }
    let popup = fixture.popup, clock = fixture.clock
    try fixture.scrub()
    let panel = try #require(fixture.presented.first)
    #expect(panel.ignoresMouseEvents)
    #expect(!panel.canBecomeKey)
    #expect(panel.frame.width > 100)
    let content = panel.contentView!.subviews[0], size = content.fittingSize

    // The volume, then the app's boost with ⌥ held: the same window, at the same size.
    for step in 1...20 { try fixture.scrub(value: 0.4 + Double(step) / 100) }
    try fixture.scrub(ScrubBar.boost, value: 0.8)
    #expect(fixture.presented.count == 1)
    panel.contentView!.layoutSubtreeIfNeeded()
    #expect(content.fittingSize == size)

    // Held still, it outlasts the delay it closes after once the fingers let go, and scrolling on keeps it open.
    try await clock.waitForSleepers()
    clock.advance(by: .seconds(1))
    await TestClock.settle()
    #expect(popup.isOpen)
    popup.endScrub()
    try await clock.waitForSleepers()
    clock.advance(by: .milliseconds(800))
    try fixture.scrub(value: 0.5, coasting: true)
    popup.endScrub()
    try await clock.waitForSleepers()
    clock.advance(by: .milliseconds(800))
    await TestClock.settle()
    #expect(popup.isOpen)
    clock.advance(by: .milliseconds(100))
    await TestClock.settle()
    #expect(!popup.isOpen)
}

/// Leaving the widget mid-gesture would close its tooltip as it does any other, but the fingers are still scrolling.
@Test @MainActor func aScrubKeepsItsTooltipWhenThePointerSlidesOffTheWidget() async throws {
    let fixture = try await ScrubBar()
    defer { fixture.close() }
    try fixture.scrub()
    fixture.popup.hover(false, store: fixture.store, anchor: try fixture.anchor("sound")) {}
    try fixture.scrub(value: 0.5)
    try await fixture.clock.waitForSleepers()
    fixture.clock.advance(by: .milliseconds(300))
    await TestClock.settle()
    #expect(fixture.popup.isOpen)
    #expect(fixture.presented.count == 1)
}

@Test @MainActor func aScrubOpensNoTooltipWhereOneWouldBeInTheWay() async throws {
    let fixture = try await ScrubBar()
    defer { fixture.close() }
    // Momentum left over once the pointer may be elsewhere.
    try fixture.scrub(coasting: true)
    // An anchor whose bar was taken down.
    fixture.popup.showScrub(ScrubBar.volume, value: 0.4, overdrag: 0, coasting: false, widget: try fixture.widget("sound"),
                            defaults: fixture.configuration.defaults, store: fixture.store, anchor: NSView())
    #expect(!fixture.popup.isOpen)
    #expect(fixture.presented.isEmpty)

    // The widget's own popup, open on hover, then a click's popup under another widget.
    let sound = try fixture.widget("sound"), anchor = try fixture.anchor("sound")
    fixture.popup.open(try #require(sound.popup), widget: sound, defaults: fixture.configuration.defaults, store: fixture.store,
                       anchor: anchor, onHover: true)
    try fixture.scrub()
    #expect(fixture.presented.count == 1)
    #expect(fixture.popup.toggleIfOpen("sound", anchor: anchor))
    try fixture.scrub(on: "clock")
    #expect(fixture.presented.count == 1)
    #expect(fixture.popup.isOpen)
}

/// Scrubbing opens at once what hovering the widget would, and moves its slider: no tooltip of its own comes first, or
/// replaces it, or closes it after.
@Test @MainActor func aScrubMovesTheHoverControls() async throws {
    final class Shown { var scrub: ControlsScrub? }
    struct Probe: View {
        let shown: Shown
        @Environment(ControlsScrub.self) private var scrub: ControlsScrub?
        var body: some View {
            shown.scrub = scrub
            return Text("Volume")
        }
    }
    let fixture = try await ScrubBar()
    defer { fixture.close() }
    let shown = Shown(), sound = try fixture.anchor("sound"), widget = try fixture.widget("sound")
    func scrub(to level: Double, coasting: Bool = false) {
        fixture.popup.scrubControls(to: level, overdrag: 0, coasting: coasting, anchor: sound) {
            fixture.popup.showControls(widget: widget, defaults: fixture.configuration.defaults, store: fixture.store, anchor: sound) { _ in
                Probe(shown: shown)
            }
        }
    }
    scrub(to: 0.5, coasting: true)
    #expect(!fixture.popup.isOpen)

    fixture.popup.hover(true, store: fixture.store, anchor: sound) { Issue.record("The hover opened what the scrub had opened.") }
    scrub(to: 0.5)
    #expect(shown.scrub?.level == 0.5)
    scrub(to: 0.7)
    #expect(shown.scrub?.level == 0.7)
    fixture.popup.endScrub()
    fixture.springs.advance(1)
    #expect(shown.scrub?.level == nil)
    await TestClock.settle()
    fixture.clock.advance(by: .seconds(5))
    await TestClock.settle()
    #expect(fixture.popup.isOpen)
    #expect(fixture.presented.count == 1)

    // ⌥ shows the app's volume in a tooltip of its own, and letting go of it brings the controls back.
    try fixture.scrub(ScrubBar.boost)
    scrub(to: 0.6)
    #expect(fixture.presented.count == 3)
    #expect(shown.scrub?.level == 0.6)
}

/// A popup follows the fingers toward the bar, springs back when they stop short, and closes once they lift past the
/// threshold, whether they push on the popup or on the bar.
@Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "Nothing travels with Reduce Motion on"), arguments: [false, true])
@MainActor func pushingAPopupBackTowardTheBarClosesIt(onMelt: Bool) async throws {
    let fixture = try await ScrubBar()
    defer { fixture.close() }
    if onMelt {
        let flow = FlowTooltip(clock: fixture.springs)
        fixture.bar.panel.flow = flow
        flow.place(behind: fixture.bar.panel, store: fixture.store, settings: fixture.configuration.bar)
    }
    let sound = try fixture.widget("sound")
    func open() throws -> PopupPanel {
        fixture.popup.open(try #require(sound.popup), widget: sound, defaults: fixture.configuration.defaults, store: fixture.store,
                           anchor: try fixture.anchor("sound"), onHover: false)
        fixture.springs.advance(3)
        return try #require(fixture.presented.last)
    }
    var panel = try open()
    let rest = panel.frame, depth = fixture.bar.panel.flow?.motion.depth.value

    panel.sendEvent(try trackpadScroll(down: 0, phase: .began))
    panel.sendEvent(try trackpadScroll(down: -70, phase: .changed))
    fixture.springs.advance(1)
    #expect(panel.frame.minY > rest.minY)
    if let depth { #expect(try #require(fixture.bar.panel.flow).motion.depth.value < depth) }
    panel.sendEvent(try trackpadScroll(down: 0, phase: .ended))
    fixture.springs.advance(3)
    #expect(panel.frame == rest)
    #expect(panel.alphaValue == 1)
    if let depth { #expect(abs(try #require(fixture.bar.panel.flow).motion.depth.value - depth) < 0.1) }

    // The harder it's pushed, the less it gives, without ever stopping dead.
    let card = try #require(panel.contentView), height = rest.height
    func given() -> Double { panel.frame.minY - rest.minY + (1 - card.layer!.sublayerTransform.m22) * height }
    panel.sendEvent(try trackpadScroll(down: 0, phase: .began))
    var gave: [Double] = [], last = 0.0
    for _ in 0..<4 {
        panel.sendEvent(try trackpadScroll(down: -100, phase: .changed))
        fixture.springs.advance(1)
        card.displayIfNeeded()
        gave.append(given() - last)
        last = given()
    }
    #expect(zip(gave, gave.dropFirst()).allSatisfy { $0 > $1 } && gave.last! > 0, "\(gave)")
    #expect((card.layer!.sublayerTransform.m22 < 1) == !onMelt)
    panel.sendEvent(try trackpadScroll(down: 390, phase: .changed))
    panel.sendEvent(try trackpadScroll(down: 0, phase: .ended))
    fixture.springs.advance(3)
    #expect(panel.frame == rest)
    #expect(CATransform3DIsIdentity(card.layer!.sublayerTransform))

    // No widget with a popup that way: it knocks against the end.
    fixture.popup.swipe(1)
    fixture.springs.advance(3)
    #expect(panel.frame == rest)
    #expect(fixture.popup.isOpen)

    panel.sendEvent(try trackpadScroll(down: 0, phase: .began))
    panel.sendEvent(try trackpadScroll(down: -240, phase: .changed))
    #expect(fixture.popup.isOpen)
    panel.sendEvent(try trackpadScroll(down: 0, phase: .ended))
    #expect(!fixture.popup.isOpen)

    panel = try open()
    let trackpad = BarTrackpadController(panel: fixture.bar.panel, clock: fixture.clock)
    trackpad.store = fixture.store
    trackpad.handleFallbackScroll(try trackpadScroll(down: -240, phase: .began))
    #expect(trackpad.isPulling)
    trackpad.handleFallbackScroll(try trackpadScroll(down: 0, phase: .ended))
    #expect(!trackpad.isPulling)
    #expect(!fixture.popup.isOpen)
}

@Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "A Mac with Reduce Motion on never morphs"))
@MainActor func aScrubTakesOverTheTooltipThatIsOpen() async throws {
    let fixture = try await ScrubBar()
    defer { fixture.close() }
    fixture.popup.showTooltip("40%", widget: try fixture.widget("sound"), defaults: fixture.configuration.defaults, store: fixture.store,
                              anchor: try fixture.anchor("sound"))
    fixture.springs.advance(1)
    try fixture.scrub()
    #expect(fixture.popup.morphCard != nil)
    fixture.springs.advance(3)
    #expect(fixture.popup.morphCard == nil)
    // Onto the next widget, it morphs again.
    try fixture.scrub(on: "clock")
    #expect(fixture.popup.morphCard != nil)
    #expect(fixture.presented.count == 3)
}

/// On Melt the scrub's tooltip hangs from the bar's tongue, which stays out as it takes over from the text on it.
@Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "The tongue is off with Reduce Motion on"))
@MainActor func aScrubHangsFromTheTongueOnMelt() async throws {
    let fixture = try await ScrubBar()
    defer { fixture.close() }
    let flow = FlowTooltip(clock: fixture.springs)
    fixture.bar.panel.flow = flow
    flow.place(behind: fixture.bar.panel, store: fixture.store, settings: fixture.configuration.bar)
    fixture.popup.showTooltip("40%", widget: try fixture.widget("sound"), defaults: fixture.configuration.defaults, store: fixture.store,
                              anchor: try fixture.anchor("sound"))
    fixture.springs.advance(3)
    try fixture.scrub()
    try fixture.scrub(ScrubBar.boost, value: 0.8)
    let panel = try #require(fixture.presented.last)
    #expect(fixture.presented.count == 1)
    #expect(flow.holds(panel))
    fixture.springs.advance(3)
    #expect(abs(flow.motion.depth.value - panel.frame.height) < 1)
    #expect(panel.contentView!.alphaValue == 1)
}

// MARK: - Peek

/// Letting go of a peek pins the popup only with the pointer on its card, never a tooltip.
@Test @MainActor func aPeekPopsOnlyOnThePopupsCard() async throws {
    var mouse = NSPoint.zero
    let fixture = try await ScrubBar()
    defer { fixture.close() }
    var presented: PopupPanel?
    let popup = WidgetPopup(present: { panel, _ in presented = panel }, mouseLocation: { mouse })
    defer { popup.close() }
    let widget = try fixture.widget("sound"), anchor = try fixture.anchor("sound"), defaults = fixture.configuration.defaults
    popup.showTooltip("Sound", widget: widget, defaults: defaults, store: fixture.store, anchor: anchor)
    var frame = try #require(presented).frame
    mouse = NSPoint(x: frame.midX, y: frame.midY)
    #expect(!popup.isPointerInsidePopup(under: anchor))

    popup.beginPeek(try #require(widget.popup), widget: widget, defaults: defaults, store: fixture.store, anchor: anchor)
    frame = try #require(presented).frame
    mouse = NSPoint(x: frame.midX, y: frame.midY)
    #expect(popup.isPointerInsidePopup(under: anchor))
    #expect(!popup.isPointerInsidePopup(under: try fixture.anchor("clock")))
    // The margin the window keeps for its shadow.
    mouse = NSPoint(x: frame.midX, y: frame.maxY - 1)
    #expect(!popup.isPointerInsidePopup(under: anchor))
}

// MARK: - TrackpadRotateStateMachine

@Test func rotateMachineSnapsAt90DegreesAndCommitsNormalizedQuarterTurns() {
    var machine = TrackpadRotateStateMachine()

    // Small twist under threshold does not commit on release.
    let small = machine.handle(.changed(clockwiseDelta: 15, phase: .began))
    #expect(small.count == 1)
    #expect(machine.handle(.changed(clockwiseDelta: 0, phase: .ended)) == [.reset])

    // Twist past 45° snaps to 90° with tick and commits 1 quarter-turn.
    let tick90 = machine.handle(.changed(clockwiseDelta: 55, phase: .began))
    #expect(tick90.contains(.snappedTick(snappedDegrees: 90)))
    #expect(machine.handle(.changed(clockwiseDelta: 0, phase: .ended)) == [.commit(quarterTurns: 1), .reset])

    // Counter-clockwise ~90° commits 3 clockwise quarter-turns (-90°).
    let tickCCW = machine.handle(.changed(clockwiseDelta: -70, phase: .began))
    #expect(tickCCW.contains(.snappedTick(snappedDegrees: -90)))
    #expect(machine.handle(.changed(clockwiseDelta: 0, phase: .ended)) == [.commit(quarterTurns: 3), .reset])

    // ~180° commits 2 quarter-turns; full ~360° wraps back to 0 without writing a file.
    _ = machine.handle(.changed(clockwiseDelta: 175, phase: .began))
    #expect(machine.handle(.changed(clockwiseDelta: 0, phase: .ended)) == [.commit(quarterTurns: 2), .reset])

    _ = machine.handle(.changed(clockwiseDelta: 355, phase: .began))
    #expect(machine.handle(.changed(clockwiseDelta: 0, phase: .ended)) == [.reset])
}

@Test func rotateMachineCancelResetsWithoutCommit() {
    var machine = TrackpadRotateStateMachine()
    _ = machine.handle(.changed(clockwiseDelta: 85, phase: .began))
    #expect(machine.handle(.changed(clockwiseDelta: 0, phase: .cancelled)) == [.reset])
    #expect(machine.mode == .idle)
}

// MARK: - TrackpadPullStateMachine

@Test func pullMachineStretchesArmsAndCommitsOnReleaseOrDeepPull() {
    var machine = TrackpadPullStateMachine(configuration: .init(deadzone: 6, armDistance: 46, commitDistance: 86))

    // Below deadzone does not swell.
    #expect(machine.handle(.scroll(pullDelta: 4, crossDelta: 0, precise: true, phase: .began, momentum: .none)).isEmpty)

    // Mid-pull updates progress without arming.
    let mid = machine.handle(.scroll(pullDelta: 22, crossDelta: 0, precise: true, phase: .changed, momentum: .none))
    #expect(mid == [.updateProgress(0.5)])

    // Releasing before arm retracts without committing.
    #expect(machine.handle(.scroll(pullDelta: 0, crossDelta: 0, precise: true, phase: .ended, momentum: .none)) == [.retract])

    // Pulling past armDistance fires armedTick and commits on release.
    _ = machine.handle(.scroll(pullDelta: 20, crossDelta: 0, precise: true, phase: .began, momentum: .none))
    let armed = machine.handle(.scroll(pullDelta: 30, crossDelta: 0, precise: true, phase: .changed, momentum: .none))
    #expect(armed == [.updateProgress(1.1), .armedTick])
    #expect(machine.handle(.scroll(pullDelta: 0, crossDelta: 0, precise: true, phase: .ended, momentum: .none)) == [.commit, .retract])

    // Deep pull commits immediately and ignores trailing deltas until next began.
    let deep = machine.handle(.scroll(pullDelta: 90, crossDelta: 0, precise: true, phase: .began, momentum: .none))
    #expect(deep == [.armedTick, .commit, .retract])
    #expect(machine.handle(.scroll(pullDelta: 20, crossDelta: 0, precise: true, phase: .changed, momentum: .none)).isEmpty)

    // Momentum means the fingers let go, even when their last event went elsewhere.
    _ = machine.handle(.scroll(pullDelta: 50, crossDelta: 0, precise: true, phase: .began, momentum: .none))
    #expect(machine.handle(.scroll(pullDelta: 9, crossDelta: 0, precise: true, phase: .none, momentum: .changed)) == [.retract])
}

/// Closing waits for the fingers to lift after a long push, and pushing back out calls it off.
@Test func pushBackCommitsOnlyOnReleaseAfterALongPush() {
    func push(_ deltas: [Double]) -> [TrackpadPullStateMachine.Effect] {
        var machine = TrackpadPullStateMachine()
        for (index, delta) in deltas.enumerated() {
            let effects = machine.handle(.scroll(pullDelta: delta, crossDelta: 0, precise: true, phase: index == 0 ? .began : .changed, momentum: .none))
            #expect(!effects.contains(.commit))
        }
        return machine.handle(.scroll(pullDelta: 0, crossDelta: 0, precise: true, phase: .ended, momentum: .none))
    }
    #expect(push([40, 60]) == [.retract])
    #expect(push([40, 300]) == [.commit, .retract])
    #expect(push([40, 100, -60]) == [.retract])
}

@Test func pullMachineIgnoresDiscreteWheelAndHorizontalSwipes() {
    var machine = TrackpadPullStateMachine()
    // A mouse with smooth scrolling is precise, but has no phases.
    #expect(machine.handle(.scroll(pullDelta: 100, crossDelta: 0, precise: true, phase: .none, momentum: .none)).isEmpty)
    #expect(machine.handle(.scroll(pullDelta: 100, crossDelta: 0, precise: false, phase: .none, momentum: .none)).isEmpty)
    #expect(machine.handle(.scroll(pullDelta: 5, crossDelta: 40, precise: true, phase: .began, momentum: .none)).isEmpty)
    #expect(machine.handle(.scroll(pullDelta: 100, crossDelta: 0, precise: true, phase: .changed, momentum: .none)).isEmpty)
}

/// A wheel has no end to commit on: it opens as soon as it has turned far enough, once, until it has been still.
@Test func pullMachineOpensOnceForAWheelTurnedFarEnough() {
    var machine = TrackpadPullStateMachine()
    // Turned sideways, it pulls nothing.
    #expect(machine.handle(.wheel(pullDelta: 0)).isEmpty && machine.mode == .idle)
    #expect(machine.handle(.wheel(pullDelta: 10)).isEmpty)
    #expect(machine.handle(.wheel(pullDelta: 57)) == [.updateProgress(0.5)])
    #expect(machine.handle(.wheel(pullDelta: -200)) == [.updateProgress(0)])
    #expect(machine.handle(.wheel(pullDelta: 130)) == [.armedTick, .commit, .retract])
    #expect(machine.handle(.wheel(pullDelta: 130)).isEmpty)
    #expect(machine.handle(.cancel).isEmpty)
    #expect(machine.handle(.wheel(pullDelta: 130)).contains(.commit))
}

/// What's under the fingers comes before the card, once they've moved far enough to tell which way they go.
@Test func aCardMovesOnlyWhenNothingUnderTheFingersDoes() {
    func effects(onControl: Bool, scrolls: Bool, _ moves: [(x: Double, y: Double)]) -> [TrackpadCardStateMachine.Effect] {
        var machine = TrackpadCardStateMachine()
        return machine.handle(.landed(onControl: onControl, scrolls: scrolls)) + moves.flatMap {
            machine.handle(.moved(x: $0.x, y: $0.y, taken: onControl && abs($0.x) > abs($0.y)))
        }
    }
    // A slide along a slider that starts with a point upward stays the slider's.
    #expect(effects(onControl: true, scrolls: false, [(0, 1), (3, 1), (9, 1), (2, 6)]) == [.moveControl, .moveControl])
    #expect(effects(onControl: true, scrolls: false, [(0, 3), (0, 9), (9, 0)]) == [.grabCard, .moveCard, .moveCard])
    #expect(effects(onControl: true, scrolls: true, [(0, 9), (9, 0)]) == [.replayStart, .scrollWindow, .scrollWindow])
    #expect(effects(onControl: false, scrolls: true, [(0, 9)]) == [.scrollWindow, .scrollWindow])
    #expect(effects(onControl: false, scrolls: false, [(9, 0)]) == [.replayStart, .scrollWindow])
}

/// The Shelf goes back with a wheel too; a popup's window keeps it, to scroll.
@Test(arguments: [true, false]) @MainActor func aWheelPushesOnlyACardThatTakesIt(takesWheel: Bool) throws {
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    var closed = false, scrolled = 0
    let push = CardTrackpadGestures.Push(barAtBottom: false, sensitivity: 1, takesWheel: takesWheel, carry: { _ in }, close: { closed = true })
    let gestures = CardTrackpadGestures()
    for _ in 0..<4 { gestures.handle(try trackpadScroll(down: -40, phase: nil), in: window, push: push) { _ in scrolled += 1 } }
    #expect(closed == takesWheel)
    #expect(scrolled == (takesWheel ? 0 : 4))
}

/// The point that settles whose the gesture is can itself stray sideways.
@Test @MainActor func aPushGoesOnWhenItsFirstPointsStraySideways() throws {
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    var closed = false
    let push = CardTrackpadGestures.Push(barAtBottom: false, sensitivity: 1, carry: { _ in }, close: { closed = true })
    let gestures = CardTrackpadGestures()
    let points: [(down: Double, across: Double, phase: CGScrollPhase)] = [
        (0, 0, .began), (-3, 0, .changed), (-1, 2, .changed), (-80, 0, .changed), (-80, 0, .changed), (0, 0, .ended),
    ]
    for point in points {
        gestures.handle(try trackpadScroll(down: point.down, across: point.across, phase: point.phase), in: window, push: push) { _ in }
    }
    #expect(closed)
}

/// Pinning keeps the popup where it hangs, even while a push that didn't close it still springs back.
@Test @MainActor func aPushedCardGoesBackAtOnceWhenReset() {
    let window = NSWindow(contentRect: CGRect(x: 100, y: 100, width: 100, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView!.wantsLayer = true
    defer { window.close() }
    let clock = SpringClock(manual: true)
    let cardPush = CardPush(clock: clock)
    let home = window.frame
    cardPush.carry(.init(windows: [window], frame: window.contentView!.bounds, source: 50, room: 20, barAtBottom: false), to: 1)
    clock.advance(0.5)
    #expect(window.frame != home)
    cardPush.letGo()
    cardPush.reset()
    #expect(window.frame == home)
    #expect(window.alphaValue == 1)
}

@Test func aPinchCountsOnceUntilTheFingersLift() {
    var machine = TrackpadPinchStateMachine(threshold: 0.5)
    #expect(machine.handle(.changed(magnification: 0.25, phase: .began)) == [.preview(0.25)])
    #expect(machine.handle(.changed(magnification: 0.25, phase: .changed)) == [.preview(0.5), .spread])
    #expect(machine.handle(.changed(magnification: 0.5, phase: .changed)) == [.preview(1)])
    #expect(machine.handle(.changed(magnification: 0, phase: .ended)) == [.reset])
    #expect(machine.handle(.changed(magnification: -0.5, phase: .began)) == [.preview(-0.5), .close])
    #expect(machine.handle(.changed(magnification: 0, phase: .cancelled)) == [.reset])
    #expect(machine.mode == .idle)
}

/// However a pull ends, the bulge it drew goes back into the bar, once. A pull needs no drop zone, so its overlay is off.
@Test func aPullsBulgeGoesBackHoweverThePullEnds() {
    let ends: [(DropZoneStateMachine.Event, [DropZoneStateMachine.Effect])] = [
        (.pullEnded, [.flattenBulge]),
        (.openShelf, [.flattenBulge, .showShelf]),
        (.mask(true), [.flattenBulge]),
        (.dragEntered, [.flattenBulge]),
    ]
    for (end, effects) in ends {
        var zone = DropZoneStateMachine()
        #expect(zone.handle(.pulled(0.6)) == [.bulge(0.6)])
        #expect(zone.handle(end) == effects, "\(end)")
        #expect(zone.handle(.pullEnded).isEmpty, "\(end)")
        #expect(!zone.bulging)
    }
}

/// A trackpad scroll whose fingers move `down` points, or `-across` points to the right, over `point` in `window`. Without a
/// phase, a smooth mouse wheel's.
private func trackpadScroll(down: Double, across: Double = 0, phase: CGScrollPhase?, over point: NSPoint = .zero,
                            in window: NSWindow? = nil) throws -> NSEvent {
    let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(-down), wheel2: Int32(across), wheel3: 0))
    event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
    if let phase { event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue)) }
    // An event made this way has no window, so its place in one is its place on the main display, from the bottom left.
    if window != nil { event.location = CGPoint(x: point.x, y: CGDisplayBounds(CGMainDisplayID()).height - point.y) }
    return try #require(NSEvent(cgEvent: event))
}

@Test @MainActor func aPullEndsWhenAPopupOpensOrItsLastEventNeverComes() async throws {
    let configuration = try JSONDecoder().decode(Configuration.self, from: Data(#"""
    {"widgets":[{"id":"toggles","type":"quickToggles","position":"right"},
      {"id":"agenda","type":"text","text":"Agenda","position":"left","popup":{"style":{},"layout":{"type":"text","text":"Today"}}}]}
    """#.utf8))
    let popup = WidgetPopup(present: { _, _ in })
    let store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), popup: popup)
    store.configuration = configuration
    store.barPresentation.preparePresentations()
    defer { store.stop() }
    let bar = OffscreenBar(configuration: configuration, display: BarDisplay(id: 1, isBuiltIn: false, isMain: true, notch: nil),
                           width: 1000, sharedStore: store)
    defer { bar.close() }
    await bar.settle()
    let clock = TestClock()
    let trackpad = BarTrackpadController(panel: bar.panel, clock: clock)
    trackpad.store = store
    func pull() throws {
        trackpad.handleFallbackScroll(try trackpadScroll(down: 20, phase: .began))
        #expect(trackpad.isPulling)
    }

    try pull()
    trackpad.handleFallbackScroll(try trackpadScroll(down: 0, phase: .ended))
    #expect(!trackpad.isPulling)

    let agenda = configuration.widgets[1]
    try pull()
    popup.open(try #require(agenda.popup), widget: agenda, defaults: configuration.defaults, store: store,
               anchor: try #require(bar.anchors("agenda").first), onHover: false)
    trackpad.handleFallbackScroll(try trackpadScroll(down: 5, phase: .changed))
    #expect(!trackpad.isPulling)
    popup.close()

    try pull()
    try await clock.waitForSleepers()
    clock.advance(by: .seconds(1))
    await TestClock.settle()
    trackpad.handleFallbackScroll(try trackpadScroll(down: 5, phase: .changed))
    try await clock.waitForSleepers()
    clock.advance(by: .seconds(1))
    await TestClock.settle()
    #expect(trackpad.isPulling)
    clock.advance(by: .milliseconds(500))
    await TestClock.settle()
    #expect(!trackpad.isPulling)
}

/// A quick scroll on Later takes every step it makes, and stays on its timer once another one ends sooner.
@Test @MainActor func aScrollOnLaterKeepsToItsTimer() async throws {
    let fixture = try await ScrubBar()
    defer { fixture.close() }
    let now = Date.now
    let timers = [("tea", 240.0), ("pasta", 420.0)].map { name, seconds in
        LaterItem(id: name, text: name, reading: LaterReading(kind: .timer, title: name, when: .after(seconds)), at: now)
    }
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = LaterFile(configuration: URL(filePath: "/tmp/config.json"), root: root)
    try file.save(LaterContents(items: timers))
    let later = Later()
    later.configure(active: true, LaterConfiguration(), file: file)
    try await awaitCondition { later.isOn }
    let pasta = later.items.first { $0.id == "pasta" }

    let scrubber = LaterTrackpadScrubber()
    var left: [Double] = []
    do {
        let shared = Later.shared
        defer { Later.shared = shared }
        Later.shared = later
        for phase in [CGScrollPhase.began, .changed] {
            scrubber.handle(try trackpadScroll(down: -160, phase: phase), widget: try fixture.widget("sound"), defaults: fixture.configuration.defaults,
                            store: fixture.store, anchor: try fixture.anchor("sound"))
            left.append(later.items.first { $0.id == "tea" }!.due!.timeIntervalSince(now))
        }
    }
    #expect(left[0] > 1000)
    #expect(left[1] > left[0] + 1000)
    #expect(later.items.first { $0.id == "pasta" } == pasta)
    try await awaitCondition { !later.finishSaving {} }
}

// MARK: - TrackpadPressureStateMachine

@Test func pressureMachineLightClickDoesNotSwallowAndDeepClickSwallows() {
    var machine = TrackpadPressureStateMachine()

    // Light click: stage 1 pressure then mouseUp leaves click untouched.
    _ = machine.handle(.mouseDown(.deepClick))
    #expect(machine.handle(.pressure(stage: 1, pressure: 0.4)) == [.compression(0.4)])
    #expect(machine.handle(.mouseUp(pointerInsidePeek: false)) == [.compression(0)])

    // Deep click: stage 2 triggers action and swallows trailing mouseUp.
    _ = machine.handle(.mouseDown(.deepClick))
    #expect(machine.handle(.pressure(stage: 2, pressure: 1.0)) == [.compression(1), .triggerDeepClick])
    #expect(machine.handle(.mouseUp(pointerInsidePeek: false)) == [.compression(0), .swallowClick])
}

@Test func pressureMachinePeekClosesOutsideAndPopsWhenPointerEntersPopup() {
    var machine = TrackpadPressureStateMachine()

    // Peek then release outside → closes peek and swallows click.
    _ = machine.handle(.mouseDown(.peek))
    #expect(machine.handle(.pressure(stage: 2, pressure: 1.0)) == [.compression(1), .beginPeek])
    #expect(machine.handle(.mouseUp(pointerInsidePeek: false)) == [.compression(0), .endPeek, .swallowClick])

    // Peek, slide finger into popup (drag stays peeking), release inside → pops pinned open.
    _ = machine.handle(.mouseDown(.peek))
    #expect(machine.handle(.pressure(stage: 2, pressure: 1.0)) == [.compression(1), .beginPeek])
    #expect(machine.handle(.dragged).isEmpty)
    #expect(machine.handle(.mouseUp(pointerInsidePeek: true)) == [.compression(0), .popPeek, .swallowClick])
}

@Test func pressureMachineCancelsStage1OnDrag() {
    var machine = TrackpadPressureStateMachine()
    _ = machine.handle(.mouseDown(.deepClick))
    _ = machine.handle(.pressure(stage: 1, pressure: 0.5))
    #expect(machine.handle(.dragged) == [.compression(0)])
    #expect(machine.handle(.pressure(stage: 2, pressure: 1.0)).isEmpty)
}

// MARK: - Bar pull target resolution & configuration

@Test @MainActor func barTrackpadPullTargetFollowsShelfThenQuickTogglesThenPalette() {
    #expect(BarTrackpadController.resolvePullTarget(action: .auto, canOpenShelf: true,
                                                    quickTogglesWidgetID: "toggles", commandPaletteEnabled: true) == .shelf)
    #expect(BarTrackpadController.resolvePullTarget(action: .auto, canOpenShelf: false,
                                                    quickTogglesWidgetID: "toggles", commandPaletteEnabled: true) == .quickToggles(widgetID: "toggles"))
    #expect(BarTrackpadController.resolvePullTarget(action: .auto, canOpenShelf: false,
                                                    quickTogglesWidgetID: nil, commandPaletteEnabled: true) == .commandPalette)
    #expect(BarTrackpadController.resolvePullTarget(action: .auto, canOpenShelf: false,
                                                    quickTogglesWidgetID: nil, commandPaletteEnabled: false) == nil)
    #expect(BarTrackpadController.resolvePullTarget(action: .none, canOpenShelf: true,
                                                    quickTogglesWidgetID: "toggles", commandPaletteEnabled: true) == nil)
}

@Test func trackpadConfigurationDecodesDefaultsCustomValuesAndRejectsInvalidBounds() throws {
    let defaultConfig = try JSONDecoder().decode(Configuration.self, from: Data(#"{"widgets":[]}"#.utf8))
    #expect(defaultConfig.trackpad == TrackpadConfiguration())
    #expect(defaultConfig.trackpad.enabled)
    #expect(defaultConfig.trackpad.barPull == .auto)
    #expect(defaultConfig.trackpad.emptyBarScroll == .none)
    #expect(defaultConfig.trackpad.emptyBarForceClick == .editBar)
    #expect(defaultConfig.trackpad.sensitivity == 0.75)

    let custom = try JSONDecoder().decode(Configuration.self, from: Data(#"""
    {"widgets":[], "trackpad": {
        "enabled": true, "widgetScroll": false, "forceClick": false, "shelfRotate": false,
        "barPull": "commandPalette", "emptyBarScroll": "brightness",
        "emptyBarForceClick": "shelf", "sensitivity": 1.5
    }}
    """#.utf8))
    #expect(!custom.trackpad.widgetScroll)
    #expect(!custom.trackpad.forceClick)
    #expect(!custom.trackpad.shelfRotate)
    #expect(custom.trackpad.barPull == .commandPalette)
    #expect(custom.trackpad.emptyBarScroll == .brightness)
    #expect(custom.trackpad.emptyBarForceClick == .shelf)
    #expect(custom.trackpad.sensitivity == 1.5)

    #expect(throws: Error.self) {
        _ = try JSONDecoder().decode(Configuration.self, from: Data(#"{"widgets":[],"trackpad":{"sensitivity":3.0}}"#.utf8))
    }
    #expect(throws: Error.self) {
        _ = try JSONDecoder().decode(Configuration.self, from: Data(#"{"widgets":[],"trackpad":{"unknown":true}}"#.utf8))
    }
}

@Test func trackpadConfigurationEditAppliesAndSettingsSearchFindsIt() throws {
    var widgetIDs: [String] = []
    let edit = ConfigurationEdit(action: .trackpad, properties: ["emptyBarScroll": .string("brightness"), "sensitivity": .number(1.25)])
    let updated = try edit.applying(to: ["widgets": .array([])], widgetIDs: &widgetIDs)
    let decoded = try ConfigurationValue.object(updated).decoded(Configuration.self)
    #expect(decoded.trackpad.emptyBarScroll == .brightness)
    #expect(decoded.trackpad.sensitivity == 1.25)

    #expect(SettingsSearchResult.results(for: "trackpad").contains(.trackpad))
    #expect(SettingsSearchResult.results(for: "force touch").contains(.trackpad))
}

// MARK: - Multi-quarter Shelf rotation

@Test @MainActor func shelfActionsRotateImageAndPDFByQuarterTurns() async throws {
    let temp = FileManager.default.temporaryDirectory.appending(path: "stablebar-trackpad-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temp) }

    // 40×20 PNG image.
    let imageURL = temp.appending(path: "rect.png")
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = try #require(CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.setFillColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
    let cgImage = try #require(ctx.makeImage())
    let writer = try #require(CGImageDestinationCreateWithURL(imageURL as CFURL, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(writer, cgImage, nil)
    #expect(CGImageDestinationFinalize(writer))

    // 180° preserves 40×20 dimensions.
    let rotated180 = try await DropShelfActions.rotateImage(file: imageURL, quarterTurns: 2, into: temp)
    let url180 = try #require(rotated180.items.first?.fileURL)
    let img180 = try #require(NSImage(contentsOf: url180)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
    #expect(img180.width == 40)
    #expect(img180.height == 20)

    // -90° (3 quarter turns) swaps dimensions to 20×40.
    let rotated270 = try await DropShelfActions.rotateImage(file: imageURL, quarterTurns: 3, into: temp)
    let url270 = try #require(rotated270.items.first?.fileURL)
    let img270 = try #require(NSImage(contentsOf: url270)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
    #expect(img270.width == 20)
    #expect(img270.height == 40)

    // PDF rotated by 2 and 3 quarter turns sets page rotation to 180° and 270°.
    let pdfURL = temp.appending(path: "doc.pdf")
    let doc = PDFDocument()
    let page = try #require(PDFPage(image: NSImage(cgImage: cgImage, size: NSSize(width: 40, height: 20))))
    doc.insert(page, at: 0)
    #expect(doc.write(to: pdfURL))

    let pdf180 = try await DropShelfActions.rotatePDF(file: pdfURL, quarterTurns: 2, into: temp)
    let pdf180URL = try #require(pdf180.items.first?.fileURL)
    let pdfDoc180 = try #require(PDFDocument(url: pdf180URL))
    #expect(pdfDoc180.page(at: 0)?.rotation == 180)

    let pdf270 = try await DropShelfActions.rotatePDF(file: pdfURL, quarterTurns: 3, into: temp)
    let pdf270URL = try #require(pdf270.items.first?.fileURL)
    let pdfDoc270 = try #require(PDFDocument(url: pdf270URL))
    #expect(pdfDoc270.page(at: 0)?.rotation == 270)
}

// MARK: - TrackpadChartZoomMachine

@Test func chartZoomAnchorsUnderPointerPansAndSnapsBackToFull() {
    var machine = TrackpadChartZoomMachine(configuration: .init(minWindow: 3600, maxWindow: 24 * 3600, zoomSpeed: 1.0, fullSnapRatio: 0.95))
    #expect(!machine.isZoomed)
    #expect(machine.windowLabel == "24h")

    // Zooming out while already at full does nothing.
    #expect(machine.handle(.magnify(delta: -0.2, anchorFraction: 0.5, phase: .began)).isEmpty)

    // Zooming in by ln(2) halves the 24h window to 12h anchored at the midpoint (12h ago stays centered).
    let zoomed = machine.handle(.magnify(delta: log(2.0), anchorFraction: 0.5, phase: .began))
    #expect(machine.isZoomed)
    #expect(abs(machine.window - 12 * 3600) < 1)
    #expect(abs(machine.endOffset - 6 * 3600) < 1)
    #expect(machine.windowLabel == "12h")
    #expect(zoomed.count == 1)

    // Panning right shifts earlier into history and hits the 24h edge cleanly.
    let panned = machine.handle(.pan(deltaX: 200, plotWidth: 200, precise: true, phase: .began, momentum: .none))
    #expect(panned.contains(.hitEdge))
    #expect(abs(machine.endOffset - 12 * 3600) < 1)

    // Panning left returns to live edge (endOffset == 0) and hits the right edge.
    let toLive = machine.handle(.pan(deltaX: -400, plotWidth: 200, precise: true, phase: .began, momentum: .none))
    #expect(toLive.contains(.hitEdge))
    #expect(machine.endOffset == 0)

    // Zooming back out snaps cleanly to full 24h.
    let snapped = machine.handle(.magnify(delta: -1.0, anchorFraction: 0.5, phase: .changed))
    #expect(!machine.isZoomed)
    #expect(snapped.contains(.snappedToFull))
    #expect(machine.windowLabel == "24h")
}

@Test func batteryChartCurveClipsBothEdgesWhenZoomed() {
    let now: TimeInterval = 100_000
    let samples = [
        BatterySample(timestamp: now - 10_000, percent: 1.0, state: .battery),
        BatterySample(timestamp: now - 5_000, percent: 0.5, state: .battery),
        BatterySample(timestamp: now, percent: 0.0, state: .battery),
    ]
    let plot = CGRect(x: 0, y: 0, width: 200, height: 100)
    // Zoom into [now - 7500, now - 2500] (5000s window offset 2500s from now).
    let curve = BatteryChartCurve(samples: samples, now: now, window: 5_000, endOffset: 2_500, in: plot)
    #expect(curve.stretches.count == 1)
    let points = curve.stretches[0].map(\.point)
    #expect(abs((points.first?.x ?? -1) - 0) < 0.5)
    #expect(abs((points.first?.y ?? -1) - 25) < 0.5)
    #expect(abs((points.last?.x ?? -1) - 200) < 0.5)
    #expect(abs((points.last?.y ?? -1) - 75) < 0.5)
}

// MARK: - TrackpadRowSwipeMachine

@Test func rowSwipeLocksHorizontallyArmsAndCommitsBothDirections() {
    var machine = TrackpadRowSwipeMachine(configuration: .init(armDistance: 40, maxTravel: 80, axisRatio: 1.3))

    // Vertical scroll never moves the row.
    #expect(machine.handle(.scroll(deltaX: 2, deltaY: 20, precise: true, phase: .began, momentum: .none)).isEmpty)
    #expect(machine.handle(.scroll(deltaX: 0, deltaY: 0, precise: true, phase: .ended, momentum: .none)).isEmpty)

    // Swipe right past armDistance arms `.right` and commits on release.
    let mid = machine.handle(.scroll(deltaX: 25, deltaY: 0, precise: true, phase: .began, momentum: .none))
    #expect(!mid.contains(.armedTick(.right)))
    let armed = machine.handle(.scroll(deltaX: 20, deltaY: 0, precise: true, phase: .changed, momentum: .none))
    #expect(armed.contains(.armedTick(.right)))
    let committed = machine.handle(.scroll(deltaX: 0, deltaY: 0, precise: true, phase: .ended, momentum: .none))
    #expect(committed == [.commit(.right), .update(offset: 0, armed: nil)])

    // Swipe left below armDistance springs back without committing.
    _ = machine.handle(.scroll(deltaX: -20, deltaY: 0, precise: true, phase: .began, momentum: .none))
    let cancelled = machine.handle(.scroll(deltaX: 0, deltaY: 0, precise: true, phase: .ended, momentum: .none))
    #expect(cancelled == [.update(offset: 0, armed: nil)])

    // Swipe left past armDistance commits `.left`.
    _ = machine.handle(.scroll(deltaX: -45, deltaY: 0, precise: true, phase: .began, momentum: .none))
    let removed = machine.handle(.scroll(deltaX: 0, deltaY: 0, precise: true, phase: .ended, momentum: .none))
    #expect(removed == [.commit(.left), .update(offset: 0, armed: nil)])
}

@Test(arguments: [0, 12]) @MainActor func onlyAClickOnAShelfThumbnailOpensQuickLook(dragged: Double) throws {
    var opened = 0
    let thumbnail = ShelfThumbnailClickNSView(enabled: true) { opened += 1 }
    thumbnail.frame = NSRect(x: 0, y: 0, width: 34, height: 34)
    func mouse(_ type: NSEvent.EventType, x: Double) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 10), modifierFlags: [], timestamp: 0, windowNumber: 0,
                                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    thumbnail.mouseDown(with: try mouse(.leftMouseDown, x: 10))
    if dragged > 0 { thumbnail.mouseDragged(with: try mouse(.leftMouseDragged, x: 10 + dragged)) }
    thumbnail.mouseUp(with: try mouse(.leftMouseUp, x: 10 + dragged))
    #expect(opened == (dragged > 0 ? 0 : 1))
}

// MARK: - Sibling popup morphing

@Test @MainActor func widgetPopupMorphsBetweenAdjacentWidgetsOnSameBar() async throws {
    let configuration = try JSONDecoder().decode(Configuration.self, from: Data(#"""
    {"widgets":[
      {"id":"first","type":"text","text":"One","position":"left","popup":{"style":{},"layout":{"type":"text","text":"First"}}},
      {"id":"middle","type":"text","text":"Two","position":"center","popup":{"style":{},"layout":{"type":"text","text":"Second"}}},
      {"id":"last","type":"text","text":"Three","position":"right","popup":{"style":{},"layout":{"type":"text","text":"Third"}}}
    ]}
    """#.utf8))
    let popup = WidgetPopup(present: { _, _ in })
    let store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), popup: popup)
    store.configuration = configuration
    store.barPresentation.preparePresentations()
    defer {
        popup.close()
        store.stop()
    }
    let bar = OffscreenBar(configuration: configuration, display: BarDisplay(id: 1, isBuiltIn: false, isMain: true, notch: nil),
                           width: 1000, sharedStore: store)
    defer { bar.close() }
    await bar.settle()

    let firstWidget = configuration.widgets[0]
    let firstAnchor = try #require(bar.anchors("first").first)
    popup.open(try #require(firstWidget.popup), widget: firstWidget, defaults: configuration.defaults, store: store,
               anchor: firstAnchor, onHover: false)
    #expect(store.widgetScripts.popupWidgetID == "first")
    #expect(!popup.morphToAdjacentWidget(step: -1))
    #expect(popup.morphToAdjacentWidget(step: 1))
    #expect(store.widgetScripts.popupWidgetID == "middle")
    #expect(popup.morphToAdjacentWidget(step: 1))
    #expect(store.widgetScripts.popupWidgetID == "last")
    #expect(!popup.morphToAdjacentWidget(step: 1))
    #expect(popup.morphToAdjacentWidget(step: -1))
    #expect(store.widgetScripts.popupWidgetID == "middle")

    // A popup that's pinned stays where it is, and the swipe goes past its widget.
    popup.pin()
    popup.open(try #require(firstWidget.popup), widget: firstWidget, defaults: configuration.defaults, store: store,
               anchor: firstAnchor, onHover: false)
    #expect(popup.morphToAdjacentWidget(step: 1))
    #expect(store.widgetScripts.popupWidgetID == "last")
    #expect(popup.pins.ids.contains("middle"))
}

/// Every slider a popup draws moves with two fingers sent to its window, and holds the popup in place while it does; the
/// other way, they push the popup. A wheel does neither.
@Test(.enabled(if: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "Nothing travels with Reduce Motion on"),
      arguments: [#""roles":{"slider":{"cornerRadius":6}},"#, ""], ["", #","endStop":{"value":9,"label":"∞"}"#])
@MainActor func twoFingersMoveAPopupsSliderBeforeThePopup(roles: String, endStop: String) async throws {
    let configuration = try JSONDecoder().decode(Configuration.self, from: Data(#"""
    {\#(roles)"widgets":[{"id":"level","type":"text","text":"Level","position":"left","popup":{"style":{"width":300},"layout":{"type":"column","children":[
      {"type":"text","text":"Title"},
      {"type":"slider","title":"Level","source":"level","min":0,"max":1,"step":0.05,"onChange":"true"\#(endStop)}]}}}]}
    """#.utf8))
    var panels: [PopupPanel] = []
    let springs = SpringClock(manual: true)
    let popup = WidgetPopup(present: { panel, _ in panels.append(panel) }, springClock: springs)
    let store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), popup: popup)
    store.configuration = configuration
    store.barPresentation.preparePresentations()
    let bar = OffscreenBar(configuration: configuration, display: BarDisplay(id: 1, isBuiltIn: false, isMain: true, notch: nil),
                           width: 1000, sharedStore: store)
    defer {
        popup.close()
        store.stop()
        bar.close()
    }
    await bar.settle()
    let widget = configuration.widgets[0]
    popup.open(try #require(widget.popup), widget: widget, defaults: configuration.defaults, store: store,
               anchor: try #require(bar.anchors("level").first), onHover: false)
    springs.advance(3)
    let panel = try #require(panels.last), content = try #require(panel.contentView)
    func slider() -> NSRect? {
        content.layoutSubtreeIfNeeded()
        func capture(in view: NSView) -> NSView? { view is TrackpadScrollNSView ? view : view.subviews.lazy.compactMap(capture).first }
        return capture(in: content).map { $0.convert($0.bounds, to: nil) }.flatMap { $0.width > 0 ? $0 : nil }
    }
    try await awaitCondition { slider() != nil }
    let place = try #require(slider())
    func scroll(down: Double = 0, across: Double = 0, _ phase: CGScrollPhase?) throws {
        panel.sendEvent(try trackpadScroll(down: down, across: across, phase: phase, over: NSPoint(x: place.midX, y: place.midY), in: panel))
    }
    /// How much of the slider is drawn in its accent.
    func drawn() throws -> Data {
        content.layoutSubtreeIfNeeded()
        let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: bitmap)
        return try #require(bitmap.tiffRepresentation)
    }
    let frame = panel.frame, before = try drawn()

    try scroll(down: -200, nil)
    #expect(popup.isOpen)
    #expect(panel.frame == frame)

    try scroll(.began)
    try scroll(down: -1, across: -2, .changed)
    for _ in 0..<10 { try scroll(down: -1, across: -8, .changed) }
    springs.advance(1)
    #expect(panel.frame == frame)
    try await awaitCondition { (try? drawn()) != before }
    try scroll(.ended)
    springs.advance(1)
    #expect(popup.isOpen)

    try scroll(.began)
    // A first point sideways doesn't give a push to the slider.
    try scroll(across: -1, .changed)
    for _ in 0..<10 { try scroll(down: -20, across: 1, .changed) }
    springs.advance(1)
    #expect(panel.frame.minY > frame.minY)
    try scroll(.ended)
    #expect(!popup.isOpen)
}

/// In a popup with several sliders, such as Sound's, two fingers move the one under the pointer and no other.
@Test @MainActor func twoFingersMoveTheSoundSliderUnderThePointer() async throws {
    let apps = ["com.apple.Music": "Music", "com.apple.Safari": "Safari"]
    var state = MixerState(settings: apps.mapValues { _ in MixerState.Setting(volume: 0.5) })
    _ = state.handle(.permissionChecked(.allowed))
    _ = state.handle(.processesChanged([.init(object: 1, bundleID: "com.apple.Music", name: "Music", playing: true),
                                        .init(object: 2, bundleID: "com.apple.Safari", name: "Safari", playing: true)], apps: apps))
    let mixer = AudioMixer(sample: state)
    let microphone = try ScriptOutput.read(Data(#"{"text":"70%","values":{"volume":0.7}}"#.utf8))
    var moved: Set<String> = []
    let context = BlockContext(values: ["volume": 0.45], open: { _ in }, providerOutput: { $0 == "microphone" ? microphone : nil }) { action, _ in
        if case let .latest(.set(control)) = action { moved.insert("\(control)") }
    }
    let panel = PopupPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    defer { panel.close() }
    let content = NSHostingView(rootView: SoundDetails(style: WidgetStyle(), fields: [:], context: context,
                                                       appearance: WidgetAppearance(WidgetStyle(), defaults: WidgetStyle()))
        .environment(\.audioMixerSample, mixer))
    panel.contentView = PopupRevealView(content: content, size: panel.frame.size)
    func sliders() -> [NSRect] {
        content.layoutSubtreeIfNeeded()
        func captures(in view: NSView) -> [NSView] { view is TrackpadScrollNSView ? [view] : view.subviews.flatMap(captures) }
        return captures(in: content).map { $0.convert($0.bounds, to: nil) }.sorted { $0.midY > $1.midY }
    }
    try await awaitCondition { sliders().count == 4 }
    for (slider, name) in zip(sliders(), ["volume", "inputVolume", "com.apple.Music", "com.apple.Safari"]) {
        moved = []
        let before = mixer.state.settings
        for (across, phase) in [(0, .began), (-8, .changed), (-8, .changed), (-8, .changed), (0, .ended)] as [(Double, CGScrollPhase)] {
            panel.sendEvent(try trackpadScroll(down: 0, across: across, phase: phase, over: NSPoint(x: slider.midX, y: slider.midY), in: panel))
        }
        try await awaitCondition { !moved.isEmpty || mixer.state.settings != before }
        #expect(moved.union(apps.keys.filter { mixer.state.settings[$0] != before[$0] }) == [name])
    }
}
