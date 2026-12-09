import Foundation

/// Scores how well a typed query matches a title, as the command palette ranks its commands. The query's characters
/// must appear in order, ignoring case, accents and spaces; matches at the start, at the start of words and in runs score
/// higher, and a shorter title wins a tie.
enum FuzzyMatcher {
    struct Match: Equatable, Sendable {
        let score: Int
        /// The matched characters' positions in the title, to highlight.
        let indices: [Int]
    }

    static func match(_ query: String, in candidate: String) -> Match? {
        let typed = query.filter { !$0.isWhitespace }
        let wanted = typed.map(fold)
        guard !wanted.isEmpty else { return Match(score: 0, indices: []) }
        let characters = Array(candidate)
        let lower = characters.map(fold)
        guard wanted.count <= lower.count else { return nil }
        let starts = wordStarts(characters)
        // Each way of placing the characters can win: at word starts, as early as they come, or in runs from any place
        // the first one appears.
        let placements = Placement.allCases.compactMap { indices(of: wanted, in: lower, starts: starts, placement: $0) }
            + runs(of: wanted, in: lower)
        return placements.map { Match(score: score($0, typed: Array(typed), characters: characters, starts: starts), indices: $0) }
            .max { $0.score < $1.score }
    }

    /// `character` without case or accents, so `e` finds `É`. Most characters are ASCII, which need no folding.
    private static func fold(_ character: Character) -> String {
        character.isASCII ? character.lowercased() : String(character).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Whether each character begins a word: the first, one after a space or punctuation, or a capital after a lowercase
    /// letter.
    static func wordStarts(_ characters: [Character]) -> [Bool] {
        characters.indices.map { index in
            guard index > 0 else { return true }
            let previous = characters[index - 1], character = characters[index]
            if !(previous.isLetter || previous.isNumber) { return character.isLetter || character.isNumber }
            return previous.isLowercase && character.isUppercase
        }
    }

    private enum Placement: CaseIterable {
        case wordStarts, earliest
    }

    /// For each place the first character appears, the placement from there that takes the next character right after
    /// the last whenever it can, so a run later in the title isn't missed for an earlier, broken one.
    private static func runs(of wanted: [String], in lower: [String]) -> [[Int]] {
        lower.indices.filter { lower[$0] == wanted[0] }.compactMap { first in
            var found = [first]
            for character in wanted.dropFirst() {
                let next = found[found.count - 1] + 1
                guard next < lower.count, let index = lower[next...].firstIndex(of: character) else { return nil }
                found.append(index)
            }
            return found
        }
    }

    private static func indices(of wanted: [String], in lower: [String], starts: [Bool], placement: Placement) -> [Int]? {
        var found: [Int] = []
        var from = 0
        for (position, character) in wanted.enumerated() {
            guard var index = lower[from...].firstIndex(of: character) else { return nil }
            // A later word start is taken only when the rest still matches after it.
            let jumps = placement == .wordStarts
            if jumps, !starts[index],
               let start = lower.indices[index...].first(where: { starts[$0] && lower[$0] == character }),
               follows(Array(wanted[(position + 1)...]), in: lower, from: start + 1) {
                index = start
            }
            found.append(index)
            from = index + 1
        }
        return found
    }

    private static func follows(_ wanted: [String], in lower: [String], from: Int) -> Bool {
        var index = from
        for character in wanted {
            guard index < lower.count, let found = lower[index...].firstIndex(of: character) else { return false }
            index = found + 1
        }
        return true
    }

    private static func score(_ indices: [Int], typed: [Character], characters: [Character], starts: [Bool]) -> Int {
        var score = 0
        for (position, index) in indices.enumerated() {
            score += 1
            if starts[index] { score += 8 }
            if position > 0, indices[position - 1] + 1 == index { score += 6 }
            if position < typed.count, characters[index] == typed[position] { score += 1 }
        }
        if indices.first == 0 { score += 12 }
        if let first = indices.first, let last = indices.last, last - first + 1 == indices.count { score += 10 }
        score -= min(indices.first ?? 0, 12) / 2
        score -= characters.count / 12
        return score
    }
}
