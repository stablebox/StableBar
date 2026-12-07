import Foundation

/// The command palette's search: whether it's open, what's typed, the commands its sources found, which result is
/// selected and the commands run lately. A command chosen runs once the panel is gone and a moment has passed, so the
/// app in front has the keyboard back; opening the palette again before then drops it. Its owner, `CommandPalette`,
/// shows and hides the panel, gathers the commands, says when the panel is gone and runs the command.
struct CommandPaletteStateMachine: StateMachine, Equatable {
    enum Mode: Equatable, Sendable {
        case closed
        case open
        /// The panel is going away, with this command chosen.
        case closing(PaletteCommand)
        /// The panel is gone, and this command runs after a moment.
        case launching(PaletteCommand)
    }

    enum Event: Equatable {
        case open
        case close
        case toggle
        /// Every command found so far; `finished` once every source has answered.
        case commandsLoaded([PaletteCommand], finished: Bool)
        case queryChanged(String)
        /// Moves the selection by this many rows, wrapping around.
        case move(Int)
        case select(Int)
        /// Runs the selected command, as Return does.
        case submit
        /// Runs the command with this id, as a click on its row does.
        case choose(String)
        case configure(limit: Int)
        /// The panel is off the screen.
        case hidden
        case launchDelayEnded
    }

    enum Effect: Equatable {
        case show
        case hide
        case loadCommands
        case startLaunchDelay
        case run(PaletteCommand)
    }

    /// The most commands the palette remembers as run lately.
    static let recentLimit = 20

    private(set) var mode = Mode.closed
    private(set) var query = ""
    private(set) var commands: [PaletteCommand] = []
    private(set) var results: [RankedPaletteCommand] = []
    /// nil while nothing is listed, or once a late source pushed the selected command out, until the person picks a row.
    private(set) var selection: Int?
    private(set) var isLoading = false
    /// Command ids, the latest first.
    private(set) var recents: [String]
    private(set) var limit: Int

    init(recents: [String] = [], limit: Int = 50) {
        self.recents = Array(recents.prefix(Self.recentLimit))
        self.limit = max(limit, 1)
    }

    var selected: PaletteCommand? {
        selection.flatMap { results.indices.contains($0) ? results[$0].command : nil }
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .open:
            guard mode != .open else { return [] }
            mode = .open
            query = ""
            commands = []
            results = []
            selection = nil
            isLoading = true
            return [.show, .loadCommands]
        case .close:
            return close()
        case .toggle:
            return handle(mode == .open ? .close : .open)
        case let .commandsLoaded(commands, finished):
            guard mode == .open else { return [] }
            let selectedID = selected?.id
            let listed = !results.isEmpty
            self.commands = commands
            isLoading = !finished
            rank()
            // A source answering late keeps the selected command selected. When it pushes that command out, nothing is
            // selected, so Return can't run a command the person didn't see.
            if let selectedID {
                selection = results.firstIndex { $0.command.id == selectedID }
            } else if !listed {
                selection = results.isEmpty ? nil : 0
            }
            return []
        case let .queryChanged(query):
            guard mode == .open, query != self.query else { return [] }
            self.query = query
            rank()
            selection = results.isEmpty ? nil : 0
            return []
        case let .move(rows):
            guard mode == .open, !results.isEmpty else { return [] }
            guard let selection else {
                selection = rows > 0 ? 0 : results.count - 1
                return []
            }
            self.selection = ((selection + rows) % results.count + results.count) % results.count
            return []
        case let .select(index):
            guard mode == .open, results.indices.contains(index) else { return [] }
            selection = index
            return []
        case .submit:
            guard mode == .open, let selected else { return [] }
            return run(selected)
        case let .choose(id):
            guard mode == .open, let command = results.first(where: { $0.command.id == id })?.command else { return [] }
            return run(command)
        case let .configure(limit):
            self.limit = max(limit, 1)
            if mode == .open { rank() }
            selection = results.isEmpty ? nil : selection.map { min($0, results.count - 1) }
            return []
        case .hidden:
            guard case let .closing(command) = mode else { return [] }
            mode = .launching(command)
            return [.startLaunchDelay]
        case .launchDelayEnded:
            guard case let .launching(command) = mode else { return [] }
            mode = .closed
            recents = Array(([command.id] + recents.filter { $0 != command.id }).prefix(Self.recentLimit))
            return [.run(command)]
        }
    }

    private mutating func rank() {
        results = PaletteRanking.rank(commands, query: query, recents: recents, limit: limit)
    }

    private mutating func run(_ command: PaletteCommand) -> [Effect] {
        guard command.isEnabled else { return [] }
        let effects = close()
        mode = .closing(command)
        return effects
    }

    private mutating func close() -> [Effect] {
        guard mode == .open else { return [] }
        mode = .closed
        query = ""
        commands = []
        results = []
        selection = nil
        isLoading = false
        return [.hide]
    }
}
