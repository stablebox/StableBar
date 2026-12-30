import AppKit
import SwiftUI

/// Drives direct trackpad scrubbing on the Sound widget: 2-finger vertical scroll sets system volume smoothly, and Option +
/// 2-finger vertical scroll sets the frontmost app's volume through `AudioMixer` with a sticky physical detent at 100% before
/// crossing into Boost (up to 300%).
@MainActor
final class SoundTrackpadScrubber {
    private static let baseSystemSensitivity = 200.0
    private static let baseAppSensitivity = 240.0
    private var systemMachine = ContinuousScrubMachine(configuration: .init(sensitivity: baseSystemSensitivity, discreteStep: 0.0625))
    private var appMachine = ContinuousScrubMachine(configuration: .init(sensitivity: baseAppSensitivity, discreteStep: 0.05,
                                                                         detent: MixerSliderScale.unity,
                                                                         detentStickDistance: 26))
    private let timeout = GestureTimeout()
    /// Cached during an active gesture so high-rate trackpad events stay ahead of CoreAudio readbacks.
    private var activeSystemVolume: Double?
    private var readsSystemVolume = false
    private var volumeWrites = LatestWrite<Double>()
    private var activeAppTarget: (id: String, icon: NSImage)?
    private var activeAppPosition: Double?

    func setSensitivity(_ multiplier: Double) {
        let clamped = min(max(multiplier, TrackpadConfiguration.sensitivityRange.lowerBound),
                          TrackpadConfiguration.sensitivityRange.upperBound)
        systemMachine.configuration.sensitivity = Self.baseSystemSensitivity / clamped
        appMachine.configuration.sensitivity = Self.baseAppSensitivity / clamped
    }

