import Foundation

/// Drives a 2-finger pull away from the bar's edge (downward from a top bar, upward from a bottom bar) to stretch
/// the bar's tongue and open a panel once past the arming or commit threshold. Also handles the reverse 2-finger
/// push-back gesture to dismiss an open Shelf.
struct TrackpadPullStateMachine: StateMachine, Equatable, Sendable {
    struct Configuration: Equatable, Sendable {
        /// Scroll points away from the bar edge before the tongue begins visibly growing.
        var deadzone: Double = 6
        /// Distance where the pull feels armed (haptic catch) and releasing opens the target.
        var armDistance: Double = 46
        /// Distance where the pull commits immediately even before fingers lift.
        var commitDistance: Double = 88
    }

    enum Mode: Equatable, Sendable {
        case idle
        case pulling(distance: Double, axis: TrackpadScrollAxis?, armed: Bool)
        case committed
    }

    enum Event: Equatable, Sendable {
        /// `pullDelta` is positive in the direction that pulls out of the bar (down for a top bar, up for a bottom bar).
        /// `crossDelta` is horizontal movement used to reject sideways swipes.
        case scroll(pullDelta: Double, crossDelta: Double, precise: Bool, phase: TrackpadScrollPhase,
                    momentum: TrackpadScrollPhase)
        case cancel
    }

    enum Effect: Equatable, Sendable {
        /// Normalized pull progress in 0…1 driving the bulge depth.
        case updateProgress(Double)
        case armedTick
        case commit
        case retract
    }

    var configuration: Configuration
    private(set) var mode: Mode = .idle

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .cancel:
            switch mode {
            case .idle: return []
            case .committed:
                mode = .idle
                return []
            case .pulling:
                mode = .idle
                return [.retract]
            }

        case let .scroll(pullDelta, crossDelta, precise, phase, momentum):
            // Only continuous trackpad gestures drive the physical pull curtain.
            guard precise else { return [] }

            if phase == .cancelled || momentum == .cancelled {
                let wasPulling = if case .pulling = mode { true } else { false }
                mode = .idle
                return wasPulling ? [.retract] : []
            }

            if momentum != .none {
                if momentum == .ended { mode = .idle }
                return []
            }

            if phase == .ended {
                switch mode {
                case let .pulling(_, _, armed):
                    mode = .idle
                    return armed ? [.commit, .retract] : [.retract]
                case .committed, .idle:
                    mode = .idle
                    return []
                }
            }

            if phase == .mayBegin { return [] }

            if case .committed = mode {
                if phase == .began { mode = .idle } else { return [] }
            }

            var distance: Double
            var axis: TrackpadScrollAxis?
            var armed: Bool

            switch mode {
            case .idle:
                distance = 0
                axis = nil
                armed = false
            case let .pulling(d, a, ar):
                if phase == .began {
                    distance = 0
                    axis = nil
                    armed = false
                } else {
                    (distance, axis, armed) = (d, a, ar)
                }
            case .committed:
                return []
            }

            if axis == nil {
                if abs(pullDelta) < 0.5 && abs(crossDelta) < 0.5 {
                    mode = .pulling(distance: 0, axis: nil, armed: false)
                    return []
                }
                axis = abs(pullDelta) >= abs(crossDelta) ? .vertical : .horizontal
            }

            guard axis == .vertical else {
                mode = .pulling(distance: 0, axis: .horizontal, armed: false)
                return []
            }

            distance = max(0, distance + pullDelta)
            if distance <= configuration.deadzone {
                let wasShowing = if case let .pulling(prev, _, _) = mode { prev > configuration.deadzone } else { false }
                mode = .pulling(distance: distance, axis: .vertical, armed: false)
                return wasShowing ? [.updateProgress(0)] : []
            }

            if distance >= configuration.commitDistance {
                mode = .committed
                var effects: [Effect] = []
                if !armed { effects.append(.armedTick) }
                effects.append(.commit)
                effects.append(.retract)
                return effects
            }

            let span = max(configuration.armDistance - configuration.deadzone, 1)
            let progress = min(max((distance - configuration.deadzone) / span, 0), 1)
            let nowArmed = distance >= configuration.armDistance
            var effects: [Effect] = [.updateProgress(progress)]
            if nowArmed && !armed {
                effects.append(.armedTick)
            }
            mode = .pulling(distance: distance, axis: .vertical, armed: nowArmed)
            return effects
        }
    }
}
