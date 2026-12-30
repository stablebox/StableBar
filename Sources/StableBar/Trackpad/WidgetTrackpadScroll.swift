import AppKit
import SwiftUI

/// Drives direct trackpad scrubbing on the Sound widget: 2-finger vertical scroll sets system volume smoothly, and
/// Option + 2-finger vertical scroll sets the frontmost app's volume through `AudioMixer` with a sticky physical detent
/// at 100% before crossing into Boost (up to 300%).
@MainActor
final class SoundTrackpadScrubber {
    private static let baseSystemSensitivity = 200.0
    private static let baseAppSensitivity = 240.0
    private var systemMachine = ContinuousScrubMachine(configuration: .init(sensitivity: baseSystemSensitivity, discreteStep: 0.0625))
    private var appMachine = ContinuousScrubMachine(configuration: .init(sensitivity: baseAppSensitivity, discreteStep: 0.05,
                                                                         detent: MixerSliderScale.unity,
                                                                         detentStickDistance: 26))
    /// Cached during an active gesture so high-rate trackpad events stay ahead of CoreAudio readbacks.
    private var activeSystemVolume: Double?
    private var fallbackSystemVolume: Double?
    private var activeAppTarget: (id: String, name: String)?
    private var activeAppPosition: Double?

    func setSensitivity(_ multiplier: Double) {
        let clamped = min(max(multiplier, TrackpadConfiguration.sensitivityRange.lowerBound),
                          TrackpadConfiguration.sensitivityRange.upperBound)
        systemMachine.configuration.sensitivity = Self.baseSystemSensitivity / clamped
        appMachine.configuration.sensitivity = Self.baseAppSensitivity / clamped
    }