    func accepts(_ event: NSEvent) -> Bool {
        if !event.hasPreciseScrollingDeltas { return event.scrollingDeltaY != 0 }
        if event.phase != .began, systemMachine.mode != .idle || appMachine.mode != .idle { return true }
        return abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX)
    }

    /// `defaults` is the popup style the scrub's tooltip starts from. When `widget` is nil (empty-bar scroll),
    /// shows the scrub tooltip in the bar's default popup look under `anchor`. `openHover` opens what hovering the widget
    /// shows, when that has the volume, for the scrub to move its slider instead.
    func handle(_ event: NSEvent, widget: WidgetConfiguration?, defaults: WidgetStyle?, store: BarStore, anchor: NSView,
                openHover: (() -> Void)? = nil) {
        if event.phase == .began { activeSystemVolume = nil }
        if event.modifierFlags.contains(.option), AudioMixer.isAvailable {
            handleAppVolume(event, widget: widget, defaults: defaults, store: store, anchor: anchor)
        } else {
            handleSystemVolume(event, widget: widget, defaults: defaults, store: store, anchor: anchor, openHover: openHover)
        }
        timeout.restart(after: event) { [weak self, weak store] in self?.stop(store) }
    }

    private func stop(_ store: BarStore?) {
        let effects = systemMachine.handle(.cancel) + appMachine.handle(.cancel)
        activeSystemVolume = nil
        readsSystemVolume = false
        activeAppTarget = nil
        activeAppPosition = nil
        if !effects.isEmpty { store?.popup.endScrub() }
    }

    private func handleSystemVolume(_ event: NSEvent, widget: WidgetConfiguration?, defaults: WidgetStyle?, store: BarStore, anchor: NSView,
                                    openHover: (() -> Void)?) {
        appMachine = ContinuousScrubMachine(configuration: appMachine.configuration)
        activeAppTarget = nil
        activeAppPosition = nil

        let audioWidgetID = widget?.id ?? store.configuration?.widgets.first {
            store.configuration?.providerType(of: $0) == DataSourceType.audio.name
        }?.id
        let script = audioWidgetID.flatMap { store.widgetScripts.scripts[$0] }
        guard let current = activeSystemVolume ?? script?.value("volume") else {
            // No widget reads the volume, so the scroll starts once it's known.
            guard event.isScrolling else { return readsSystemVolume = false }
            guard !readsSystemVolume else { return }
            readsSystemVolume = true
            Task {
                let volume = try? await BlockingWork.run { try AudioMonitor().read().values?["volume"] }
                // The gesture can end before the volume is known.
                guard readsSystemVolume else { return }
                readsSystemVolume = false
                activeSystemVolume = volume
                guard volume != nil else {
                    FeedbackToast.shared.show("This output has no volume control", symbol: "speaker.slash", tone: .neutral, bar: anchor.window)
                    return
                }
                handleSystemVolume(event, widget: widget, defaults: defaults, store: store, anchor: anchor, openHover: openHover)
            }
            return
        }
        let effects = systemMachine.handle(.scroll(
            deltaX: Double(event.scrollingDeltaX),
            deltaY: event.trackpadPhysicalUpDelta,
            precise: event.hasPreciseScrollingDeltas,
            phase: event.trackpadScrollPhase,
            momentum: event.trackpadMomentumPhase,
            currentValue: current
        ))

        for effect in effects {
            switch effect {
            case .detentTick:
                Haptic.detent()
            case .endStopThunk:
                Haptic.thunk()
            case let .update(value, overdrag):
                activeSystemVolume = value
                write(volumeWrites.handle(.set(value)), for: widget, store: store, bar: anchor.window)
                let coasting = event.trackpadMomentumPhase != .none
                if let openHover {
                    store.popup.scrubControls(to: value, overdrag: overdrag, coasting: coasting, anchor: anchor, open: openHover)
                    continue
                }
                let percent = Int((value * 100).rounded())
                let reading = TrackpadScrubReading(icon: .symbol(Self.volumeSymbol(for: value, muted: percent == 0)), readout: "\(percent)%")
                if let widget, let defaults {
                    store.popup.showScrub(reading, value: value, overdrag: overdrag, coasting: coasting,
                                          widget: widget, defaults: defaults, store: store, anchor: anchor)
                } else {
                    store.popup.showBarScrub(reading, value: value, overdrag: overdrag, coasting: coasting,
                                             store: store, anchor: anchor)
                }
            case .ended:
                store.popup.endScrub()
            }
        }
    }

    private func write(_ effects: [LatestWrite<Double>.Effect], for widget: WidgetConfiguration?, store: BarStore, bar: NSWindow?) {
        for case let .write(volume) in effects {
            Task {
                var failure: String?
                do {
                    try await BlockingWork.run { try AudioMonitor.setVolume(volume) }
                } catch {
                    failure = error.localizedDescription
                }
                if let widget {
                    if store.widgetScripts.actionErrors[widget.id] != failure { store.widgetScripts.actionErrors[widget.id] = failure }
                } else if let failure {
                    FeedbackToast.shared.show("Couldn’t change the volume", detail: failure, symbol: "speaker.slash", tone: .warning, bar: bar)
                }
                write(volumeWrites.handle(.finished), for: widget, store: store, bar: bar)
            }
        }
    }

    private func handleAppVolume(_ event: NSEvent, widget: WidgetConfiguration?, defaults: WidgetStyle?, store: BarStore, anchor: NSView) {
        systemMachine = ContinuousScrubMachine(configuration: systemMachine.configuration)
        activeSystemVolume = nil

        let mixer = AudioMixer.shared
        if activeAppTarget == nil || event.phase == .began {
            guard event.isScrolling else { return }
            mixer.start()
            activeAppTarget = mixer.state.permission == .denied ? nil : Self.resolveAppTarget(store: store, mixer: mixer)
        }
        guard let target = activeAppTarget else {
            FeedbackToast.shared.show(mixer.state.permission == .denied ? "Allow StableBar under System Audio Recording" : "No active app for mixer",
                                      symbol: "speaker.slash", tone: .neutral, bar: anchor.window)
            return
        }

        let setting = mixer.state.settings[target.id] ?? MixerState.Setting()
        let reportedPos = setting.muted ? 0 : MixerSliderScale.position(volume: setting.volume, boost: setting.boost)
        let current = activeAppPosition ?? reportedPos
        let effects = appMachine.handle(.scroll(
            deltaX: Double(event.scrollingDeltaX),
            deltaY: event.trackpadPhysicalUpDelta,
            precise: event.hasPreciseScrollingDeltas,
            phase: event.trackpadScrollPhase,
            momentum: event.trackpadMomentumPhase,
            currentValue: current
        ))

        for effect in effects {
            switch effect {
            case .detentTick:
                Haptic.detent()
            case .endStopThunk:
                Haptic.thunk()
            case let .update(value, overdrag):
                activeAppPosition = value
                let choice = MixerSliderScale.setting(at: value)
                if setting.muted, value > 0.005 { mixer.setMuted(false, of: target.id) }
                if abs(choice.volume - setting.volume) > 0.0005 { mixer.setVolume(choice.volume, of: target.id) }
                if abs(choice.boost - setting.boost) > 0.0005 { mixer.setBoost(choice.boost, of: target.id) }
                let percent = Int((choice.volume * choice.boost * 100).rounded())
                let reading = TrackpadScrubReading(icon: .app(target.icon), readout: "\(percent)%", widestReadout: "300%", detent: MixerSliderScale.unity)
                let coasting = event.trackpadMomentumPhase != .none
                if let widget, let defaults {
                    store.popup.showScrub(reading, value: value, overdrag: overdrag, coasting: coasting,
                                          widget: widget, defaults: defaults, store: store, anchor: anchor)
                } else {
                    store.popup.showBarScrub(reading, value: value, overdrag: overdrag, coasting: coasting,
                                             store: store, anchor: anchor)
                }
            case .ended:
                activeAppPosition = nil
                store.popup.endScrub()
            }
        }
    }

    private static func resolveAppTarget(store: BarStore, mixer: AudioMixer) -> (id: String, icon: NSImage)? {
        let ownBundleID = Bundle.main.bundleIdentifier
        if let front = store.appWatcher.activeApp,
           let bundleID = front.bundleIdentifier,
           bundleID != ownBundleID {
            return (bundleID, SoundDetails.appIcon(bundleID))
        }
        if let playing = mixer.state.apps.first(where: \.playing) ?? mixer.state.apps.first {
            return (playing.id, SoundDetails.appIcon(playing.id))
        }
        return nil
    }

    static func volumeSymbol(for volume: Double, muted: Bool) -> String {
        if muted || volume <= 0.005 { return "speaker.slash.fill" }
        if volume < 0.34 { return "speaker.wave.1.fill" }
        if volume < 0.67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }
}

