import Foundation

/// Which notes the floating notes window holds, which one it shows and when they're saved: once typing pauses, when the
/// window hides, when a note is deleted and before StableBar quits. Its owner, `FloatingNotes`, holds the window, the
/// save timer and the files.
struct FloatingNotesStateMachine: StateMachine, Equatable {
    struct Note: Equatable, Sendable {
        /// Its file's name without `.md`: when it was made, in milliseconds since 1970, so newer notes sort first.
        let id: String
        var text: String

        init(id: String, text: String = "") {
            self.id = id
            self.text = text
        }

        init(at date: Date) {
            self.init(id: String(Int(date.timeIntervalSince1970 * 1000)))
        }

        var isEmpty: Bool { text.allSatisfy(\.isWhitespace) }

        /// Its first line with text, without a Markdown heading's `#`.
        var title: String {
            let line = text.split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) } ?? ""
            // The palette matches it on every key, and a text pasted in can be one long line.
            let title = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces).prefix(100)
            return title.isEmpty ? "New Note" : String(title)
        }

        /// The start of its text after the title, on one line.
        var preview: String {
            let lines = text.split(whereSeparator: \.isNewline).drop { $0.allSatisfy(\.isWhitespace) }.dropFirst()
            return String(lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ").prefix(80))
        }
    }

    /// What a save does: write these notes' files and remove the files of these ids, leaving every other file as it is.
    struct Changes: Equatable, Sendable {
        var written: [Note] = []
        var removed: [String] = []
        /// The number of edits and deletes made before it was asked for.
        var revision = 0
    }

    enum Mode: Equatable {
        /// The notes haven't been read yet, so nothing shows.
        case unloaded
        case loading
        case hidden
        case shown
        /// Shown, with changes that are saved once typing pauses, under this timer's number.
        case typing(Int)
    }

    enum Event: Equatable {
        case load
        case loaded([Note])
        /// Shows the window, or hides it while it shows.
        case toggle(at: Date)
        /// Shows the note with this id, or the note shown last for nil.
        case show(String?, at: Date)
        case hide
        /// Shows a new, empty note.
        case newNote(at: Date)
        /// Shows the note this many places later in the list, or earlier for a negative number.
        case step(Int)
        /// The note shown now holds this text.
        case edit(String)
        case paused(Int)
        case delete(String, at: Date)
        /// Saves changes that wait for typing to pause, or that failed to save, as StableBar quits.
        case flush
        /// The changes a save asked for are written.
        case saved(Changes)
    }

    enum Effect: Equatable {
        case load
        case show
        case hide
        case startSaveTimer(Int)
        /// Writes the notes changed since their files were, and removes the files of the notes deleted or emptied.
        case save(Changes)
        /// The list ends there.
        case edge
    }

    private(set) var mode = Mode.unloaded
    /// Newest first.
    private(set) var notes: [Note] = []
    private(set) var selected = 0
    /// The ids of the notes changed, emptied or deleted since their files were last written.
    private(set) var unsaved: Set<String> = []
    private var timers = 0
    private var revision = 0

    var isShown: Bool {
        switch mode {
        case .shown, .typing: true
        default: false
        }
    }

    var note: Note? { notes.indices.contains(selected) ? notes[selected] : nil }

    /// The notes with text, which the palette lists.
    var saved: [Note] { notes.filter { !$0.isEmpty } }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .load:
            guard mode == .unloaded else { return [] }
            mode = .loading
            return [.load]
        case let .loaded(notes):
            guard mode == .loading else { return [] }
            self.notes = notes
            mode = .hidden
            return []
        case let .toggle(date):
            return isShown ? handle(.hide) : handle(.show(nil, at: date))
        case let .show(id, date):
            guard mode != .unloaded, mode != .loading else { return [] }
            if let id, let index = notes.firstIndex(where: { $0.id == id }) { selected = index }
            if notes.isEmpty { notes = [Note(at: date)] }
            guard !isShown else { return [] }
            mode = .shown
            return [.show]
        case .hide:
            guard isShown else { return [] }
            let effects: [Effect] = unsaved.isEmpty ? [.hide] : [.hide, .save(changes)]
            let id = note?.id
            notes.removeAll(where: \.isEmpty)
            selected = notes.firstIndex { $0.id == id } ?? 0
            mode = .hidden
            return effects
        case let .newNote(date):
            guard mode != .unloaded, mode != .loading else { return [] }
            // An empty note is already new.
            if let index = notes.firstIndex(where: \.isEmpty) {
                selected = index
            } else {
                notes.insert(Note(at: date), at: 0)
                selected = 0
            }
            return handle(.show(nil, at: date))
        case let .step(offset):
            guard isShown else { return [] }
            guard notes.indices.contains(selected + offset) else { return [.edge] }
            selected += offset
            return []
        case let .edit(text):
            guard isShown, notes[selected].text != text else { return [] }
            notes[selected].text = text
            unsaved.insert(notes[selected].id)
            revision += 1
            timers += 1
            mode = .typing(timers)
            return [.startSaveTimer(timers)]
        case let .paused(timer):
            guard mode == .typing(timer) else { return [] }
            mode = .shown
            return [.save(changes)]
        case let .delete(id, date):
            guard let index = notes.firstIndex(where: { $0.id == id }) else { return [] }
            notes.remove(at: index)
            unsaved.insert(id)
            revision += 1
            if notes.isEmpty { notes = [Note(at: date)] }
            if index < selected || selected == notes.count { selected -= 1 }
            if mode != .hidden { mode = .shown }
            return [.save(changes)]
        case .flush:
            guard !unsaved.isEmpty else { return [] }
            if case .typing = mode { mode = .shown }
            return [.save(changes)]
        case let .saved(changes):
            // After a change made while it was saved, a save of older text can still be waiting to be written after it.
            if changes.revision == revision { unsaved = [] }
            return []
        }
    }

    private var changes: Changes {
        let written = notes.filter { unsaved.contains($0.id) && !$0.isEmpty }
        return Changes(written: written, removed: unsaved.subtracting(written.map(\.id)).sorted(), revision: revision)
    }
}
