import Foundation

/// Phase of a trackpad scroll gesture or its post-release momentum, independent of AppKit.
enum TrackpadScrollPhase: Equatable, Sendable {
    case none
    case mayBegin
    case began
    case changed
    case ended
    case cancelled
}

/// Dominant axis locked for a continuous trackpad gesture.
enum TrackpadScrollAxis: Equatable, Sendable {
    case horizontal
    case vertical
}

/// Which way two fingers move a slider: sideways or up and down, whichever they set off in, so a slide that drifts keeps
/// to its way.
struct TrackpadScrubAxis: Equatable, Sendable {
    /// How far the fingers go before their way is clear.
    private static let slop = 3.0
    private var right = 0.0
    private var up = 0.0
    private var axis: TrackpadScrollAxis?

    /// How far a scroll moves the slider: more to the right or up, less to the left or down.
    mutating func travel(right deltaRight: Double, up deltaUp: Double, phase: TrackpadScrollPhase, momentum: TrackpadScrollPhase) -> Double {
        // A wheel turns one way at a time.
        if phase == .none, momentum == .none { return abs(deltaRight) > abs(deltaUp) ? deltaRight : deltaUp }
        if phase == .began { self = TrackpadScrubAxis() }
        switch axis {
        case .horizontal: return deltaRight
        case .vertical: return deltaUp
        case nil:
            right += deltaRight
            up += deltaUp
            guard max(abs(right), abs(up)) >= Self.slop else { return 0 }
            axis = abs(right) > abs(up) ? .horizontal : .vertical
            return axis == .horizontal ? right : up
        }
    }
}

/// Drives continuous 0…1 scrubbing (volume, boost, brightness, warmth) from trackpad scroll deltas or mouse wheel ticks.
/// Optional sticky `detent` pauses scrolling at a landmark such as 100% boost or hardware 0% brightness, stopping
/// post-release momentum cleanly on the notch until the user pushes past it deliberately.
struct ContinuousScrubMachine: StateMachine, Equatable, Sendable {
    struct Configuration: Equatable, Sendable {
        /// Trackpad scroll points spanning the full 0…1 range.
        var sensitivity: Double = 220
        /// Value delta per discrete mouse-wheel tick.
        var discreteStep: Double = 0.05
        /// Optional landmark in 0…1 that catches the value with physical push-through resistance.
        var detent: Double? = nil
        /// Distance in points to push through `detent` before breaking past it.
        var detentStickDistance: Double = 22
        /// Maximum normalized overdrag reported past 0 or 1 for rubber-band visuals.
        var overdragLimit: Double = 1.0
    }

    enum Mode: Equatable, Sendable {
        case idle
        case scrubbing(value: Double, axis: TrackpadScrollAxis?, heldDetent: Double?, detentPush: Double,
                       overdrag: Double, hitLow: Bool, hitHigh: Bool, coasting: Bool)
    }

    enum Event: Equatable, Sendable {
        /// `deltaX` and `deltaY` are physical finger deltas: positive `deltaY` increases the value.
        case scroll(deltaX: Double, deltaY: Double, precise: Bool, phase: TrackpadScrollPhase,
                    momentum: TrackpadScrollPhase, currentValue: Double)
        case cancel
    }

    enum Effect: Equatable, Sendable {
        /// Value in 0…1 and signed normalized overdrag (-1…1) past an end stop.
        case update(value: Double, overdrag: Double)
        case detentTick
        case endStopThunk(atMax: Bool)
        case ended
    }

    var configuration: Configuration
    private(set) var mode: Mode = .idle

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .cancel:
            guard mode != .idle else { return [] }
            mode = .idle
            return [.ended]

        case let .scroll(deltaX, deltaY, precise, phase, momentum, currentValue):
            // A display or Night Shift can report a level that isn't a number, which clamping keeps and `Int` traps on.
            guard currentValue.isFinite else { return [] }
            let clampedCurrent = min(max(currentValue, 0), 1)
            if !precise {
                return handleDiscrete(deltaY: deltaY, currentValue: clampedCurrent)
            }
            if phase == .cancelled || momentum == .cancelled {
                guard mode != .idle else { return [] }
                mode = .idle
                return [.ended]
            }
            // Release resets overdrag and transitions to coasting so inertia can continue smoothly up to a detent or end stop.
            if phase == .ended {
                if case let .scrubbing(value, axis, heldDetent, _, overdrag, hitLow, hitHigh, _) = mode {
                    mode = .scrubbing(value: value, axis: axis, heldDetent: heldDetent, detentPush: 0,
                                      overdrag: 0, hitLow: hitLow, hitHigh: hitHigh, coasting: true)
                    var effects: [Effect] = []
                    if overdrag != 0 { effects.append(.update(value: value, overdrag: 0)) }
                    effects.append(.ended)
                    return effects
                }
                return []
            }
            if momentum == .ended {
                if mode != .idle {
                    mode = .idle
                    return [.ended]
                }
                return []
            }
            if phase == .mayBegin { return [] }