/// Drives direct trackpad scrubbing on the Quick Toggles widget: 2-finger vertical scroll adjusts the brightness of the
/// display under the pointer (built-in, DDC/CI external, and software dimming with a sticky detent at hardware 0%), and
/// Option + 2-finger vertical scroll adjusts Night Shift warmth.
@MainActor
final class QuickTogglesTrackpadScrubber {
    private static let baseSensitivity = 220.0
    private var brightnessMachine = ContinuousScrubMachine(configuration: .init(sensitivity: baseSensitivity, discreteStep: 0.05,
                                                                                detent: BrightnessScale.dimmedShare,
                                                                                detentStickDistance: 26))
    private var warmthMachine = ContinuousScrubMachine(configuration: .init(sensitivity: baseSensitivity, discreteStep: 0.05))
    private let timeout = GestureTimeout()
    private var activeBrightness: Double?
    private var activeWarmth: Double?

    func setSensitivity(_ multiplier: Double) {
        let clamped = min(max(multiplier, TrackpadConfiguration.sensitivityRange.lowerBound),
                          TrackpadConfiguration.sensitivityRange.upperBound)
        brightnessMachine.configuration.sensitivity = Self.baseSensitivity / clamped
        warmthMachine.configuration.sensitivity = Self.baseSensitivity / clamped
    }

