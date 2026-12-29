import Foundation

/// What a press on a widget with ⌘ held does: a drag moves the widget, as macOS moves its menu bar items, and a click
/// still goes to the widget. The bar keeps the press back until it's one or the other, because some widgets, such as
/// App menus, act as soon as the button goes down.
struct CommandDragStateMachine: StateMachine, Equatable {
    /// How far the pointer moves before a press is a drag.
    static let threshold: CGFloat = 4

    enum Mode: Equatable {
        case idle
        case pressed(widget: String, at: CGPoint)
        /// The press was a click, which the bar sends once more, for the widget.
        case clicking
        case dragging
    }

    enum Event: Equatable {
        /// `widget` is the one to move under a press with ⌘ held, or nil for any other press.
        case pressed(widget: String?, at: CGPoint)
        case moved(to: CGPoint)
        /// `over` is the widget now under where the press began.
        case released(over: String?)
        case dragEnded
    }

    enum Effect: Equatable {
        /// The event goes on to the bar's widgets. Without it, the bar keeps the event.
        case deliver
        /// Sends the press kept back and its release again.
        case click
        case pickUp(String)
    }

    private(set) var mode = Mode.idle

    mutating func handle(_ event: Event) -> [Effect] {
        switch (event, mode) {
        case (.pressed, .clicking):
            return [.deliver]
        case let (.pressed(widget?, point), _):
            mode = .pressed(widget: widget, at: point)
            return []
        case (.pressed(nil, _), _):
            mode = .idle
            return [.deliver]
        case let (.moved(point), .pressed(widget, start)):
            guard hypot(point.x - start.x, point.y - start.y) >= Self.threshold else { return [] }
            mode = .dragging
            return [.pickUp(widget)]
        case let (.released(widget), .pressed(pressed, _)):
            // A widget that took the pressed one's place meanwhile doesn't get its click.
            guard widget == pressed else {
                mode = .idle
                return []
            }
            mode = .clicking
            return [.click]
        case (.released, .clicking):
            mode = .idle
            return [.deliver]
        case (.moved, .dragging), (.released, .dragging):
            return []
        case (.moved, _), (.released, _):
            return [.deliver]
        case (.dragEnded, _):
            mode = .idle
            return []
        }
    }
}
