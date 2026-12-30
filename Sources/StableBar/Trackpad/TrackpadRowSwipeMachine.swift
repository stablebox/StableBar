import Foundation

/// Drives 2-finger horizontal swipe actions on a list row (such as Shelf items: swipe right to pin/unpin, swipe left
/// to remove with Undo). Strict horizontal axis locking keeps vertical list scrolling uninterrupted.
struct TrackpadRowSwipeMachine: StateMachine, Equatable, Sendable {
    enum Direction: Equatable, Sendable {
        case left
        case right
    }

    struct Configuration: Equatable, Sendable {
        /// Horizontal trackpad distance in points required to arm an action.
        var armDistance: Double = 46
        /// Maximum rubber-banded visual offset in points.
        var maxTravel: Double = 78
        /// Required horizontal-to-vertical ratio to lock onto a horizontal row swipe.
        var axisRatio: Double = 1.3
    }

    enum Mode: Equatable, Sendable {
        case idle
        case swiping(rawDelta: Double, axis: TrackpadScrollAxis?, armed: Direction?)
    }

    enum Event: Equatable, Sendable {
        /// `deltaX` is the physical rightward finger delta on the trackpad.
        case scroll(deltaX: Double, deltaY: Double, precise: Bool, phase: TrackpadScrollPhase,
                    momentum: TrackpadScrollPhase)
        case cancel
    }

    enum Effect: Equatable, Sendable {
        case update(offset: Double, armed: Direction?)
        case armedTick(Direction)
        case commit(Direction)
    }

    var configuration: Configuration
    private(set) var mode: Mode = .idle

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    var isHorizontal: Bool {
        if case .swiping(_, .horizontal, _) = mode { true } else { false }
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .cancel:
            guard case .swiping(_, .horizontal, _) = mode else {
                mode = .idle
                return []
            }
            mode = .idle
            return [.update(offset: 0, armed: nil)]

        case let .scroll(deltaX, deltaY, precise, phase, momentum):
            guard precise else { return [] }
            if momentum != .none {
                if momentum == .ended || momentum == .cancelled {
                    return finish(commit: false)
                }
                return []
            }
            if phase == .cancelled {
                return finish(commit: false)
            }
            if phase == .ended {
                return finish(commit: true)
            }
            if phase == .mayBegin { return [] }

            var rawDelta: Double
            var axis: TrackpadScrollAxis?
            var armed: Direction?
            switch mode {
            case .idle:
                rawDelta = 0
                axis = nil
                armed = nil
            case let .swiping(r, a, arm):
                if phase == .began {
                    rawDelta = 0
                    axis = nil
                    armed = nil
                } else {
                    (rawDelta, axis, armed) = (r, a, arm)
                }
            }

            if axis == nil {
                if abs(deltaX) < 0.5 && abs(deltaY) < 0.5 {
                    mode = .swiping(rawDelta: 0, axis: nil, armed: nil)
                    return []
                }
                axis = abs(deltaX) > abs(deltaY) * configuration.axisRatio ? .horizontal : .vertical
            }

            guard axis == .horizontal else {
                mode = .swiping(rawDelta: 0, axis: .vertical, armed: nil)
                return []
            }

            rawDelta += deltaX
            let nextArmed: Direction? = if rawDelta >= configuration.armDistance {
                .right
            } else if rawDelta <= -configuration.armDistance {
                .left
            } else {
                nil
            }

            var effects: [Effect] = []
            if let nextArmed, nextArmed != armed {
                effects.append(.armedTick(nextArmed))
            }
            mode = .swiping(rawDelta: rawDelta, axis: .horizontal, armed: nextArmed)
            effects.append(.update(offset: visualOffset(for: rawDelta), armed: nextArmed))
            return effects
        }
    }

    private mutating func finish(commit: Bool) -> [Effect] {
        guard case let .swiping(_, axis, armed) = mode else { return [] }
        mode = .idle
        guard axis == .horizontal else { return [] }
        var effects: [Effect] = []
        if commit, let armed {
            effects.append(.commit(armed))
        }
        effects.append(.update(offset: 0, armed: nil))
        return effects
    }

    private func visualOffset(for rawDelta: Double) -> Double {
        let sign = rawDelta >= 0 ? 1.0 : -1.0
        let magnitude = abs(rawDelta)
        let linearCap = configuration.armDistance * 0.85
        let excess = max(magnitude - configuration.armDistance, 0)
        let headroom = max(configuration.maxTravel - linearCap, 0)
        let rubber = headroom * (1 - exp(-excess / 60))
        return sign * (min(magnitude, configuration.armDistance) * 0.85 + rubber)
    }
}
