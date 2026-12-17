import Foundation

/// Whether what's typed in any app ends with a snippet's keyword, which is then swapped for the snippet. It keeps the
/// last characters typed, as many as the longest keyword; a click, a navigation key, a shortcut, Return, Escape or
/// another app in front starts the typing over. Its owner watches the keys and maps each through `event`.
struct SnippetExpansionStateMachine: StateMachine, Equatable {
    enum Event: Equatable {
        case typed(String)
        case deleted
        /// A click, a navigation key, a shortcut, Return, Escape or another app in front.
        case interrupted
    }

    enum Effect: Equatable {
        /// Delete the keyword's characters and paste its snippet.
        case expand(String)
    }

    let keywords: Set<String>
    private let longest: Int
    private(set) var typed = ""

    init(keywords: Set<String>) {
        self.keywords = keywords
        longest = keywords.map(\.count).max() ?? 0
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case let .typed(characters):
            typed = String((typed + characters).suffix(longest))
            guard let keyword = keywords.filter({ typed.hasSuffix($0) }).max(by: { $0.count < $1.count }) else { return [] }
            typed = ""
            return [.expand(keyword)]
        case .deleted:
            typed = String(typed.dropLast())
            return []
        case .interrupted:
            typed = ""
            return []
        }
    }

    /// What a key press means: `keyCode` is its virtual key code, `flags` its modifier flags as `NSEvent.ModifierFlags`
    /// has them, and `characters` the text it types.
    static func event(keyCode: Int, flags: UInt, characters: String) -> Event {
        guard flags & (commandFlag | controlFlag) == 0, !interrupting.contains(keyCode) else { return .interrupted }
        return keyCode == deleteKey ? .deleted : .typed(characters)
    }

    private static let commandFlag: UInt = 1 << 20
    private static let controlFlag: UInt = 1 << 18
    private static let deleteKey = 51
    /// Return, Enter, Tab, Escape, forward delete, Home, End, Page Up, Page Down and the arrows.
    private static let interrupting: Set = [36, 76, 48, 53, 117, 115, 119, 116, 121, 123, 124, 125, 126]
}
