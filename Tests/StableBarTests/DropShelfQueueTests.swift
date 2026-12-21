import Foundation
@testable import StableBar
import Testing

private func makeTempFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "stablebar-shelf-queue-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func makeFile(_ name: String, _ text: String, in folder: URL) throws -> URL {
    let file = folder.appending(path: name)
    try Data(text.utf8).write(to: file)
    return file
}

private func text(of file: URL?) throws -> String {
    try String(contentsOf: #require(file), encoding: .utf8)
}

/// Holds a runner's batch slot until `finish`, so the next batch waits in its queue.
@MainActor private struct BusyBatch {
    private let gate: AsyncStream<Void>.Continuation

    init(on runner: DropShelfActionRunner) {
        let (stream, gate) = AsyncStream<Void>.makeStream()
        self.gate = gate
        runner.runBatch(status: "Busy", files: []) { _ in
            for await _ in stream {}
            return ShelfActionOutput()
        }
    }

    func finish() { gate.finish() }
}

// MARK: Files that move or change while an action waits

@MainActor @Test func aQueuedActionFollowsFilesPinnedAndRenamedWhileItWaited() async throws {
    let temp = try makeTempFolder()
    let persist = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: temp)
        try? FileManager.default.removeItem(at: persist)
    }
    let pinned = try makeFile("pinned.txt", "pinned", in: temp)
    let renamed = try makeFile("renamed.txt", "renamed", in: temp)
    let store = DropShelfStore(folder: temp, persistenceFolder: persist)
    store.add([ShelfItem(.file(pinned)), ShelfItem(.file(renamed))], owned: [pinned, renamed])

    let runner = DropShelfActionRunner()
    let busy = BusyBatch(on: runner)
    var received: [URL] = []
    runner.runBatch(status: "Zipping", files: [pinned, renamed]) { files in
        received = try files.resolved()
        return ShelfActionOutput()
    }
    #expect(runner.batchStatus == "Busy (+1 queued)")

    store.togglePin(try #require(store.items.first { $0.fileURL == pinned }?.id))
    await store.waitForPendingPromotions()
    _ = try await store.renameOwnedItem(try #require(store.items.first { $0.fileURL == renamed }?.id), to: "other")
    // A new file under the old name isn't the one that was chosen.
    _ = try makeFile("renamed.txt", "impostor", in: temp)

    busy.finish()
    try await awaitCondition { runner.batchStatus == nil }
    try #require(received.count == 2)
    #expect(try text(of: received[0]) == "pinned")
    #expect(try text(of: received[1]) == "renamed")
    #expect(received.map(\.lastPathComponent) == ["pinned.txt", "other.txt"])
}

@Test func aFileReplacedDeletedOrTrashedBeforeItsTurnIsRefused() throws {
    let folder = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }

    let replaced = try makeFile("replaced.txt", "chosen", in: folder)
    let replacedReference = DropFileReference(replaced)
    try FileManager.default.removeItem(at: replaced)
    _ = try makeFile("replaced.txt", "someone else's", in: folder)
    #expect(throws: CommandFailure.self) { try replacedReference.resolve() }

    let deleted = try makeFile("deleted.txt", "chosen", in: folder)
    let deletedReference = DropFileReference(deleted)
    try FileManager.default.removeItem(at: deleted)
    #expect(throws: CommandFailure.self) { try deletedReference.resolve() }

    let trashed = try makeFile("trashed.txt", "chosen", in: folder)
    let trashedReference = DropFileReference(trashed)
    let trash = folder.appending(path: ".Trash", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: trashed, to: trash.appending(path: "trashed.txt"))
    #expect(throws: CommandFailure.self) { try trashedReference.resolve() }
}

@Test func aFileReplacedOnAVolumeWithoutFileIDsIsRefused() throws {
    let folder = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = try makeFile("a.txt", "chosen", in: folder)
    let reference = DropFileReference(file, tracksByID: false)
    #expect(try reference.resolve() == file)
    try FileManager.default.removeItem(at: file)
    #expect(throws: CommandFailure.self) { try reference.resolve() }
    _ = try makeFile("a.txt", "taken!", in: folder)
    #expect(throws: CommandFailure.self) { try reference.resolve() }
}

@Test func movingWithinAVolumeNeverReplacesAFile() throws {
    let folder = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (file, taken) = (try makeFile("a.txt", "a", in: folder), try makeFile("b.txt", "b", in: folder))
    #expect(throws: POSIXError(.EEXIST)) { try DropShelfStore.moveWithinVolume(file, to: taken) }
    #expect(try text(of: taken) == "b")
    try DropShelfStore.moveWithinVolume(file, to: folder.appending(path: "c.txt"))
    #expect(try text(of: folder.appending(path: "c.txt")) == "a")
}

