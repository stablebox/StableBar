import Foundation

/// The command palette's search: whether it's turned on and open, and on what, everything or the clipboard history,
/// what's typed, the commands its sources found, which result is selected and the commands run lately. A command chosen
/// runs once the panel is gone and a moment has passed, so the app in front has the keyboard back; opening the palette
/// again before then drops it. Its owner, `CommandPalette`, shows and hides the panel, gathers the commands, says when
/// the panel is gone and runs the command. Searching everything, a query that is a sum, a conversion, a number in another
/// base or a color lists its answer first, which Return copies and ⌘Return pastes.
struct CommandPaletteStateMachine: StateMachine, Equatable {
    enum Mode: Equatable, Sendable {
        /// Turned off in the configuration: nothing opens it.
        case off
        case closed
        case open
        /// The panel is going away, with this command chosen.
        case closing(PaletteCommand)
        /// The panel is gone, and this command runs after a moment.
        case launching(PaletteCommand)
    }

    /// What the palette searches: every command, or the clipboard history only, newest first.
    enum Scope: Equatable, Sendable {
        case everything
        case clipboard
    }

    enum Event: Equatable {
        /// Opens it on `scope`, or switches to `scope` while it's open on the other.
        case open(Scope)
        case close
        /// Closes it while it's open on `scope`, else opens it there.
        case toggle(Scope)
        /// Every command found so far; `finished` once every source has answered.
        case commandsLoaded([PaletteCommand], finished: Bool)
        case queryChanged(String)
        /// Moves the selection by this many rows, wrapping around.
        case move(Int)
        /// Moves the selection by this many rows, stopping at the first and the last, as Page Up and Page Down do;
        /// `Int.min` and `Int.max` go to either end.
        case page(Int)
        case select(Int)
        /// Runs the selected command, as Return does.
        case submit
        /// Pastes the selected answer into the app in front, as ⌘Return does, or runs the selected command.
        case submitPasting
        /// Runs the command with this id, as a click on its row does.
        case choose(String)
        case configure(limit: Int, enabled: Bool)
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
        /// Puts the answer on the clipboard.
        case copy(PaletteAnswer)
        /// Puts the answer on the clipboard and pastes it into the app in front.
        case paste(PaletteAnswer)
    }

    /// The most commands the palette remembers as run lately.
    static let recentLimit = 20

    private(set) var mode = Mode.closed
    private(set) var scope = Scope.everything
    private(set) var query = ""
    private(set) var commands: [PaletteCommand] = []
    private(set) var results: [RankedPaletteCommand] = []
    /// nil while nothing is listed, or once a late source pushed the selected command out, until the person picks a row.
    private(set) var selection: Int?
    private(set) var isLoading = false
    /// Command ids, the latest first.
    private(set) var recents: [String]
    private(set) var limit: Int
    /// The number of the answer last copied or pasted, which `ans` stands for; kept only while StableBar runs.
    private(set) var lastAnswer: Double?

    init(recents: [String] = [], limit: Int = 50, enabled: Bool = true) {
        mode = enabled ? .closed : .off
        self.recents = Array(recents.prefix(Self.recentLimit))
        self.limit = max(limit, 1)
    }

    var selected: PaletteCommand? {
        selection.flatMap { results.indices.contains($0) ? results[$0].command : nil }
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case let .open(scope):
            guard mode != .off, mode != .open || scope != self.scope else { return [] }
            let opening = mode != .open
            mode = .open
            self.scope = scope
            query = ""
            commands = []
            results = []
            selection = nil
            isLoading = true
            return opening ? [.show, .loadCommands] : [.loadCommands]
        case .close:
            return close()
        case let .toggle(scope):
            return handle(mode == .open && scope == self.scope ? .close : .open(scope))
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
        case let .page(rows):
            guard mode == .open, !results.isEmpty else { return [] }
            guard let selection else {
                self.selection = rows == .min ? 0 : rows == .max ? results.count - 1 : (rows > 0 ? 0 : results.count - 1)
                return []
            }
            let (sum, overflow) = selection.addingReportingOverflow(rows)
            self.selection = overflow ? (rows > 0 ? results.count - 1 : 0) : min(max(sum, 0), results.count - 1)
            return []
        case let .select(index):
            guard mode == .open, results.indices.contains(index) else { return [] }
            selection = index
            return []
        case .submit:
            guard mode == .open, let selected else { return [] }
            return run(selected)
        case .submitPasting:
            guard mode == .open, let selected else { return [] }
            return run(selected, pasting: true)
        case let .choose(id):
            guard mode == .open, let command = results.first(where: { $0.command.id == id })?.command else { return [] }
            return run(command)
        case let .configure(limit, enabled):
            self.limit = max(limit, 1)
            guard enabled else {
                // A command chosen just before is dropped with the rest.
                let effects = close()
                mode = .off
                return effects
            }
            if mode == .off { mode = .closed }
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
            if let answer = command.answer {
                if let number = answer.number { lastAnswer = number }
                return [.paste(answer)]
            }
            if scope == .everything {
                recents = Array(([command.id] + recents.filter { $0 != command.id }).prefix(Self.recentLimit))
            }
            return [.run(command)]
        }
    }

    private mutating func rank() {
        guard scope == .everything else {
            results = PaletteRanking.filter(commands, query: query, limit: limit)
            return
        }
        let ranked = PaletteRanking.rank(commands, query: query, recents: recents, limit: limit)
        let answer = PaletteAnswers.evaluate(query, ans: lastAnswer)
        results = Array(((answer.map { [RankedPaletteCommand(command: $0.command, score: .max, titleMatches: [])] } ?? []) + ranked).prefix(limit))
    }

    /// Runs `command`, or copies an answer, or pastes it once the panel is gone and the app in front has the keyboard.
    private mutating func run(_ command: PaletteCommand, pasting: Bool = false) -> [Effect] {
        guard command.isEnabled else { return [] }
        if let answer = command.answer, !pasting {
            if let number = answer.number { lastAnswer = number }
            return close() + [.copy(answer)]
        }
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
