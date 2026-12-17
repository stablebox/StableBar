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
        /// Original-case ASCII bytes without spaces when `ascii != nil`.
        let typedASCII: [UInt8]?
        /// Non-ASCII fallback characters without spaces, as typed and folded.
        let typedCharacters: [Character]
        let foldedCharacters: [String]
        let bestScore: Int

        init(_ text: String) {
            self.text = text
            var raw: [UInt8] = []
            var lowered: [UInt8] = []
            raw.reserveCapacity(text.utf8.count)
            lowered.reserveCapacity(text.utf8.count)
            var allASCII = true
            for byte in text.utf8 {
                if byte >= 0x80 {
                    allASCII = false
                    break
                }
                if !FuzzyMatcher.isASCIIWhitespace(byte) {
                    raw.append(byte)
                    lowered.append(FuzzyMatcher.lower(byte))
                }
            }
            if allASCII {
                ascii = lowered
                typedASCII = raw
                typedCharacters = []
                foldedCharacters = []
                bestScore = lowered.count * 16 - 6 + 22
            } else {
                ascii = nil
                typedASCII = nil
                let typed = Array(text.filter { !$0.isWhitespace })
                typedCharacters = typed
                foldedCharacters = typed.map(FuzzyMatcher.fold)
                bestScore = typed.count * 16 - 6 + 22
            }
        }
    }

    /// Whether `part` could hold the query's characters in order without allocating a wrapper array.
    static func mayMatch(_ query: Query, in part: String) -> Bool {
        guard let wanted = query.ascii, !wanted.isEmpty else { return true }
        var next = 0
        return advanceMayMatch(wanted, in: part, next: &next)
    }

    /// Whether `parts` followed by `last` could hold the query's characters in order without concatenating arrays.
    static func mayMatch(_ query: Query, in parts: [String], then last: String) -> Bool {
        guard let wanted = query.ascii, !wanted.isEmpty else { return true }
        var next = 0
        for part in parts {
            if advanceMayMatch(wanted, in: part, next: &next) { return true }
        }
        return advanceMayMatch(wanted, in: last, next: &next)
    }

    /// Whether `parts`, read one after another, could hold the query's characters in order: false only when they surely
    /// can't, so `match` is left out for most titles once a few letters are typed. It reads Unicode scalars folded as
    /// `match` folds characters, which can only find more than `match` does.
    static func mayMatch(_ query: Query, in parts: [String]) -> Bool {
        guard let wanted = query.ascii, !wanted.isEmpty else { return true }
        var next = 0
        for part in parts {
            if advanceMayMatch(wanted, in: part, next: &next) { return true }
        }
        return false
    }

    private static func advanceMayMatch(_ wanted: [UInt8], in part: String, next: inout Int) -> Bool {
        let startNext = next
        var sawNonASCII = false
        for byte in part.utf8 {
            if byte >= 0x80 {
                sawNonASCII = true
                break
            }
            if lower(byte) == wanted[next] {
                next += 1
                if next == wanted.count { return true }
            }
        }
        guard sawNonASCII else { return false }
        // Non-ASCII strings fall back to scalar folding from the start of `part` so diacritics and compatibility forms match.
        next = startNext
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
        return false
    }

    /// No title scores more than this for `query`: every character at a word start, right after the last and as typed,
    /// in one run from the first character.
    static func bestScore(for query: Query) -> Int {
        query.bestScore
    }

    fileprivate static func lower(_ byte: UInt8) -> UInt8 {
        byte >= 0x41 && byte <= 0x5A ? byte + 32 : byte
    }

    static func match(_ query: String, in candidate: String) -> Match? {
        match(Query(query), in: candidate)
    }

    /// Matches a pre-parsed `Query` against `candidate`, avoiding repeated query scanning across thousands of commands.
    static func match(_ query: Query, in candidate: String) -> Match? {
        // Titles and queries are mostly ASCII, whose bytes are its characters, apart from a CR LF pair, which is one.
        if let wanted = query.ascii, let typed = query.typedASCII {
            guard !wanted.isEmpty else { return Match(score: 0, indices: []) }
            // The first letter typed matches most titles, so it's scored as the title is read, without its arrays.
            if wanted.count == 1, let match = bestASCII(wanted[0], typed: typed[0], in: candidate) { return match }
            let utf8Count = candidate.utf8.count
            guard wanted.count <= utf8Count else { return nil }
            var characters: [UInt8] = []
            var lowered: [UInt8] = []
            var starts: [Bool] = []
            characters.reserveCapacity(utf8Count)
            lowered.reserveCapacity(utf8Count)
            starts.reserveCapacity(utf8Count)
            var previous: UInt8 = 0
            var allASCII = true
            var index = 0
            for byte in candidate.utf8 {
                if byte >= 0x80 || (previous == 13 && byte == 10) {
                    allASCII = false
                    break
                }
                characters.append(byte)
                lowered.append(lower(byte))
                if index == 0 {
                    starts.append(true)
                } else if !isASCIIAlphanumeric(previous) {
                    starts.append(isASCIIAlphanumeric(byte))
                } else {
                    starts.append((0x61...0x7A).contains(previous) && (0x41...0x5A).contains(byte))
                }
                previous = byte
                index += 1
            }
            if allASCII {
                return bestASCII(wanted: wanted, lower: lowered, typed: typed, characters: characters, starts: starts)
            }
            let typedChars = Array(query.text.filter { !$0.isWhitespace })
            let candidateChars = Array(candidate)
            return best(wanted: typedChars.map(fold), lower: candidateChars.map(fold), typed: typedChars,
                        characters: candidateChars, starts: wordStarts(candidateChars))
        }
        let characters = Array(candidate)
        return best(wanted: query.foldedCharacters, lower: characters.map(fold), typed: query.typedCharacters,
                    characters: characters, starts: wordStarts(characters))
    }

    /// The best place in `candidate` for the one character `target`, typed as `exact`: nil when it isn't there, or when
    /// `candidate` isn't ASCII, which the general path reads.
    private static func bestASCII(_ target: UInt8, typed exact: UInt8, in candidate: String) -> Match? {
        var bestScore = Int.min
        var bestIndex = -1
        var previous: UInt8 = 0
        var index = 0
        for byte in candidate.utf8 {
            if byte >= 0x80 || (previous == 13 && byte == 10) { return nil }
            if lower(byte) == target {
                let start = index == 0 || (isASCIIAlphanumeric(previous)
                    ? (0x61...0x7A).contains(previous) && (0x41...0x5A).contains(byte) : isASCIIAlphanumeric(byte))
                var score = 11 - min(index, 12) / 2
                if start { score += 8 }
                if byte == exact { score += 1 }
                if index == 0 { score += 12 }
                if score > bestScore {
                    bestScore = score
                    bestIndex = index
                }
            }
            previous = byte
            index += 1
        }
        guard bestIndex >= 0 else { return nil }
        return Match(score: bestScore - index / 12, indices: [bestIndex])
    }

    /// Concrete ASCII fast path avoiding generic witness dispatch.
    private static func bestASCII(wanted: [UInt8], lower: [UInt8], typed: [UInt8],
                                  characters: [UInt8], starts: [Bool]) -> Match? {
        let wantedCount = wanted.count
        let lowerCount = lower.count
        guard wantedCount <= lowerCount else { return nil }
        guard let wordPlacement = indicesASCII(of: wanted, in: lower, starts: starts, jumpToWordStarts: true) else { return nil }
        var bestScore = scoreASCII(wordPlacement, typed: typed, characters: characters, starts: starts)
        var bestIndices = wordPlacement

        if let earliestPlacement = indicesASCII(of: wanted, in: lower, starts: starts, jumpToWordStarts: false) {
            let earliestScore = scoreASCII(earliestPlacement, typed: typed, characters: characters, starts: starts)
            if earliestScore > bestScore {
                bestScore = earliestScore
                bestIndices = earliestPlacement
            }
        }

        let firstWanted = wanted[0]
        var runIndices: [Int] = []
        runIndices.reserveCapacity(wantedCount)
        for first in 0..<lowerCount where lower[first] == firstWanted {
            runIndices.removeAll(keepingCapacity: true)
            runIndices.append(first)
            var matchedRun = true
            var cursor = first + 1
            for w in 1..<wantedCount {
                let target = wanted[w]
                var foundAt = -1
                while cursor < lowerCount {
                    if lower[cursor] == target {
                        foundAt = cursor
                        break
                    }
                    cursor += 1
                }
                guard foundAt >= 0 else {
                    matchedRun = false
                    break
                }
                runIndices.append(foundAt)
                cursor = foundAt + 1
            }
            if matchedRun {
                let runScore = scoreASCII(runIndices, typed: typed, characters: characters, starts: starts)
                if runScore > bestScore {
                    bestScore = runScore
                    bestIndices = runIndices
                }
            }
        }
        return Match(score: bestScore, indices: bestIndices)
    }

    private static func indicesASCII(of wanted: [UInt8], in lower: [UInt8], starts: [Bool], jumpToWordStarts: Bool) -> [Int]? {
        let wantedCount = wanted.count
        let lowerCount = lower.count
        var found: [Int] = []
        found.reserveCapacity(wantedCount)
        var from = 0
        for position in 0..<wantedCount {
            let target = wanted[position]
            var index = -1
            var cursor = from
            while cursor < lowerCount {
                if lower[cursor] == target {
                    index = cursor
                    break
                }
                cursor += 1
            }
            guard index >= 0 else { return nil }
            if jumpToWordStarts, !starts[index] {
                var candidate = index + 1
                while candidate < lowerCount {
                    if starts[candidate] && lower[candidate] == target {
                        if followsASCII(wanted, fromWanted: position + 1, in: lower, fromLower: candidate + 1) {
                            index = candidate
                        }
                        break
                    }
                    candidate += 1
                }
            }
            found.append(index)
            from = index + 1
        }
        return found
    }

    private static func followsASCII(_ wanted: [UInt8], fromWanted: Int, in lower: [UInt8], fromLower: Int) -> Bool {
        let wantedCount = wanted.count
        let lowerCount = lower.count
        var cursor = fromLower
        for w in fromWanted..<wantedCount {
            let target = wanted[w]
            var matched = false
            while cursor < lowerCount {
                if lower[cursor] == target {
                    cursor += 1
                    matched = true
                    break
                }
                cursor += 1
            }
            if !matched { return false }
        }
        return true
    }

    private static func scoreASCII(_ indices: [Int], typed: [UInt8], characters: [UInt8], starts: [Bool]) -> Int {
        let count = indices.count
        let typedCount = typed.count
        var score = count
        for position in 0..<count {
            let index = indices[position]
            if starts[index] { score += 8 }
            if position > 0 && indices[position - 1] + 1 == index { score += 6 }
            if position < typedCount && characters[index] == typed[position] { score += 1 }
        }
        let first = indices[0]
        if first == 0 { score += 12 }
        if indices[count - 1] - first + 1 == count { score += 10 }
        score -= min(first, 12) / 2
        score -= characters.count / 12
        return score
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
        guard let wordPlacement = indices(of: wanted, in: lower, starts: starts, placement: .wordStarts) else { return nil }
        var bestScore = score(wordPlacement, typed: typed, characters: characters, starts: starts)
        var bestIndices = wordPlacement

        if let earliestPlacement = indices(of: wanted, in: lower, starts: starts, placement: .earliest) {
            let earliestScore = score(earliestPlacement, typed: typed, characters: characters, starts: starts)
            if earliestScore > bestScore {
                bestScore = earliestScore
                bestIndices = earliestPlacement
            }
        }

        let firstWanted = wanted[0]
        let lowerCount = lower.count
        let wantedCount = wanted.count
        var runIndices: [Int] = []
        runIndices.reserveCapacity(wantedCount)
        for first in 0..<lowerCount where lower[first] == firstWanted {
            runIndices.removeAll(keepingCapacity: true)
            runIndices.append(first)
            var matchedRun = true
            var cursor = first + 1
            for w in 1..<wantedCount {
                let target = wanted[w]
                var foundAt = -1
                while cursor < lowerCount {
                    if lower[cursor] == target {
                        foundAt = cursor
                        break
                    }
                    cursor += 1
                }
                guard foundAt >= 0 else {
                    matchedRun = false
                    break
                }
                runIndices.append(foundAt)
                cursor = foundAt + 1
            }
            if matchedRun {
                let runScore = score(runIndices, typed: typed, characters: characters, starts: starts)
                if runScore > bestScore {
                    bestScore = runScore
                    bestIndices = runIndices
                }
            }
        }
        return Match(score: bestScore, indices: bestIndices)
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

    private static func indices<Folded: Equatable>(of wanted: [Folded], in lower: [Folded], starts: [Bool], placement: Placement) -> [Int]? {
        var found: [Int] = []
        found.reserveCapacity(wanted.count)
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