@Test func aFileThatAppearsAfterItWasChosenIsRefused() throws {
    let folder = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let reference = DropFileReference(folder.appending(path: "late.txt"))
    _ = try makeFile("late.txt", "not chosen", in: folder)
    #expect(throws: CommandFailure.self) { try reference.resolve() }
}

@Test func aFileChosenFromTheTrashCanBeUsed() throws {
    let folder = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let trash = folder.appending(path: ".Trash", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
    let file = try makeFile("a.txt", "chosen", in: trash)
    #expect(try DropFileReference(file).resolve() == file)
}

@Test func aFileEditedInPlaceOrReachedThroughALinkKeepsItsPath() throws {
    let folder = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = try makeFile("notes.txt", "before", in: folder)
    let link = folder.appending(path: "link.txt")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    let (fileReference, linkReference) = (DropFileReference(file), DropFileReference(link))

    let handle = try FileHandle(forWritingTo: file)
    try handle.write(contentsOf: Data("after!".utf8))
    try handle.close()
    #expect(try fileReference.resolve() == file)
    #expect(try linkReference.resolve() == link)
}

@MainActor @Test func aBatchLooksUpEachFileWhenItsTurnComes() async throws {
    let folder = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let first = try makeFile("first.txt", "first", in: folder)
    let second = try makeFile("second.txt", "second", in: folder)
    let gone = try makeFile("gone.txt", "gone", in: folder)
    var seen: [String] = []
    let output = try await DropShelfActionRunner.collectPerFile(
        [first, second, gone].map(DropFileReference.init), toastTitle: { "\($0)" }, toastSymbol: "checkmark"
    ) { file in
        if file.lastPathComponent == "first.txt" {
            try FileManager.default.moveItem(at: second, to: folder.appending(path: "moved.txt"))
            try FileManager.default.removeItem(at: gone)
        }
        seen.append(try text(of: file))
        return ShelfActionOutput(items: [ShelfItem(.file(file))])
    }
    #expect(seen == ["first", "second"])
    #expect(output.toastDetail?.hasPrefix("1 failed") == true)
}

// MARK: Scripts

/// A script that writes its arguments, one per line, and then the dropped text to `output`.
private func recordingScript(to output: URL, title: String = "Record", extensions: [String] = []) -> DropScript {
    DropScript(id: "record", title: title,
               command: #"{ printf '%s\n' "$@"; printf 'text=%s' "$STABLEBAR_DROP_TEXT"; } > '\#(output.path)'"#, extensions: extensions)
}

@MainActor @Test func aWaitingScriptDoesNotRunOnceItsTargetIsRemovedOrChanged() async throws {
    let folder = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let output = folder.appending(path: "output")
    let file = try makeFile("a.txt", "a", in: folder)
    let script = recordingScript(to: output)
    let payload = DropPayload(files: [file])
    let files = [DropFileReference(file)]

    await #expect(throws: CommandFailure.self) {
        try await DropPipes.runWhenDue(script, payload: payload, files: files, targets: [.builtIn(.shelf)])
    }
    await #expect(throws: CommandFailure.self) {
        try await DropPipes.runWhenDue(script, payload: payload, files: files,
                                       targets: [.script(recordingScript(to: output, title: "Renamed"))])
    }
    #expect(!FileManager.default.fileExists(atPath: output.path))

    try await DropPipes.runWhenDue(script, payload: payload, files: files, targets: [.builtIn(.shelf), .script(script)])
    #expect(try text(of: output) == "\(file.path)\ntext=")
}

@MainActor @Test func aWaitingScriptIsStoppedWhenAChosenFileNoLongerFitsIt() async throws {
    let folder = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let output = folder.appending(path: "output")
    let (kept, renamed) = (try makeFile("kept.txt", "a", in: folder), try makeFile("renamed.txt", "b", in: folder))
    let script = recordingScript(to: output, extensions: ["txt"])
    let files = [kept, renamed].map(DropFileReference.init)
    try FileManager.default.moveItem(at: renamed, to: folder.appending(path: "renamed.md"))
    await #expect(throws: CommandFailure.self) {
        try await DropPipes.runWhenDue(script, payload: DropPayload(files: [kept, renamed]), files: files, targets: [.script(script)])
    }
    #expect(!FileManager.default.fileExists(atPath: output.path))
}

@Test func aScriptForSomeFilesGetsOnlyThoseFromAMixedShelfSelection() throws {
    let selection = DropPayload(files: [URL(filePath: "/tmp/a.txt"), URL(filePath: "/tmp/b.pdf")],
                                links: [URL(string: "https://example.com")!], text: "private")
    let filtered = DropScript(id: "pdf", title: "PDF", command: "true", extensions: ["pdf"])
    #expect(selection.limited(to: filtered) == DropPayload(files: [URL(filePath: "/tmp/b.pdf")]))
    let open = DropScript(id: "any", title: "Any", command: "true")
    #expect(selection.limited(to: open) == selection)
}

