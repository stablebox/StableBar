import Foundation

/// Tells a docked app that macOS brings back on its own from one the user switches to. Some apps step back from the
/// front once their last window closes, or quit, and macOS then unhides and activates the app used before them, which
/// can be a docked app StableBar hid. `DockedApps` hides that app again.
struct BroughtBackStateMachine: StateMachine, Equatable {
    enum Mode: Equatable {
        case watching
        /// The docked app out closed its window or quit then.
        case wentAway(Date)
        /// Then macOS unhid the app `pid`, which it activates next.
        case unhid(pid_t, wentAway: Date)
        /// Then macOS activated the docked app `pid` while it was still hidden, which it unhides next.
        case activated(pid_t, wentAway: Date)
    }

    enum Event: Equatable {
        /// The docked app out closed its window or quit.
        case outWentAway(now: Date)
        /// The docked app whose window closed still has another, so it stays in front and macOS brings nothing back.
        case outStayed
        case unhid(pid_t, now: Date)
        /// The app `pid` came to the front. `tucked` when it's a docked app that no station shows.
        case activated(pid_t?, tucked: Bool, now: Date)
    }

    enum Effect: Equatable {
        /// Hides the docked app `pid` again.
        case keepHidden(pid_t)
    }

    /// How soon after the docked app goes away macOS brings back the app before it: a switch after that is the user's.
    static let window: TimeInterval = 1

    private(set) var mode = Mode.watching

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case let .outWentAway(now):
            mode = .wentAway(now)
            return []
        case .outStayed:
            mode = .watching
            return []
        case let .unhid(pid, now):
            switch mode {
            case let .wentAway(at) where now.timeIntervalSince(at) <= Self.window:
                mode = .unhid(pid, wentAway: at)
            case let .activated(activated, at) where activated == pid && now.timeIntervalSince(at) <= Self.window:
                // Hiding it before it unhid did nothing, so it's hidden again now that it shows.
                mode = .watching
                return [.keepHidden(pid)]
            case .unhid, .activated, .wentAway:
                mode = .watching
            case .watching:
                break
            }
            return []
        case let .activated(pid, tucked, now):
            let since: Date? = switch mode {
            case .watching: nil
            case let .wentAway(at): at
            case let .unhid(unhidden, at): unhidden == pid ? at : nil
            case let .activated(activated, at): activated == pid ? at : nil
            }
            // Only the first app to come forward is the one macOS picked.
            guard let pid, tucked, let since, now.timeIntervalSince(since) <= Self.window else {
                if case let .activated(activated, _) = mode, activated == pid { return [] }
                mode = .watching
                return []
            }
            if case .wentAway = mode {
                mode = .activated(pid, wentAway: since)
            } else if case .unhid = mode {
                mode = .watching
            }
            return [.keepHidden(pid)]
        }
    }
}
