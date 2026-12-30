import AppKit
import Foundation
import PDFKit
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

    func widget(_ id: String) throws -> WidgetConfiguration { try #require(configuration.widgets.first { $0.id == id }) }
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

    static let volume = TrackpadScrubReading(symbol: "speaker.wave.2.fill", title: "Volume", readout: "40%")
    static let boost = TrackpadScrubReading(symbol: "bolt.fill", title: "Music", readout: "180%", detent: 0.7, tint: .warning)
}

@Test @MainActor func aScrubUpdatesItsTooltipInPlaceAndClosesItOnceTheFingersLetGo() async throws {
    let fixture = try await ScrubBar()
    defer { fixture.close() }
    let popup = fixture.popup, clock = fixture.clock
    try fixture.scrub()
    let panel = try #require(fixture.presented.first)
    #expect(panel.ignoresMouseEvents)
    #expect(!panel.canBecomeKey)
    let frame = panel.frame
    #expect(frame.width > 100)

    // The volume, then the app's boost with ⌥ held: the same window, at the same size.
    for step in 1...20 { try fixture.scrub(value: 0.4 + Double(step) / 100) }
    try fixture.scrub(ScrubBar.boost, value: 0.8)
    #expect(fixture.presented.count == 1)
    panel.contentView!.layoutSubtreeIfNeeded()
    #expect(panel.contentView!.subviews[0].fittingSize == frame.size)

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
    fixture.springs.advance(1)
    let depth = flow.motion.depth.value
    try fixture.scrub()
    try fixture.scrub(ScrubBar.boost, value: 0.8)
    let panel = try #require(fixture.presented.last)
    #expect(fixture.presented.count == 1)
    #expect(flow.holds(panel))
    fixture.springs.advance(1)
    #expect(flow.motion.depth.value > depth)
    #expect(panel.contentView!.alphaValue == 1)
}

/// The track fills in the theme's accent, and in its warning color past 100%.
@Test @MainActor func aScrubIsDrawnInTheThemesColors() async throws {
    let fixture = try await ScrubBar(defaults: ##"{"accent":"#00ff00","states":{"warning":{"accent":"#ff0000"}}}"##)
    defer { fixture.close() }
    try fixture.scrub(value: 0.6)
    let view = try #require(fixture.presented.first?.contentView?.subviews[0])
    /// How many pixels of the tooltip are red and how many green, whatever the screen's color space makes of them.
    func pixels() throws -> (red: Int, green: Int) {
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        var count = (red: 0, green: 0)
        for x in 0..<bitmap.pixelsWide {
            for y in 0..<bitmap.pixelsHigh {
                let color = try #require(bitmap.colorAt(x: x, y: y))
                if color.redComponent > max(color.greenComponent, color.blueComponent) + 0.4 { count.red += 1 }
                if color.greenComponent > max(color.redComponent, color.blueComponent) + 0.4 { count.green += 1 }
            }
        }
        return count
    }
    var drawn = try pixels()
    #expect(drawn.green > 100 && drawn.red == 0)
    try fixture.scrub(ScrubBar.boost, value: 0.8)
    fixture.springs.advance(1)
    await fixture.bar.settle()
    drawn = try pixels()
    #expect(drawn.red > 100 && drawn.green == 0)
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
    #expect(!popup.isPointerInsideOpenPopup())

    popup.beginPeek(try #require(widget.popup), widget: widget, defaults: defaults, store: fixture.store, anchor: anchor)
    frame = try #require(presented).frame
    mouse = NSPoint(x: frame.midX, y: frame.midY)
    #expect(popup.isPointerInsideOpenPopup())
    // The margin the window keeps for its shadow.
    mouse = NSPoint(x: frame.midX, y: frame.maxY - 1)
    #expect(!popup.isPointerInsideOpenPopup())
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
    #expect(armed == [.updateProgress(1.0), .armedTick])
    #expect(machine.handle(.scroll(pullDelta: 0, crossDelta: 0, precise: true, phase: .ended, momentum: .none)) == [.commit, .retract])

    // Deep pull commits immediately and ignores trailing deltas until next began.
    let deep = machine.handle(.scroll(pullDelta: 90, crossDelta: 0, precise: true, phase: .began, momentum: .none))
    #expect(deep == [.armedTick, .commit, .retract])
    #expect(machine.handle(.scroll(pullDelta: 20, crossDelta: 0, precise: true, phase: .changed, momentum: .none)).isEmpty)
}

@Test func pullMachineIgnoresDiscreteWheelAndHorizontalSwipes() {
    var machine = TrackpadPullStateMachine()
    #expect(machine.handle(.scroll(pullDelta: 100, crossDelta: 0, precise: false, phase: .none, momentum: .none)).isEmpty)
    #expect(machine.handle(.scroll(pullDelta: 5, crossDelta: 40, precise: true, phase: .began, momentum: .none)).isEmpty)
    #expect(machine.handle(.scroll(pullDelta: 100, crossDelta: 0, precise: true, phase: .changed, momentum: .none)).isEmpty)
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

/// A trackpad scroll whose fingers move `down` points, or `across` them.
private func trackpadScroll(down: Double, across: Double = 0, phase: CGScrollPhase) throws -> NSEvent {
    let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(-down), wheel2: Int32(across), wheel3: 0))
    event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
    event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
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
    #expect(defaultConfig.trackpad.sensitivity == 1.0)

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
