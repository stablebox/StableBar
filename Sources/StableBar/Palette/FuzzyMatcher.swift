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

    /// A query read once for the many titles it's matched against.
    struct Query: Sendable {
        let text: String
        /// Its characters without spaces, lowercased, when they're all ASCII; nil otherwise, which `mayMatch` can't check.
        let ascii: [UInt8]?

        init(_ text: String) {
            self.text = text
            let typed = text.unicodeScalars.filter { !$0.properties.isWhitespace }
            ascii = typed.allSatisfy(\.isASCII) ? typed.map { FuzzyMatcher.lower(UInt8($0.value)) } : nil
        }
    }

    /// Whether `parts`, read one after another, could hold the query's characters in order: false only when they surely
    /// can't, so `match` is left out for most titles once a few letters are typed. It reads Unicode scalars folded as
    /// `match` folds characters, which can only find more than `match` does.
    static func mayMatch(_ query: Query, in parts: [String]) -> Bool {
        guard let wanted = query.ascii, !wanted.isEmpty else { return true }
        var next = 0
        for part in parts {
            for scalar in part.unicodeScalars {
                if scalar.isASCII {
                    if lower(UInt8(scalar.value)) == wanted[next] {
                        next += 1
                        if next == wanted.count { return true }
                    }
                    continue
                }
                // É folds to e, as `match` folds it, and a few signs to ASCII, such as the kelvin sign to k.
                for folded in String(scalar).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).unicodeScalars
                where folded.isASCII && lower(UInt8(folded.value)) == wanted[next] {
                    next += 1
                    if next == wanted.count { return true }
                }
            }
        }
        return false
    }

    /// No title scores more than this for `query`: every character at a word start, right after the last and as typed,
    /// in one run from the first character.
    static func bestScore(for query: Query) -> Int {
        let count = query.text.reduce(0) { $1.isWhitespace ? $0 : $0 + 1 }
        return count * 16 - 6 + 22
    }

    fileprivate static func lower(_ byte: UInt8) -> UInt8 {
        byte >= 0x41 && byte <= 0x5A ? byte + 32 : byte
    }

    static func match(_ query: String, in candidate: String) -> Match? {
        // Titles and queries are mostly ASCII, whose bytes are its characters, apart from a CR LF pair, which is one.
        if let typed = ascii(query, whitespace: true), let characters = ascii(candidate, whitespace: false) {
            let filtered = typed.filter { !isASCIIWhitespace($0) }
            return best(wanted: filtered.map(lower), lower: characters.map(lower), typed: filtered, characters: characters,
                        starts: wordStarts(ascii: characters))
        }
        let typed = Array(query.filter { !$0.isWhitespace })
        let characters = Array(candidate)
        return best(wanted: typed.map(fold), lower: characters.map(fold), typed: typed, characters: characters,
                    starts: wordStarts(characters))
    }

    /// `character` without case or accents, so `e` finds `É`. Most characters are ASCII, which need no folding.
    private static func fold(_ character: Character) -> String {
        character.isASCII ? character.lowercased() : String(character).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// The best of the ways to place the query's characters: at word starts, as early as they come, or in runs from any
    /// place the first one appears. `wanted` and `lower` are compared ignoring case, `typed` and `characters` as typed.
    private static func best<Folded: Equatable, Exact: Equatable>(wanted: [Folded], lower: [Folded], typed: [Exact],
                                                                  characters: [Exact], starts: [Bool]) -> Match? {
        guard !wanted.isEmpty else { return Match(score: 0, indices: []) }
        guard wanted.count <= lower.count else { return nil }
        var found: Match?
        for placement in Placement.allCases.compactMap({ indices(of: wanted, in: lower, starts: starts, placement: $0) })
            + runs(of: wanted, in: lower) {
            let candidate = Match(score: score(placement, typed: typed, characters: characters, starts: starts), indices: placement)
            if found.map({ candidate.score > $0.score }) ?? true { found = candidate }
        }
        return found
    }

    /// `text`'s bytes when it's all ASCII without a CR LF pair, which is one character; a query's may hold one, since
    /// its spaces are dropped.
    private static func ascii(_ text: String, whitespace: Bool) -> [UInt8]? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.utf8.count)
        var previous: UInt8 = 0
        for byte in text.utf8 {
            guard byte < 0x80, whitespace || !(previous == 13 && byte == 10) else { return nil }
            bytes.append(byte)
            previous = byte
        }
        return bytes
    }

    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool { byte == 32 || (9...13).contains(byte) }

    private static func isASCIIAlphanumeric(_ byte: UInt8) -> Bool {
        (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
    }

    /// `wordStarts` for ASCII characters.
    static func wordStarts(ascii characters: [UInt8]) -> [Bool] {
        characters.indices.map { index in
            guard index > 0 else { return true }
            let previous = characters[index - 1], character = characters[index]
            if !isASCIIAlphanumeric(previous) { return isASCIIAlphanumeric(character) }
            return (0x61...0x7A).contains(previous) && (0x41...0x5A).contains(character)
        }
    }

    /// Whether each character begins a word: the first, one after a space or punctuation, or a capital after a lowercase
    /// letter.
    static func wordStarts(_ characters: [Character]) -> [Bool] {
        let kinds = characters.map(Kind.init)
        return kinds.indices.map { index in
            guard index > 0 else { return true }
            let previous = kinds[index - 1], character = kinds[index]
            if !previous.alphanumeric { return character.alphanumeric }
            return previous.lowercase && character.uppercase
        }
    }

    /// What `wordStarts` asks of a character, read from its ASCII value when it has one, since Unicode's properties
    /// take most of a match's time.
    private struct Kind {
        let alphanumeric: Bool, lowercase: Bool, uppercase: Bool

        init(_ character: Character) {
            if let value = character.asciiValue {
                lowercase = (0x61...0x7A).contains(value)
                uppercase = (0x41...0x5A).contains(value)
                alphanumeric = lowercase || uppercase || (0x30...0x39).contains(value)
            } else {
                alphanumeric = character.isLetter || character.isNumber
                lowercase = character.isLowercase
                uppercase = character.isUppercase
            }
        }
    }

    private enum Placement: CaseIterable {
        case wordStarts, earliest
    }

    /// For each place the first character appears, the placement from there that takes the next character right after
    /// the last whenever it can, so a run later in the title isn't missed for an earlier, broken one.
    private static func runs<Folded: Equatable>(of wanted: [Folded], in lower: [Folded]) -> [[Int]] {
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

    private static func indices<Folded: Equatable>(of wanted: [Folded], in lower: [Folded], starts: [Bool], placement: Placement) -> [Int]? {
        var found: [Int] = []
        var from = 0
        for (position, character) in wanted.enumerated() {
            guard var index = lower[from...].firstIndex(of: character) else { return nil }
            // A later word start is taken only when the rest still matches after it.
            let jumps = placement == .wordStarts
            if jumps, !starts[index],
               let start = lower.indices[index...].first(where: { starts[$0] && lower[$0] == character }),
               follows(wanted[(position + 1)...], in: lower, from: start + 1) {
                index = start
            }
            found.append(index)
            from = index + 1
        }
        return found
    }

    private static func follows<Folded: Equatable>(_ wanted: ArraySlice<Folded>, in lower: [Folded], from: Int) -> Bool {
        var index = from
        for character in wanted {
            guard index < lower.count, let found = lower[index...].firstIndex(of: character) else { return false }
            index = found + 1
        }
        return true
    }

    private static func score<Exact: Equatable>(_ indices: [Int], typed: [Exact], characters: [Exact], starts: [Bool]) -> Int {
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