// MARK: Saved pins

/// A shelf with one pinned file of its own, saved under `persist`.
@MainActor private func shelfWithPinnedFile(_ name: String, temp: URL, persist: URL) async throws -> (store: DropShelfStore, file: URL) {
    let file = try makeFile(name, "pinned", in: temp)
    let store = DropShelfStore(folder: temp, persistenceFolder: persist)
    store.add([ShelfItem(.file(file))], owned: [file])
    store.togglePin(try #require(store.items.first?.id))
    await store.waitForPendingPromotions()
    return (store, try #require(store.items.first?.fileURL))
}

@MainActor @Test func aPinnedFileMovedJustBeforeACrashComesBack() async throws {
    let temp = try makeTempFolder()
    let persist = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: temp)
        try? FileManager.default.removeItem(at: persist)
    }
    // The file was renamed, and StableBar stopped before it saved the new name.
    let (_, pinned) = try await shelfWithPinnedFile("draft.txt", temp: temp, persist: persist)
    let renamed = pinned.deletingLastPathComponent().appending(path: "final.txt")
    try FileManager.default.moveItem(at: pinned, to: renamed)

    let reloaded = DropShelfStore(folder: temp, persistenceFolder: persist)
    reloaded.setPersistPinned(true)
    #expect(reloaded.items.map(\.title) == ["final.txt"])
    #expect(reloaded.items.first?.isPinned == true)
    #expect(try text(of: reloaded.items.first?.fileURL) == "pinned")
    #expect(try reloaded.isOwned(#require(reloaded.items.first?.fileURL)))

    // The new name was saved, so the next launch finds it directly.
    let saved = try String(contentsOf: persist.appending(path: "pinned.json"), encoding: .utf8)
    #expect(saved.contains("final.txt") && !saved.contains("draft.txt"))
}

@MainActor @Test func aFileThatIsNotThePinnedOneDoesNotTakeItsPlace() async throws {
    let temp = try makeTempFolder()
    let persist = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: temp)
        try? FileManager.default.removeItem(at: persist)
    }
    let (_, pinned) = try await shelfWithPinnedFile("draft.txt", temp: temp, persist: persist)
    _ = try makeFile("unrelated.txt", "unrelated", in: pinned.deletingLastPathComponent())
    try FileManager.default.removeItem(at: pinned)

    let reloaded = DropShelfStore(folder: temp, persistenceFolder: persist)
    reloaded.setPersistPinned(true)
    #expect(reloaded.items.isEmpty)
}

@MainActor @Test(arguments: [true, false]) func aFileThatReplacedAPinnedOneIsNeverDeleted(persistsAtLaunch: Bool) async throws {
    let temp = try makeTempFolder()
    let persist = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: temp)
        try? FileManager.default.removeItem(at: persist)
    }
    let (_, pinned) = try await shelfWithPinnedFile("draft.txt", temp: temp, persist: persist)
    try FileManager.default.removeItem(at: pinned)
    try Data("the user's own".utf8).write(to: pinned)

    let relaunched = DropShelfStore(folder: temp, persistenceFolder: persist)
    relaunched.configurePersistence(folder: persist, enabled: persistsAtLaunch)
    #expect(relaunched.items.map(\.title) == (persistsAtLaunch ? ["draft.txt"] : []))
    #expect(!relaunched.isOwned(pinned))
    relaunched.configurePersistence(folder: persist, enabled: false)
    relaunched.clear(includePinned: true)
    relaunched.shutdown()
    #expect(try text(of: pinned) == "the user's own")
}

/// Refuses to move between folders, as macOS does between volumes.
private let separateVolumes: @Sendable (URL, URL) throws -> Void = { source, destination in
    guard source.deletingLastPathComponent().standardizedFileURL == destination.deletingLastPathComponent().standardizedFileURL else {
        throw POSIXError(.EXDEV)
    }
    try FileManager.default.moveItem(at: source, to: destination)
}

