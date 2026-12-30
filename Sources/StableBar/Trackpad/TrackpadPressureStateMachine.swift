import Foundation

/// Tracks Force Touch pressure from stage 1 compression through a stage 2 deep click and release, supporting both
/// immediate actions (mute, Quick Look, Edit Bar) and hold-to-peek popups that pop open if the pointer enters them.
struct TrackpadPressureStateMachine: StateMachine, Equatable, Sendable {
    enum Behavior: Equatable, Sendable {
        /// Triggers once on entering stage 2; releasing swallows the normal click.
        case deepClick
        /// Opens a peek preview on entering stage 2; releasing closes unless `pointerInsidePeek` is true.
        case peek
    }

    enum Mode: Equatable, Sendable {
        case idle
        case pressing(behavior: Behavior, progress: Double)
        case deepPressed(behavior: Behavior)
    }

    enum Event: Equatable, Sendable {
        case mouseDown(Behavior)
        /// `stage` is AppKit's `NSEvent.stage` (0, 1, 2); `pressure` is `NSEvent.pressure` (0…1).
        case pressure(stage: Int, pressure: Double)
        /// Pointer dragged far enough to start a drag rather than a Force Click.
        case dragged
        /// Mouse released; `pointerInsidePeek` promotes a peek to a pinned pop instead of closing it.
        case mouseUp(pointerInsidePeek: Bool)
        case cancel
    }

    enum Effect: Equatable, Sendable {
        /// Continuous stage-1 compression progress in 0…1 for tactile visual feedback under the finger.
        case compression(Double)
        case triggerDeepClick
        case beginPeek
        case popPeek
        case endPeek
        /// Suppresses the trailing mouseUp so the underlying normal click does not also fire.
        case swallowClick
    }

    private(set) var mode: Mode = .idle

    var isDeepPressed: Bool {
        if case .deepPressed = mode { true } else { false }
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case let .mouseDown(behavior):
            mode = .pressing(behavior: behavior, progress: 0)
            return []

        case let .pressure(stage, pressure):
            let clamped = min(max(pressure, 0), 1)
            switch mode {
            case .idle:
                return []
            case let .pressing(behavior, previous):
                if stage >= 2 {
                    mode = .deepPressed(behavior: behavior)
                    switch behavior {
                    case .deepClick:
                        return [.compression(1), .triggerDeepClick]
                    case .peek:
                        return [.compression(1), .beginPeek]
                    }
                }
                if stage == 1 {
                    guard abs(clamped - previous) > 0.01 else { return [] }
                    mode = .pressing(behavior: behavior, progress: clamped)
                    return [.compression(clamped)]
                }
                return []
            case .deepPressed:
                return []
            }

        case .dragged:
            switch mode {
            case .idle:
                return []
            case .pressing:
                mode = .idle
                return [.compression(0)]
            case .deepPressed(.deepClick):
                return []
            case .deepPressed(.peek):
                // Dragging while peeking lets the user slide the pointer into the peeked popup to pop it.
                return []
            }

        case let .mouseUp(pointerInsidePeek):
            switch mode {
            case .idle:
                return []
            case .pressing:
                mode = .idle
                return [.compression(0)]
            case .deepPressed(.deepClick):
                mode = .idle
                return [.compression(0), .swallowClick]
            case .deepPressed(.peek):
                mode = .idle
                return [.compression(0), pointerInsidePeek ? .popPeek : .endPeek, .swallowClick]
            }

        case .cancel:
            switch mode {
            case .idle:
                return []
            case .pressing:
                mode = .idle
                return [.compression(0)]
            case .deepPressed(.deepClick):
                mode = .idle
                return [.compression(0)]
            case .deepPressed(.peek):
                mode = .idle
                return [.compression(0), .endPeek]
            }
        }
    }
}
