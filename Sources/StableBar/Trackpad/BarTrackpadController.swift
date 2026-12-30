import AppKit

/// Coordinates trackpad gestures owned by a `BarPanel`:
/// - 2-finger pull away from the bar / notch stretches `DropZoneBulge` and opens Shelf (or Quick Toggles / Palette), and
///   the reverse push closes whichever is open.
/// - 3-finger sideways swipe moves the open popup on to the next widget's.
/// - Optional 2-finger scroll on empty bar space (`trackpad.emptyBarScroll`: brightness, volume or workspaces).
/// - Force Touch (stage 2) compresses and triggers Sound mute, Popup Peek & Pop, or the configured empty-bar action.
@MainActor
final class BarTrackpadController {
    enum PullTarget: Equatable {
        case shelf
        case quickToggles(widgetID: String)
        case commandPalette
    }

    private enum PressureTarget {
        case widget(TrackpadPressureAnchorView)
        case emptyBar(TrackpadConfiguration.EmptyBarForceClickAction, screenX: CGFloat)
    }

    private weak var panel: BarPanel?
    weak var store: BarStore?

    private var pullMachine = TrackpadPullStateMachine()
    private let pushBack: TrackpadPushBack
    private let pullTimeout: GestureTimeout
    private var pressureMachine = TrackpadPressureStateMachine()
    private var activePressure: PressureTarget?
    private var mouseDownPoint: CGPoint?

    private lazy var emptyBarVolumeScrubber = SoundTrackpadScrubber()
    private lazy var emptyBarBrightnessScrubber = QuickTogglesTrackpadScrubber()
    private lazy var emptyBarWorkspaceStepper = WorkspaceTrackpadStepper()
    private lazy var emptyBarAnchor: NSView = {
        let view = PassiveAnchorView(frame: .zero)
        return view
    }()

    init(panel: BarPanel? = nil, clock: any Clock<Duration> = ContinuousClock()) {
        self.panel = panel
        pullTimeout = GestureTimeout(clock: clock)
        pushBack = TrackpadPushBack(clock: clock)
    }

    /// Whether two fingers are pulling the bar out or pushing back in what hangs from it, which keeps the gesture's
    /// events from the widgets under the pointer.
    var isPulling: Bool {
        if case .pulling(_, .vertical, _) = pullMachine.mode { true } else { pushBack.isPushing }
    }

    /// Resolves what pulling down from the bar / notch opens on `bar` for `action`.
    static func resolvePullTarget(action: TrackpadConfiguration.PullAction, canOpenShelf: Bool,
                                  quickTogglesWidgetID: String?, commandPaletteEnabled: Bool) -> PullTarget? {
        switch action {
        case .none:
            return nil
        case .shelf:
            return canOpenShelf ? .shelf : nil
        case .quickToggles:
            return quickTogglesWidgetID.map { .quickToggles(widgetID: $0) }
        case .commandPalette:
            return commandPaletteEnabled ? .commandPalette : nil
        case .auto:
            if canOpenShelf { return .shelf }
            if let id = quickTogglesWidgetID { return .quickToggles(widgetID: id) }
            if commandPaletteEnabled { return .commandPalette }
            return nil
        }
    }

    /// Handles scroll events not claimed by any widget (e.g. over empty bar space or the notch).
    func handleFallbackScroll(_ event: NSEvent) {
        guard let panel, let store,
              store.barEditing.allowsWidgetActions,
              let screen = panel.screen else { return cancelPull() }

        let trackpad = store.configuration?.trackpad ?? TrackpadConfiguration()
        guard trackpad.enabled else { return cancelPull() }

        // Optional scroll action on empty bar space runs before pull-down, and leaves what's open to the push that closes it.
        if trackpad.emptyBarScroll != .none, openCard(store) == nil, panel.widgetID(at: event.locationInWindow) == nil {
            if handleEmptyBarScroll(event, action: trackpad.emptyBarScroll, sensitivity: trackpad.sensitivity,
                                    on: panel, store: store, screen: screen) {
                cancelPull()
                return
            }
        }

        let atBottom = panel.frame.midY < screen.frame.midY
        if let card = openCard(store) {
            retractPull()
            return pushBack.handle(event, push: .init(barAtBottom: atBottom, sensitivity: trackpad.sensitivity,
                                                      carry: card.carry, close: card.close))
        }
        pushBack.cancel()

        guard !store.popup.isOpen,
              let target = currentPullTarget(action: trackpad.barPull, on: panel, store: store, screen: screen) else {
            return cancelPull()
        }

        pullMachine.configuration = .init(sensitivity: trackpad.sensitivity)
        let effects = pullMachine.handle(event.trackpadPull(event.trackpadPullOutDelta(barAtBottom: atBottom)))
        pullTimeout.restart(after: event) { [weak self] in self?.retractPull() }

        let point = panel.convertPoint(toScreen: event.locationInWindow)
        for effect in effects {
            switch effect {
            case let .updateProgress(progress):
                if progress > 0 {
                    DropZone.shared.showTrackpadPullBulge(progress: min(progress, 1), at: point)
                } else {
                    DropZone.shared.flattenTrackpadPullBulge()
                }
            case .armedTick:
                Haptic.detent()
            case .commit:
                Haptic.pop()
                performPull(target, at: point.x, on: panel, store: store, screen: screen)
            case .retract:
                DropZone.shared.flattenTrackpadPullBulge()
            }
        }
    }

