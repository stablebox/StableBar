import Foundation

/// The command palette's search: whether it's turned on and open, and on what, everything or the clipboard history,
/// what's typed, the commands its sources found, which result is selected and the commands run lately. The results sit
/// on four arms around the search field: the answer to a sum, a conversion, a number in another base or a color to the
/// north, apps and windows to the south, what was copied to the west and commands to the east; the arrows move the focus
/// between them and within them. An answer is listed first and selected, so Return copies it and ⌘Return pastes it. A
/// command chosen runs once the panel is gone and a moment has passed, so the app in front has the keyboard back;
/// opening the palette again before then drops it. A switch flips in place, and the palette stays open; one that fails
/// goes back and says why on its row. While nothing is typed, the north arm shows the time in a few places, whose times
/// it copies. Its owner, `CommandPalette`, shows and hides the panel, gathers the commands, says when the panel is gone
/// and runs the command.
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

    /// Where the focus is: the search field in the middle, or one of the arms around it.
    enum Axis: Equatable, Sendable, CaseIterable {
        /// The search field; Return runs the selected result, the answer when there is one.
        case center
        /// The answer to a sum, a conversion, a base or a color, or the world clock while nothing is typed.
        case north
        /// Apps, windows, docked apps and widget popups, two to a row.
        case south
        /// What was copied, the shelf, and the commands run lately when nothing was copied.
        case west
        /// Menus, menu bar items, toggles, sound, reflexes and StableBar's own commands.
        case east
    }

    enum Direction: Equatable, Sendable {
        case up, down, left, right
    }

    /// Where the search field's caret is, since ← and → leave the field only from its ends.
    struct Caret: Equatable, Sendable {
        var atStart = true
        var atEnd = true
    }

    /// The results on each arm, as indices into `results`, in their order there. The west arm can repeat a command of
    /// another arm: the commands run lately, while nothing was copied.
    struct Arms: Equatable, Sendable {
        /// The answer, when the query has one.
        var north: [Int] = []
        var south: [Int] = []
        var west: [Int] = []
        var east: [Int] = []

        subscript(axis: Axis) -> [Int] {
            switch axis {
            case .north: north
            case .south: south
            case .west: west
            case .east: east
            case .center: []
            }
        }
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
        /// Moves the selection by this many rows, wrapping around: through every result from the center, else within
        /// the arm in focus. ⌃N and ⌃P.
        case move(Int)
        /// Moves the selection by this many rows, stopping at the first and the last, as Page Up and Page Down do;
        /// `Int.min` and `Int.max` go to either end. Within the arm in focus, else through every result.
        case page(Int)
        case select(Int)
        /// An arrow key, which moves the focus between the arms and within them.
        case arrow(Direction, caret: Caret)
        /// Moves the focus to the next arm that shows something, clockwise from the north, or back: Tab and ⇧Tab.
        case cycle(Int)
        /// Moves the focus to an arm, as a click on it does.
        case focus(Axis)
        /// Brings the focus back to the search field, or closes the palette when it's there.
        case escape
        /// Runs the selected command, as Return does, or copies the answer.
        case submit
        /// Pastes the answer into the app in front, as ⌘Return does, or runs the selected command.
        case submitPasting
        /// Runs the command with this id, as a click on its row does.
        case choose(String)
        /// Flips the switch of the command with this id, keeping the palette open.
        case flip(String)
        /// Copies the answer's choice at this index, as a click on its chip does, or the world clock's time there.
        case copyAnswer(Int)
        /// A switch's work succeeded for this flip generation, allowing another flip.
        case flipSucceeded(String, generation: Int)
        /// A switch's work failed with this message for this flip generation, so it goes back to how it was.
        case flipFailed(String, String, generation: Int)
        /// How many places the world clock shows.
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
        /// The focus pushed against the end of an arm, or Return against a dimmed command.
        case edge
    }

    /// The most commands the palette remembers as run lately.
    static let recentLimit = 20
    /// The tiles in each row of the south arm.
    static let southColumns = 2
    /// The commands run lately the west arm shows while nothing was copied.
    static let westRecents = 6

    private(set) var mode = Mode.closed
    private(set) var scope = Scope.everything
    private(set) var query = ""
    private(set) var commands: [PaletteCommand] = []
    /// The answer first, then every listed command, best first; each arm shows its own in this order, at most `limit`
    /// each.
    private(set) var results: [RankedPaletteCommand] = []
    private(set) var arms = Arms()
    /// nil while nothing is listed, or once a late source pushed the selected command out, until the person picks a row.
    private(set) var selection: Int?
    private(set) var axis = Axis.center
    /// The answer's choice selected, or the world clock's place, which Return copies.
    private(set) var chip = 0
    /// How many places the world clock on the north arm shows while nothing is typed; none hides it from the arrows.
    private(set) var clocks: Int
    /// Why a switch's last flip failed, by id, until it's flipped again or the query changes.
    private(set) var errors: [String: String] = [:]
    private(set) var isLoading = false
    /// The switches flipped since the palette opened, by id, which a source answering later still reads as they were.
    private(set) var flipped: [String: Bool] = [:]
    /// The latest flip generation for each switch, incremented monotonically so stale failures never revert newer flips.
    private(set) var flipGeneration: [String: Int] = [:]
    /// Switches whose flip work is still running, by id -> generation; a second flip while running pushes back.
    private(set) var inFlightFlips: [String: Int] = [:]
    private var nextFlip = 0
    /// Command ids, the latest first.
    private(set) var recents: [String]
    private(set) var limit: Int
    /// The number of the answer last copied or pasted, which `ans` stands for; kept only while StableBar runs.
    private(set) var lastAnswer: Double?

    init(recents: [String] = [], limit: Int = 50, enabled: Bool = true, clocks: Int = 0) {
        mode = enabled ? .closed : .off
        self.recents = Array(recents.prefix(Self.recentLimit))
        self.limit = max(limit, 1)
        self.clocks = max(clocks, 0)
    }

    var selected: PaletteCommand? {
        selection.flatMap { results.indices.contains($0) ? results[$0].command : nil }
    }

    /// The answer to the query, listed first and shown on the north arm.
    var answer: PaletteAnswer? {
        arms.north.first.flatMap { results.indices.contains($0) ? results[$0].command.answer : nil }
    }

    /// Where the focus rests: the search field, or the clipboard history in its own scope.
    var home: Axis { scope == .clipboard ? .west : .center }

    /// Whether the north arm shows the world clock: nothing is typed and nothing answered.
    var showsClocks: Bool { scope == .everything && query.isEmpty && answer == nil && clocks > 0 }

    /// What the north arm offers to copy: the answer's choices, or the world clock's places.
    var northCount: Int { answer?.choices.count ?? (showsClocks ? clocks : 0) }

    /// The only arm that shows something for what's typed, whose first result is armed from the search field: Return
    /// runs it, or copies its answer, as if the arm were in focus.
    var soleAvailableArm: Axis? {
        guard scope == .everything, !query.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let shown = [Axis.north, .south, .west, .east].filter(available)
        return shown.count == 1 ? shown[0] : nil
    }

    /// The arm a command sits on.
    static func arm(of command: PaletteCommand) -> Axis {
        switch command.kind {
        case .answer: return .north
        case .app, .window, .dockedApp, .popup: return .south
        case .clipboard: return .west
        case .stableBar where memoryCommands.contains(command.id): return .west
        default: return .east
        }
    }

    /// StableBar's commands about what was copied or dropped, which sit with the copies.
    static let memoryCommands: Set = ["stablebar:clipboard", "stablebar:clearClipboard", "clipboard:access", "stablebar:shelf",
                                      "stablebar:clearShelf"]

    /// Whether an arrow key moves the focus rather than the field's caret: ← and → move the caret until it's at the end
    /// it points to, and always in the clipboard history, whose arm holds the focus.
    func takes(_ direction: Direction, caret: Caret) -> Bool {
        guard mode == .open else { return false }
        switch direction {
        case .up, .down: return true
        case .left, .right:
            if scope == .clipboard { return false }
            guard axis == .center else { return true }
            return direction == .left ? caret.atStart : caret.atEnd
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
            arms = Arms()
            selection = nil
            axis = home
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
            // An arm emptied by a late source gives the focus back.
            if axis != home, !available(axis) { axis = home }
            return []
        case let .queryChanged(query):
            guard mode == .open, query != self.query else { return [] }
            self.query = query
            rank()
            chip = 0
            errors = [:]
            axis = home
            selection = soleAvailableArm.flatMap { arms[$0].first } ?? (results.isEmpty ? nil : 0)
            return []
        case let .move(rows):
            guard mode == .open, !results.isEmpty else { return [] }
            if axis == .north { return [] }
            if axis != .center {
                let arm = arms[axis]
                guard !arm.isEmpty else { return [] }
                guard let position = selection.flatMap({ arm.firstIndex(of: $0) }) else {
                    selection = rows > 0 ? arm[0] : arm[arm.count - 1]
                    return []
                }
                selection = arm[((position + rows) % arm.count + arm.count) % arm.count]
                return []
            }
            guard let selection else {
                selection = rows > 0 ? 0 : results.count - 1
                return []
            }
            self.selection = ((selection + rows) % results.count + results.count) % results.count
            return []
        case let .page(rows):
            guard mode == .open, !results.isEmpty, axis != .north else { return [] }
            let list = axis == .center ? Array(results.indices) : arms[axis]
            guard !list.isEmpty else { return [] }
            guard let position = selection.flatMap({ list.firstIndex(of: $0) }) else {
                selection = rows == .min ? list[0] : rows == .max ? list[list.count - 1] : (rows > 0 ? list[0] : list[list.count - 1])
                return []
            }
            let (sum, overflow) = position.addingReportingOverflow(rows)
            selection = list[overflow ? (rows > 0 ? list.count - 1 : 0) : min(max(sum, 0), list.count - 1)]
            return []
        case let .select(index):
            guard mode == .open, results.indices.contains(index) else { return [] }
            selection = index
            if axis != .center, axis != .north, !arms[axis].contains(index) { axis = Self.arm(of: results[index].command) }
            return []
        case let .arrow(direction, caret):
            guard takes(direction, caret: caret) else { return [] }
            return arrow(direction)
        case let .cycle(steps):
            guard mode == .open, scope == .everything else { return [] }
            let order: [Axis] = [.center, .north, .east, .south, .west].filter { $0 == .center || available($0) }
            let current = order.firstIndex(of: axis) ?? 0
            return focus(order[((current + steps) % order.count + order.count) % order.count])
        case let .focus(axis):
            guard mode == .open, axis == home || available(axis) else { return [] }
            return focus(axis)
        case .escape:
            guard mode == .open else { return [] }
            guard axis == home else { return focus(home) }
            return close()
        case .submit:
            guard mode == .open else { return [] }
            if axis == .north { return copy(chip) }
            guard let selected else { return [] }
            return run(selected)
        case .submitPasting:
            guard mode == .open else { return [] }
            if axis == .north {
                if let answer, answer.choices.indices.contains(chip), let index = arms.north.first {
                    return run(results[index].command, pasting: true)
                }
                return copy(chip)
            }
            guard let selected else { return [] }
            return run(selected, pasting: true)
        case let .choose(id):
            guard mode == .open, let command = results.first(where: { $0.command.id == id })?.command else { return [] }
            return run(command)
        case let .flip(id):
            guard mode == .open, let command = commands.first(where: { $0.id == id }) else { return [] }
            return flip(command)
        case let .copyAnswer(index):
            guard mode == .open else { return [] }
            return copy(index)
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
            if answer == nil, chip >= clocks { chip = 0 }
            if axis == .north, !available(.north) { return focus(home) }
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
            if scope == .everything { remember(command) }
            return [.run(command)]
        }
    }

    /// Whether an arm shows something the focus can land on.
    func available(_ axis: Axis) -> Bool {
        switch axis {
        case .center: true
        case .north: northCount > 0
        case .south, .west, .east: !arms[axis].isEmpty
        }
    }

    private mutating func arrow(_ direction: Direction) -> [Effect] {
        switch axis {
        case .center:
            let target: Axis = switch direction {
            case .up: .north
            case .down: .south
            case .left: .west
            case .right: .east
            }
            // With one arm showing something, its first result is already armed, so ↓ steps past it as in a list.
            if direction == .down, let sole = soleAvailableArm, sole != .north {
                let effects = focus(sole)
                _ = arrow(.down)
                return effects
            }
            return available(target) ? focus(target) : [.edge]
        case .north:
            let count = northCount
            guard count > 0 else { return focus(.center) }
            switch direction {
            case .down: return focus(.center)
            case .up: return [.edge]
            case .left, .right:
                guard count > 1 else { return [.edge] }
                let step = direction == .right ? 1 : -1
                chip = ((chip + step) % count + count) % count
                return []
            }
        case .south:
            let arm = arms.south, columns = Self.southColumns
            guard let position = selection.flatMap({ arm.firstIndex(of: $0) }) else { return focus(.south) }
            let next: Int? = switch direction {
            case .up: position >= columns ? position - columns : nil
            case .down: position + columns < arm.count ? position + columns
                : position / columns < (arm.count - 1) / columns ? arm.count - 1 : nil
            case .left: position % columns > 0 ? position - 1 : nil
            case .right: position % columns < columns - 1 && position + 1 < arm.count ? position + 1 : nil
            }
            if let next {
                selection = arm[next]
                return []
            }
            return direction == .up ? focus(.center) : [.edge]
        case .west, .east:
            let back: Direction = axis == .west ? .right : .left
            if direction == back { return scope == .clipboard ? [.edge] : focus(.center) }
            guard direction == .up || direction == .down else { return [.edge] }
            let arm = arms[axis]
            guard let position = selection.flatMap({ arm.firstIndex(of: $0) }) else { return focus(axis) }
            let next = position + (direction == .down ? 1 : -1)
            // The only arm showing something reads as one list with the field above it.
            if next < 0, soleAvailableArm == axis { return focus(.center) }
            guard arm.indices.contains(next) else { return [.edge] }
            selection = arm[next]
            return []
        }
    }

    /// Moves the focus to `axis`, keeping the selected command when it's on that arm, else selecting the arm's first;
    /// back in the middle, the best match is selected again.
    private mutating func focus(_ axis: Axis) -> [Effect] {
        self.axis = axis
        switch axis {
        case .center:
            selection = soleAvailableArm.flatMap { arms[$0].first } ?? (results.isEmpty ? nil : 0)
        case .north:
            if let answer = arms.north.first { selection = answer }
        case .south, .west, .east:
            let arm = arms[axis]
            if let selection, arm.contains(selection) { break }
            selection = arm.first
        }
        return []
    }

    private mutating func rank() {
        guard scope == .everything else {
            results = PaletteRanking.filter(commands, query: query, limit: limit)
            arms = Arms(west: Array(results.indices))
            return
        }
        // The copies are searched for every word, as their own scope does, since a fuzzy match would find any long text.
        let copies = commands.filter { $0.kind == .clipboard }
        let rest = copies.isEmpty ? commands : commands.filter { $0.kind != .clipboard }
        var counts: [Axis: Int] = [:]
        var listed: [RankedPaletteCommand] = []
        if let answer = PaletteAnswers.evaluate(query, ans: lastAnswer) {
            listed.append(RankedPaletteCommand(command: answer.command, score: .max, titleMatches: []))
        }
        for result in PaletteRanking.rank(rest, query: query, recents: recents, limit: .max) {
            let arm = Self.arm(of: result.command)
            guard counts[arm, default: 0] < limit else { continue }
            counts[arm, default: 0] += 1
            listed.append(result)
        }
        results = listed + PaletteRanking.filter(copies, query: query, limit: max(limit - counts[.west, default: 0], 0))
        var arms = Arms()
        for (index, result) in results.enumerated() {
            switch Self.arm(of: result.command) {
            case .north: arms.north.append(index)
            case .south: arms.south.append(index)
            case .west: arms.west.append(index)
            default: arms.east.append(index)
            }
        }
        if arms.west.isEmpty, query.trimmingCharacters(in: .whitespaces).isEmpty, !recents.isEmpty {
            let recent = Set(recents.prefix(Self.westRecents))
            arms.west = Array(results.indices.filter { recent.contains(results[$0].command.id) }.prefix(Self.westRecents))
        }
        self.arms = arms
    }

    /// Copies the answer's choice at `index`, or the time of the world clock's place there.
    private mutating func copy(_ index: Int) -> [Effect] {
        guard let answer else {
            guard showsClocks, (0..<clocks).contains(index) else { return [] }
            return close() + [.copyClock(index)]
        }
        guard answer.choices.indices.contains(index) else { return [] }
        let chosen = answer.choosing(index)
        if let number = chosen.number { lastAnswer = number }
        return close() + [.copy(chosen)]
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
        // A copy is pasted from its own arm, and an answer copied, rather than remembered among the commands.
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
        copy.arms = Arms(north: arms.north.compactMap { map[$0] },
                         south: arms.south.compactMap { map[$0] },
                         west: arms.west.compactMap { map[$0] },
                         east: arms.east.compactMap { map[$0] })
        copy.selection = selection.flatMap { map[$0] }
        if copy.scope == .everything, copy.axis == .west, copy.arms.west.isEmpty { copy.axis = .center }
        return copy
    }

    private mutating func close() -> [Effect] {
        guard mode == .open else { return [] }
        mode = .closed
        query = ""
        commands = []
        results = []
        arms = Arms()
        selection = nil
        axis = .center
        chip = 0
        flipped = [:]
        flipGeneration = [:]
        inFlightFlips = [:]
        errors = [:]
        isLoading = false
        return [.hide]
    }
}
