import Foundation

/// The command palette's search: whether it's turned on and open, and on what, everything or the clipboard history,
/// what's typed, the commands its sources found, which result is selected and the commands run lately. Searching
/// everything, a query that is a sum, a conversion, a number in another base or a color pins its answer first, which
/// Return copies and ⌘Return pastes, with Tab cycling its notations when it offers several. Remaining results are
/// grouped into sections ordered by their best match, so ↓ always steps straight down the list. A switch flips in
/// place and keeps the palette open; one that fails reverts and says why on its row. A command chosen runs once the
/// panel is gone and a moment has passed, so the app in front has the keyboard back; opening the palette again before
/// then drops it. Its owner, `CommandPalette`, shows and hides the panel, gathers the commands, says when the panel is
/// gone and runs the command.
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

    /// A group of rows in the everything list, shown under a header with its count.
    enum Section: Equatable, Sendable {
        case apps
        case commands

        var title: String {
            switch self {
            case .apps: "Apps & Windows"
            case .commands: "Commands"
            }
        }
    }

    /// A contiguous slice of `results` belonging to one section, in displayed order.
    struct Group: Equatable, Sendable {
        let section: Section
        let range: Range<Int>

        var count: Int { range.count }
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
        /// Cycles the selected notation chip on a multi-notation answer, wrapping around.
        case cycleChip(Int)
        /// Runs the selected command, flips a selected switch, or copies the selected answer, as Return does.
        case submit
        /// Pastes the selected answer into the app in front, as ⌘Return does, or runs the selected command.
        case submitPasting
        /// Runs the command with this id, as a click on its row does.
        case choose(String)
        /// Flips the switch of the command with this id, keeping the palette open.
        case flip(String)
        /// Copies the answer's choice at this index, as a click on its chip does.
        case copyAnswer(Int)
        /// Copies the world clock's time at this index, as a click on its place does.
        case copyClock(Int)
        /// A switch's work succeeded for this flip generation, allowing another flip.
        case flipSucceeded(String, generation: Int)
        /// A switch's work failed with this message for this flip generation, so it goes back to how it was.
        case flipFailed(String, String, generation: Int)
        /// How many places the world clock shows while idle.
        case clocksChanged(Int)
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
        /// Puts the time of the world clock's place at this index on the clipboard.
        case copyClock(Int)
        /// Sets the switch of the command with this id, now showing `on`, tagged with its flip `generation`.
        case flip(String, on: Bool, generation: Int)
        /// A dimmed command or busy switch refused activation.
        case edge
    }

    /// The most commands the palette remembers as run lately.
    static let recentLimit = 20

    private(set) var mode = Mode.closed
    private(set) var scope = Scope.everything
    private(set) var query = ""
    private(set) var commands: [PaletteCommand] = []
    /// The pinned answer first when present, then the listed commands in exact visual order.
    private(set) var results: [RankedPaletteCommand] = []
    /// Non-empty sections for `.everything` rows after the optional answer; empty for `.clipboard`.
    private(set) var sections: [Group] = []
    /// nil while nothing is listed, or once a late source pushed the selected command out, until the person picks a row.
    private(set) var selection: Int?
    /// The selected notation chip when `answer` offers multiple notations.
    private(set) var chip = 0
    /// How many places the idle world clock shows.
    private(set) var clocks: Int
    private(set) var isLoading = false
    /// Command ids, the latest first.
    private(set) var recents: [String]
    private(set) var limit: Int
    /// The number of the answer last copied or pasted, which `ans` stands for; kept only while StableBar runs.
    private(set) var lastAnswer: Double?
    /// Switches flipped during this visit, kept when late sources arrive, cleared when the palette closes.
    private(set) var flipped: [String: Bool] = [:]
    /// Monotonic generation of the latest flip per switch in this visit, so stale failures can't overwrite newer ones.
    private(set) var flipGeneration: [String: Int] = [:]
    /// Switches whose async flip work is still running, by generation, preventing overlapping flips from racing.
    private(set) var inFlightFlips: [String: Int] = [:]
    /// Why a switch couldn't flip during this visit, shown on its row.
    private(set) var errors: [String: String] = [:]
    private var nextFlip = 0

    init(recents: [String] = [], limit: Int = 50, enabled: Bool = true, clocks: Int = 0) {
        mode = enabled ? .closed : .off
        self.recents = Array(recents.prefix(Self.recentLimit))
        self.limit = max(limit, 1)
        self.clocks = max(clocks, 0)
    }

    var selected: PaletteCommand? {
        selection.flatMap { results.indices.contains($0) ? results[$0].command : nil }
    }

    /// The live answer pinned at index 0, if any.
    var answer: PaletteAnswer? { results.first?.command.answer }

    /// Index of the first scrollable list row (1 when a pinned answer sits at 0, else 0).
    var listStartIndex: Int { answer == nil ? 0 : 1 }

    /// Whether the idle world clock header shows below the search field.
    var showsClocks: Bool { scope == .everything && query.isEmpty && answer == nil && clocks > 0 }

    /// Whether Tab / ⌥← / ⌥→ can cycle notation chips right now.
    var canCycleChips: Bool {
        guard selected?.answer != nil, let answer else { return false }
        return answer.choices.count > 1
    }

    /// Which section an `.everything` command sits in.
    static func section(of command: PaletteCommand) -> Section {
        switch command.kind {
        case .app, .window, .dockedApp, .popup: .apps
        default: .commands
        }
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
            sections = []
            selection = nil
            chip = 0
            flipped = [:]
            flipGeneration = [:]
            inFlightFlips = [:]
            errors = [:]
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
            self.commands = flipped.isEmpty ? commands : commands.map { command in
                guard let on = flipped[command.id], command.isOn != nil else { return command }
                var command = command
                command.isOn = on
                return command
            }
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
            chip = 0
            rank()
            selection = results.isEmpty ? nil : 0
            return []
        case let .move(rows):
            guard mode == .open, !results.isEmpty else { return [] }
            guard let selection else {
                self.selection = rows > 0 ? 0 : results.count - 1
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
        case let .cycleChip(steps):
            guard mode == .open, canCycleChips, let count = answer?.choices.count, count > 1 else { return [] }
            chip = ((chip + steps) % count + count) % count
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
        case let .flip(id):
            guard mode == .open, let command = commands.first(where: { $0.id == id }) else { return [] }
            return flip(command)
        case let .copyAnswer(index):
            guard mode == .open, let answer, answer.choices.indices.contains(index) else { return [] }
            let chosen = answer.choosing(index)
            if let number = chosen.number { lastAnswer = number }
            return close() + [.copy(chosen)]
        case let .copyClock(index):
            guard mode == .open, showsClocks, (0..<clocks).contains(index) else { return [] }
            return close() + [.copyClock(index)]
        case let .flipSucceeded(id, generation):
            guard inFlightFlips[id] == generation else { return [] }
            inFlightFlips.removeValue(forKey: id)
            return []
        case let .flipFailed(id, message, generation):
            guard mode == .open, flipGeneration[id] == generation, let on = flipped.removeValue(forKey: id) else { return [] }
            flipGeneration.removeValue(forKey: id)
            if inFlightFlips[id] == generation { inFlightFlips.removeValue(forKey: id) }
            set(id, on: !on)
            errors[id] = message
            return []
        case let .clocksChanged(count):
            clocks = max(count, 0)
            return []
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
                remember(command)
            }
            return [.run(command)]
        }
    }

    private mutating func rank() {
        guard scope == .everything else {
            results = PaletteRanking.filter(commands, query: query, limit: limit)
            sections = []
            return
        }
        let answer = PaletteAnswers.evaluate(query, ans: lastAnswer)
        let commandLimit = answer == nil ? limit : max(limit - 1, 0)
        let ranked = PaletteRanking.rank(commands, query: query, recents: recents, limit: commandLimit)
        var apps: [RankedPaletteCommand] = []
        var commandItems: [RankedPaletteCommand] = []
        var firstSection: Section?
        for item in ranked {
            let section = Self.section(of: item.command)
            if firstSection == nil { firstSection = section }
            if section == .apps {
                apps.append(item)
            } else {
                commandItems.append(item)
            }
        }
        var listed: [RankedPaletteCommand] = []
        listed.reserveCapacity(ranked.count + (answer == nil ? 0 : 1))
        if let answer {
            listed.append(RankedPaletteCommand(command: answer.command, score: .max, titleMatches: []))
        }
        var groups: [Group] = []
        groups.reserveCapacity(2)
        let ordered: [(Section, [RankedPaletteCommand])] = firstSection == .apps
            ? [(.apps, apps), (.commands, commandItems)]
            : [(.commands, commandItems), (.apps, apps)]
        for (section, items) in ordered where !items.isEmpty {
            let start = listed.count
            listed.append(contentsOf: items)
            groups.append(Group(section: section, range: start..<listed.count))
        }
        results = listed
        sections = groups
        if let answer, chip >= answer.choices.count { chip = 0 }
    }

    /// Runs `command`, flips its switch, or copies an answer, or pastes it once the panel is gone and the app in front
    /// has the keyboard.
    private mutating func run(_ command: PaletteCommand, pasting: Bool = false) -> [Effect] {
        guard command.isEnabled else { return [.edge] }
        if command.isOn != nil { return flip(command) }
        var command = command
        if let answer = command.answer {
            let chosen = answer.choosing(chip)
            guard pasting else {
                if let number = chosen.number { lastAnswer = number }
                return close() + [.copy(chosen)]
            }
            command.answer = chosen
        }
        let effects = close()
        mode = .closing(command)
        return effects
    }

    /// Flips a switch at once, showing its new state before its work is done, so several can be flipped in one visit.
    /// Pushing a switch whose previous flip is still running pushes back instead of letting overlapping work race.
    private mutating func flip(_ command: PaletteCommand) -> [Effect] {
        guard let on = command.isOn else { return [] }
        guard command.isEnabled, inFlightFlips[command.id] == nil else { return [.edge] }
        nextFlip += 1
        let generation = nextFlip
        flipped[command.id] = !on
        flipGeneration[command.id] = generation
        inFlightFlips[command.id] = generation
        errors[command.id] = nil
        set(command.id, on: !on)
        if scope == .everything, let flipped = commands.first(where: { $0.id == command.id }) { remember(flipped) }
        return [.flip(command.id, on: !on, generation: generation)]
    }

    /// Shows the switch of the command with `id` as `on`, in the commands and the results.
    private mutating func set(_ id: String, on: Bool) {
        if let index = commands.firstIndex(where: { $0.id == id }) { commands[index].isOn = on }
        for index in results.indices where results[index].command.id == id {
            let result = results[index]
            var command = result.command
            command.isOn = on
            results[index] = RankedPaletteCommand(command: command, score: result.score, titleMatches: result.titleMatches)
        }
    }

    private mutating func remember(_ command: PaletteCommand) {
        guard command.kind != .clipboard, command.kind != .answer else { return }
        recents = Array(([command.id] + recents.filter { $0 != command.id }).prefix(Self.recentLimit))
    }

    /// A copy with clipboard entries, thumbnails and copy counts removed, so a departing snapshot hides them if
    /// screen sharing begins while the panel is closing.
    func hidingClipboard() -> CommandPaletteStateMachine {
        var copy = self
        var map: [Int: Int] = [:]
        var kept: [RankedPaletteCommand] = []
        for (index, result) in results.enumerated() {
            var command = result.command
            if command.kind == .clipboard || command.id == "stablebar:clearClipboard" { continue }
            if command.id == "stablebar:clipboard" { command.subtitle = nil }
            map[index] = kept.count
            kept.append(RankedPaletteCommand(command: command, score: result.score, titleMatches: result.titleMatches))
        }
        copy.commands = commands.compactMap { command in
            if command.kind == .clipboard || command.id == "stablebar:clearClipboard" { return nil }
            guard command.id == "stablebar:clipboard" else { return command }
            var sanitized = command
            sanitized.subtitle = nil
            return sanitized
        }
        copy.results = kept
        copy.sections = sections.compactMap { group in
            let indices = group.range.compactMap { map[$0] }
            guard let first = indices.first, let last = indices.last else { return nil }
            return Group(section: group.section, range: first..<(last + 1))
        }
        copy.selection = selection.flatMap { map[$0] }
        return copy
    }

    private mutating func close() -> [Effect] {
        guard mode == .open else { return [] }
        mode = .closed
        query = ""
        commands = []
        results = []
        sections = []
        selection = nil
        chip = 0
        flipped = [:]
        flipGeneration = [:]
        inFlightFlips = [:]
        errors = [:]
        isLoading = false
        return [.hide]
    }
}
