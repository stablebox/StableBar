import Foundation

/// The emoji the command palette finds by name: those Unicode draws as emoji, the pictographs it draws as text unless
/// asked otherwise, and the flags of the ISO regions, named as Unicode and English name them.
enum PaletteEmoji {
    private struct Emoji {
        let emoji: String
        let name: String
        let words: [String]
    }

    private static let catalog: [Emoji] = {
        var catalog: [Emoji] = []
        // Every emoji is in the first two planes; ASCII's emoji are its digits, # and *.
        for value in UInt32(0x80)...0x1FFFF {
            guard let scalar = Unicode.Scalar(value) else { continue }
            let properties = scalar.properties
            guard properties.isEmoji, !properties.isEmojiModifier else { continue }
            let name = properties.name!.lowercased()
            // Regional indicators only make sense in pairs, as flags; hair components only after a person.
            guard !name.hasPrefix("regional indicator"), !name.hasPrefix("emoji component") else { continue }
            let emoji = properties.isEmojiPresentation ? String(scalar) : String(scalar) + "\u{FE0F}"
            catalog.append(Emoji(emoji: emoji, name: name, words: words(name)))
        }
        let english = Locale(identifier: "en")
        // The other ISO regions are numbered groups, such as 150 for Europe.
        for region in Locale.Region.isoRegions where region.identifier.count == 2 {
            let flag = String(String.UnicodeScalarView(region.identifier.unicodeScalars.map { Unicode.Scalar($0.value + 0x1F1E6 - 0x41)! }))
            let name = "flag " + english.localizedString(forRegionCode: region.identifier)!
            catalog.append(Emoji(emoji: flag, name: name, words: words(name)))
        }
        return catalog
    }()

    /// The emoji whose name has a word starting with each word of `query`, at most `limit`: a name that is the query,
    /// then names that have each word whole, then shorter names first.
    static func matches(_ query: String, limit: Int) -> [(emoji: String, name: String)] {
        let wanted = words(query)
        func rank(_ emoji: Emoji) -> Int {
            if emoji.words == wanted { return 0 }
            return wanted.allSatisfy(emoji.words.contains) ? 1 : 2
        }
        return catalog
            .filter { emoji in wanted.allSatisfy { word in emoji.words.contains { $0.hasPrefix(word) } } }
            .map { (emoji: $0, rank: rank($0)) }
            .sorted { $0.rank != $1.rank ? $0.rank < $1.rank : $0.emoji.name.count < $1.emoji.name.count }
            .prefix(limit)
            .map { (emoji: $0.emoji.emoji, name: $0.emoji.name) }
    }

    /// The words of `text` in lowercase without accents, split at anything but letters and digits, such as the hyphen
    /// of Guinea-Bissau.
    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }
}