            var value: Double
            var axis: TrackpadScrollAxis?
            var heldDetent: Double?
            var detentPush: Double
            var overdrag: Double
            var hitLow: Bool
            var hitHigh: Bool
            var coasting: Bool

            switch mode {
            case .idle:
                // Ignore stray momentum after a gesture was already cancelled or finished.
                if momentum != .none { return [] }
                value = clampedCurrent
                axis = nil
                heldDetent = isAtDetent(clampedCurrent) ? configuration.detent : nil
                detentPush = 0
                overdrag = 0
                hitLow = clampedCurrent <= 0
                hitHigh = clampedCurrent >= 1
                coasting = false
            case let .scrubbing(v, a, hd, dp, od, hl, hh, c):
                if phase == .began || (c && momentum == .none) {
                    value = clampedCurrent
                    axis = nil
                    heldDetent = isAtDetent(clampedCurrent) ? configuration.detent : nil
                    detentPush = 0
                    overdrag = 0
                    hitLow = clampedCurrent <= 0
                    hitHigh = clampedCurrent >= 1
                    coasting = false
                } else {
                    (value, axis, heldDetent, detentPush, overdrag, hitLow, hitHigh, coasting) = (v, a, hd, dp, od, hl, hh, c)
                }
            }

            if axis == nil {
                if abs(deltaX) < 0.5 && abs(deltaY) < 0.5 {
                    mode = .scrubbing(value: value, axis: nil, heldDetent: heldDetent, detentPush: detentPush,
                                      overdrag: overdrag, hitLow: hitLow, hitHigh: hitHigh, coasting: coasting)
                    return []
                }
                axis = abs(deltaY) >= abs(deltaX) ? .vertical : .horizontal
            }
            guard axis == .vertical else {
                mode = .scrubbing(value: value, axis: .horizontal, heldDetent: heldDetent, detentPush: detentPush,
                                  overdrag: overdrag, hitLow: hitLow, hitHigh: hitHigh, coasting: coasting)
                return []
            }

            guard deltaY != 0 else { return [] }

            let isMomentum = momentum != .none || coasting
            let sensitivity = max(configuration.sensitivity, 1)
            let deltaValue = deltaY / sensitivity
            var effects: [Effect] = []

            // Sticky detent catches crossings and stops inertia cleanly on the notch.
            if let detent = configuration.detent {
                if let held = heldDetent {
                    if isMomentum {
                        mode = .scrubbing(value: held, axis: .vertical, heldDetent: held, detentPush: detentPush,
                                          overdrag: 0, hitLow: false, hitHigh: false, coasting: coasting)
                        return []
                    }
                    detentPush += deltaY
                    if abs(detentPush) < configuration.detentStickDistance {
                        mode = .scrubbing(value: held, axis: .vertical, heldDetent: held, detentPush: detentPush,
                                          overdrag: 0, hitLow: false, hitHigh: false, coasting: coasting)
                        return []
                    }
                    let overshoot = detentPush - (detentPush > 0 ? configuration.detentStickDistance : -configuration.detentStickDistance)
                    heldDetent = nil
                    detentPush = 0
                    value = min(max(held + overshoot / sensitivity, 0), 1)
                    effects.append(.detentTick)
                } else {
                    let proposed = value + deltaValue
                    let crossedUp = value < detent && proposed >= detent
                    let crossedDown = value > detent && proposed <= detent
                    if crossedUp || crossedDown {
                        value = detent
                        heldDetent = detent
                        detentPush = 0
                        overdrag = 0
                        hitLow = false
                        hitHigh = false
                        effects.append(.detentTick)
                        effects.append(.update(value: value, overdrag: 0))
                        mode = .scrubbing(value: value, axis: .vertical, heldDetent: heldDetent, detentPush: 0,
                                          overdrag: 0, hitLow: false, hitHigh: false, coasting: coasting)
                        return effects
                    }
                    value = proposed
                }
            } else {
                value += deltaValue
            }

            // Clamp to 0…1 and track rubber-band overdrag past either end.
            if value <= 0 {
                if !hitLow {
                    hitLow = true
                    effects.append(.endStopThunk(atMax: false))
                }
                hitHigh = false
                if !isMomentum {
                    overdrag = max(-configuration.overdragLimit, overdrag + deltaValue * 3)
                }
                value = 0
            } else if value >= 1 {
                if !hitHigh {
                    hitHigh = true
                    effects.append(.endStopThunk(atMax: true))
                }
                hitLow = false
                if !isMomentum {
                    overdrag = min(configuration.overdragLimit, overdrag + deltaValue * 3)
                }
                value = 1
            } else {
                hitLow = false
                hitHigh = false
                overdrag = 0
            }

