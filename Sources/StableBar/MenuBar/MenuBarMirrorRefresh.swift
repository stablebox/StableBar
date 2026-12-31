import Foundation

/// When the menu bar mirror copies its live items, and whether a finished copy still shows. One copy runs at a time,
/// and a copy started for items that changed before it finished is dropped.
struct MenuBarMirrorRefresh: StateMachine {
    enum Mode: Equatable {
        case off
        case waiting
        case copying
        /// A copy runs for items no longer live; `live` says whether others are.
        case discarding(live: Bool)
    }

    enum Event: Equatable {
        case itemsChanged(live: Bool)
        /// The timer fired, the items just turned live, or items came or went.
        case due(displayAwake: Bool)
        case copied
    }

    enum Effect: Equatable {
        /// Starts the timer over, then sends `due` now and on each tick.
        case startTimer
        case stopTimer
        /// Copies the items, then sends `copied`.
        case copy
        case publish
        case retry
    }

    private(set) var mode = Mode.off

    /// Whether the running copy is still for the live items, so its captures are still worth taking.
    var copiesCurrentItems: Bool { mode == .copying }

    mutating func handle(_ event: Event) -> [Effect] {
        switch (event, mode) {
        case let (.itemsChanged(live), .copying), let (.itemsChanged(live), .discarding):
            mode = .discarding(live: live)
            return live ? [.startTimer] : [.stopTimer]
        case let (.itemsChanged(live), _):
            mode = live ? .waiting : .off
            return live ? [.startTimer] : [.stopTimer]
        case (.due(displayAwake: true), .waiting):
            mode = .copying
            return [.copy]
        case (.copied, .copying):
            mode = .waiting
            return [.publish]
        case let (.copied, .discarding(live)):
            mode = live ? .waiting : .off
            return live ? [.retry] : []
        default:
            return []
        }
    }
}

/// A miss must never extend the lifetime of stale text or keep a removed item.
struct MenuBarMirrorHistory {
    private var lastSuccess: [String: TimeInterval] = [:]

    mutating func update(requested: Set<String>, received: Set<String>, at now: TimeInterval) -> Set<String> {
        lastSuccess = lastSuccess.filter { requested.contains($0.key) && now - $0.value < 5 }
        for key in received.intersection(requested) { lastSuccess[key] = now }
        return Set(lastSuccess.keys)
    }
}

/// An empty AX read while displays change is inconclusive. Keep the previous
/// snapshot briefly, without renewing its lifetime after another empty read.
struct MenuBarSnapshotGap: StateMachine {
    enum Event { case read(empty: Bool, at: TimeInterval) }
    enum Effect { case publish, retry }

    private var since: TimeInterval?
    var waiting: Bool { since != nil }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .read(false, _):
            since = nil
            return [.publish]
        case let .read(true, now):
            guard let since else {
                since = now
                return [.retry]
            }
            guard now - since >= 5 else { return [] }
            self.since = nil
            return [.publish]
        }
    }
}
