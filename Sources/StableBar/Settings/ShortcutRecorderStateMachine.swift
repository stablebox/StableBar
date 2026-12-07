import Foundation

/// The shortcut fields in Settings: which one records the next keys pressed, if any, and whether the last ones were
/// refused. Its owner, `CommandPaletteSettings`, listens for the keys, pauses the palette's shortcuts while it records
/// and saves what it records.
struct ShortcutRecorderStateMachine: StateMachine, Equatable {
    /// What a shortcut opens: the palette, or its clipboard history.
    enum Target: Equatable, Sendable {
        case palette, clipboard
    }

    enum Mode: Equatable, Sendable {
        case idle
        /// `refused` once keys that can't open anything were pressed.
        case recording(Target, refused: Bool)
    }

    enum Event: Equatable {
        /// A click on a target's field, which starts or stops recording it.
        case toggle(Target)
        case stop
        /// A target's field went away, such as the clipboard's when its history is turned off, which stops recording it.
        case removed(Target)
        /// `modifiers` as `HotKeyShortcut` writes them.
        case keyDown(keyCode: UInt16, modifiers: UInt32)
    }

    enum Effect: Equatable {
        case listen
        case stopListening
        /// Saves this shortcut for the target, or none.
        case save(String?, Target)
        case beep
    }

    private(set) var mode = Mode.idle

    func isRecording(_ target: Target) -> Bool {
        if case let .recording(current, _) = mode { current == target } else { false }
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch (mode, event) {
        case let (.idle, .toggle(target)):
            mode = .recording(target, refused: false)
            return [.listen]
        case let (.recording(current, _), .toggle(target)):
            guard target != current else {
                mode = .idle
                return [.stopListening]
            }
            // Another field records instead, with the keys already listened for.
            mode = .recording(target, refused: false)
            return []
        case (.recording, .stop):
            mode = .idle
            return [.stopListening]
        case let (.recording(current, _), .removed(target)):
            guard target == current else { return [] }
            mode = .idle
            return [.stopListening]
        case (.idle, _):
            return []
        case let (.recording(target, _), .keyDown(keyCode, modifiers)):
            switch keyCode {
            case 53 where modifiers == 0:
                mode = .idle
                return [.stopListening]
            // Delete and Forward Delete remove the shortcut.
            case 51 where modifiers == 0, 117 where modifiers == 0:
                mode = .idle
                return [.stopListening, .save(nil, target)]
            default:
                guard let text = HotKeyShortcut.text(keyCode: UInt32(keyCode), modifiers: modifiers) else {
                    mode = .recording(target, refused: true)
                    return [.beep]
                }
                mode = .idle
                return [.stopListening, .save(text, target)]
            }
        }
    }
}
