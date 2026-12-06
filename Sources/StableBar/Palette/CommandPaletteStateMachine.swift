import Foundation

/// The command palette's search: whether it's open, what's typed, the commands its sources found, which result is
/// selected and the commands run lately. Its owner, `CommandPalette`, shows the panel, gathers the commands and runs the
/// one chosen once the panel has closed, so the app in front has the keyboard back.
struct CommandPaletteStateMachine: StateMachine, Equatable {
    enum Mode: Equatable, Sendable {
        case closed
        case open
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
    }

    enum Effect: Equatable {
        case show
        case hide
        case loadCommands
        case run(PaletteCommand)
    }

    /// The most commands the palette remembers as run lately.
    static let recentLimit = 20

    private(set) var mode = Mode.closed
    private(set) var query = ""
    private(set) var commands: [PaletteCommand] = []
    private(set) var results: [RankedPaletteCommand] = []
    private(set) var selection = 0
    private(set) var isLoading = false
    /// Command ids, the latest first.
    private(set) var recents: [String]
    private(set) var limit: Int

    init(recents: [String] = [], limit: Int = 50) {
        self.recents = Array(recents.prefix(Self.recentLimit))
        self.limit = max(limit, 1)
    }

    var selected: PaletteCommand? { results.indices.contains(selection) ? results[selection].command : nil }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .open:
            guard mode == .closed else { return [] }
            mode = .open
            query = ""
            commands = []
            results = []
            selection = 0
            isLoading = true
            return [.show, .loadCommands]
        case .close:
            return close()
        case .toggle:
            return handle(mode == .open ? .close : .open)
        case let .commandsLoaded(commands, finished):
            guard mode == .open else { return [] }
            let selectedID = selected?.id
            self.commands = commands
            isLoading = !finished
            rank()
            // A source answering late doesn't move the selection away from the row under the person's eyes.
            selection = selectedID.flatMap { id in results.firstIndex { $0.command.id == id } } ?? 0
            return []
        case let .queryChanged(query):
            guard mode == .open, query != self.query else { return [] }
            self.query = query
            rank()
            selection = 0
            return []
        case let .move(rows):
            guard mode == .open, !results.isEmpty else { return [] }
            selection = ((selection + rows) % results.count + results.count) % results.count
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
            selection = min(selection, max(results.count - 1, 0))
            return []
        }
    }

    private mutating func rank() {
        results = PaletteRanking.rank(commands, query: query, recents: recents, limit: limit)
    }

    private mutating func run(_ command: PaletteCommand) -> [Effect] {
        guard command.isEnabled else { return [] }
        recents = Array(([command.id] + recents.filter { $0 != command.id }).prefix(Self.recentLimit))
        return close() + [.run(command)]
    }

    private mutating func close() -> [Effect] {
        guard mode == .open else { return [] }
        mode = .closed
        query = ""
        commands = []
        results = []
        selection = 0
        isLoading = false
        return [.hide]
    }
}
