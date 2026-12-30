import Foundation

/// Decides what two fingers move on a card that hangs from the bar, such as a popup or the Shelf: a control under them
/// that takes the move, then what scrolls there, then the card itself.
struct TrackpadCardStateMachine: StateMachine, Equatable, Sendable {
    /// How far the fingers travel before the gesture is anyone's, since its first points can go any way.
    static let slop = 4.0

    enum Mode: Equatable, Sendable {
        case idle
        case undecided(x: Double, y: Double, onControl: Bool, scrolls: Bool)
        case control, window, card
    }

    enum Event: Equatable, Sendable {
        /// Fingers touch down, on a control that takes gestures or not, where the window has more to scroll or not.
        case landed(onControl: Bool, scrolls: Bool)
        /// `taken`: the control under the fingers takes this move.
        case moved(x: Double, y: Double, taken: Bool)
        /// The fingers lift, or their scroll coasts on without them.
        case released
    }

    enum Effect: Equatable, Sendable {
        /// Sends the window the event the gesture began with, which was held back.
        case replayStart
        case moveControl, scrollWindow, moveCard
        /// The fingers take hold of the card, toward or away from the bar, whichever way their next point strays.
        case grabCard
    }

    private(set) var mode = Mode.idle

    mutating func handle(_ event: Event) -> [Effect] {
        switch (mode, event) {
        case let (_, .landed(onControl, scrolls)):
            mode = scrolls && !onControl ? .window : .undecided(x: 0, y: 0, onControl: onControl, scrolls: scrolls)
            return mode == .window ? [.scrollWindow] : []
        case let (.undecided(x, y, onControl, scrolls), .moved(dx, dy, taken)):
            let across = x + dx, along = y + dy
            mode = .undecided(x: across, y: along, onControl: onControl, scrolls: scrolls)
            guard hypot(across, along) >= Self.slop else { return [] }
            if taken {
                mode = .control
                return [.moveControl]
            }
            let vertical = abs(along) > abs(across)
            if vertical, !scrolls {
                mode = .card
                return [.grabCard, .moveCard]
            }
            guard vertical || !onControl else { return [] }
            mode = .window
            return [.replayStart, .scrollWindow]
        case (.undecided, .released):
            mode = .idle
            return []
        case (.idle, _): return []
        case (.control, _): return [.moveControl]
        case (.window, _): return [.scrollWindow]
        case (.card, _): return [.moveCard]
        }
    }
}
