@testable import StableBar
import Testing

@Test func emojiAreFoundByTheStartOfEachWordOfTheirName() {
    #expect(PaletteEmoji.matches("thumbs", limit: 8).map(\.emoji).contains("👍"))
    #expect(PaletteEmoji.matches("switzerland", limit: 8).first?.emoji == "🇨🇭")
    #expect(PaletteEmoji.matches("flag swi", limit: 8).first?.emoji == "🇨🇭")
    #expect(PaletteEmoji.matches("cote ivoire", limit: 8).first?.emoji == "🇨🇮")
    #expect(PaletteEmoji.matches("umbs", limit: 8).isEmpty)
}

@Test func emojiNamedByTheQueryOrItsWholeWordsComeFirstThenShorterNames() {
    #expect(PaletteEmoji.matches("cat", limit: 2).map(\.emoji) == ["🐈", "🐱"])
    let hearts = PaletteEmoji.matches("heart", limit: 100).map(\.emoji)
    #expect(hearts.first == "💙")
    #expect(hearts.firstIndex(of: "❤️")! < hearts.firstIndex(of: "💕")!)
}
