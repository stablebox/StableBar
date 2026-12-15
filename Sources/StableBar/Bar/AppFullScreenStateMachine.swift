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
        /// The app in front hides the menu bar, and the startup reads are in. The window list is read again every
        /// `refreshDelay`, since the app can move or close its windows without a word.
        case read
    }

    enum Event {
        /// The app in front changed, or the menu bar it asks for, or the displays.
        case changed(hidesMenuBar: Bool)
        /// A read of the window list found the app in front covering these displays, of all `displays`.
        case read(Set<CGDirectDisplayID>, of: Int)
    }

    enum Effect: Equatable {
        /// Reads the window list after `delay` seconds.
        case read(after: TimeInterval)
        case cancelRead
        /// The bars on these displays step aside, and the others show.
        case cover(Set<CGDirectDisplayID>)
    }

    /// An app hides the menu bar a moment before its windows show, one display at a time, so a read that leaves a display
    /// uncovered is tried again, up to this many reads in all.
    static let attempts = 5
    static let retryDelay: TimeInterval = 0.2
    /// A game can load for seconds before its window shows, and leave full screen with the menu bar still hidden.
    static let refreshDelay: TimeInterval = 2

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
        case let .read(displays, of: count):
            switch mode {
            case .shown:
                return []
            case let .reading(attempt) where displays.count < count && attempt < Self.attempts:
                // Until the last read, a bar only steps aside: one coming back could flash over a window on its way.
                mode = .reading(attempt: attempt + 1)
                return cover(covered.union(displays)) + [.read(after: Self.retryDelay)]
            case .reading, .read:
                mode = .read
                return cover(displays) + [.read(after: Self.refreshDelay)]
            }
        }
    }

    private mutating func cover(_ displays: Set<CGDirectDisplayID>) -> [Effect] {
        guard displays != covered else { return [] }
        covered = displays
        return [.cover(displays)]
    }
}
