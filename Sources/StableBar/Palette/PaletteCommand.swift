import Foundation

/// Something the command palette can do: a menu item of the app in front, a menu bar item, a window or app to switch to,
/// an app to open, a docked app, a quick toggle, a sound action or a widget's popup. Its owner keeps what running
/// it does, by `id`.
struct PaletteCommand: Identifiable, Equatable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case menu, menuBarItem, window, app, dockedApp, toggle, audio, popup, reflex, stableBar, clipboard
        /// What the palette works out from the query, such as a sum or a conversion.
        case answer
        /// A file or folder Spotlight found.
        case file
        /// One of the person's own commands, from `commandPalette.commands` or a package.
        case script
        /// Text kept in `commandPalette.snippets`, pasted into the app in front.
        case snippet
        /// Something macOS does: restart, sleep, a System Settings pane, a shortcut, or arranging the window in front.
        case system
        case emoji
        /// A coding agent's session, or a question for an agent.
        case agent
        /// Something on the shelf.
        case shelf

        /// Shown beside a command that has no symbol of its own.
        var symbol: String {
            switch self {
            case .menu: "filemenu.and.selection"
            case .menuBarItem: "menubar.rectangle"
            case .window: "macwindow"
            case .app: "app"
            case .dockedApp: "dock.rectangle"
            case .toggle: "switch.2"
            case .audio: "speaker.wave.2"
            case .popup: "rectangle.portrait.and.arrow.forward"
            case .reflex: "bolt.horizontal"
            case .stableBar: "menubar.dock.rectangle"
            case .clipboard: "doc.on.clipboard"
            case .answer: "equal"
            case .file: "doc"
            case .script: "terminal"
            case .snippet: "text.quote"
            case .system: "gearshape"
            case .emoji: "face.smiling"
            case .agent: "sparkles"
            case .shelf: "tray.full"
            }
        }

        /// What Return does to a command of this kind, as the palette's footer says.
        var action: String {
            switch self {
            case .clipboard, .snippet, .emoji: "Paste"
            case .answer: "Copy"
            case .app, .window, .agent: "Switch"
            case .popup, .dockedApp, .file, .shelf: "Open"
            default: "Run"
            }
        }
    }

    /// Something ⌘K offers to do with a command besides running it, such as Show in Finder.
    struct Action: Equatable, Sendable {
        let id: String
        let title: String
        let symbol: String
        /// The keys that run it without opening the list, as a menu shows them, such as ⇧⌘C.
        var shortcut: String?
        /// Whether the palette stays open after it, as it does for deleting a copy.
        var keepsOpen = false
    }

    let id: String
    let title: String
    let kind: Kind
    /// The menus above a menu item, such as File and Export for File › Export › PDF….
    var path: [String] = []
    /// Where it comes from or its state, such as the window's app or On.
    var subtitle: String?
    /// Its key equivalent as a menu shows it, such as ⇧⌘E.
    var shortcut: String?
    var symbol: String?
    /// More words it's found by, such as "mute" for a microphone toggle.
    var keywords: [String] = []
    var isEnabled = true
    /// The bundle identifier, or the path, of an app whose icon it shows, such as for a window or a menu bar item.
    var appIcon: String?
    /// The clipboard history's entry whose image it shows instead of an icon.
    var clipboardImage: Int?
    /// What a clipboard history entry holds, which Tab filters by.
    var clipboardKind: ClipboardHistoryStateMachine.Kind?
    /// The answer a `.answer` row shows, copies and pastes.
    var answer: PaletteAnswer?
    /// What Return does to it when that isn't its kind's, such as Open for an app that isn't running.
    var verb: String?
    /// The state of a switch it flips in place, keeping the palette open, such as a quick toggle's; nil for a command
    /// that runs once the palette is gone.
    var isOn: Bool?
    /// Whether it's listed before anything is typed.
    enum Listing: Sendable { case always, whenRecent, never }
    /// An app that isn't running is listed before typing only when run lately, so the many installed apps don't crowd
    /// out the rest; Quit StableBar never is, so Return on an empty search can't quit.
    var listedBeforeTyping = Listing.always
    /// What it asks for before it runs, such as Search GitHub for; nil for a command that runs at once.
    var argument: String?
    /// What was typed for its `argument`.
    var input: String?
    /// Offered below the results of any search, which it then runs with.
    var isFallback = false
    /// The search it switches the open palette to instead of running, as the clipboard history's command does.
    var opens: CommandPaletteStateMachine.Scope?
    /// What ⌘K offers besides running it; ⌘Return runs the first.
    var actions: [Action] = []

    var action: String { verb ?? (isOn != nil ? "Toggle" : kind.action) }

    /// The file or folder it stands for, which Quick Look shows.
    var file: URL? {
        switch kind {
        case .file: PaletteFileSearch.url(of: self)
        case .shelf: appIcon.map { URL(fileURLWithPath: $0) }
        default: nil
        }
    }

    /// The emoji an `.emoji` command pastes, which its id ends with.
    var emoji: String { String(id.dropFirst("emoji:".count)) }

    /// The menu path and title, as the palette shows a menu item: File › Export….
    /// The path and the title, to match together. It's never shown, so it's joined with ASCII, which `FuzzyMatcher`
    /// reads much faster than `›`, and scores the same.
    var pathTitle: String { (path + [title]).joined(separator: " > ") }
}

