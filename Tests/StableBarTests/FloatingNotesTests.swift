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
    #expect(machine.handle(.paused(2)) == [.save([Notes.Note(id: "2", text: "Two!!"), Notes.Note(id: "1", text: "One")])])
    #expect(machine.handle(.flush).isEmpty)
    #expect(machine.handle(.hide) == [.hide])
    machine = showing([Notes.Note(id: "1", text: "One")])
    _ = machine.handle(.edit("One more"))
    #expect(machine.handle(.flush) == [.save([Notes.Note(id: "1", text: "One more")])])
    _ = machine.handle(.edit("One"))
    #expect(machine.handle(.hide) == [.hide, .save([Notes.Note(id: "1", text: "One")])])
    #expect(machine.handle(.paused(4)).isEmpty)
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
    #expect(machine.handle(.delete("3", at: date)) == [.save([Notes.Note(id: "2", text: "Two"), Notes.Note(id: "1", text: "One!")])])
    #expect(machine.note?.id == "1" && machine.mode == .shown)
    _ = machine.handle(.delete("1", at: date))
    #expect(machine.note?.id == "2")
    #expect(machine.handle(.delete("2", at: date)) == [.save([Notes.Note(id: "1000000")])])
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
    #expect(try folder.load().isEmpty)
    var notes = [Notes.Note(id: "3", text: "# Three\n**bold** stays text"), Notes.Note(id: "2", text: "  \n"), Notes.Note(id: "1", text: "One")]
    try folder.save(notes)
    #expect(try folder.load() == [notes[0], notes[2]])
    let attributes = { (path: String) in try FileManager.default.attributesOfItem(atPath: folder.url.appending(path: path).path)[.posixPermissions] as? Int }
    #expect(try attributes("") == 0o700 && attributes("3.md") == 0o600)
    // Other files in the folder stay.
    try Data().write(to: folder.url.appending(path: ".DS_Store"))
    notes.remove(at: 0)
    notes[1].text = "One, changed"
    try folder.save(notes)
    #expect(try folder.load() == [notes[1]])
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).sorted() == [".DS_Store", "1.md"])
}

@MainActor @Test func quittingWaitsForTheNotesToBeSaved() async throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder.url.deletingLastPathComponent()) }
    try folder.save([Notes.Note(id: "2", text: "Two"), Notes.Note(id: "1", text: "One")])
    let notes = FloatingNotes(folder: folder)
    notes.load()
    try await awaitCondition { notes.machine.mode == .hidden }
    #expect(notes.machine.saved.count == 2)
    var saved = false
    #expect(!notes.finishSaving { saved = true })
    notes.delete("2")
    #expect(notes.finishSaving { saved = true })
    try await awaitCondition { saved }
    #expect(try folder.load() == [Notes.Note(id: "1", text: "One")])
}