    func accepts(_ event: NSEvent) -> Bool {
        if !event.hasPreciseScrollingDeltas { return event.scrollingDeltaY != 0 }
        if event.phase != .began, brightnessMachine.mode != .idle || warmthMachine.mode != .idle { return true }
        return abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX)
    }

    /// `defaults` is the popup style the scrub's tooltip starts from. When `widget` is nil (empty-bar scroll),
    /// shows the scrub tooltip in the bar's default popup look under `anchor`.
    func handle(_ event: NSEvent, widget: WidgetConfiguration?, defaults: WidgetStyle?, store: BarStore, anchor: NSView) {
        if event.modifierFlags.contains(.option), PrivateAPI.blueLightClient != nil {
            handleNightShift(event, widget: widget, defaults: defaults, store: store, anchor: anchor)
        } else {
            handleBrightness(event, widget: widget, defaults: defaults, store: store, anchor: anchor)
        }
        timeout.restart(after: event) { [weak self, weak store] in self?.stop(store) }
    }

    private func stop(_ store: BarStore?) {
        let effects = brightnessMachine.handle(.cancel) + warmthMachine.handle(.cancel)
        activeBrightness = nil
        activeWarmth = nil
        if !effects.isEmpty { store?.popup.endScrub() }
    }

    private func handleBrightness(_ event: NSEvent, widget: WidgetConfiguration?, defaults: WidgetStyle?, store: BarStore, anchor: NSView) {
        warmthMachine = ContinuousScrubMachine(configuration: warmthMachine.configuration)
        activeWarmth = nil

        let displays = QuickToggles.shared.displays
        let phase = event.trackpadScrollPhase
        let id = (anchor.window!.screen!.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value
        if !displays.displays.contains(where: { $0.id == id }) {
            displays.read()
        } else if phase == .began || !event.hasPreciseScrollingDeltas {
            displays.readBuiltIn()
        }

        guard let display = displays.displays.first(where: { $0.id == id }) else { return }
        brightnessMachine.configuration.detent = display.ownBrightness ? BrightnessScale.dimmedShare : nil

        let current = activeBrightness ?? display.level
        let effects = brightnessMachine.handle(.scroll(
            deltaX: Double(event.scrollingDeltaX),
            deltaY: event.trackpadPhysicalUpDelta,
            precise: event.hasPreciseScrollingDeltas,
            phase: phase,
            momentum: event.trackpadMomentumPhase,
            currentValue: current
        ))

        for effect in effects {
            switch effect {
            case .detentTick:
                Haptic.detent()
            case .endStopThunk:
                Haptic.thunk()
            case let .update(value, overdrag):
                activeBrightness = value
                displays.setLevel(value, of: display.id)
                let (own, dim) = BrightnessScale.split(value, ownBrightness: display.ownBrightness)
                let inDim = dim > 0.005
                let shown = inDim ? dim / BrightnessScale.deepest : own ?? value
                let reading = TrackpadScrubReading(icon: .symbol(inDim ? "moon.fill" : shown < 0.35 ? "sun.min.fill" : "sun.max.fill"),
                                                   readout: "\(Int((shown * 100).rounded()))%",
                                                   detent: display.ownBrightness ? BrightnessScale.dimmedShare : nil)
                let coasting = event.trackpadMomentumPhase != .none
                if let widget, let defaults {
                    store.popup.showScrub(reading, value: value, overdrag: overdrag, coasting: coasting,
                                          widget: widget, defaults: defaults, store: store, anchor: anchor)
                } else {
                    store.popup.showBarScrub(reading, value: value, overdrag: overdrag, coasting: coasting,
                                             store: store, anchor: anchor)
                }
            case .ended:
                activeBrightness = nil
                store.popup.endScrub()
            }
        }
    }

    private func handleNightShift(_ event: NSEvent, widget: WidgetConfiguration?, defaults: WidgetStyle?, store: BarStore, anchor: NSView) {
        brightnessMachine = ContinuousScrubMachine(configuration: brightnessMachine.configuration)
        activeBrightness = nil

        let toggles = QuickToggles.shared
        let current = activeWarmth ?? PrivateAPI.nightShiftStrength() ?? 0.5
        let effects = warmthMachine.handle(.scroll(
            deltaX: Double(event.scrollingDeltaX),
            deltaY: event.trackpadPhysicalUpDelta,
            precise: event.hasPreciseScrollingDeltas,
            phase: event.trackpadScrollPhase,
            momentum: event.trackpadMomentumPhase,
            currentValue: current
        ))

        for effect in effects {
            switch effect {
            case .detentTick:
                Haptic.detent()
            case .endStopThunk:
                Haptic.thunk()
            case let .update(value, overdrag):
                toggles.setNightShiftStrength(value)
                if toggles.nightShiftStrength != value, let error = toggles.error {
                    FeedbackToast.shared.show(error, symbol: "thermometer.sun.fill", tone: .warning, bar: anchor.window)
                    continue
                }
                activeWarmth = value
                let percent = Int((value * 100).rounded())
                let reading = TrackpadScrubReading(icon: .symbol("thermometer.sun.fill"), readout: "\(percent)%")
                let coasting = event.trackpadMomentumPhase != .none
                if let widget, let defaults {
                    store.popup.showScrub(reading, value: value, overdrag: overdrag, coasting: coasting,
                                          widget: widget, defaults: defaults, store: store, anchor: anchor)
                } else {
                    store.popup.showBarScrub(reading, value: value, overdrag: overdrag, coasting: coasting,
                                             store: store, anchor: anchor)
                }
            case .ended:
                activeWarmth = nil
                store.popup.endScrub()
            }
        }
    }
}

/// Switches workspaces horizontally with 2-finger trackpad swipes (or mouse wheel) over a Workspaces widget.
@MainActor
final class WorkspaceTrackpadStepper {
    private static let baseStepDistance = 44.0
    private var machine = SteppedScrollMachine(configuration: .init(axis: .horizontal, stepDistance: baseStepDistance,
                                                                    ignoreMomentum: true,
                                                                    allowDiscreteVerticalFallback: true))
    private let timeout = GestureTimeout()
    /// The workspace the gesture last stepped to, which its window manager can take a moment to report.
    private var chosen: Workspace.ID?