/// A command the palette lists for a query, with where its title matched.
struct RankedPaletteCommand: Equatable, Sendable {
    let command: PaletteCommand
    let score: Int
    let titleMatches: [Int]
}

enum PaletteRanking {
    /// The commands that match `query`, best first, at most `limit`: a match in the title counts most, then in the
    /// menu path, keywords and subtitle; recently run commands rise and disabled ones sink. Without a query, the recent
    /// ones come first and the rest keep their order, with the disabled ones after them all.
    /// A query that is a keyboard shortcut, such as ⌘⇧K or cmd shift k, lists the commands it runs first.
    static func rank(_ commands: [PaletteCommand], query: String, recents: [String], limit: Int) -> [RankedPaletteCommand] {
        guard limit > 0 else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let recency = Dictionary(recents.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        guard !trimmed.isEmpty else {
            var recent: [(command: PaletteCommand, rank: Int)] = []
            if !recency.isEmpty {
                recent.reserveCapacity(min(recency.count, commands.count))
                for command in commands where command.listedBeforeTyping != .never {
                    if let rank = recency[command.id] { recent.append((command, rank)) }
                }
                recent.sort { $0.rank < $1.rank }
            }
            var result: [RankedPaletteCommand] = []
            result.reserveCapacity(min(limit, commands.count))
            for item in recent where item.command.isEnabled {
                result.append(RankedPaletteCommand(command: item.command, score: 0, titleMatches: []))
                if result.count == limit { return result }
            }
            for command in commands where command.isEnabled && command.listedBeforeTyping == .always && recency[command.id] == nil {
                result.append(RankedPaletteCommand(command: command, score: 0, titleMatches: []))
                if result.count == limit { return result }
            }
            for item in recent where !item.command.isEnabled {
                result.append(RankedPaletteCommand(command: item.command, score: 0, titleMatches: []))
                if result.count == limit { return result }
            }
            for command in commands where !command.isEnabled && command.listedBeforeTyping == .always && recency[command.id] == nil {
                result.append(RankedPaletteCommand(command: command, score: 0, titleMatches: []))
                if result.count == limit { return result }
            }
            return result
        }
        if let shortcut = PaletteShortcutQuery(trimmed) {
            let matching = commands.enumerated().filter { shortcut.matches($0.element.shortcut) }.sorted { lhs, rhs in
                if lhs.element.isEnabled != rhs.element.isEnabled { return lhs.element.isEnabled }
                let left = recency[lhs.element.id] ?? .max, right = recency[rhs.element.id] ?? .max
                return left != right ? left < right : lhs.offset < rhs.offset
            }.map(\.element)
            if !matching.isEmpty {
                let found = matching.prefix(limit).map { RankedPaletteCommand(command: $0, score: .max, titleMatches: []) }
                if found.count >= limit { return Array(found) }
                let ids = Set(matching.map(\.id))
                return found + fuzzyRank(commands.filter { !ids.contains($0.id) }, trimmed, recency, limit: limit - found.count)
            }
        }
        return fuzzyRank(commands, trimmed, recency, limit: limit)
    }

    private static func fuzzyRank(_ commands: [PaletteCommand], _ trimmed: String, _ recency: [String: Int],
                                  limit: Int) -> [RankedPaletteCommand] {
        let query = FuzzyMatcher.Query(trimmed)
        let best = query.bestScore
        // Many commands share the same subtitle (every menu item of the front app, "Open app", "Switch to app"),
        // so memoize subtitle scores for this pass.
        var subtitleScores: [String: Int?] = [:]
        // A match keeps its command's place rather than a copy of it, and only the first `limit` get theirs back, since
        // the first letter typed matches most commands. With the title's length, counted once rather than in every
        // comparison of the sort.
        var ranked: [(score: Int, length: Int, order: Int, titleMatches: [Int])] = []
        ranked.reserveCapacity(min(commands.count, 64))
        for (order, command) in commands.enumerated() {
            let title = FuzzyMatcher.mayMatch(query, in: command.title) ? FuzzyMatcher.match(query, in: command.title) : nil
            var score = title?.score
            // Each other field counts for less than the title, so it's matched only when it could still raise the score.
            func raises(_ penalty: Int) -> Bool { score.map { best - penalty > $0 } ?? true }
            // The path is checked in parts, so its joined title is made only for the few that can match.
            if !command.path.isEmpty, raises(4), FuzzyMatcher.mayMatch(query, in: command.path, then: command.title),
               let path = FuzzyMatcher.match(query, in: command.pathTitle) {
                score = max(score ?? .min, path.score - 4)
            }
            for keyword in command.keywords where raises(8) && FuzzyMatcher.mayMatch(query, in: keyword) {
                if let match = FuzzyMatcher.match(query, in: keyword) { score = max(score ?? .min, match.score - 8) }
            }
            if let subtitle = command.subtitle, raises(14) {
                let subtitleScore: Int?
                if let cached = subtitleScores[subtitle] {
                    subtitleScore = cached
                } else {
                    let computed = FuzzyMatcher.mayMatch(query, in: subtitle) ? FuzzyMatcher.match(query, in: subtitle)?.score : nil
                    subtitleScores[subtitle] = computed
                    subtitleScore = computed
                }
                if let subtitleScore { score = max(score ?? .min, subtitleScore - 14) }
            }
            guard var total = score else { continue }
            if let recent = recency[command.id] { total += max(0, 24 - 3 * recent) }
            if !command.isEnabled { total -= 40 }
            ranked.append((total, command.title.count, order, title?.indices ?? []))
        }
        ranked.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.length != rhs.length { return lhs.length < rhs.length }
            return lhs.order < rhs.order
        }
        return ranked.prefix(limit).map { RankedPaletteCommand(command: commands[$0.order], score: $0.score, titleMatches: $0.titleMatches) }
    }

