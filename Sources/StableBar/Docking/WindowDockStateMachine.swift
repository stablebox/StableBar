import Foundation

/// Whether another app's window is being dragged toward the docked apps' stations, and onto which. A drag counts once
/// the window under the pointer moves without changing size, so a resize, a text selection or a drag inside the window
/// never does. Releasing it over a station docks its app there. Its owner, `DockStation`, watches the mouse, looks the
/// window up and docks the app.
struct WindowDockStateMachine: StateMachine, Equatable {
    /// A window on screen: its window number, its app's process, and its frame in the window server's coordinates.
    struct Window: Equatable, Sendable {
        let id: Int
        let pid: Int32
        let frame: CGRect
    }

    enum Mode: Equatable, Sendable {
        case idle
        /// The mouse is down, not yet dragged.
        case pressed
        /// Dragging over a window that hasn't moved yet.
        case watching(Window)
        /// The window moves with the pointer; `over` is the station under the pointer.
        case moving(Window, over: String?)
        /// Dragging something that isn't another app's window, until the mouse comes up.
        case ignoring
    }

    enum Event: Equatable {
        case pressed
        /// The first drag after the press, with the window under where it began, if another app's.
        case dragStarted(Window?)
        /// The watched window's frame now, or nil once it's gone.
        case windowFrame(CGRect?)
        /// The station under the pointer, if any.
        case pointer(over: String?)
        case released
    }

    enum Effect: Equatable {
        /// Shows the stations that a window is on its way, lighting `over`.
        case show(over: String?)
        case hide
        case dock(Window, into: String)
    }

    private(set) var mode = Mode.idle

    /// Whether the owner needs the watched window's frame.
    var watchesWindow: Bool {
        if case .watching = mode { true } else { false }
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .pressed:
            let wasMoving = if case .moving = mode { true } else { false }
            mode = .pressed
            return wasMoving ? [.hide] : []
        case let .dragStarted(window):
            guard mode == .pressed else { return [] }
            mode = window.map(Mode.watching) ?? .ignoring
            return []
        case let .windowFrame(frame):
            guard case let .watching(window) = mode else { return [] }
            guard let frame, frame.size == window.frame.size else {
                mode = .ignoring
                return []
            }
            guard frame.origin != window.frame.origin else { return [] }
            mode = .moving(window, over: nil)
            return [.show(over: nil)]
        case let .pointer(station):
            guard case let .moving(window, current) = mode, current != station else { return [] }
            mode = .moving(window, over: station)
            return [.show(over: station)]
        case .released:
            defer { mode = .idle }
            guard case let .moving(window, station) = mode else { return [] }
            return [.hide] + (station.map { [.dock(window, into: $0)] } ?? [])
        }
    }
}