    func setSensitivity(_ multiplier: Double) {
        let clamped = min(max(multiplier, TrackpadConfiguration.sensitivityRange.lowerBound),
                          TrackpadConfiguration.sensitivityRange.upperBound)
        machine.configuration.stepDistance = Self.baseStepDistance / clamped
    }

    func accepts(_ event: NSEvent) -> Bool {
        if !event.hasPreciseScrollingDeltas {
            return event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0
        }
        if event.phase != .began, machine.mode != .idle { return true }
        return abs(event.scrollingDeltaX) >= abs(event.scrollingDeltaY)
    }

    func handle(_ event: NSEvent, workspaces: [Workspace], store: WorkspaceStore) {
        let effects = machine.handle(.scroll(
            deltaX: event.trackpadWorkspaceHorizontalDelta,
            deltaY: event.trackpadPhysicalUpDelta,
            precise: event.hasPreciseScrollingDeltas,
            phase: event.trackpadScrollPhase,
            momentum: event.trackpadMomentumPhase
        ))
        if event.phase == .began { chosen = nil }
        timeout.restart(after: event) { [weak self] in
            _ = self?.machine.handle(.cancel)
            self?.chosen = nil
        }
        let steps = effects.steps
        guard steps != 0, !workspaces.isEmpty else { return }

        let current = workspaces.firstIndex { $0.id == chosen }
            ?? workspaces.firstIndex(where: \.isFocused)
            ?? workspaces.firstIndex(where: \.isVisible)
            ?? 0
        let target = min(max(current + steps, 0), workspaces.count - 1)
        guard target != current else { return Haptic.thunk() }
        chosen = workspaces[target].id
        store.select(workspaces[target])
        Haptic.detent()
    }
}

/// Nudges an active timer on the Later widget with 2-finger vertical scroll (adaptive steps; Shift for 1-minute steps,
/// Option for 1-hour steps), updating the native scrub tooltip in place.
@MainActor
final class LaterTrackpadScrubber {
    private static let baseStepDistance = 32.0
    private var machine = SteppedScrollMachine(configuration: .init(axis: .vertical,
                                                                    stepDistance: baseStepDistance,
                                                                    ignoreMomentum: true,
                                                                    allowDiscreteVerticalFallback: false))
    private let timeout = GestureTimeout()
    /// The timer the gesture began on, which the bar stops showing once it ends after another one.
    private var timerID: LaterItem.ID?
    private var timer: LaterItem? {
        let later = Later.shared
        guard let item = timerID == nil ? later.shown : later.items.first(where: { $0.id == timerID }),
              item.kind == .timer, !item.rang, item.due != nil else { return nil }
        return item
    }

    func setSensitivity(_ multiplier: Double) {
        let clamped = min(max(multiplier, TrackpadConfiguration.sensitivityRange.lowerBound),
                          TrackpadConfiguration.sensitivityRange.upperBound)
        machine.configuration.stepDistance = Self.baseStepDistance / clamped
    }

    func accepts(_ event: NSEvent) -> Bool {
        guard timer != nil else { return false }
        if !event.hasPreciseScrollingDeltas { return event.scrollingDeltaY != 0 }
        if event.phase != .began, machine.mode != .idle { return true }
        return abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX)
    }

    func handle(_ event: NSEvent, widget: WidgetConfiguration, defaults: WidgetStyle, store: BarStore, anchor: NSView) {
        if event.phase == .began { timerID = nil }
        guard let timer else { return }
        let effects = machine.handle(.scroll(
            deltaX: Double(event.scrollingDeltaX),
            deltaY: event.trackpadPhysicalUpDelta,
            precise: event.hasPreciseScrollingDeltas,
            phase: event.trackpadScrollPhase,
            momentum: event.trackpadMomentumPhase
        ))
        let size: LaterTimeStep.Size = if event.modifierFlags.contains(.option) {
            .option
        } else if event.modifierFlags.contains(.shift) {
            .shift
        } else {
            .normal
        }

        timeout.restart(after: event) { [weak self, weak store] in
            self?.timerID = nil
            if self?.machine.handle(.cancel).isEmpty == false { store?.popup.endScrub() }
        }

        let reference = timer.pausedAt ?? .now
        if effects.steps != 0, let current = timer.when(at: reference),
           let result = LaterTimeStep.nudge(current, by: effects.steps, size: size, now: reference) {
            if result.hitsEnd { Haptic.thunk() } else { Haptic.detent() }
            timerID = timer.id
            Later.shared.choose(timer.id, result.when)
            let seconds: TimeInterval = switch result.when {
            case let .after(s): s
            case let .at(date): max(date.timeIntervalSince(reference), 0)
            }
            let span = max(timer.due!.timeIntervalSince(timer.started), 3600)
            let progress = min(max(seconds / max(span, seconds), 0), 1)
            let reading = TrackpadScrubReading(icon: .symbol("timer"), readout: LaterTime.left(seconds), widestReadout: "23h 59m")
            store.popup.showScrub(reading, value: progress, overdrag: 0, coasting: false,
                                  widget: widget, defaults: defaults, store: store, anchor: anchor)
        }
        if effects.contains(.ended) { store.popup.endScrub() }
    }
}

