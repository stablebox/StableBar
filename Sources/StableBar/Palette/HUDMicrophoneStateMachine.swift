/// Whether the contextual HUD's microphone meter listens: it asks for the microphone once, starts when the strip wants
/// it and macOS allows it, and tries again on the next demand after a start that failed, such as on a device that was
/// switching. Its owner, `HUDMicrophone`, asks macOS and runs the audio engine.
struct HUDMicrophoneStateMachine: StateMachine {
    enum Mode: Equatable {
        /// The strip doesn't want the meter.
        case off
        /// Waiting for the answer to macOS's microphone prompt.
        case asking
        case starting
        case listening
        /// The engine couldn't start; the next demand tries again.
        case failed
        /// macOS won't let StableBar use the microphone, which only the next demand checks again.
        case denied
    }

    /// What macOS said about the microphone when the strip asked for the meter.
    enum Access: Equatable {
        case allowed, notAsked, denied
    }

    enum Event: Equatable {
        case watch(Bool, Access)
        case answered(granted: Bool)
        case started(Bool)
        /// Another input device stopped the engine.
        case deviceChanged
    }

    enum Effect: Equatable {
        case ask
        case start
        /// Stops the engine and drops the level.
        case stop
    }

    private(set) var mode = Mode.off

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case let .watch(watches, access):
            guard watches else {
                let wasListening = mode == .listening
                mode = .off
                return wasListening ? [.stop] : []
            }
            switch mode {
            case .listening where access == .denied:
                // Access taken back in System Settings.
                mode = .denied
                return [.stop]
            case .asking, .starting, .listening: return []
            case .off, .failed, .denied:
                switch access {
                case .allowed:
                    mode = .starting
                    return [.start]
                case .notAsked:
                    mode = .asking
                    return [.ask]
                case .denied:
                    mode = .denied
                    return []
                }
            }
        case let .answered(granted):
            guard mode == .asking else { return [] }
            mode = granted ? .starting : .denied
            return granted ? [.start] : []
        case let .started(started):
            guard mode == .starting else { return started ? [.stop] : [] }
            mode = started ? .listening : .failed
            return []
        case .deviceChanged:
            guard mode == .listening else { return [] }
            mode = .starting
            return [.stop, .start]
        }
    }
}
