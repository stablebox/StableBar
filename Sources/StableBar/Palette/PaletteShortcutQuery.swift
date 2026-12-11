import Foundation

/// A keyboard shortcut typed into the palette to find the command it runs, as symbols (⌘⇧K) or words (cmd shift k,
/// opt+cmd+e), with its modifiers in the order macOS menus show them.
struct PaletteShortcutQuery: Equatable, Sendable {
    /// 🌐, ⌃, ⌥, ⇧ and ⌘, in that order.
    let modifiers: String
    /// The key as a menu shows it, such as K, F5, Space or ↩.
    let key: String

    /// Typed as "enter", which can mean keypad Enter, ⌤, as well as Return.
    private var orKeypadEnter = false

    var text: String { modifiers + key }

    private static let order: [Character] = ["🌐", "⌃", "⌥", "⇧", "⌘"]

    private static let modifierWords: [String: Character] = [
        "cmd": "⌘", "command": "⌘", "⌘": "⌘", "shift": "⇧", "⇧": "⇧", "opt": "⌥", "option": "⌥", "alt": "⌥", "⌥": "⌥",
        "ctrl": "⌃", "control": "⌃", "ctl": "⌃", "⌃": "⌃", "fn": "🌐", "🌐": "🌐",
    ]

    private static let keyNames: [String: String] = [
        "space": "Space", "spacebar": "Space", "return": "↩", "enter": "↩", "esc": "⎋", "escape": "⎋", "tab": "⇥",
        "delete": "⌫", "backspace": "⌫", "del": "⌫", "forwarddelete": "⌦", "left": "←", "right": "→", "up": "↑",
        "down": "↓", "pageup": "⇞", "pagedown": "⇟", "home": "↖", "end": "↘",
    ]

    /// The shortcut `text` names: modifiers and then one key, or a function key on its own, such as F5; nil for anything
    /// else, such as a letter, a lone modifier word like "command", or a key's name like "enter", which titles such as
    /// Enter Full Screen use.
    init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Plain single-word searches without modifier symbols, spaces, `+`, or `F1..F20` cannot name a shortcut.
        var hasShortcutCue = false
        for byte in trimmed.utf8 {
            if byte >= 0x80 || byte == 0x20 || byte == 0x09 || byte == 0x2B {
                hasShortcutCue = true
                break
            }
        }
        if !hasShortcutCue {
            guard trimmed.utf8.count >= 2 && trimmed.utf8.count <= 3,
                  let first = trimmed.utf8.first, first == 0x66 || first == 0x46,
                  trimmed.utf8.dropFirst().allSatisfy({ $0 >= 0x30 && $0 <= 0x39 })
            else { return nil }
        }
        // Modifier symbols stand apart from what follows them, so ⌘⇧K reads as ⌘ ⇧ K.
        var spaced = ""
        spaced.reserveCapacity(trimmed.utf8.count + 8)
        for character in trimmed {
            if Self.order.contains(character) {
                spaced += " \(character) "
            } else {
                spaced.append(character)
            }
        }
        // A + joins words, as in cmd+shift+k, unless it's the key itself, last, as in ⌘+ or cmd++.
        let parts = spaced.split { $0.isWhitespace }.flatMap { word -> [String] in
            guard word != "+" else { return ["+"] }
            return word.split(separator: "+").map(String.init) + (word.hasSuffix("++") ? ["+"] : [])
        }
        let words = parts.enumerated().filter { $0.element != "+" || $0.offset == parts.count - 1 }.map(\.element)
        guard let last = words.last, words.count >= 2 || Self.key(last)?.hasPrefix("F") == true && last.count > 1 else { return nil }
        var modifiers = Set<Character>()
        for word in words.dropLast() {
            guard let modifier = Self.modifierWords[word.lowercased()] else { return nil }
            modifiers.insert(modifier)
        }
        guard Self.modifierWords[last.lowercased()] == nil, let key = Self.key(last) else { return nil }
        self.modifiers = String(Self.order.filter(modifiers.contains))
        self.key = key
        orKeypadEnter = last.lowercased() == "enter"
    }

    /// The key a menu shows for `word`: one character, uppercased, or a named key such as F5 or Space.
    private static func key(_ word: String) -> String? {
        if word.count == 1 { return word.uppercased() }
        let lowered = word.lowercased()
        if let named = keyNames[lowered] { return named }
        if lowered.hasPrefix("f"), let number = Int(lowered.dropFirst()), (1...20).contains(number) { return "F\(number)" }
        return nil
    }

    /// Whether `shortcut`, a command's shortcut as its menu shows it, is this one.
    func matches(_ shortcut: String?) -> Bool {
        guard let shortcut else { return false }
        if shortcut == text { return true }
        if orKeypadEnter, shortcut == modifiers + "⌤" { return true }
        // Menu shortcuts built by `MenuCommands.text` are already in canonical modifier order with no spaces or `+`.
        if Self.isCanonical(shortcut) { return false }
        guard let parsed = PaletteShortcutQuery(shortcut), parsed.modifiers == modifiers else { return false }
        return parsed.key == key || orKeypadEnter && parsed.key == "⌤"
    }

    private static func isCanonical(_ shortcut: String) -> Bool {
        var lastOrder = -1
        var index = shortcut.startIndex
        while index < shortcut.endIndex {
            let ch = shortcut[index]
            if let pos = order.firstIndex(of: ch) {
                guard pos > lastOrder else { return false }
                lastOrder = pos
                index = shortcut.index(after: index)
            } else {
                break
            }
        }
        let remainder = shortcut[index...]
        guard !remainder.isEmpty else { return false }
        if remainder.count == 1 {
            let c = remainder.first!
            guard !c.isWhitespace, c != "+" else { return false }
            if c.isASCII { return !c.isLowercase }
            let text = String(c)
            return text.uppercased() == text
        }
        return remainder == "Space" || (remainder.first == "F" && remainder.dropFirst().allSatisfy { $0.isASCII && $0.isNumber })
    }
}
