import CoreGraphics
import Foundation

/// Which displays an app in front has taken over without a full-screen Space, as a PowerPoint slide show does: it
/// hides the menu bar and covers a display with an ordinary window, which the bar's Space behavior can't keep it off.
struct AppFullScreenStateMachine: StateMachine {
    enum Mode: Equatable {
        /// The app in front leaves the menu bar alone.
        case shown
        /// The app in front hides the menu bar, and read `attempt` of the window list is on its way.
        case reading(attempt: Int)
        /// The app in front hides the menu bar, and the last read is in.
        case read
    }

    enum Event {
        /// The app in front changed, or the menu bar it asks for, or the displays.
        case changed(hidesMenuBar: Bool)
        /// A read of the window list found the app in front covering these displays.
        case read(Set<CGDirectDisplayID>)
    }

    enum Effect: Equatable {
        /// Reads the window list after `delay` seconds.
        case read(after: TimeInterval)
        case cancelRead
        /// The bars on these displays step aside, and the others show.
        case cover(Set<CGDirectDisplayID>)
    }

    /// An app hides the menu bar a moment before its window shows, so an empty read is tried again, up to this many
    /// reads in all.
    static let attempts = 5
    static let retryDelay: TimeInterval = 0.2

    private(set) var mode = Mode.shown
    private(set) var covered: Set<CGDirectDisplayID> = []

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .changed(hidesMenuBar: true):
            // The bars already aside stay so until the new read is in, so they don't flash over the app.
            mode = .reading(attempt: 1)
            return [.cancelRead, .read(after: 0)]
        case .changed(hidesMenuBar: false):
            guard mode != .shown else { return [] }
            mode = .shown
            return [.cancelRead] + cover([])
        case let .read(displays):
            guard case let .reading(attempt) = mode else { return [] }
            if displays.isEmpty, attempt < Self.attempts {
                mode = .reading(attempt: attempt + 1)
                return [.read(after: Self.retryDelay)]
            }
            mode = .read
            return cover(displays)
        }
    }

    private mutating func cover(_ displays: Set<CGDirectDisplayID>) -> [Effect] {
        guard displays != covered else { return [] }
        covered = displays
        return [.cover(displays)]
    }
}