            mode = .scrubbing(value: value, axis: .vertical, heldDetent: heldDetent, detentPush: detentPush,
                              overdrag: overdrag, hitLow: hitLow, hitHigh: hitHigh, coasting: coasting)
            effects.append(.update(value: value, overdrag: overdrag))
            return effects
        }
    }

    private mutating func handleDiscrete(deltaY: Double, currentValue: Double) -> [Effect] {
        guard deltaY != 0 else { return [] }
        let direction: Double = deltaY > 0 ? 1 : -1
        let proposed = currentValue + direction * configuration.discreteStep
        var effects: [Effect] = []

        if let detent = configuration.detent {
            if (currentValue < detent && proposed > detent) || (currentValue > detent && proposed < detent) {
                effects.append(.detentTick)
                effects.append(.update(value: detent, overdrag: 0))
                effects.append(.ended)
                return effects
            }
        }

        let next = min(max(proposed, 0), 1)
        if next == 0 && currentValue > 0 {
            effects.append(.endStopThunk(atMax: false))
        } else if next == 1 && currentValue < 1 {
            effects.append(.endStopThunk(atMax: true))
        } else if next == currentValue && (next == 0 || next == 1) {
            effects.append(.endStopThunk(atMax: next == 1))
        } else if let detent = configuration.detent, abs(next - detent) < 0.001 {
            effects.append(.detentTick)
        }
        effects.append(.update(value: next, overdrag: 0))
        effects.append(.ended)
        return effects
    }

    private func isAtDetent(_ value: Double) -> Bool {
        guard let detent = configuration.detent else { return false }
        return abs(value - detent) < 0.005
    }
}

/// Accumulates trackpad scroll distance into crisp +1 / -1 steps (e.g. switching workspaces), suppressing
/// post-release momentum so one swipe moves predictably instead of flying past multiple targets.
struct SteppedScrollMachine: StateMachine, Equatable, Sendable {
    struct Configuration: Equatable, Sendable {
        var axis: TrackpadScrollAxis = .horizontal
        /// Trackpad scroll points required for each discrete step.
        var stepDistance: Double = 44
        /// Suppresses inertial momentum events after fingers lift.
        var ignoreMomentum: Bool = true
        /// Allows vertical discrete mouse wheel ticks when no horizontal wheel is present.
        var allowDiscreteVerticalFallback: Bool = true
    }

    enum Mode: Equatable, Sendable {
        case idle
        case tracking(accumulated: Double, axis: TrackpadScrollAxis?)
    }

    enum Event: Equatable, Sendable {
        /// `deltaX` positive steps forward (+1) on horizontal axis; `deltaY` positive steps forward on vertical axis.
        case scroll(deltaX: Double, deltaY: Double, precise: Bool, phase: TrackpadScrollPhase,
                    momentum: TrackpadScrollPhase)
        case cancel
    }

    enum Effect: Equatable, Sendable {
        case step(Int)
        case ended
    }

    var configuration: Configuration
    private(set) var mode: Mode = .idle

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .cancel:
            guard mode != .idle else { return [] }
            mode = .idle
            return [.ended]

        case let .scroll(deltaX, deltaY, precise, phase, momentum):
            if !precise {
                let delta: Double
                switch configuration.axis {
                case .horizontal:
                    delta = deltaX != 0 ? deltaX : (configuration.allowDiscreteVerticalFallback ? deltaY : 0)
                case .vertical:
                    delta = deltaY
                }
                guard delta != 0 else { return [] }
                return [.step(delta > 0 ? 1 : -1), .ended]
            }

            if configuration.ignoreMomentum && momentum != .none {
                if momentum == .ended || momentum == .cancelled {
                    guard mode != .idle else { return [] }
                    mode = .idle
                    return [.ended]
                }
                return []
            }

            if phase == .ended || phase == .cancelled {
                guard mode != .idle else { return [] }
                mode = .idle
                return [.ended]
            }
            if phase == .mayBegin { return [] }

            var accumulated: Double
            var lockedAxis: TrackpadScrollAxis?
            switch mode {
            case .idle:
                accumulated = 0
                lockedAxis = nil
            case let .tracking(acc, axis):
                if phase == .began {
                    accumulated = 0
                    lockedAxis = nil
                } else {
                    accumulated = acc
                    lockedAxis = axis
                }
            }

            if lockedAxis == nil {
                if abs(deltaX) < 0.5 && abs(deltaY) < 0.5 {
                    mode = .tracking(accumulated: accumulated, axis: nil)
                    return []
                }
                lockedAxis = abs(deltaX) >= abs(deltaY) ? .horizontal : .vertical
            }

            guard lockedAxis == configuration.axis else {
                mode = .tracking(accumulated: 0, axis: lockedAxis)
                return []
            }

            let primary = configuration.axis == .horizontal ? deltaX : deltaY
            guard primary != 0 else { return [] }

            accumulated += primary
            let threshold = max(configuration.stepDistance, 1)
            var effects: [Effect] = []
            while abs(accumulated) >= threshold {
                let dir = accumulated > 0 ? 1 : -1
                accumulated -= Double(dir) * threshold
                effects.append(.step(dir))
            }
            mode = .tracking(accumulated: accumulated, axis: lockedAxis)
            return effects
        }
    }
}

extension [SteppedScrollMachine.Effect] {
    /// How far one event steps, since a quick one can take several.
    var steps: Int {
        reduce(0) { if case let .step(step) = $1 { $0 + step } else { $0 } }
    }
}