/// Drives direct 2-finger trackpad gestures on a Dock Station tile:
/// - Pull away from the bar slides the docked app's window out; push toward the bar tucks it back in.
/// - Horizontal swipe across a multi-app station switches between docked apps.
@MainActor
final class DockStationTrackpadController {
    private static let baseArmDistance = 20.0
    private static let basePullDistance = 34.0
    private static let baseSwitchDistance = 44.0
    private var pullMachine = TrackpadPullStateMachine()
    private var pushMachine = TrackpadPullStateMachine()
    private var switchMachine = SteppedScrollMachine(configuration: .init(axis: .horizontal,
                                                                          stepDistance: baseSwitchDistance,
                                                                          ignoreMomentum: true,
                                                                          allowDiscreteVerticalFallback: false))
    private var activeAxis: TrackpadScrollAxis?
    private let timeout = GestureTimeout()
    /// The app the gesture last switched to, which comes out before the one it replaces goes back.
    private var switchedTo: String?

    func accepts(_ event: NSEvent, hasSiblings: Bool) -> Bool {
        let dx = abs(event.scrollingDeltaX)
        let dy = abs(event.scrollingDeltaY)
        if !event.isFromFingers { return hasSiblings && dx > dy }
        if event.phase != .began, activeAxis != nil || pullMachine.mode != .idle || pushMachine.mode != .idle || switchMachine.mode != .idle {
            return true
        }
        return dy >= dx || (hasSiblings && dx > dy * 1.2)
    }

    func handle(
        _ event: NSEvent,
        stationID: String,
        apps: [DockedAppSettings],
        currentEntry: String,
        anchor: NSView,
        sensitivity: Double
    ) {
        let clamped = min(max(sensitivity, TrackpadConfiguration.sensitivityRange.lowerBound),
                          TrackpadConfiguration.sensitivityRange.upperBound)
        switchMachine.configuration.stepDistance = Self.baseSwitchDistance / clamped
        pullMachine.configuration = .init(deadzone: 4, armDistance: Self.baseArmDistance / clamped, commitDistance: Self.basePullDistance / clamped)
        pushMachine.configuration = pullMachine.configuration

        let phase = event.trackpadScrollPhase
        let momentum = event.trackpadMomentumPhase
        if phase == .began {
            activeAxis = nil
            switchedTo = nil
            _ = pullMachine.handle(.cancel)
            _ = pushMachine.handle(.cancel)
            _ = switchMachine.handle(.cancel)
        }
        timeout.restart(after: event) { [weak self] in
            self?.switchedTo = nil
            _ = self?.switchMachine.handle(.cancel)
        }

        if activeAxis == nil {
            let dx = abs(event.scrollingDeltaX)
            let dy = abs(event.scrollingDeltaY)
            if !event.hasPreciseScrollingDeltas {
                activeAxis = dx > dy ? .horizontal : .vertical
            } else if dx > dy * 1.2, dx >= 0.5, apps.count >= 2 {
                activeAxis = .horizontal
            } else if dy >= dx, dy >= 0.5 {
                activeAxis = .vertical
            }
        }

        let docked = DockedApps.shared
        switch activeAxis {
        case .vertical:
            let atBottom = anchor.window.flatMap { w in w.screen.map { w.frame.midY < $0.frame.midY } } ?? false
            let pullOut = event.trackpadPullOutDelta(barAtBottom: atBottom)
            if docked.isRevealed(currentEntry) {
                let effects = pushMachine.handle(.scroll(
                    pullDelta: -pullOut,
                    crossDelta: Double(event.scrollingDeltaX),
                    precise: event.hasPreciseScrollingDeltas,
                    phase: phase,
                    momentum: momentum
                ))
                for effect in effects {
                    if case .commit = effect {
                        Haptic.detent()
                        docked.tuck(currentEntry)
                    }
                }
            } else {
                let effects = pullMachine.handle(.scroll(
                    pullDelta: pullOut,
                    crossDelta: Double(event.scrollingDeltaX),
                    precise: event.hasPreciseScrollingDeltas,
                    phase: phase,
                    momentum: momentum
                ))
                for effect in effects {
                    if case .commit = effect {
                        Haptic.pop()
                        docked.reveal(currentEntry, anchor: anchor)
                    }
                }
            }

        case .horizontal where apps.count >= 2:
            let effects = switchMachine.handle(.scroll(
                deltaX: event.trackpadWorkspaceHorizontalDelta,
                deltaY: event.trackpadPhysicalUpDelta,
                precise: event.hasPreciseScrollingDeltas,
                phase: phase,
                momentum: momentum
            ))
            for effect in effects {
                if case let .step(delta) = effect {
                    let entries = apps.map { DockedApps.entryID(station: stationID, app: $0.app) }
                    // With `autoTuck` off, several can be out.
                    let currentIndex = entries.firstIndex { $0 == switchedTo }
                        ?? (docked.isRevealed(currentEntry) ? nil : entries.firstIndex(where: docked.isRevealed))
                        ?? entries.firstIndex(of: currentEntry)!
                    let targetIndex = currentIndex + (delta > 0 ? 1 : -1)
                    if entries.indices.contains(targetIndex) {
                        switchedTo = entries[targetIndex]
                        docked.reveal(entries[targetIndex])
                        Haptic.detent()
                    } else {
                        Haptic.thunk()
                    }
                    _ = switchMachine.handle(.cancel)
                    break
                }
            }

        default:
            break
        }

        if phase == .ended || phase == .cancelled || momentum == .ended || momentum == .cancelled || !event.isFromFingers {
            activeAxis = nil
        }
    }
}

