import Foundation

/// Adds up a two-finger pinch, which counts once, when the fingers have spread or closed far enough.
struct TrackpadPinchStateMachine: StateMachine, Equatable, Sendable {
    enum Mode: Equatable, Sendable {
        case idle
        case pinching(Double)
        /// The pinch has counted, and only moves its preview until the fingers lift.
        case counted(Double)
    }

    enum Event: Equatable, Sendable {
        case changed(magnification: Double, phase: TrackpadScrollPhase)
    }

    enum Effect: Equatable, Sendable {
        /// How far the fingers have spread so far, below 0 when they've closed.
        case preview(Double)
        case spread, close, reset
    }

    let threshold: Double
    private(set) var mode = Mode.idle

    init(threshold: Double) {
        self.threshold = threshold
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .changed(_, .ended), .changed(_, .cancelled):
            mode = .idle
            return [.reset]
        case let .changed(magnification, phase):
            if phase == .began { mode = .idle }
            var total = magnification
            switch mode {
            case .idle: break
            case let .pinching(before): total += before
            case let .counted(before):
                mode = .counted(before + magnification)
                return [.preview(before + magnification)]
            }
            guard abs(total) >= threshold else {
                mode = .pinching(total)
                return [.preview(total)]
            }
            mode = .counted(total)
            return [.preview(total), total > 0 ? .spread : .close]
        }
    }
}