    func accepts(_ event: NSEvent, hasCustomScroll: Bool) -> Bool {
        guard !hasCustomScroll else { return false }
        if !event.hasPreciseScrollingDeltas { return event.scrollingDeltaY != 0 }
        if systemMachine.mode != .idle || appMachine.mode != .idle { return true }
        return abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX)
    }

    /// `defaults` is the popup style the scrub's tooltip starts from. When `widget` is nil (empty-bar scroll),
    /// shows the scrub tooltip in the bar's default popup look under `anchor`.
    func handle(_ event: NSEvent, widget: WidgetConfiguration?, defaults: WidgetStyle?, store: BarStore, anchor: NSView) {
        if event.modifierFlags.contains(.option), AudioMixer.isAvailable {
            handleAppVolume(event, widget: widget, defaults: defaults, store: store, anchor: anchor)
        } else {
            handleSystemVolume(event, widget: widget, defaults: defaults, store: store, anchor: anchor)
        }
    }

    private func handleSystemVolume(_ event: NSEvent, widget: WidgetConfiguration?, defaults: WidgetStyle?, store: BarStore, anchor: NSView) {
        appMachine = ContinuousScrubMachine(configuration: appMachine.configuration)
        activeAppTarget = nil
        activeAppPosition = nil

        let audioWidgetID = widget?.id ?? store.configuration?.widgets.first {
            store.configuration?.providerType(of: $0) == DataSourceType.audio.name
        }?.id
        let script = audioWidgetID.flatMap { store.widgetScripts.scripts[$0] }
        let reported = script?.value("volume") ?? fallbackSystemVolume ?? 0.5
        let current = activeSystemVolume ?? reported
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
                fallbackSystemVolume = value
                do {
                    if script?.field("muted") == "true", value > 0.005 {
                        try AudioMonitor.setMuted(false)
                    }
                    try AudioMonitor.setVolume(value)
                    if let widget, store.widgetScripts.actionErrors[widget.id] != nil {
                        store.widgetScripts.actionErrors[widget.id] = nil
                    }
                } catch {
                    if let widget {
                        store.widgetScripts.actionErrors[widget.id] = error.localizedDescription
                    }
                }
                let percent = Int((value * 100).rounded())
                let reading = TrackpadScrubReading(symbol: Self.volumeSymbol(for: value, muted: percent == 0),
                                                   title: "Volume", readout: "\(percent)%")
                let coasting = event.trackpadMomentumPhase != .none
                if let widget, let defaults {
                    store.popup.showScrub(reading, value: value, overdrag: overdrag, coasting: coasting,
                                          widget: widget, defaults: defaults, store: store, anchor: anchor)
                } else {
                    store.popup.showBarScrub(reading, value: value, overdrag: overdrag, coasting: coasting,
                                             store: store, anchor: anchor)
                }
            case .ended:
                activeSystemVolume = nil
                store.popup.endScrub()
            }
        }
    }

    private func handleAppVolume(_ event: NSEvent, widget: WidgetConfiguration?, defaults: WidgetStyle?, store: BarStore, anchor: NSView) {
        systemMachine = ContinuousScrubMachine(configuration: systemMachine.configuration)
        activeSystemVolume = nil

        let mixer = AudioMixer.shared
        mixer.start()

        let phase = event.trackpadScrollPhase
        if activeAppTarget == nil || phase == .began {
            activeAppTarget = Self.resolveAppTarget(store: store, mixer: mixer)
        }
        guard let target = activeAppTarget else {
            if phase == .began || !event.hasPreciseScrollingDeltas {
                Haptic.thunk()
                FeedbackToast.shared.show("No active app for mixer", symbol: "speaker.slash", tone: .neutral, bar: anchor.window)
            }
            return
        }

        let setting = mixer.state.settings[target.id] ?? MixerState.Setting()
        let reportedPos = setting.muted ? 0 : MixerSliderScale.position(volume: setting.volume, boost: setting.boost)
        let current = activeAppPosition ?? reportedPos
        let effects = appMachine.handle(.scroll(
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
                activeAppPosition = value
                let choice = MixerSliderScale.setting(at: value)
                if setting.muted, value > 0.005 { mixer.setMuted(false, of: target.id) }
                if abs(choice.volume - setting.volume) > 0.0005 { mixer.setVolume(choice.volume, of: target.id) }
                if abs(choice.boost - setting.boost) > 0.0005 { mixer.setBoost(choice.boost, of: target.id) }
                let percent = Int((choice.volume * choice.boost * 100).rounded())
                let boosted = choice.boost > 1.01
                let symbol = boosted ? "bolt.fill" : Self.volumeSymbol(for: choice.volume, muted: percent == 0)
                let reading = TrackpadScrubReading(symbol: symbol, title: target.name, readout: "\(percent)%",
                                                   detent: MixerSliderScale.unity, tint: boosted ? .warning : .accent)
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
                activeAppTarget = nil
                store.popup.endScrub()
            }
        }
    }

    private static func resolveAppTarget(store: BarStore, mixer: AudioMixer) -> (id: String, name: String)? {
        let ownBundleID = Bundle.main.bundleIdentifier
        if let front = store.appWatcher.activeApp,
           let bundleID = front.bundleIdentifier,
           bundleID != ownBundleID {
            let name = front.localizedName ?? bundleID
            return (bundleID, name)
        }
        if let playing = mixer.state.apps.first(where: \.playing) ?? mixer.state.apps.first {
            return (playing.id, playing.name)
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
    private var activeBrightness: Double?
    private var activeWarmth: Double?

    func setSensitivity(_ multiplier: Double) {
        let clamped = min(max(multiplier, TrackpadConfiguration.sensitivityRange.lowerBound),
                          TrackpadConfiguration.sensitivityRange.upperBound)
        brightnessMachine.configuration.sensitivity = Self.baseSensitivity / clamped
        warmthMachine.configuration.sensitivity = Self.baseSensitivity / clamped
    }

    func accepts(_ event: NSEvent, hasCustomScroll: Bool) -> Bool {
        guard !hasCustomScroll else { return false }
        if !event.hasPreciseScrollingDeltas { return event.scrollingDeltaY != 0 }
        if brightnessMachine.mode != .idle || warmthMachine.mode != .idle { return true }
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
    }

    private func handleBrightness(_ event: NSEvent, widget: WidgetConfiguration?, defaults: WidgetStyle?, store: BarStore, anchor: NSView) {
        warmthMachine = ContinuousScrubMachine(configuration: warmthMachine.configuration)
        activeWarmth = nil

        let displays = QuickToggles.shared.displays
        let phase = event.trackpadScrollPhase
        if displays.displays.isEmpty {
            displays.read()
        } else if phase == .began || !event.hasPreciseScrollingDeltas {
            displays.readBuiltIn()
        }

        guard let display = Self.display(for: anchor.window?.screen, in: displays.displays) else { return }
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
                let symbol: String
                let readout: String
                let tint: TrackpadScrubReading.Tint
                if inDim {
                    let dimPercent = Int((dim / BrightnessScale.deepest * 100).rounded())
                    symbol = "moon.fill"
                    readout = "Dim \(dimPercent)%"
                    tint = .dimmed
                } else {
                    let hw = own ?? value
                    symbol = hw < 0.35 ? "sun.min.fill" : "sun.max.fill"
                    readout = "\(Int((hw * 100).rounded()))%"
                    tint = .accent
                }
                let reading = TrackpadScrubReading(symbol: symbol, title: display.name, readout: readout,
                                                   detent: display.ownBrightness ? BrightnessScale.dimmedShare : nil, tint: tint)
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
        if toggles.nightShiftStrength == nil { toggles.prepareForPopup() }
        let current = activeWarmth ?? toggles.nightShiftStrength ?? 0.5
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
                activeWarmth = value
                toggles.setNightShiftStrength(value)
                let percent = Int((value * 100).rounded())
                let reading = TrackpadScrubReading(symbol: "sun.haze.fill", title: "Night Shift",
                                                   readout: "\(percent)%", tint: .warning)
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

    static func display(for screen: NSScreen?, in displays: [DisplayControls.Display]) -> DisplayControls.Display? {
        if let id = (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
           let match = displays.first(where: { $0.id == id }) {
            return match
        }
        return displays.first
    }
}

/// Switches workspaces horizontally with 2-finger trackpad swipes (or mouse wheel) over a Workspaces widget.
@MainActor
final class WorkspaceTrackpadStepper {
    private static let baseStepDistance = 44.0
    private var machine = SteppedScrollMachine(configuration: .init(axis: .horizontal, stepDistance: baseStepDistance,
                                                                    ignoreMomentum: true,
                                                                    allowDiscreteVerticalFallback: true))

    func setSensitivity(_ multiplier: Double) {
        let clamped = min(max(multiplier, TrackpadConfiguration.sensitivityRange.lowerBound),
                          TrackpadConfiguration.sensitivityRange.upperBound)
        machine.configuration.stepDistance = Self.baseStepDistance / clamped
    }

    func accepts(_ event: NSEvent) -> Bool {
        if !event.hasPreciseScrollingDeltas {
            return event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0
        }
        if machine.mode != .idle { return true }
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
        guard !workspaces.isEmpty else { return }

        for effect in effects {
            switch effect {
            case let .step(delta):
                let currentIndex = workspaces.firstIndex(where: \.isFocused)
                    ?? workspaces.firstIndex(where: \.isVisible)
                    ?? 0
                let targetIndex = currentIndex + delta
                if workspaces.indices.contains(targetIndex) {
                    store.select(workspaces[targetIndex])
                    Haptic.detent()
                } else {
                    Haptic.thunk()
                }
            case .ended:
                break
            }
        }
    }
}

/// Attaches direct trackpad scrubbing (Sound volume / Option+App boost, Quick Toggles brightness / Option+Night Shift,
/// Workspaces horizontal switching) and Force Touch (Sound mute/unmute, Popup Peek & Pop) to a widget without
/// invalidating sibling widgets at rest.
struct WidgetTrackpadModifier: ViewModifier {
    let widget: WidgetConfiguration
    let monitor: Int
    let defaults: WidgetStyle
    let popupDefaults: WidgetStyle
    let store: BarStore
    let anchor: NSView
    let active: Bool

    @State private var soundScrubber = SoundTrackpadScrubber()
    @State private var quickTogglesScrubber = QuickTogglesTrackpadScrubber()
    @State private var workspaceStepper = WorkspaceTrackpadStepper()
    @State private var pressureCompression: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isSound: Bool {
        store.configuration?.providerType(of: widget) == DataSourceType.audio.name
    }

    private var isQuickToggles: Bool {
        if case .quickToggles = widget.content { true } else { false }
    }

    private var isWorkspaces: Bool {
        widget.content == .workspaces
    }

    private var hasCustomScroll: Bool {
        widget.actions?.scrollUp != nil || widget.actions?.scrollDown != nil
    }

    private var trackpad: TrackpadConfiguration {
        store.configuration?.trackpad ?? TrackpadConfiguration()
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
                    store.popup.isPointerInsideOpenPopup()
                }
            )
        }
        return nil
    }

    func body(content: Content) -> some View {
        let scale: CGFloat = reduceMotion ? 1 : CGFloat(1 - 0.055 * pressureCompression)
        content
            .scaleEffect(scale)
            .animation(reduceMotion ? nil : .interactiveSpring(response: 0.14, dampingFraction: 0.8), value: pressureCompression)
            .overlay {
                if active, trackpad.enabled, trackpad.widgetScroll {
                    let sensitivity = trackpad.sensitivity
                    if isSound, !hasCustomScroll {
                        TrackpadScrollCapture(
                            accepts: { soundScrubber.accepts($0, hasCustomScroll: hasCustomScroll) },
                            onScroll: {
                                soundScrubber.setSensitivity(sensitivity)
                                soundScrubber.handle($0, widget: widget, defaults: popupDefaults.popupStyle(over: defaults), store: store, anchor: anchor)
                            }
                        )
                    } else if isQuickToggles, !hasCustomScroll {
                        TrackpadScrollCapture(
                            accepts: { quickTogglesScrubber.accepts($0, hasCustomScroll: hasCustomScroll) },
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
        let currentlyMuted = store.widgetScripts.scripts[widget.id]?.field("muted") == "true"
        let nextMuted = !currentlyMuted
        do {
            try AudioMonitor.setMuted(nextMuted)
            if store.widgetScripts.actionErrors[widget.id] != nil {
                store.widgetScripts.actionErrors[widget.id] = nil
            }
            Haptic.thunk()
            FeedbackToast.shared.show(
                nextMuted ? "Muted" : "Unmuted",
                symbol: nextMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                tone: .neutral,
                duration: 1.4,
                bar: anchor.window
            )
        } catch {
            store.widgetScripts.actionErrors[widget.id] = error.localizedDescription
            Haptic.thunk()
        }
    }
}

