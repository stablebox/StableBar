import Foundation

/// The command palette's search: whether it's turned on and open, and on what, everything or the clipboard history,
/// what's typed, the commands its sources found, which result is selected and the commands run lately. Searching
/// everything, a query that is a sum, a conversion, a number in another base or a color pins its answer first, which
/// Return copies and ⌘Return pastes, with Tab cycling its notations when it offers several; one that says it's a timer,
/// a reminder or an idea pins what Later would keep, which Return saves, and one about something kept there, such as
/// "push the call to friday", pins the change, which Return makes. Remaining results are
/// grouped into sections ordered by their best match, so ↓ always steps straight down the list: the favorites before
/// anything is typed, apps and commands, the files Spotlight found, and the commands that take the search itself. An
/// alias finds its command first, and with a space after it starts typing what the command asks for; `=` lists the
/// answers copied lately. ⌘K lists what else the selected command does. A switch flips in place and keeps the palette
/// open; one that fails reverts and says why on its row. A command chosen runs once the panel is gone; a menu item or a
/// paste waits a moment more, so the app in front has the keyboard back, and opening the palette again before then drops
/// it. A question for an agent keeps the palette open on its reply. Its owner, `CommandPalette`, shows and hides the
/// panel, gathers the commands, says when the panel is gone and runs the command.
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
        case favorites
        /// The commands run often and lately, before anything is typed.
        case suggestions
        case apps
        case commands
        case shelf
        case files
        /// The commands that take the search itself.
        case fallbacks

        var title: String {
            switch self {
            case .favorites: "Favorites"
            case .suggestions: "Suggestions"
            case .apps: "Apps & Windows"
            case .commands: "Commands"
            case .shelf: "Shelf"
            case .files: "Files"
            case .fallbacks: "Use With"
            }
        }
    }

    /// A contiguous slice of `results` belonging to one section, in displayed order.
    struct Group: Equatable, Sendable {
        let section: Section
        let range: Range<Int>

        var count: Int { range.count }
    }

    /// What the query field holds while a command waits for it.
    enum Asking: Equatable, Sendable {
        /// What the command's `argument` asks for, which it then runs with.
        case input(PaletteCommand)
        /// A word that finds the command first.
        case alias(PaletteCommand)
        /// A shortcut that runs the command from any app.
        case hotkey(PaletteCommand)

        var command: PaletteCommand {
            switch self {
            case let .input(command), let .alias(command), let .hotkey(command): command
            }
        }
    }

    /// An agent's answer to a question asked from the palette: nil `text` while it works.
    struct Reply: Equatable, Sendable {
        let agent: String
        let question: String
        var text: String?
        var failure: String?
        /// It failed because the agent isn't signed in, which Return helps with.
        var isSignedOut = false
    }

    /// What ⌘K offers for any command the person can keep: making it a favorite, giving it an alias or a hotkey, and
    /// taking it out of the suggestions.
    enum Personal: String, CaseIterable, Sendable {
        case favorite, unfavorite, alias, unalias, hotkey, unhotkey, forget

        var id: String { "palette:\(rawValue)" }
    }

    enum Event: Equatable {
        /// Opens it on `scope`, or switches to `scope` while it's open on the other.
        case open(Scope)
        case close
        /// Goes back to the search from the clipboard history opened from it, or closes, as Escape does.
        case back
        /// Closes it while it's open on `scope`, else opens it there.
        case toggle(Scope)
        /// Every command found so far; `finished` once every source has answered.
        case commandsLoaded([PaletteCommand], finished: Bool)
        /// Command ids by how often and how lately they ran, the first first.
        case usage([String])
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
        /// Pastes the selected answer or the agent's reply into the app in front, as ⌘Return does, or runs the
        /// selected command.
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
        case configure(limit: Int, enabled: Bool, favorites: [String] = [], aliases: [String: String] = [:],
                       hotkeys: Set<String> = [], searchesFiles: Bool = false, suggestions: Int = 8)
        /// Opens ⌘K's list of the selected command's actions, or closes it.
        case toggleActions
        /// Moves the selection in the list of actions by this many rows, wrapping around.
        case moveAction(Int)
        /// Runs the selected command's action with this id, from its list or by its shortcut.
        case chooseAction(String)
        /// Starts typing what the command with this id asks for, as Tab on its row and its hotkey do.
        case startInput(String)
        /// Goes back to the search from typing a command's input, alias or hotkey, or from an agent's answer.
        case stopInput
        /// The files Spotlight found named like this query.
        case filesFound(String, [PaletteCommand])
        /// The exchange rates that currency conversions use.
        case ratesLoaded(PaletteRates)
        /// The exchange rates couldn't be fetched, so conversions don't ask again until the palette next opens.
        case ratesFailed
        /// Lists only the clipboard history's copies of the next kind, or of the one before, as Tab and ⇧Tab do, from
        /// every kind through each one and back.
        case filterClipboard(Int)
        /// What a sentence for Later is read with, and what it can be about.
        case laterContext(LaterContext, LaterContents)
        /// The agent's answer, or why it couldn't give one.
        case replied(String)
        case replyFailed(String, isSignedOut: Bool)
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
        /// Keeps the text for later, as this reading.
        case saveForLater(String, LaterReading)
        /// Does what the text asks of what's kept for later.
        case askLater(String, LaterRequest)
        /// Puts the text on the clipboard, and pastes it into the app in front when `pasting`.
        case put(String, pasting: Bool)
        /// Puts the time of the world clock's place at this index on the clipboard.
        case copyClock(Int)
        /// Sets the switch of the command with this id, now showing `on`, tagged with its flip `generation`.
        case flip(String, on: Bool, generation: Int)
        /// Runs the command's action with this id.
        case perform(PaletteCommand, String)
        /// Adds the command to the favorites, or takes it out.
        case favorite(PaletteCommand, Bool)
        /// Gives the command this alias, or takes its alias away.
        case alias(PaletteCommand, String?)
        /// Gives the command this hotkey, as `HotKeyShortcut` reads it, or takes its hotkey away.
        case hotkey(PaletteCommand, String?)
        /// Asks Spotlight for files named like this.
        case searchFiles(String)
        /// Asks the command's agent its input.
        case ask(PaletteCommand)
        /// Opens Settings › AI assistants, where the person signs in.
        case openAssistants
        /// The command with this id ran, which ranks it higher next time.
        case used(String)
        /// Forgets the runs of the command with this id, which takes it out of the suggestions.
        case forget(String)
        /// Fetches the exchange rates for a currency conversion.
        case loadRates
        /// A dimmed command or busy switch refused activation.
        case edge
    }

    /// The most commands the palette remembers as run lately.
    static let recentLimit = 20
    /// The most answers `=` lists.
    static let historyLimit = 20
    /// How old exchange rates get before a conversion fetches them again.
    static let ratesLast: TimeInterval = 3600
    /// Where a command offered for the search itself gets its id, so it can be listed beside itself.
    static let fallbackPrefix = "fallback:"
    /// The command that keeps what's typed for later, listed while a Later widget is on the bar.
    static let laterID = "later:save"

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
    /// Command ids by how often and how lately they ran, the first first; running one moves it first.
    private(set) var recents: [String]
    private(set) var limit: Int
    /// The number of the answer last copied or pasted, which `ans` stands for; kept only while StableBar runs.
    private(set) var lastAnswer: Double?
    /// The answers copied or pasted lately, the latest first, which `=` lists; kept only while StableBar runs.
    private(set) var history: [PaletteAnswer] = []
    /// Switches flipped during this visit, kept when late sources arrive, cleared when the palette closes.
    private(set) var flipped: [String: Bool] = [:]
    /// Monotonic generation of the latest flip per switch in this visit, so stale failures can't overwrite newer ones.
    private(set) var flipGeneration: [String: Int] = [:]
    /// Switches whose async flip work is still running, by generation, preventing overlapping flips from racing.
    private(set) var inFlightFlips: [String: Int] = [:]
    /// Why a switch couldn't flip during this visit, shown on its row.
    private(set) var errors: [String: String] = [:]
    private(set) var favorites: [String] = []
    /// Command ids by alias.
    private(set) var aliases: [String: String] = [:]
    /// The ids of the commands that have a hotkey.
    private(set) var hotkeys: Set<String> = []
    private(set) var searchesFiles = false
    /// How many commands run lately are listed before anything is typed, after the favorites.
    private(set) var suggestions = 8
    /// The command whose input, alias or hotkey the query field holds.
    private(set) var asking: Asking?
    /// The selected row of ⌘K's list of actions while it's open.
    private(set) var actionSelection: Int?
    /// The files Spotlight found for `filesQuery`.
    private(set) var files: [PaletteCommand] = []
    private var filesQuery = ""
    private(set) var reply: Reply?
    /// Kept while StableBar runs.
    private(set) var rates: PaletteRates?
    /// Whether fetching the rates failed since the palette opened.
    private(set) var ratesFailed = false
    /// The kind of copies the clipboard scope lists, or nil for every kind.
    private(set) var clipboardKind: ClipboardHistoryStateMachine.Kind?
    private(set) var laterContext = LaterContext()
    private(set) var laterContents = LaterContents()
    /// Whether Escape goes back to the search, which the clipboard history was opened from.
    private(set) var returnsToSearch = false
    /// Whether the person moved the selection since the search changed, which arriving rates then leave alone.
    private var selectionMoved = false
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
    var answer: PaletteAnswer? {
        results.first.flatMap { $0.command.id == PaletteAnswer.commandID ? $0.command.answer : nil }
    }

    /// Index of the first scrollable list row (1 when a pinned answer sits at 0, else 0).
    var listStartIndex: Int { answer == nil ? 0 : 1 }

    /// Whether the idle world clock header shows below the search field.
    var showsClocks: Bool { scope == .everything && query.isEmpty && answer == nil && asking == nil && clocks > 0 }

    /// Whether Tab / ⌥← / ⌥→ can cycle notation chips right now.
    var canCycleChips: Bool {
        guard selected?.answer != nil, let answer else { return false }
        return answer.choices.count > 1
    }

    /// What ⌘K lists for the selected command.
    var actions: [PaletteCommand.Action] { selected.map(actions(for:)) ?? [] }

    /// What ⌘K lists for `command`: its own actions, then, for one the person can keep, making it a favorite, giving it
    /// an alias or a hotkey, and taking it out of the suggestions.
    func actions(for command: PaletteCommand) -> [PaletteCommand.Action] {
        // A window or an agent's session keeps its id only while it's open, and something on the shelf while it's there,
        // so they can't be kept; nor can the clipboard history's rows, which favorites, aliases and hotkeys don't find.
        guard scope == .everything, ![.clipboard, .answer, .emoji, .file, .window, .shelf].contains(command.kind),
              command.kind != .agent || command.argument != nil, !command.id.hasPrefix(Self.fallbackPrefix) else {
            return command.actions
        }
        let alias = aliases.first { $0.value == command.id }?.key
        let personal: [(Personal, String, String, String?)] = [
            favorites.contains(command.id) ? (.unfavorite, "Remove from Favorites", "star.slash", "⇧⌘F") : (.favorite, "Add to Favorites", "star", "⇧⌘F"),
            alias.map { (.unalias, "Remove Alias “\($0)”", "character.cursor.ibeam", nil) } ?? (.alias, "Set Alias…", "character.cursor.ibeam", nil),
            hotkeys.contains(command.id) ? (.unhotkey, "Remove Hotkey", "keyboard.badge.ellipsis", nil) : (.hotkey, "Set Hotkey…", "keyboard", nil),
        ] + (recents.contains(command.id) && !favorites.contains(command.id)
            ? [(.forget, "Remove from Suggestions", "clock.badge.xmark", nil)] : [])
        return command.actions + personal.map {
            PaletteCommand.Action(id: $0.0.id, title: $0.1, symbol: $0.2, shortcut: $0.3, keepsOpen: true)
        }
    }

    /// Which section an `.everything` command sits in.
    static func section(of command: PaletteCommand) -> Section {
        switch command.kind {
        case .app, .window, .dockedApp, .popup: .apps
        case .agent: command.argument == nil ? .apps : .commands
        case .file: .files
        case .shelf: .shelf
        default: .commands
        }
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case let .open(scope):
            guard mode != .off, mode != .open || scope != self.scope else { return [] }
            let opening = mode != .open
            returnsToSearch = !opening && self.scope == .everything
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
            asking = nil
            actionSelection = nil
            files = []
            filesQuery = ""
            reply = nil
            clipboardKind = nil
            isLoading = true
            return opening ? [.show, .loadCommands] : [.loadCommands]
        case .close:
            return close()
        case .back:
            guard mode == .open, returnsToSearch else { return close() }
            return handle(.open(.everything))
        case let .toggle(scope):
            return handle(mode == .open && scope == self.scope ? .close : .open(scope))
        case let .commandsLoaded(commands, finished):
            guard mode == .open else { return [] }
            self.commands = flipped.isEmpty ? commands : commands.map { command in
                guard let on = flipped[command.id], command.isOn != nil else { return command }
                var command = command
                command.isOn = on
                return command
            }
            isLoading = !finished
            rankKeepingSelection()
            return []
        case let .laterContext(context, contents):
            laterContext = context
            laterContents = contents
            if mode == .open { rankKeepingSelection() }
            return []
        case let .usage(recents):
            self.recents = Array(recents.prefix(Self.recentLimit))
            return []
        case let .queryChanged(query):
            guard mode == .open, query != self.query else { return [] }
            self.query = query
            chip = 0
            actionSelection = nil
            reply = nil
            selectionMoved = false
            if asking == nil, let (command, rest) = aliasedInput(query) {
                asking = .input(command)
                self.query = rest
            }
            rank()
            selection = results.isEmpty ? nil : 0
            return searchFiles() + loadRates()
        case let .move(rows):
            guard mode == .open, actionSelection == nil, !results.isEmpty else { return [] }
            selectionMoved = true
            guard let selection else {
                self.selection = rows > 0 ? 0 : results.count - 1
                return []
            }
            self.selection = ((selection + rows) % results.count + results.count) % results.count
            return []
        case let .page(rows):
            guard mode == .open, actionSelection == nil, !results.isEmpty else { return [] }
            selectionMoved = true
            guard let selection else {
                self.selection = rows == .min ? 0 : rows == .max ? results.count - 1 : (rows > 0 ? 0 : results.count - 1)
                return []
            }
            let (sum, overflow) = selection.addingReportingOverflow(rows)
            self.selection = overflow ? (rows > 0 ? results.count - 1 : 0) : min(max(sum, 0), results.count - 1)
            return []
        case let .select(index):
            guard mode == .open, actionSelection == nil, results.indices.contains(index) else { return [] }
            selection = index
            selectionMoved = true
            return []
        case let .cycleChip(steps):
            guard mode == .open, canCycleChips, let count = answer?.choices.count, count > 1 else { return [] }
            chip = ((chip + steps) % count + count) % count
            return []
        case .submit:
            guard mode == .open else { return [] }
            if let reply {
                if reply.isSignedOut { return close() + [.openAssistants] }
                return reply.text.map { close() + [.put($0, pasting: false)] } ?? []
            }
            if let asking { return submit(asking) }
            guard let selected else { return [] }
            return run(selected)
        case .submitPasting:
            guard mode == .open else { return [] }
            if let reply { return reply.text.map { close() + [.put($0, pasting: true)] } ?? [] }
            if let asking { return submit(asking) }
            guard let selected else { return [] }
            return run(selected, pasting: true)
        case let .choose(id):
            guard mode == .open, let command = results.first(where: { $0.command.id == id })?.command else { return [] }
            if let asking { return submit(asking) }
            return run(command)
        case let .flip(id):
            guard mode == .open, let command = commands.first(where: { $0.id == id }) else { return [] }
            return flip(command)
        case let .copyAnswer(index):
            guard mode == .open, let answer, answer.choices.indices.contains(index) else { return [] }
            if let effects = later(answer) { return effects }
            let chosen = answer.choosing(index)
            remember(chosen)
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
        case let .configure(limit, enabled, favorites, aliases, hotkeys, searchesFiles, suggestions):
            self.limit = max(limit, 1)
            var seen = Set<String>()
            self.favorites = favorites.filter { seen.insert($0).inserted }
            self.aliases = aliases
            self.hotkeys = hotkeys
            self.searchesFiles = searchesFiles
            self.suggestions = suggestions
            guard enabled else {
                // A command chosen just before is dropped with the rest.
                let effects = close()
                mode = .off
                return effects
            }
            if mode == .off { mode = .closed }
            if mode == .open {
                let index = selection
                rankKeepingSelection()
                // A smaller limit that drops the selected command selects the last row instead.
                if selection == nil, let index, !results.isEmpty { selection = min(index, results.count - 1) }
            }
            return []
        case .toggleActions:
            guard mode == .open else { return [] }
            guard actionSelection == nil else {
                actionSelection = nil
                return []
            }
            guard !actions.isEmpty else { return [.edge] }
            actionSelection = 0
            return []
        case let .moveAction(rows):
            guard mode == .open, let actionSelection else { return [] }
            let count = actions.count
            self.actionSelection = ((actionSelection + rows) % count + count) % count
            return []
        case let .chooseAction(id):
            guard mode == .open, let command = selected, let action = actions(for: command).first(where: { $0.id == id }) else { return [] }
            actionSelection = nil
            switch Personal.allCases.first(where: { $0.id == id }) {
            case .favorite: return [.favorite(command, true)]
            case .unfavorite: return [.favorite(command, false)]
            case .alias: return ask(.alias(command))
            case .unalias: return [.alias(command, nil)]
            case .hotkey: return ask(.hotkey(command))
            case .unhotkey: return [.hotkey(command, nil)]
            case .forget:
                recents.removeAll { $0 == command.id }
                rankKeepingSelection()
                return [.forget(command.id)]
            case nil: return action.keepsOpen ? [.perform(command, id)] : close() + [.perform(command, id)]
            }
        case let .startInput(id):
            guard mode == .open, asking == nil, let command = commands.first(where: { $0.id == id }), command.argument != nil,
                  command.isEnabled else { return [] }
            return ask(.input(command))
        case .stopInput:
            guard mode == .open, asking != nil || reply != nil else { return [] }
            asking = nil
            reply = nil
            actionSelection = nil
            query = ""
            rank()
            selection = results.isEmpty ? nil : 0
            return []
        case let .filesFound(query, files):
            guard mode == .open, query == fileSearch else { return [] }
            self.files = files
            filesQuery = query
            rankKeepingSelection()
            return []
        case .ratesFailed:
            ratesFailed = true
            return []
        case let .ratesLoaded(rates):
            self.rates = rates
            guard mode == .open else { return [] }
            let first = selection == 0 && !selectionMoved
            rankKeepingSelection()
            // The answer takes the first row only from a selection the person hasn't moved.
            if first, actionSelection == nil, answer != nil { selection = 0 }
            return []
        case let .filterClipboard(steps):
            guard mode == .open, scope == .clipboard else { return [] }
            let kinds = [nil] + ClipboardHistoryStateMachine.Kind.allCases
            let index = kinds.firstIndex(of: clipboardKind)!
            clipboardKind = kinds[((index + steps) % kinds.count + kinds.count) % kinds.count]
            actionSelection = nil
            rank()
            selection = results.isEmpty ? nil : 0
            return []
        case let .replied(text):
            guard mode == .open, reply != nil else { return [] }
            reply?.text = text
            return []
        case let .replyFailed(message, isSignedOut):
            guard mode == .open, reply != nil else { return [] }
            reply?.failure = message
            reply?.isSignedOut = isSignedOut
            return []
        case .hidden:
            guard case let .closing(command) = mode else { return [] }
            guard [.menu, .clipboard, .snippet, .emoji].contains(command.kind) || command.answer != nil else { return launch(command) }
            mode = .launching(command)
            return [.startLaunchDelay]
        case .launchDelayEnded:
            guard case let .launching(command) = mode else { return [] }
            return launch(command)
        }
    }

    private mutating func launch(_ command: PaletteCommand) -> [Effect] {
        mode = .closed
        if let answer = command.answer {
            remember(answer)
            return [.paste(answer)]
        }
        return (scope == .everything ? remember(command) : []) + [.run(command)]
    }

    /// The query Spotlight is asked about: the search, while it's long enough and is neither an input nor `=`.
    private var fileSearch: String? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard searchesFiles, scope == .everything, asking == nil, trimmed.count >= 2, trimmed != "=", !trimmed.hasPrefix(":") else { return nil }
        return trimmed
    }

    private mutating func searchFiles() -> [Effect] {
        guard let search = fileSearch else {
            files = []
            filesQuery = ""
            return []
        }
        if search != filesQuery { files = [] }
        return [.searchFiles(search)]
    }

    /// Fetches the exchange rates when the search is a currency conversion and they're missing or old.
    private func loadRates() -> [Effect] {
        guard scope == .everything, asking == nil, !ratesFailed, PaletteCurrency.isConversion(query),
              (rates?.fetched.timeIntervalSinceNow ?? -.infinity) < -Self.ratesLast else { return [] }
        return [.loadRates]
    }

    /// The command an alias at the start of `query` names, when it asks for input and a space follows the alias, with
    /// what's typed after the space.
    private func aliasedInput(_ query: String) -> (PaletteCommand, String)? {
        guard scope == .everything, let space = query.firstIndex(of: " "),
              let id = aliases[query[..<space].lowercased()],
              let command = commands.first(where: { $0.id == id && $0.argument != nil && $0.isEnabled }) else { return nil }
        return (command, String(query[query.index(after: space)...]))
    }

    private mutating func ask(_ asking: Asking) -> [Effect] {
        self.asking = asking
        query = ""
        chip = 0
        actionSelection = nil
        rank()
        selection = results.isEmpty ? nil : 0
        return []
    }

    /// Runs the command with what's typed for it, or gives it the alias or hotkey typed.
    private mutating func submit(_ asking: Asking) -> [Effect] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        switch asking {
        case var .input(command):
            guard !text.isEmpty else { return [.edge] }
            command.input = text
            return run(command)
        case let .alias(command):
            guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return [.edge] }
            return close() + [.alias(command, text.lowercased())]
        case let .hotkey(command):
            guard !text.isEmpty else { return [.edge] }
            return close() + [.hotkey(command, text)]
        }
    }

    /// Ranks again after the commands or files changed, keeping the command selected. When a late source pushes it out,
    /// nothing is selected, so Return can't run a command the person didn't see. ⌘K's list closes once what it lists
    /// changed.
    private mutating func rankKeepingSelection() {
        let selectedID = selected?.id
        let listed = !results.isEmpty
        let shownActions = actionSelection.map { _ in actions }
        rank()
        if let selectedID {
            selection = results.firstIndex { $0.command.id == selectedID }
        } else if !listed {
            selection = results.isEmpty ? nil : 0
        }
        if let shownActions, actions != shownActions { actionSelection = nil }
    }

    private mutating func rank() {
        // An agent's answer takes the list's place, so no hidden row answers the keys.
        guard reply == nil else {
            results = []
            sections = []
            return
        }
        guard scope == .everything else {
            let listed = clipboardKind.map { kind in commands.filter { $0.clipboardKind == kind } } ?? commands
            results = PaletteRanking.filter(listed, query: query, limit: limit)
            sections = []
            return
        }
        if let asking {
            var command = asking.command
            command.input = query
            results = [RankedPaletteCommand(command: command, score: .max, titleMatches: [])]
            sections = []
            return
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "=" {
            results = history.enumerated().map { index, answer in
                var command = PaletteCommand(id: "answer:\(index)", title: answer.value, kind: .answer, subtitle: answer.detail,
                                             symbol: answer.kind.symbol)
                command.answer = answer
                return RankedPaletteCommand(command: command, score: 0, titleMatches: [])
            }
            sections = []
            return
        }
        if trimmed.hasPrefix(":"), trimmed.count > 1 {
            results = PaletteEmoji.matches(String(trimmed.dropFirst()), limit: limit).map { emoji, name in
                let command = PaletteCommand(id: "emoji:\(emoji)", title: name.prefix(1).uppercased() + name.dropFirst(), kind: .emoji)
                return RankedPaletteCommand(command: command, score: 0, titleMatches: [])
            }
            sections = []
            return
        }
        if trimmed.isEmpty, rankFavoritesAndSuggestions() { return }
        let answer = PaletteAnswers.evaluate(query, ans: lastAnswer, rates: rates)
            ?? (commands.contains { $0.id == Self.laterID }
                ? PaletteAnswers.later(query, laterContext, laterContents) : nil)
        let commandLimit = answer == nil ? limit : max(limit - 1, 0)
        var ranked = PaletteRanking.rank(commands, query: query, recents: favorites + recents, limit: commandLimit)
        if let id = aliases[trimmed.lowercased()], let command = commands.first(where: { $0.id == id }) {
            ranked.removeAll { $0.command.id == id }
            ranked.insert(RankedPaletteCommand(command: command, score: .max, titleMatches: []), at: 0)
            ranked = Array(ranked.prefix(commandLimit))
        }
        var groups: [Section: [RankedPaletteCommand]] = [:]
        var order: [Section] = []
        for item in ranked {
            let section = Self.section(of: item.command)
            if !order.contains(section) { order.append(section) }
            groups[section, default: []].append(item)
        }
        // Files and the commands that take the search list last, in the order they come.
        if filesQuery == trimmed, !files.isEmpty {
            order.append(.files)
            groups[.files] = files.map { RankedPaletteCommand(command: $0, score: 0, titleMatches: []) }
        }
        if !trimmed.isEmpty {
            order.append(.fallbacks)
            groups[.fallbacks] = commands.filter { $0.isFallback && $0.isEnabled }.map { command in
                let fallback = PaletteCommand(id: Self.fallbackPrefix + command.id, title: command.title, kind: command.kind,
                                              subtitle: command.subtitle, symbol: command.symbol, appIcon: command.appIcon,
                                              verb: command.verb, argument: command.argument, input: trimmed)
                return RankedPaletteCommand(command: fallback, score: 0, titleMatches: [])
            }
        }
        var listed: [RankedPaletteCommand] = []
        listed.reserveCapacity(ranked.count + (answer == nil ? 0 : 1))
        if let answer {
            listed.append(RankedPaletteCommand(command: answer.command, score: .max, titleMatches: []))
        }
        var sections: [Group] = []
        for section in order {
            guard let items = groups[section], !items.isEmpty else { continue }
            let start = listed.count
            listed.append(contentsOf: items)
            sections.append(Group(section: section, range: start..<listed.count))
        }
        results = listed
        self.sections = sections
        if let answer, chip >= answer.choices.count { chip = 0 }
    }

    /// Lists the favorites, then the commands run often and lately, as the list before anything is typed; false while
    /// there are none, which leaves that list to every command listed before typing.
    private mutating func rankFavoritesAndSuggestions() -> Bool {
        let wanted = Set(favorites + recents)
        var byID: [String: PaletteCommand] = [:]
        for command in commands where wanted.contains(command.id) && byID[command.id] == nil { byID[command.id] = command }
        let pinned = favorites.compactMap { byID[$0] }
        // Return on an empty search never runs a command that is never listed before typing, such as Quit StableBar.
        let suggested = recents.filter { !favorites.contains($0) }.compactMap { byID[$0] }
            .filter { $0.isEnabled && $0.listedBeforeTyping != .never }.prefix(suggestions)
        guard !pinned.isEmpty || !suggested.isEmpty else { return false }
        var listed: [RankedPaletteCommand] = []
        var sections: [Group] = []
        for (section, commands) in [(Section.favorites, pinned), (.suggestions, Array(suggested))] where !commands.isEmpty {
            sections.append(Group(section: section, range: listed.count..<listed.count + commands.count))
            listed += commands.map { RankedPaletteCommand(command: $0, score: 0, titleMatches: []) }
        }
        results = listed
        self.sections = sections
        return true
    }

    /// Runs `command`, flips its switch, copies an answer, starts typing what it asks for, or asks its agent; or pastes
    /// an answer once the panel is gone and the app in front has the keyboard.
    private mutating func run(_ command: PaletteCommand, pasting: Bool = false) -> [Effect] {
        guard command.isEnabled else { return [.edge] }
        if command.isOn != nil { return flip(command) }
        if command.argument != nil, command.input == nil { return ask(.input(command)) }
        if let scope = command.opens { return remember(command) + handle(.open(scope)) }
        var command = command
        if command.kind == .agent, let question = command.input {
            asking = nil
            reply = Reply(agent: command.title, question: question)
            rank()
            selection = nil
            return remember(command) + [.ask(command)]
        }
        if let effects = command.answer.flatMap({ later($0) }) { return effects }
        if let answer = command.answer {
            let chosen = command.id == PaletteAnswer.commandID ? answer.choosing(chip) : answer
            guard pasting else {
                remember(chosen)
                return close() + [.copy(chosen)]
            }
            command.answer = chosen
        }
        let effects = close()
        mode = .closing(command)
        return effects
    }

    /// Hands an answer of Later's to it; nil for any other.
    private mutating func later(_ answer: PaletteAnswer) -> [Effect]? {
        let text = query
        return switch answer.later {
        case let .keep(reading): close() + [.saveForLater(text, reading)]
        case let .ask(request): close() + [.askLater(text, request)]
        case nil: nil
        }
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
        return (scope == .everything ? remember(command) : []) + [.flip(command.id, on: !on, generation: generation)]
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

    /// The id of the command a row runs: a row offered for the search runs the command it copies.
    static func commandID(of command: PaletteCommand) -> String {
        command.id.hasPrefix(fallbackPrefix) ? String(command.id.dropFirst(fallbackPrefix.count)) : command.id
    }

    /// Ranks the command higher next time. A row offered for the search doesn't count, so a command run only that way
    /// isn't listed before typing.
    private mutating func remember(_ command: PaletteCommand) -> [Effect] {
        // What keeps its id only while it's open or on the shelf isn't suggested later either.
        guard ![.clipboard, .answer, .emoji, .window, .shelf].contains(command.kind), command.kind != .agent || command.argument != nil,
              !command.id.hasPrefix(Self.fallbackPrefix) else { return [] }
        recents = Array(([command.id] + recents.filter { $0 != command.id }).prefix(Self.recentLimit))
        return [.used(command.id)]
    }

    private mutating func remember(_ answer: PaletteAnswer) {
        if let number = answer.number { lastAnswer = number }
        history = Array(([answer] + history.filter { $0.value != answer.value }).prefix(Self.historyLimit))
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
        asking = nil
        actionSelection = nil
        files = []
        filesQuery = ""
        reply = nil
        clipboardKind = nil
        returnsToSearch = false
        ratesFailed = false
        isLoading = false
        return [.hide]
    }
}
