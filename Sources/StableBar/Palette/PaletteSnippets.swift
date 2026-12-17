import AppKit
import Carbon.HIToolbox

/// The palette's snippets: `commandPalette.snippets` as commands, filled in and pasted into the app in front.
@MainActor
enum PaletteSnippets {
    static func entries(_ snippets: [PaletteSnippetConfiguration]) -> [PaletteEntry] {
        snippets.map { snippet in
            var command = PaletteCommand(id: snippet.id, title: snippet.name, kind: .snippet, subtitle: ClipboardPreview.title(snippet.text),
                                         keywords: [snippet.keyword].compactMap(\.self))
            command.actions = [PaletteCommand.Action(id: "copy", title: "Copy", symbol: "doc.on.doc")]
            command.listedBeforeTyping = .whenRecent
            return PaletteEntry(command: command, perform: { _ in copy(snippet) }) { paste(snippet) }
        }
    }

    private nonisolated static let dateStyle = Date.FormatStyle(date: .abbreviated, time: .omitted)
    private nonisolated static let timeStyle = Date.FormatStyle(date: .omitted, time: .shortened)
    private nonisolated static let dateTimeStyle = Date.FormatStyle(date: .abbreviated, time: .shortened)
    /// What the clipboard held before the snippets pasted lately, put back once they're done.
    private static var clipboard = SnippetClipboardStateMachine<[NSPasteboardItem]>()

    /// `text` with `{date}`, `{time}`, `{datetime}` and `{clipboard}` filled in and `{cursor}` taken out, and how many
    /// characters from the end the first `{cursor}` was. Any other `{word}` stays as typed.
    nonisolated static func fill(_ text: String, date: Date, clipboard: String?, locale: Locale) -> (text: String, cursorFromEnd: Int?) {
        var filled = ""
        var cursor: Int?
        var rest = text[...]
        while let match = rest.firstMatch(of: /\{(date|time|datetime|clipboard|cursor)\}/) {
            filled += rest[..<match.range.lowerBound]
            switch match.1 {
            case "date": filled += date.formatted(dateStyle.locale(locale))
            case "time": filled += date.formatted(timeStyle.locale(locale))
            case "datetime": filled += date.formatted(dateTimeStyle.locale(locale))
            case "clipboard": filled += clipboard ?? ""
            default: if cursor == nil { cursor = filled.count }
            }
            rest = rest[match.range.upperBound...]
        }
        filled += rest
        return (filled, cursor.map { filled.count - $0 })
    }

    private static func copy(_ snippet: PaletteSnippetConfiguration) {
        let pasteboard = NSPasteboard.general
        let text = fill(snippet.text, date: .now, clipboard: pasteboard.string(forType: .string), locale: .autoupdatingCurrent).text
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        FeedbackToast.shared.show("Copied \(snippet.name)", symbol: "doc.on.clipboard", tone: .neutral)
    }

    /// Puts `snippet` on the clipboard, presses ⌘V in the app in front once the palette has let go of the keyboard,
    /// moves the caret to its `{cursor}`, then puts back what the clipboard held. Without Accessibility access, which
    /// posting keys needs, it's only copied.
    static func paste(_ snippet: PaletteSnippetConfiguration) {
        let pasteboard = NSPasteboard.general
        let filled = fill(snippet.text, date: .now, clipboard: pasteboard.string(forType: .string), locale: .autoupdatingCurrent)
        let before = pasteboard.changeCount
        let saved = (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
        let item = NSPasteboardItem()
        item.setString(filled.text, forType: .string)
        // Clipboard histories, StableBar's own included, leave out what's marked transient.
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        let change = pasteboard.changeCount
        guard AXIsProcessTrusted() else {
            FeedbackToast.shared.show("Copied", detail: "Press ⌘V to paste", symbol: "doc.on.clipboard", tone: .neutral)
            return
        }
        _ = clipboard.handle(.pasted(replaced: saved, before: before, after: change))
        Task {
            var polls = 0
            while CommandPalette.shared.holdsKeyboard, polls < 20 {
                polls += 1
                try? await Task.sleep(for: .milliseconds(25))
            }
            press(CGKeyCode(kVK_ANSI_V), flags: .maskCommand)
            press(CGKeyCode(kVK_LeftArrow), times: filled.cursorFromEnd ?? 0)
            // The app reads the clipboard when it handles ⌘V, some time after the press.
            try? await Task.sleep(for: .seconds(1))
            for case let .putBack(items) in clipboard.handle(.done(put: change, now: NSPasteboard.general.changeCount)) {
                ClipboardHistory.shared.putBack(items)
            }
        }
    }

    /// Presses `key` `times` times in the app in front.
    static func press(_ key: CGKeyCode, flags: CGEventFlags = [], times: Int = 1) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for _ in 0..<times {
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
                event?.flags = flags
                event?.post(tap: .cghidEventTap)
            }
        }
    }
}
