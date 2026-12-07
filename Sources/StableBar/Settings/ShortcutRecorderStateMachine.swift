import Foundation

/// The palette's shortcut field in Settings: whether it records the next keys pressed, and whether the last ones were
/// refused. Its owner, `CommandPaletteSettings`, listens for the keys, pauses the palette's shortcuts while it records
/// and saves what it records.
struct ShortcutRecorderStateMachine: StateMachine, Equatable {
    enum Mode: Equatable, Sendable {
        case idle
        /// `refused` once keys that can't open the palette were pressed.
        case recording(refused: Bool)
    }

    enum Event: Equatable {
        /// A click on the field, which starts or stops recording.
        case toggle
        case stop
        /// `modifiers` as `HotKeyShortcut` writes them.
        case keyDown(keyCode: UInt16, modifiers: UInt32)
    }

    enum Effect: Equatable {
        case listen
        case stopListening
        /// Saves this shortcut, or none.
        case save(String?)
        case beep
    }

    private(set) var mode = Mode.idle

    var isRecording: Bool { mode != .idle }

    mutating func handle(_ event: Event) -> [Effect] {
        switch (mode, event) {
        case (.idle, .toggle):
            mode = .recording(refused: false)
            return [.listen]
        case (.recording, .toggle), (.recording, .stop):
            mode = .idle
            return [.stopListening]
        case (.idle, _):
            return []
        case let (.recording, .keyDown(keyCode, modifiers)):
            switch keyCode {
            case 53 where modifiers == 0:
                mode = .idle
                return [.stopListening]
            // Delete and Forward Delete remove the shortcut.
            case 51 where modifiers == 0, 117 where modifiers == 0:
                mode = .idle
                return [.stopListening, .save(nil)]
            default:
                guard let text = HotKeyShortcut.text(keyCode: UInt32(keyCode), modifiers: modifiers) else {
                    mode = .recording(refused: true)
                    return [.beep]
                }
                mode = .idle
                return [.stopListening, .save(text)]
            }
        }
    }
}
