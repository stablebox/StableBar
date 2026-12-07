import Foundation

/// A modifier key that opens the command palette when pressed twice on its own, such as `cmd` or `right opt`.
struct DoublePressKey: Equatable, Sendable {
    enum Modifier: CaseIterable, Sendable {
        case command, option, control, shift, function
    }

    enum Side: Sendable {
        case either, left, right
    }

    let modifier: Modifier
    let side: Side

    init(_ modifier: Modifier, side: Side = .either) {
        self.modifier = modifier
        self.side = modifier == .function ? .either : side
    }

    /// Parses `cmd`, `opt`, `ctrl`, `shift` or `fn`, or their symbols, with `left` or `right` before it for one side.
    init?(_ text: String) {
        let words = text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard (1...2).contains(words.count), let modifier = Self.names[words[words.count - 1]] else { return nil }
        let side: Side
        switch words.count == 2 ? words[0] : nil {
        case nil: side = .either
        case "left": side = .left
        case "right": side = .right
        default: return nil
        }
        guard modifier != .function || side == .either else { return nil }
        self.init(modifier, side: side)
    }

    private static let names: [String: Modifier] = [
        "cmd": .command, "command": .command, "⌘": .command, "opt": .option, "option": .option, "alt": .option, "⌥": .option,
        "ctrl": .control, "control": .control, "⌃": .control, "shift": .shift, "⇧": .shift, "fn": .function, "globe": .function,
        "🌐": .function,
    ]

    /// As the configuration writes it, such as `right opt`.
    var text: String {
        let name = switch modifier {
        case .command: "cmd"
        case .option: "opt"
        case .control: "ctrl"
        case .shift: "shift"
        case .function: "fn"
        }
        return switch side {
        case .either: name
        case .left: "left \(name)"
        case .right: "right \(name)"
        }
    }

    /// As Settings lists it, such as Right ⌥ Option.
    var title: String {
        let name = switch modifier {
        case .command: "⌘ Command"
        case .option: "⌥ Option"
        case .control: "⌃ Control"
        case .shift: "⇧ Shift"
        case .function: "🌐 Fn"
        }
        return switch side {
        case .either: name
        case .left: "Left \(name)"
        case .right: "Right \(name)"
        }
    }

    /// Whether a press of one key can count for both, such as `opt` and `right opt`.
    func overlaps(_ other: DoublePressKey) -> Bool { !keyCodes.isDisjoint(with: other.keyCodes) }

    /// The virtual key codes of the keys it listens to.
    var keyCodes: Set<Int> {
        let (left, right) = Self.keys[modifier]!
        return switch side {
        case .either: [left.code, right.code]
        case .left: [left.code]
        case .right: [right.code]
        }
    }

    /// What a `flagsChanged` event means for this key: `keyCode` is the key that changed and `flags` the modifier flags
    /// after it. Another modifier held, or the same one's other side, makes the press part of a shortcut.
    func event(keyCode: Int, flags: UInt, time: TimeInterval) -> DoublePressStateMachine.Event {
        guard keyCodes.contains(keyCode) else { return .interrupted }
        let own = Self.flags[modifier]!
        guard flags & Self.allFlags & ~own == 0 else { return .interrupted }
        let (left, right) = Self.keys[modifier]!
        let sides = left.side | right.side
        // Some events, such as synthesized ones, carry the modifier's class without the side of the key.
        guard flags & sides != 0 else { return flags & own != 0 ? .pressed(time) : .released(time) }
        let (this, other) = keyCode == left.code ? (left.side, right.side) : (right.side, left.side)
        guard flags & other == 0 else { return .interrupted }
        return flags & this != 0 ? .pressed(time) : .released(time)
    }

    /// Each modifier's keys, left then right: their virtual key code and the flag of that side, as `NX_DEVICE…KEYMASK`
    /// names them. The fn key has one key, so both sides are the same.
    private static let keys: [Modifier: (left: (code: Int, side: UInt), right: (code: Int, side: UInt))] = [
        .command: ((55, 0x08), (54, 0x10)), .option: ((58, 0x20), (61, 0x40)), .control: ((59, 0x01), (62, 0x2000)),
        .shift: ((56, 0x02), (60, 0x04)), .function: ((63, 0), (63, 0)),
    ]

    /// Each modifier's device-independent flag, as `NSEvent.ModifierFlags` has it.
    private static let flags: [Modifier: UInt] = [.command: 1 << 20, .option: 1 << 19, .control: 1 << 18, .shift: 1 << 17, .function: 1 << 23]
    private static let allFlags = flags.values.reduce(0, |)
}

/// Whether a modifier key was pressed twice in quick succession on its own, which opens the command palette. Each press
/// is short and the second follows the first closely; another key, modifier or click in between makes them part of a
/// shortcut instead. It counts once the second press lets go, so holding the key for a shortcut never opens the palette.
/// Its owner watches the keys and maps each change through `DoublePressKey.event`, with the events' own times.
struct DoublePressStateMachine: StateMachine, Equatable {
    /// How long a press may last, in seconds.
    static let longestPress: TimeInterval = 0.35
    /// How long the key may rest between the presses, in seconds.
    static let longestPause: TimeInterval = 0.4

    enum Mode: Equatable, Sendable {
        case idle
        case firstDown(TimeInterval)
        case firstUp(TimeInterval)
        case secondDown(TimeInterval)
    }

    enum Event: Equatable {
        /// The key went down on its own, at this time in seconds.
        case pressed(TimeInterval)
        case released(TimeInterval)
        /// Another key, modifier or click.
        case interrupted
    }

    enum Effect: Equatable {
        case trigger
    }

    private(set) var mode = Mode.idle

    mutating func handle(_ event: Event) -> [Effect] {
        switch (mode, event) {
        case let (.firstUp(released), .pressed(time)) where time - released <= Self.longestPause:
            mode = .secondDown(time)
            return []
        case let (_, .pressed(time)):
            mode = .firstDown(time)
            return []
        case let (.firstDown(pressed), .released(time)) where time - pressed <= Self.longestPress:
            mode = .firstUp(time)
            return []
        case let (.secondDown(pressed), .released(time)) where time - pressed <= Self.longestPress:
            mode = .idle
            return [.trigger]
        case (_, .released), (_, .interrupted):
            mode = .idle
            return []
        }
    }
}
