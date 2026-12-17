import AppKit

/// A system-wide shortcut such as `cmd+shift+space`, as Carbon registers it: a virtual key code and Carbon's modifier
/// flags.
struct HotKeyShortcut: Equatable, Sendable {
    static let command: UInt32 = 1 << 8
    static let shift: UInt32 = 1 << 9
    static let option: UInt32 = 1 << 11
    static let control: UInt32 = 1 << 12

    let keyCode: UInt32
    let modifiers: UInt32
    /// As a menu shows it, such as ⇧⌘Space.
    let display: String

    /// Parses modifiers and one key joined with `+`, or written as symbols: `cmd+shift+space`, `ctrl+opt+p`, `⌥⌘K`, `f5`.
    /// A key other than a function key needs ⌘, ⌃ or ⌥, so typing it never goes to the palette by accident.
    init?(_ text: String) {
        var rest = text.trimmingCharacters(in: .whitespaces).lowercased()
        var modifiers: UInt32 = 0
        for (symbol, flag) in [("⌘", Self.command), ("⇧", Self.shift), ("⌥", Self.option), ("⌃", Self.control)] where rest.contains(symbol) {
            modifiers |= flag
            rest = rest.replacingOccurrences(of: symbol, with: "+")
        }
        let parts = rest.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let key = parts.last, let code = Self.keyCodes[key] else { return nil }
        for part in parts.dropLast() {
            switch part {
            case "cmd", "command": modifiers |= Self.command
            case "shift": modifiers |= Self.shift
            case "opt", "option", "alt": modifiers |= Self.option
            case "ctrl", "control": modifiers |= Self.control
            default: return nil
            }
        }
        let isFunctionKey = key.hasPrefix("f") && key.count > 1
        guard isFunctionKey || modifiers & (Self.command | Self.option | Self.control) != 0 else { return nil }
        keyCode = code
        self.modifiers = modifiers
        var symbols = ""
        if modifiers & Self.control != 0 { symbols += "⌃" }
        if modifiers & Self.option != 0 { symbols += "⌥" }
        if modifiers & Self.shift != 0 { symbols += "⇧" }
        if modifiers & Self.command != 0 { symbols += "⌘" }
        display = symbols + (Self.names[key] ?? key.uppercased())
    }

    /// Carbon's flags for the modifier keys held in `flags`.
    static func modifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        (flags.contains(.command) ? command : 0) | (flags.contains(.shift) ? shift : 0)
            | (flags.contains(.option) ? option : 0) | (flags.contains(.control) ? control : 0)
    }

    /// The hotkey's text for the key with virtual key code `keyCode` and Carbon's `modifiers`, as a recorded shortcut is
    /// written, such as `shift+cmd+space`; nil for a key without a name here or a shortcut `init` refuses.
    static func text(keyCode: UInt32, modifiers: UInt32) -> String? {
        // The longest name, so Escape is written `escape` rather than `esc`.
        guard let key = keyCodes.filter({ $0.value == keyCode }).map(\.key).max(by: { $0.count < $1.count }) else { return nil }
        let held = [(control, "ctrl"), (option, "opt"), (shift, "shift"), (command, "cmd")].filter { modifiers & $0.0 != 0 }.map(\.1)
        let text = (held + [key]).joined(separator: "+")
        return HotKeyShortcut(text) == nil ? nil : text
    }

    private static let names = ["space": "Space", "return": "↩", "tab": "⇥", "escape": "⎋", "esc": "⎋"]

    /// The virtual key codes of an ANSI keyboard, which name the key's place rather than its character.
    private static let keyCodes: [String: UInt32] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14,
        "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27,
        "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "return": 36, "l": 37, "j": 38, "'": 39,
        "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50,
        "escape": 53, "esc": 53,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109,
        "f11": 103, "f12": 111,
    ]
}

extension HotKeyShortcut: Decodable {
    init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let shortcut = HotKeyShortcut(text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown hotkey \(text)."))
        }
        self = shortcut
    }
}