/// Attaches direct trackpad scrubbing (Sound volume / Option+App boost, Quick Toggles
/// brightness / Option+Night Shift, Workspaces horizontal switching, Later active timer scrub) and Force Touch
/// (Sound mute/unmute, Popup Peek & Pop) to a widget without invalidating sibling widgets at rest.
struct WidgetTrackpadModifier: ViewModifier {
    let widget: WidgetConfiguration
    let monitor: Int
    let defaults: WidgetStyle
    let popupDefaults: WidgetStyle
    let store: BarStore
    let anchor: NSView
    let active: Bool
    let showHoverControls: () -> Void

    @State private var soundScrubber = SoundTrackpadScrubber()
    @State private var quickTogglesScrubber = QuickTogglesTrackpadScrubber()
    @State private var workspaceStepper = WorkspaceTrackpadStepper()
    @State private var laterScrubber = LaterTrackpadScrubber()
    @State private var pressureCompression: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isSound: Bool {
        widget.layout == nil && store.configuration?.providerType(of: widget) == DataSourceType.audio.name
    }

    private var isQuickToggles: Bool {
        if case .quickToggles = widget.content { true } else { false }
    }

    private var isWorkspaces: Bool {
        widget.content == .workspaces
    }

    private var isLater: Bool {
        widget.content == .later
    }

    private var hasCustomScroll: Bool {
        widget.actions?.scrollUp != nil || widget.actions?.scrollDown != nil
    }

    private var trackpad: TrackpadConfiguration {
        store.configuration?.trackpad ?? TrackpadConfiguration()
    }

    /// Opens at once what hovering Sound shows after a delay; nil when that has no volume to move, as with an output that
    /// has none or a `hoverLayout` that leaves it out.
    private var openHover: (() -> Void)? {
        guard store.widgetScripts.scripts[widget.id]?.value("volume") != nil else { return nil }
        if let popup = widgetPopup(widget, store: store), popup.openOnHover {
            return { store.popup.open(popup, widget: widget, defaults: popupDefaults.popupStyle(over: defaults), store: store, anchor: anchor, onHover: true) }
        }
        guard store.configuration?.bar.inlineHoverControls != true,
              widget.hoverLayout?.dataNeeds(liveLeaves: true).values.contains("volume") ?? true else { return nil }
        return showHoverControls
    }

