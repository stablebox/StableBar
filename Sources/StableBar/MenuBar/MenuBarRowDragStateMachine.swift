/// Whether a ⌘-press on an icon of the Menu bar items row clicks it or drags it to another place. Icons go by their place
/// in the row when the press began. The owner, `MenuBarRowArrangement`, measures the row, moves the icons and saves
/// where one is dropped.
struct MenuBarRowDragStateMachine: StateMachine, Equatable {
    enum Mode: Equatable {
        case idle
        case pressed(Int)
        /// `slot` is the place the icon takes when it's let go.
        case dragging(Int, slot: Int)
    }

    enum Event: Equatable {
        case pressed(Int)
        /// The pointer is `distance` points from the press, and the icon nearest to `slot`.
        case moved(distance: Double, slot: Int)
        case released
        case cancelled
    }

    enum Effect: Equatable {
        case click(Int)
        case lift(Int)
        /// The other icons leave `slot` free.
        case makeRoom(Int, slot: Int)
        case drop(Int, slot: Int)
        /// The icon goes back where it came from, and so do the others.
        case putBack(Int)
    }

    /// How far the pointer moves before a press is a drag, in points, so a click that slips still clicks.
    static let dragDistance = 3.0

    private(set) var mode = Mode.idle

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case let .pressed(item):
            let effects = handle(.cancelled)
            mode = .pressed(item)
            return effects
        case let .moved(distance, slot):
            switch mode {
            case .idle:
                return []
            case let .pressed(item):
                guard distance >= Self.dragDistance else { return [] }
                mode = .dragging(item, slot: slot)
                return [.lift(item)] + (slot == item ? [] : [.makeRoom(item, slot: slot)])
            case let .dragging(item, current):
                guard slot != current else { return [] }
                mode = .dragging(item, slot: slot)
                return [.makeRoom(item, slot: slot)]
            }
        case .released:
            defer { mode = .idle }
            return switch mode {
            case .idle: []
            case let .pressed(item): [.click(item)]
            case let .dragging(item, slot): [slot == item ? .putBack(item) : .drop(item, slot: slot)]
            }
        case .cancelled:
            defer { mode = .idle }
            if case let .dragging(item, _) = mode { return [.putBack(item)] }
            return []
        }
    }
}