@MainActor @Test func pinningAcrossVolumesKeepsTheOriginalUntilTheCopyIsSaved() async throws {
    let temp = try makeTempFolder()
    let persist = try makeTempFolder()
    func lock(_ locked: Bool) throws {
        try FileManager.default.setAttributes([.posixPermissions: locked ? 0o555 : 0o755], ofItemAtPath: persist.path)
    }
    defer {
        try? lock(false)
        try? FileManager.default.removeItem(at: temp)
        try? FileManager.default.removeItem(at: persist)
    }
    let pinnedFolder = persist.appending(path: "Pinned", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: pinnedFolder, withIntermediateDirectories: true)
    let (saved, unsaved) = (try makeFile("saved.txt", "saved", in: temp), try makeFile("unsaved.txt", "unsaved", in: temp))
    let store = DropShelfStore(folder: temp, persistenceFolder: persist, moveFile: separateVolumes)
    store.add([ShelfItem(.file(saved)), ShelfItem(.file(unsaved))], owned: [saved, unsaved])

    store.togglePin(try #require(store.items.first { $0.fileURL == saved }?.id))
    await store.waitForPendingPromotions()
    #expect(!FileManager.default.fileExists(atPath: saved.path))
    #expect(try text(of: pinnedFolder.appending(path: "saved.txt")) == "saved")

    // The copy is made, but StableBar stops before the list says where it is.
    store.togglePin(try #require(store.items.first { $0.fileURL == unsaved }?.id))
    try lock(true)
    await store.waitForPendingPromotions()
    #expect(FileManager.default.fileExists(atPath: unsaved.path))
    try lock(false)

    let reloaded = DropShelfStore(folder: temp, persistenceFolder: persist)
    reloaded.loadPersistedPinnedIfNeeded()
    #expect(try reloaded.items.map { try text(of: $0.fileURL) }.sorted() == ["saved", "unsaved"])
    // No half-made copies stay behind.
    #expect(try FileManager.default.contentsOfDirectory(atPath: pinnedFolder.path).allSatisfy { !$0.hasPrefix(".") })
}

@MainActor @Test func turningOffPersistenceKeepsACopyOfAListItCannotRead() throws {
    let temp = try makeTempFolder()
    let persist = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: temp)
        try? FileManager.default.removeItem(at: persist)
    }
    let list = persist.appending(path: "pinned.json")
    for (contents, copy) in [("{ first", "pinned-unreadable.json"), ("{ second", "pinned-unreadable 2.json")] {
        try Data(contents.utf8).write(to: list)
        let store = DropShelfStore(folder: temp, persistenceFolder: persist)
        store.configurePersistence(folder: persist, enabled: false)
        #expect(!FileManager.default.fileExists(atPath: list.path))
        #expect(try text(of: persist.appending(path: copy)) == contents)
        #expect(store.persistenceError?.contains(copy) == true)
        // Later configuration changes don't hide where the copy went, and pins work again once persistence is back on.
        store.configurePersistence(folder: persist, enabled: false)
        #expect(store.persistenceError?.contains(copy) == true)
        store.configurePersistence(folder: persist, enabled: true)
        #expect(store.persistenceError == nil)
    }
}

@MainActor @Test func turningOffPersistenceBeforeLaunchDeletesTheSavedPinsAndTheirFiles() async throws {
    let temp = try makeTempFolder()
    let persist = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: temp)
        try? FileManager.default.removeItem(at: persist)
    }
    let (_, pinned) = try await shelfWithPinnedFile("secret.txt", temp: temp, persist: persist)
    let copy = try makeFile("saved by the user.txt", "keep", in: pinned.deletingLastPathComponent())

    let relaunched = DropShelfStore(folder: temp, persistenceFolder: persist)
    relaunched.configurePersistence(folder: persist, enabled: false)
    #expect(!FileManager.default.fileExists(atPath: persist.appending(path: "pinned.json").path))
    #expect(!FileManager.default.fileExists(atPath: pinned.path))
    #expect(FileManager.default.fileExists(atPath: copy.path))
}

@MainActor @Test func savedPinsThatCannotBeDeletedAreReportedRetriedAndNotLoadedAgain() throws {
    let temp = try makeTempFolder()
    let persist = try makeTempFolder()
    func lock(_ locked: Bool) throws {
        try FileManager.default.setAttributes([.posixPermissions: locked ? 0o555 : 0o755], ofItemAtPath: persist.path)
    }
    defer {
        try? lock(false)
        try? FileManager.default.removeItem(at: temp)
        try? FileManager.default.removeItem(at: persist)
    }
    let list = persist.appending(path: "pinned.json")
    let first = DropShelfStore(folder: temp, persistenceFolder: persist)
    first.add([ShelfItem(.text("old pin"))])
    first.togglePin(try #require(first.items.first?.id))

    let store = DropShelfStore(folder: temp, persistenceFolder: persist)
    var reported: [String] = []
    store.onPersistenceError = { reported.append($0) }
    try lock(true)
    store.configurePersistence(folder: persist, enabled: false)
    #expect(FileManager.default.fileExists(atPath: list.path))
    #expect(store.persistenceError != nil)
    #expect(reported.count == 1)

    // Pins the user chose to delete don't come back when persistence is turned on again.
    store.configurePersistence(folder: persist, enabled: true)
    #expect(store.items.isEmpty)
    store.configurePersistence(folder: persist, enabled: false)

    // The next change deletes them once macOS allows it, and the warning goes away.
    try lock(false)
    store.configurePersistence(folder: persist, enabled: false)
    #expect(!FileManager.default.fileExists(atPath: list.path))
    #expect(store.persistenceError == nil)
}