    /// The commands whose title or keywords contain every word of `query`, in their own order, at most `limit`: the
    /// clipboard history's search, where the newest copy comes first and a long text would match any letters in order.
    static func filter(_ commands: [PaletteCommand], query: String, limit: Int) -> [RankedPaletteCommand] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let ascii = words.map(isPrintableASCII)
        func contains(_ text: String, _ index: Int) -> Bool {
            if ascii[index], let found = asciiContains(text, words[index]) { return found }
            // NSString searches a long text, such as a whole copy, many times faster than String does.
            return (text as NSString).range(of: words[index], options: options).location != NSNotFound
        }
        return commands.lazy.filter { command in
            words.indices.allSatisfy { index in
                contains(command.title, index) || command.keywords.contains { contains($0, index) }
            }
        }
        .prefix(limit)
        .map { command in
            let matches = words.flatMap { word -> [Int] in
                guard let range = command.title.range(of: word, options: options) else { return [] }
                let start = command.title.distance(from: command.title.startIndex, to: range.lowerBound)
                return Array(start..<(start + command.title[range].count))
            }
            return RankedPaletteCommand(command: command, score: 0, titleMatches: matches)
        }
    }

    /// Whether `word` is printable ASCII, which `asciiContains` can look for.
    private static func isPrintableASCII(_ word: String) -> Bool {
        !word.isEmpty && word.utf8.allSatisfy { $0 >= 0x20 && $0 < 0x7F }
    }

    /// Whether ASCII `text` holds printable ASCII `word` in any case, which is what a search ignoring case and accents
    /// finds there, with C's search; nil for other text, which NSString searches instead.
    static func asciiContains(_ text: String, _ word: String) -> Bool? {
        guard text.canBeConverted(to: .ascii) else { return nil }
        let length = text.utf8.count
        return text.withCString { pointer -> Bool? in
            // C stops at a NUL, which would hide the rest of the text.
            guard memchr(pointer, 0, length) == nil else { return nil }
            return word.withCString { strcasestr(pointer, $0) != nil }
        }
    }
}
