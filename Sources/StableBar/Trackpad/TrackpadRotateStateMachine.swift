import Foundation

/// Tracks a 2-finger trackpad rotation gesture on a Shelf image or PDF, magnetically snapping the live preview to
/// 90° increments with haptic ticks and committing the net clockwise quarter-turns (1, 2 or 3) on release.
struct TrackpadRotateStateMachine: StateMachine, Equatable, Sendable {
    enum Mode: Equatable, Sendable {
        case idle
        case rotating(rawDegrees: Double, snappedQuarter: Int)
    }

    enum Event: Equatable, Sendable {
        /// `clockwiseDelta` is in degrees where positive rotates clockwise (negated from AppKit's `NSEvent.rotation`).
        case changed(clockwiseDelta: Double, phase: TrackpadScrollPhase)
        case cancel
    }

    enum Effect: Equatable, Sendable {
        /// Live preview angle in clockwise degrees (magnetically pulled near 90° stops) and active snap angle (0, ±90, 180…).
        case preview(displayDegrees: Double, snappedDegrees: Int)
        case snappedTick(snappedDegrees: Int)
        /// Net clockwise 90° turns in 1…3 to persist on disk.
        case commit(quarterTurns: Int)
        case reset
    }

    /// Degrees around each 90° stop where the preview feels magnetically drawn toward the cardinal angle.
    static let magnetZone = 18.0
    /// Minimum cumulative angle before committing a quarter-turn when releasing early.
    static let commitThreshold = 32.0

    private(set) var mode: Mode = .idle

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .cancel:
            guard mode != .idle else { return [] }
            mode = .idle
            return [.reset]

        case let .changed(clockwiseDelta, phase):
            if phase == .cancelled {
                guard mode != .idle else { return [] }
                mode = .idle
                return [.reset]
            }

            if phase == .ended {
                guard case let .rotating(rawDegrees, snappedQuarter) = mode else { return [] }
                mode = .idle
                // Require deliberate twist past `commitThreshold` so accidental micro-rotations do nothing.
                let quarter = abs(rawDegrees) >= Self.commitThreshold ? snappedQuarter : 0
                let normalized = ((quarter % 4) + 4) % 4
                if normalized != 0 {
                    return [.commit(quarterTurns: normalized), .reset]
                }
                return [.reset]
            }

            var raw: Double
            var previousQuarter: Int
            switch mode {
            case .idle:
                raw = 0
                previousQuarter = 0
            case let .rotating(r, q):
                if phase == .began {
                    raw = 0
                    previousQuarter = 0
                } else {
                    raw = r
                    previousQuarter = q
                }
            }

            raw += clockwiseDelta
            let quarter = Int((raw / 90.0).rounded())
            mode = .rotating(rawDegrees: raw, snappedQuarter: quarter)

            var effects: [Effect] = []
            if quarter != previousQuarter {
                effects.append(.snappedTick(snappedDegrees: Self.normalizedSignedDegrees(quarter: quarter)))
            }
            let display = Self.magnetized(rawDegrees: raw, nearestQuarter: quarter)
            effects.append(.preview(displayDegrees: display, snappedDegrees: Self.normalizedSignedDegrees(quarter: quarter)))
            return effects
        }
    }

    /// Gently pulls `rawDegrees` toward `nearestQuarter * 90` inside `magnetZone` so cardinal stops feel tangible.
    static func magnetized(rawDegrees: Double, nearestQuarter: Int) -> Double {
        let target = Double(nearestQuarter) * 90.0
        let offset = rawDegrees - target
        guard abs(offset) < magnetZone else { return rawDegrees }
        let ratio = abs(offset) / magnetZone
        // Cubic easing keeps movement smooth while giving a noticeable magnetic pull near 0 offset.
        return target + offset * (0.28 + 0.72 * ratio * ratio)
    }

    /// Maps a quarter-turn count into compact user-facing degrees in `[-90, 0, 90, 180]`.
    static func normalizedSignedDegrees(quarter: Int) -> Int {
        let turns = ((quarter % 4) + 4) % 4
        return switch turns {
        case 1: 90
        case 2: 180
        case 3: -90
        default: 0
        }
    }
}