    func handleSwipe(_ event: NSEvent) {
        guard let store, store.configuration?.trackpad.enabled == true, store.popup.closesByPush else { return }
        store.popup.swipe(event.trackpadSwipeStep)
    }

    /// What hangs open from the bar, which pushing two fingers back toward the bar closes.
    private func openCard(_ store: BarStore) -> (carry: (Double?) -> Void, close: () -> Void)? {
        if DropZone.shared.isShelfOpen { return (DropZone.shared.pushShelf, DropZone.shared.closeShelf) }
        if store.popup.closesByPush {
            return ({ [weak popup = store.popup] in popup?.push($0) }, { [weak popup = store.popup] in popup?.close() })
        }
        if CommandPalette.shared.isOpen { return ({ _ in }, CommandPalette.shared.close) }
        return nil
    }

    private func handleEmptyBarScroll(_ event: NSEvent, action: TrackpadConfiguration.EmptyBarScrollAction,
                                      sensitivity: Double, on panel: BarPanel, store: BarStore, screen: NSScreen) -> Bool {
        switch action {
        case .none:
            return false
        case .brightness:
            guard emptyBarBrightnessScrubber.accepts(event) else { return false }
            let anchor = positionedAnchor(at: event.locationInWindow.x, in: panel)
            emptyBarBrightnessScrubber.setSensitivity(sensitivity)
            emptyBarBrightnessScrubber.handle(event, widget: nil, defaults: nil, store: store, anchor: anchor)
            return true
        case .volume:
            guard emptyBarVolumeScrubber.accepts(event) else { return false }
            let anchor = positionedAnchor(at: event.locationInWindow.x, in: panel)
            emptyBarVolumeScrubber.setSensitivity(sensitivity)
            emptyBarVolumeScrubber.handle(event, widget: nil, defaults: nil, store: store, anchor: anchor)
            return true
        case .workspaces:
            guard emptyBarWorkspaceStepper.accepts(event) else { return false }
            let display = BarDisplay(screen: screen)
            let wsConfig = store.barEditing.widgets(on: display).first { $0.content == .workspaces }?.workspace
            let workspaces = store.workspaceStore.workspaces(
                on: display.id,
                showEmpty: wsConfig?.showEmpty == true,
                hideApps: (wsConfig?.hideApps ?? []) + DockedApps.shared.bundleIDs,
                hideWorkspaces: wsConfig?.hideWorkspaces ?? [],
                order: wsConfig?.order ?? []
            )
            emptyBarWorkspaceStepper.setSensitivity(sensitivity)
            emptyBarWorkspaceStepper.handle(event, workspaces: workspaces, store: store.workspaceStore)
            return true
        }
    }

    private func positionedAnchor(at x: CGFloat, in panel: BarPanel) -> NSView {
        guard let contentView = panel.contentView else { return emptyBarAnchor }
        if emptyBarAnchor.superview !== contentView {
            contentView.addSubview(emptyBarAnchor)
        }
        emptyBarAnchor.frame = NSRect(x: x - 1, y: 0, width: 2, height: contentView.bounds.height)
        return emptyBarAnchor
    }

