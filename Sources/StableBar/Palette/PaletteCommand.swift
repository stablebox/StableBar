import Foundation

/// Something the command palette can do: a menu item of the app in front, a menu bar item, a window or app to switch to,
/// an app to open, a docked app, a quick toggle, a sound action or a widget's popup. Its owner keeps what running
/// it does, by `id`.
struct PaletteCommand: Identifiable, Equatable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case menu, menuBarItem, window, app, dockedApp, toggle, audio, popup, reflex, stableBar, clipboard
        /// What the palette works out from the query, such as a sum or a conversion.
        case answer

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
            }
        }

        /// What Return does to a command of this kind, as the palette's footer says.
        var action: String {
            switch self {
            case .clipboard: "Paste"
            case .answer: "Copy"
            case .app, .window: "Switch"
            case .popup, .dockedApp: "Open"
            default: "Run"
            }
        }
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
    /// The answer a `.answer` row shows, copies and pastes.
    var answer: PaletteAnswer?
    /// What Return does to it when that isn't its kind's, such as Open for an app that isn't running.
    var verb: String?
    /// Whether it's listed before anything is typed.
    enum Listing: Sendable { case always, whenRecent, never }
    /// An app that isn't running is listed before typing only when run lately, so the many installed apps don't crowd
    /// out the rest; Quit StableBar never is, so Return on an empty search can't quit.
    var listedBeforeTyping = Listing.always

    var action: String { verb ?? kind.action }

    /// The menu path and title, as the palette shows a menu item: File › Export….
    var pathTitle: String { (path + [title]).joined(separator: " › ") }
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
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let recency = Dictionary(recents.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        if let shortcut = PaletteShortcutQuery(trimmed) {
            let matching = commands.enumerated().filter { shortcut.matches($0.element.shortcut) }.sorted { lhs, rhs in
                if lhs.element.isEnabled != rhs.element.isEnabled { return lhs.element.isEnabled }
                let left = recency[lhs.element.id] ?? .max, right = recency[rhs.element.id] ?? .max
                return left != right ? left < right : lhs.offset < rhs.offset
            }.map(\.element)
            if !matching.isEmpty {
                let ids = Set(matching.map(\.id))
                let found = matching.map { RankedPaletteCommand(command: $0, score: .max, titleMatches: []) }
                return Array((found + fuzzyRank(commands.filter { !ids.contains($0.id) }, trimmed, recency)).prefix(limit))
            }
        }
        guard !trimmed.isEmpty else {
            let recent = commands.filter { recency[$0.id] != nil && $0.listedBeforeTyping != .never }
                .sorted { recency[$0.id]! < recency[$1.id]! }
            let rest = commands.filter { recency[$0.id] == nil && $0.listedBeforeTyping == .always }
            let listed = recent + rest
            return (listed.filter(\.isEnabled) + listed.filter { !$0.isEnabled }).prefix(limit)
                .map { RankedPaletteCommand(command: $0, score: 0, titleMatches: []) }
        }
        return Array(fuzzyRank(commands, trimmed, recency).prefix(limit))
    }

    private static func fuzzyRank(_ commands: [PaletteCommand], _ trimmed: String, _ recency: [String: Int]) -> [RankedPaletteCommand] {
        var ranked: [(RankedPaletteCommand, Int)] = []
        for (order, command) in commands.enumerated() {
            let title = FuzzyMatcher.match(trimmed, in: command.title)
            var score = title?.score
            if !command.path.isEmpty, let path = FuzzyMatcher.match(trimmed, in: command.pathTitle) {
                score = max(score ?? .min, path.score - 4)
            }
            for keyword in command.keywords {
                if let match = FuzzyMatcher.match(trimmed, in: keyword) { score = max(score ?? .min, match.score - 8) }
            }
            if let subtitle = command.subtitle, let match = FuzzyMatcher.match(trimmed, in: subtitle) {
                score = max(score ?? .min, match.score - 14)
            }
            guard var total = score else { continue }
            if let recent = recency[command.id] { total += max(0, 24 - 3 * recent) }
            if !command.isEnabled { total -= 40 }
            ranked.append((RankedPaletteCommand(command: command, score: total, titleMatches: title?.indices ?? []), order))
        }
        ranked.sort { lhs, rhs in
            if lhs.0.score != rhs.0.score { return lhs.0.score > rhs.0.score }
            if lhs.0.command.title.count != rhs.0.command.title.count { return lhs.0.command.title.count < rhs.0.command.title.count }
            return lhs.1 < rhs.1
        }
        return ranked.map(\.0)
    }

    /// The commands whose title or keywords contain every word of `query`, in their own order, at most `limit`: the
    /// clipboard history's search, where the newest copy comes first and a long text would match any letters in order.
    static func filter(_ commands: [PaletteCommand], query: String, limit: Int) -> [RankedPaletteCommand] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return commands.lazy.filter { command in
            words.allSatisfy { word in
                // NSString searches a long text, such as a whole copy, many times faster than String does.
                command.title.range(of: word, options: options) != nil
                    || command.keywords.contains { ($0 as NSString).range(of: word, options: options).location != NSNotFound }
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
}
