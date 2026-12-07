import Foundation

/// When the contextual HUD asks GitHub about the CI of the project in front: as soon as the repository or its commit
/// changes, or comes back after the window showed none, and otherwise once a minute, or every 15 seconds while a run is
/// going.
struct CICheckStateMachine: StateMachine {
    enum Mode: Equatable {
        case idle
        case asked(repository: String, commit: String)
    }

    enum Event {
        /// The project in front, on GitHub, whose last answer had a run going when `running`, `sinceAsked` after the last
        /// `ask`.
        case project(repository: String, commit: String, running: Bool, sinceAsked: Duration)
        /// No project on GitHub in front, or no CI button.
        case none
    }

    enum Effect: Equatable {
        case ask(repository: String, commit: String)
        case clear
    }

    private(set) var mode = Mode.idle

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case let .project(repository, commit, running, sinceAsked):
            if mode == .asked(repository: repository, commit: commit), sinceAsked < (running ? .seconds(15) : .seconds(60)) {
                return []
            }
            mode = .asked(repository: repository, commit: commit)
            return [.ask(repository: repository, commit: commit)]
        case .none:
            // A watch that starts with CI off can find the last one's answer still showing.
            mode = .idle
            return [.clear]
        }
    }
}