    /// Observes mouse-down / drag / pressure / mouse-up on `BarPanel`. Returns `true` when the caller should suppress
    /// the trailing `leftMouseUp` so a Force Touch press doesn't also trigger the underlying SwiftUI button click.
    func handlePointerEvent(_ event: NSEvent) -> Bool {
        guard let panel, let store else { return false }
        let trackpad = store.configuration?.trackpad ?? TrackpadConfiguration()
        guard trackpad.enabled else {
            cancelPressure()
            return false
        }

        switch event.type {
        case .leftMouseDown:
            cancelPressure()
            let location = event.locationInWindow
            let resolved = panel.tilePoint(for: location) ?? location
            mouseDownPoint = location
            if store.barEditing.allowsWidgetActions, trackpad.forceClick,
               let anchor = panel.trackpadCaptures(TrackpadPressureAnchorView.self, at: resolved).first {
                activePressure = .widget(anchor)
                _ = pressureMachine.handle(.mouseDown(anchor.target.behavior))
            } else if store.barEditing.allowsWidgetActions,
                      trackpad.emptyBarForceClick != .none,
                      panel.widgetID(at: location) == nil {
                let screenX = panel.convertPoint(toScreen: location).x
                activePressure = .emptyBar(trackpad.emptyBarForceClick, screenX: screenX)
                _ = pressureMachine.handle(.mouseDown(.deepClick))
            }
            return false

        case .leftMouseDragged:
            guard let start = mouseDownPoint, activePressure != nil else { return false }
            let moved = hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y)
            if moved >= 4 {
                performPressure(pressureMachine.handle(.dragged))
            }
            return false

        case .pressure:
            guard activePressure != nil else { return false }
            performPressure(pressureMachine.handle(.pressure(stage: event.stage, pressure: Double(event.pressure))))
            return false

        case .leftMouseUp:
            mouseDownPoint = nil
            guard activePressure != nil else { return false }
            let insidePeek: Bool = if case let .widget(anchor) = activePressure {
                anchor.target.isPointerInsidePeek()
            } else {
                false
            }
            let effects = pressureMachine.handle(.mouseUp(pointerInsidePeek: insidePeek))
            performPressure(effects)
            activePressure = nil
            return effects.contains(.swallowClick)

        default:
            return false
        }
    }

    func cancel() {
        cancelPressure()
        cancelPull()
    }

    private func cancelPull() {
        pullTimeout.cancel()
        retractPull()
        pushBack.cancel()
    }

    private func retractPull() {
        if pullMachine.handle(.cancel).contains(.retract) { DropZone.shared.flattenTrackpadPullBulge() }
    }

    private func cancelPressure() {
        mouseDownPoint = nil
        guard activePressure != nil else { return }
        performPressure(pressureMachine.handle(.cancel))
        activePressure = nil
    }

    private func performPressure(_ effects: [TrackpadPressureStateMachine.Effect]) {
        guard let activePressure else { return }
        for effect in effects {
            switch effect {
            case let .compression(progress):
                if case let .widget(anchor) = activePressure {
                    anchor.target.onCompression(progress)
                }
            case .triggerDeepClick:
                switch activePressure {
                case let .widget(anchor):
                    anchor.target.onDeepClick()
                case let .emptyBar(action, screenX):
                    performEmptyBarForceClick(action, screenX: screenX)
                }
            case .beginPeek:
                if case let .widget(anchor) = activePressure {
                    anchor.target.onBeginPeek()
                }
            case .popPeek:
                if case let .widget(anchor) = activePressure {
                    anchor.target.onPopPeek()
                }
            case .endPeek:
                if case let .widget(anchor) = activePressure {
                    anchor.target.onEndPeek()
                }
            case .swallowClick:
                break
            }
        }
    }

    private func performEmptyBarForceClick(_ action: TrackpadConfiguration.EmptyBarForceClickAction, screenX: CGFloat) {
        switch action {
        case .editBar:
            if let store, store.barEditing.isAvailable {
                Haptic.pop()
                store.barEditing.toggle()
            }
        case .commandPalette:
            if CommandPalette.shared.isEnabled {
                Haptic.pop()
                CommandPalette.shared.open()
            }
        case .shelf:
            if let panel, DropZone.shared.canPullDownShelf {
                Haptic.pop()
                DropZone.shared.openShelfFromPull(at: screenX, on: panel)
            }
        case .none:
            break
        }
    }

    private func currentPullTarget(action: TrackpadConfiguration.PullAction, on panel: BarPanel, store: BarStore, screen: NSScreen) -> PullTarget? {
        let display = BarDisplay(screen: screen)
        let quickTogglesID = store.barEditing.widgets(on: display).first {
            if case .quickToggles = $0.content { widgetPopup($0, store: store) != nil } else { false }
        }?.id
        return Self.resolvePullTarget(
            action: action,
            canOpenShelf: DropZone.shared.canPullDownShelf,
            quickTogglesWidgetID: quickTogglesID,
            commandPaletteEnabled: CommandPalette.shared.isEnabled
        )
    }

    private func performPull(_ target: PullTarget, at screenX: CGFloat, on panel: BarPanel, store: BarStore, screen: NSScreen) {
        switch target {
        case .shelf:
            DropZone.shared.openShelfFromPull(at: screenX, on: panel)
        case let .quickToggles(widgetID):
            openWidgetPopup(widgetID, on: panel, store: store, screen: screen)
        case .commandPalette:
            CommandPalette.shared.open()
        }
    }

    private func openWidgetPopup(_ id: String, on panel: BarPanel, store: BarStore, screen: NSScreen) {
        func find(_ name: String, in view: NSView) -> NSView? {
            view.identifier?.rawValue == name ? view : view.subviews.lazy.compactMap { find(name, in: $0) }.first
        }
        let display = BarDisplay(screen: screen)
        guard let contentView = panel.contentView,
              let config = store.configuration?.onScreen(ScreenKind(display)),
              let widget = store.barEditing.widgets(on: display).first(where: { $0.id == id }),
              let popup = widgetPopup(widget, store: store) else { return }
        let anchor = find(id, in: contentView)
            ?? find(BarView.moreWidgetsID(widget.position, notched: config.bar.notch(on: display) != nil), in: contentView)
        guard let anchor else { return }
        store.popup.open(popup, widget: widget, defaults: config.popupDefaults.popupStyle(over: config.defaults),
                         store: store, anchor: anchor, onHover: false, userInitiated: true)
    }
}

private final class PassiveAnchorView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
