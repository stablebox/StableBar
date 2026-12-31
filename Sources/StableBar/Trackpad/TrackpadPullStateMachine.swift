import Foundation

/// Drives a 2-finger pull away from the bar's edge (downward from a top bar, upward from a bottom bar) to stretch
/// the bar's tongue and open a panel once past the arming or commit threshold. Fed the other way around, it's the push
/// toward the bar that closes what hangs from it.
struct TrackpadPullStateMachine: StateMachine, Equatable, Sendable {
    struct Configuration: Equatable, Sendable {
        /// Scroll points away from the bar edge before the tongue begins visibly growing.
        var deadzone: Double = 14
        /// Distance where the pull feels armed (haptic catch) and releasing opens the target. Long, so a stray scroll
        /// opens and closes nothing.
        var armDistance: Double = 120
        /// Distance where the pull commits immediately even before fingers lift, or nil to commit only once they do.
        var commitDistance: Double?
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
        /// A mouse's wheel turned, which never says that it stopped: `cancel` does, once it's been still for a moment.
        case wheel(pullDelta: Double)
        /// The fingers are known to pull rather than swipe sideways.
        case grabbed
        case cancel
    }

    enum Effect: Equatable, Sendable {
        /// How far the pull has come: 0 before it shows, 1 where it's armed, and on past that.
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

        case .grabbed:
            mode = .pulling(distance: 0, axis: .vertical, armed: false)
            return []

        case let .wheel(pullDelta):
            guard pullDelta != 0 else { return [] }
            var distance = 0.0
            switch mode {
            case .idle: break
            case let .pulling(before, _, _): distance = before
            case .committed: return []
            }
            let before = distance
            distance = max(0, distance + pullDelta)
            if distance >= configuration.armDistance {
                mode = .committed
                return [.armedTick, .commit, .retract]
            }
            mode = .pulling(distance: distance, axis: .vertical, armed: false)
            return max(before, distance) > configuration.deadzone ? [.updateProgress(progress(at: distance))] : []

        case let .scroll(pullDelta, crossDelta, precise, phase, momentum):
            // Only fingers have phases: a mouse's smooth scrolling is as precise as a trackpad's, but has none.
            guard precise, phase != .none || momentum != .none else { return [] }

            // Momentum comes once the fingers have let go, so a pull still on then missed its last event.
            if phase == .cancelled || momentum != .none {
                let wasPulling = if case .pulling = mode { true } else { false }
                mode = .idle
                return wasPulling ? [.retract] : []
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

            if let commitDistance = configuration.commitDistance, distance >= commitDistance {
                mode = .committed
                var effects: [Effect] = []
                if !armed { effects.append(.armedTick) }
                effects.append(.commit)
                effects.append(.retract)
                return effects
            }

            let nowArmed = distance >= configuration.armDistance
            var effects: [Effect] = [.updateProgress(progress(at: distance))]
            if nowArmed && !armed {
                effects.append(.armedTick)
            }
            mode = .pulling(distance: distance, axis: .vertical, armed: nowArmed)
            return effects
        }
    }

    private func progress(at distance: Double) -> Double {
        let span = max(configuration.armDistance - configuration.deadzone, 1)
        return max((distance - configuration.deadzone) / span, 0)
    }
}

extension TrackpadPullStateMachine.Configuration {
    init(sensitivity: Double) {
        self.init()
        armDistance /= sensitivity
    }
}
