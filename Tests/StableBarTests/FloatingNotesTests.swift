import Foundation
@testable import StableBar
import Testing

private typealias Notes = FloatingNotesStateMachine

private let date = Date(timeIntervalSince1970: 1000)

/// A machine that has read `notes` and shows the first.
private func showing(_ notes: [Notes.Note]) -> Notes {
    var machine = Notes()
    _ = machine.handle(.load)
    _ = machine.handle(.loaded(notes))
    _ = machine.handle(.show(nil, at: date))
    return machine
}

private func temporaryFolder() -> FloatingNotesFolder {
    FloatingNotesFolder(url: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "Notes"))
}

@Test func notesShowOnceTheyAreRead() {
    var machine = Notes()
    #expect(machine.handle(.toggle(at: date)).isEmpty)
    #expect(machine.handle(.load) == [.load])
    #expect(machine.handle(.load).isEmpty)
    #expect(machine.handle(.newNote(at: date)).isEmpty)
    _ = machine.handle(.loaded([]))
    // With no note saved, the window opens on an empty one.
    #expect(machine.handle(.toggle(at: date)) == [.show])
    #expect(machine.notes == [Notes.Note(id: "1000000")])
    #expect(machine.handle(.toggle(at: date)) == [.hide])
    #expect(machine.notes.isEmpty && !machine.isShown)
}

@Test func notesSaveOnceTypingPausesAndWhenHidden() {
    var machine = showing([Notes.Note(id: "2", text: "Two"), Notes.Note(id: "1", text: "One")])
    #expect(machine.handle(.edit("Two")).isEmpty)
    #expect(machine.handle(.edit("Two!")) == [.startSaveTimer(1)])
    #expect(machine.handle(.edit("Two!!")) == [.startSaveTimer(2)])
    #expect(machine.handle(.paused(1)).isEmpty)
    // Only the note typed in is written.
    let typed = Notes.Changes(written: [Notes.Note(id: "2", text: "Two!!")], revision: 2)
    #expect(machine.handle(.paused(2)) == [.save(typed)])
    _ = machine.handle(.saved(typed))
    #expect(machine.handle(.flush).isEmpty)
    #expect(machine.handle(.hide) == [.hide])
    machine = showing([Notes.Note(id: "1", text: "One")])
    _ = machine.handle(.edit("One more"))
    #expect(machine.handle(.flush) == [.save(Notes.Changes(written: [Notes.Note(id: "1", text: "One more")], revision: 1))])
    _ = machine.handle(.edit("One"))
    #expect(machine.handle(.hide) == [.hide, .save(Notes.Changes(written: [Notes.Note(id: "1", text: "One")], revision: 2))])
    #expect(machine.handle(.paused(4)).isEmpty)
}

@Test func aNoteNotSavedIsSavedAgainUntilItsTextIsWritten() {
    var machine = showing([Notes.Note(id: "1", text: "One")])
    _ = machine.handle(.edit("One!"))
    let first = Notes.Changes(written: [Notes.Note(id: "1", text: "One!")], revision: 1)
    #expect(machine.handle(.paused(1)) == [.save(first)])
    // That save failed, so hiding saves again.
    #expect(machine.handle(.hide) == [.hide, .save(first)])
    _ = machine.handle(.show(nil, at: date))
    _ = machine.handle(.edit("One!!"))
    // Written, but typed in since.
    _ = machine.handle(.saved(first))
    let second = Notes.Changes(written: [Notes.Note(id: "1", text: "One!!")], revision: 2)
    #expect(machine.handle(.flush) == [.save(second)])
    _ = machine.handle(.saved(second))
    #expect(machine.handle(.flush).isEmpty && machine.unsaved.isEmpty)
}

@Test func aSaveOfTextTypedAgainLeavesTheNoteUnsavedWhileAnOlderOneWaits() {
    var machine = showing([Notes.Note(id: "1", text: "One")])
    _ = machine.handle(.edit("A"))
    let a = Notes.Changes(written: [Notes.Note(id: "1", text: "A")], revision: 1)
    #expect(machine.handle(.paused(1)) == [.save(a)])
    _ = machine.handle(.edit("B"))
    let b = Notes.Changes(written: [Notes.Note(id: "1", text: "B")], revision: 2)
    #expect(machine.handle(.hide) == [.hide, .save(b)])
    _ = machine.handle(.show(nil, at: date))
    _ = machine.handle(.edit("A"))
    // A is written, then B, which waited for it; the note holds A again.
    _ = machine.handle(.saved(a))
    _ = machine.handle(.saved(b))
    #expect(machine.handle(.flush) == [.save(Notes.Changes(written: [Notes.Note(id: "1", text: "A")], revision: 3))])
}

