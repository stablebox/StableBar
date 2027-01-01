struct EnergyModeSelection: StateMachine {
    enum Mode: Equatable {
        case idle
        case ready(EnergyModeSettings)
        case changing(EnergyModeSettings)
        case failed(EnergyModeSettings?, String)
    }

    enum Event {
        case loaded(EnergyModeSettings?)
        case selected(EnergyMode)
        case applied(EnergyModeSettings?)
        case failed(String)
        case cancelled
    }

    enum Effect: Equatable {
        case apply(EnergyModeSettings, EnergyMode)
    }

    private(set) var mode = Mode.idle

    var settings: EnergyModeSettings? {
        switch mode {
        case .idle: nil
        case .ready(let settings), .changing(let settings): settings
        case .failed(let settings, _): settings
        }
    }

    var isChanging: Bool {
        if case .changing = mode { return true }
        return false
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .loaded(let settings):
            if !isChanging { mode = settings.map(Mode.ready) ?? .idle }
        case .selected(let selected):
            guard !isChanging, let settings, settings.selected != selected, settings.supported.contains(selected) else { return [] }
            mode = .changing(settings)
            return [.apply(settings, selected)]
        case .applied(let settings):
            if isChanging { mode = settings.map(Mode.ready) ?? .idle }
        case .failed(let message):
            mode = .failed(settings, message)
        case .cancelled:
            mode = settings.map(Mode.ready) ?? .idle
        }
        return []
    }
}