    private var pressureTarget: TrackpadPressureTarget? {
        guard active, trackpad.enabled, trackpad.forceClick else { return nil }
        if isSound {
            return TrackpadPressureTarget(
                behavior: .deepClick,
                onCompression: { progress in
                    if abs(pressureCompression - progress) > 0.005 { pressureCompression = progress }
                },
                onDeepClick: {
                    toggleSystemMute()
                }
            )
        }
        if let popup = widgetPopup(widget, store: store) {
            let popupStyle = popupDefaults.popupStyle(over: defaults)
            return TrackpadPressureTarget(
                behavior: .peek,
                onCompression: { progress in
                    if abs(pressureCompression - progress) > 0.005 { pressureCompression = progress }
                },
                onBeginPeek: {
                    guard store.barEditing.allowsWidgetActions else { return }
                    Haptic.pop()
                    store.popup.beginPeek(popup, widget: widget, defaults: popupStyle, store: store, anchor: anchor)
                },
                onPopPeek: {
                    Haptic.detent()
                    store.popup.popPeek()
                },
                onEndPeek: {
                    store.popup.endPeek(anchor: anchor)
                },
                isPointerInsidePeek: {
                    store.popup.isPointerInsidePopup(under: anchor)
                }
            )
        }
        return nil
    }

    func body(content: Content) -> some View {
        let scale: CGFloat = reduceMotion ? 1 : CGFloat(1 - 0.055 * pressureCompression)
        content
            .scaleEffect(scale)
            .opacity(reduceMotion ? 1 - 0.3 * pressureCompression : 1)
            .animation(reduceMotion ? nil : .interactiveSpring(response: 0.14, dampingFraction: 0.8), value: pressureCompression)
            .overlay {
                if active, trackpad.enabled, trackpad.widgetScroll {
                    let sensitivity = trackpad.sensitivity
                    if isSound, !hasCustomScroll {
                        TrackpadScrollCapture(
                            accepts: { soundScrubber.accepts($0) },
                            onScroll: {
                                soundScrubber.setSensitivity(sensitivity)
                                soundScrubber.handle($0, widget: widget, defaults: popupDefaults.popupStyle(over: defaults), store: store, anchor: anchor,
                                                     openHover: openHover)
                            }
                        )
                    } else if isQuickToggles, !hasCustomScroll {
                        TrackpadScrollCapture(
                            accepts: { quickTogglesScrubber.accepts($0) },
                            onScroll: {
                                quickTogglesScrubber.setSensitivity(sensitivity)
                                quickTogglesScrubber.handle($0, widget: widget, defaults: popupDefaults.popupStyle(over: defaults), store: store, anchor: anchor)
                            }
                        )
                    } else if isWorkspaces, !hasCustomScroll {
                        TrackpadScrollCapture(
                            accepts: { workspaceStepper.accepts($0) },
                            onScroll: { event in
                                workspaceStepper.setSensitivity(sensitivity)
                                let workspaces = store.workspaceStore.workspaces(
                                    on: monitor,
                                    showEmpty: widget.workspace?.showEmpty == true,
                                    hideApps: (widget.workspace?.hideApps ?? []) + DockedApps.shared.bundleIDs,
                                    hideWorkspaces: widget.workspace?.hideWorkspaces ?? [],
                                    order: widget.workspace?.order ?? []
                                )
                                workspaceStepper.handle(event, workspaces: workspaces, store: store.workspaceStore)
                            }
                        )
                    } else if isLater, !hasCustomScroll {
                        TrackpadScrollCapture(
                            accepts: { laterScrubber.accepts($0) },
                            onScroll: {
                                laterScrubber.setSensitivity(sensitivity)
                                laterScrubber.handle($0, widget: widget, defaults: popupDefaults.popupStyle(over: defaults), store: store, anchor: anchor)
                            }
                        )
                    }
                }
            }
            .background {
                if let target = pressureTarget {
                    TrackpadPressureAnchor(target: target)
                }
            }
    }

    private func toggleSystemMute() {
        let mutes = store.widgetScripts.scripts[widget.id]?.field("muted") != "true"
        Haptic.thunk()
        Task {
            do {
                try await BlockingWork.run { try AudioMonitor.setMuted(mutes) }
                if store.widgetScripts.actionErrors[widget.id] != nil {
                    store.widgetScripts.actionErrors[widget.id] = nil
                }
                FeedbackToast.shared.show(
                    mutes ? "Muted" : "Unmuted",
                    symbol: mutes ? "speaker.slash.fill" : "speaker.wave.2.fill",
                    tone: .neutral,
                    duration: 1.4,
                    bar: anchor.window
                )
            } catch {
                store.widgetScripts.actionErrors[widget.id] = error.localizedDescription
            }
        }
    }
}