@Test func hidingForgetsEmptyNotesAndKeepsTheOneShown() {
    var machine = showing([Notes.Note(id: "2", text: "Two"), Notes.Note(id: "1", text: "One")])
    _ = machine.handle(.newNote(at: date))
    #expect(machine.notes.map(\.id) == ["1000000", "2", "1"] && machine.selected == 0)
    // An empty note is already new.
    _ = machine.handle(.step(2))
    _ = machine.handle(.newNote(at: date.addingTimeInterval(1)))
    #expect(machine.notes.count == 3 && machine.selected == 0)
    _ = machine.handle(.step(2))
    _ = machine.handle(.hide)
    #expect(machine.notes.map(\.id) == ["2", "1"] && machine.selected == 1)
    #expect(machine.handle(.show("2", at: date)) == [.show])
    #expect(machine.note?.text == "Two")
}

@Test func switchingNotesStopsAtEitherEnd() {
    var machine = showing([Notes.Note(id: "2", text: "Two"), Notes.Note(id: "1", text: "One")])
    #expect(machine.handle(.step(-1)) == [.edge])
    #expect(machine.handle(.step(1)).isEmpty && machine.selected == 1)
    #expect(machine.handle(.step(1)) == [.edge] && machine.selected == 1)
    _ = machine.handle(.hide)
    #expect(machine.handle(.step(-1)).isEmpty && machine.selected == 1)
}

@Test func deletingANoteShowsItsNeighbourAndTheLastLeavesAnEmptyOne() {
    var machine = showing([Notes.Note(id: "3", text: "Three"), Notes.Note(id: "2", text: "Two"), Notes.Note(id: "1", text: "One")])
    _ = machine.handle(.step(2))
    _ = machine.handle(.edit("One!"))
    #expect(machine.handle(.delete("3", at: date)) == [.save(Notes.Changes(written: [Notes.Note(id: "1", text: "One!")], removed: ["3"], revision: 2))])
    #expect(machine.note?.id == "1" && machine.mode == .shown)
    _ = machine.handle(.delete("1", at: date))
    #expect(machine.note?.id == "2")
    #expect(machine.handle(.delete("2", at: date)) == [.save(Notes.Changes(removed: ["1", "2", "3"], revision: 4))])
    #expect(machine.notes == [Notes.Note(id: "1000000")] && machine.saved.isEmpty)
    #expect(machine.handle(.delete("gone", at: date)).isEmpty)
}

@Test func aNoteIsTitledByItsFirstLine() {
    let note = Notes.Note(id: "1", text: "\n  \n## Groceries  \n- milk\n\n- eggs and a very long list\n")
    #expect(note.title == "Groceries")
    #expect(note.preview == "- milk - eggs and a very long list")
    #expect(Notes.Note(id: "1", text: " \n ").isEmpty && Notes.Note(id: "1", text: " \n ").title == "New Note")
}

@Test func notesSaveAsMarkdownFilesOnlyTheirUserReads() throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder.url.deletingLastPathComponent()) }
    #expect(folder.load().notes.isEmpty)
    let three = Notes.Note(id: "3", text: "# Three\n**bold** stays text"), one = Notes.Note(id: "1", text: "One")
    try folder.save(Notes.Changes(written: [three, one]))
    #expect(folder.load().notes == [three, one])
    let attributes = { (path: String) in try FileManager.default.attributesOfItem(atPath: folder.url.appending(path: path).path)[.posixPermissions] as? Int }
    #expect(try attributes("") == 0o700 && attributes("3.md") == 0o600)
    // Files the changes don't name stay, such as a note another StableBar saved; a note never saved has no file to remove.
    try Data().write(to: folder.url.appending(path: ".DS_Store"))
    try Data("Four".utf8).write(to: folder.url.appending(path: "4.md"))
    try folder.save(Notes.Changes(written: [Notes.Note(id: "1", text: "One, changed")], removed: ["3", "2"]))
    #expect(folder.load().notes == [Notes.Note(id: "4", text: "Four"), Notes.Note(id: "1", text: "One, changed")])
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).sorted() == [".DS_Store", "1.md", "4.md"])
    // A note that isn't UTF-8 is left out, and the others still show.
    try Data([0x41, 0xFF]).write(to: folder.url.appending(path: "5.md"))
    let loaded = folder.load()
    #expect(loaded.notes.map(\.id) == ["4", "1"] && loaded.failures.count == 1 && loaded.failures[0].hasPrefix("5.md: "))
}

@MainActor @Test func quittingWaitsForTheNotesToBeSaved() async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder.url.deletingLastPathComponent()) }
    try folder.save(Notes.Changes(written: [Notes.Note(id: "2", text: "Two"), Notes.Note(id: "1", text: "One")]))
    let notes = FloatingNotes(folder: folder)
    notes.load()
    try await awaitCondition { notes.machine.mode == .hidden }
    #expect(notes.machine.saved.count == 2)
    var saved = false
    #expect(!notes.finishSaving { saved = true })
    notes.delete("2")
    #expect(notes.finishSaving { saved = true })
    try await awaitCondition { saved }
    #expect(folder.load().notes == [Notes.Note(id: "1", text: "One")])
}
