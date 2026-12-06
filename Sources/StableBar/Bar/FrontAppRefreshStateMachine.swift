import Foundation

/// When the profiles follow a new front app and scripts hear of it: at once, once docked apps stop moving, since a
/// reload holds a docked window mid-slide, or once the app comes back from a permission prompt that came up while it
/// waited, since the profiles would read the prompt as the front app. Its owner, `AppWatcher`, waits and refreshes.
struct FrontAppRefreshStateMachine: StateMachine, Equatable {
    enum Mode: Equatable {
        case idle
        /// Waiting for docked apps to stop moving, for the app named.
        case waiting(String)
        /// Put off while a permission prompt is in front, until the app named comes back.
        case behindPrompt(String)
    }

    enum Event: Equatable {
        /// The app named came to the front, while a docked app is `moving` or not.
        case activated(String, moving: Bool)
        /// Docked apps stopped moving, or the wait for them ran out, with a permission prompt in front or not.
        case settled(prompt: Bool)
        /// The app a permission prompt covered came back, while a docked app is `moving` or not.
        case returned(moving: Bool)
    }

    enum Effect: Equatable {
        case refresh(String)
        /// Waits for docked apps to stop moving, then sends `settled`.
        case wait
        case cancelWait
    }

    private(set) var mode = Mode.idle

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case let .activated(name, moving):
            let cancel: [Effect] = if case .waiting = mode { [.cancelWait] } else { [] }
            return cancel + refresh(name, moving: moving)
        case let .settled(prompt):
            guard case let .waiting(name) = mode else { return [] }
            if prompt {
                mode = .behindPrompt(name)
                return []
            }
            mode = .idle
            return [.refresh(name)]
        case let .returned(moving):
            guard case let .behindPrompt(name) = mode else { return [] }
            return refresh(name, moving: moving)
        }
    }

    private mutating func refresh(_ name: String, moving: Bool) -> [Effect] {
        guard !moving else {
            mode = .waiting(name)
            return [.wait]
        }
        mode = .idle
        return [.refresh(name)]
    }
}
