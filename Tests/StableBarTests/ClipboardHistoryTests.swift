import AppKit
import Foundation
@testable import StableBar
import Testing

private typealias History = ClipboardHistoryStateMachine

private func watching(_ configuration: ClipboardHistoryConfiguration = ClipboardHistoryConfiguration(enabled: true)) -> History {
    var history = History()
    _ = history.handle(.configure(configuration))
    return history
}

/// Copies `text` as `copy` describes, and returns what the history did.
@discardableResult
private func copy(_ text: String?, _ copy: History.Copy = .init(app: "com.apple.Safari", appName: "Safari"), into history: inout History,
                  at date: Date = Date(timeIntervalSince1970: 1000)) -> [History.Effect] {
    let effects = history.handle(.changed(copy))
    guard effects == [.read] else { return effects }
    return history.handle(.read(text, at: date))
}

@Test func theClipboardHistoryWatchesOnlyWhileItsOn() {
    var history = History()
    // What an earlier run saved goes at startup, since the configuration no longer keeps it.
    #expect(history.handle(.configure(ClipboardHistoryConfiguration())) == [.deleteSaved])
    #expect(history.handle(.configure(ClipboardHistoryConfiguration())).isEmpty)
    #expect(history.handle(.changed(.init())).isEmpty)
    #expect(history.handle(.configure(ClipboardHistoryConfiguration(enabled: true))) == [.watch(true)])
    #expect(history.mode == .watching)
    copy("hello", into: &history)
    #expect(history.entries.map(\.text) == ["hello"])
    #expect(history.handle(.configure(ClipboardHistoryConfiguration())) == [.watch(false)])
    #expect(history.mode == .off && history.entries.isEmpty)
}

@Test func theClipboardHistoryKeepsTheNewestCopyFirstOnce() {
    var history = watching()
    copy("one", into: &history)
    copy("two", .init(app: "com.microsoft.VSCode", appName: "Code"), into: &history)
    copy("one", into: &history, at: Date(timeIntervalSince1970: 2000))
    #expect(history.entries.map(\.text) == ["one", "two"])
    #expect(history.entries[0].appName == "Safari" && history.entries[1].app == "com.microsoft.VSCode")
    #expect(history.entries[0].date == Date(timeIntervalSince1970: 2000))
    // Blank text, no text and text too long to keep aren't kept.
    copy("  \n", into: &history)
    copy(nil, into: &history)
    copy(String(repeating: "a", count: History.longest + 1), into: &history)
    #expect(history.entries.count == 2)
    // A read with no copy waiting keeps nothing.
    #expect(history.handle(.read("stray", at: .now)).isEmpty && history.entries.count == 2)
}

@Test func theClipboardHistoryLeavesOutSecrets() {
    var history = watching(ClipboardHistoryConfiguration(enabled: true).ignoring(["com.tinyspeck.slackmacgap"]))
    // Marked as secret by the app that copied it.
    #expect(copy("hunter2", .init(types: ["public.utf8-plain-text", "org.nspasteboard.ConcealedType"]), into: &history).isEmpty)
    #expect(copy("123456", .init(types: ["public.utf8-plain-text", "org.nspasteboard.TransientType"]), into: &history).isEmpty)
    // Copied from a password manager, or an app the person ignores.
    #expect(copy("hunter2", .init(app: "com.1password.1password"), into: &history).isEmpty)
    #expect(copy("hunter2", .init(app: "com.apple.Passwords"), into: &history).isEmpty)
    #expect(copy("dm", .init(app: "com.tinyspeck.slackmacgap"), into: &history).isEmpty)
    // Copied while a password field has the keyboard.
    #expect(copy("hunter2", .init(app: "com.apple.Safari", secureInput: true), into: &history).isEmpty)
    // Text that only looks like a key is kept.
    copy("ghp_abcdefghijklmnopqrstuvwxyz0123456789", into: &history)
    #expect(history.entries.map(\.text) == ["ghp_abcdefghijklmnopqrstuvwxyz0123456789"])
}

@Test func aCopyAnyIgnoredAppMayHaveMadeIsLeftOut() {
    var history = watching(ClipboardHistoryConfiguration(enabled: true).ignoring(["com.tinyspeck.slackmacgap"]))
    // Copied in an ignored app or a password manager, then Safari came to the front before the clipboard was checked.
    #expect(copy("dm", .init(app: "com.apple.Safari", alsoInFront: ["com.tinyspeck.slackmacgap"]), into: &history).isEmpty)
    #expect(copy("hunter2", .init(app: "com.apple.Safari", alsoInFront: ["com.bitwarden.desktop"]), into: &history).isEmpty)
    #expect(history.entries.isEmpty)
    // Neither app is left out, so it's kept, without saying which app made it.
    copy("notes", .init(app: "com.apple.Safari", appName: "Safari", alsoInFront: ["com.apple.Notes"]), into: &history)
    #expect(history.entries.map(\.text) == ["notes"] && history.entries[0].app == nil && history.entries[0].appName == nil)
}

@Test func theClipboardHistoryWaitsWhileMacOSAsksBeforeEachRead() {
    var history = watching()
    // macOS asks before each read: nothing is read, and the person is told once.
    #expect(history.handle(.changed(.init(access: .asks))) == [.askForAccess])
    #expect(history.mode == .needsAccess)
    #expect(history.handle(.changed(.init(access: .asks))).isEmpty)
    #expect(history.handle(.changed(.init(access: .denied))).isEmpty)
    // Once StableBar may paste from other apps, it reads again.
    copy("back", into: &history)
    #expect(history.mode == .watching && history.entries.map(\.text) == ["back"])
}

@Test func theCopyMacOSWouldntLetItReadIsReadOnceItMay() {
    var history = watching()
    #expect(history.handle(.allowed(["public.utf8-plain-text"])).isEmpty)
    _ = history.handle(.changed(.init(app: "com.apple.Notes", appName: "Notes", access: .asks)))
    // Allowed with the clipboard unchanged, it reads the copy it waited on, as the app that made it.
    #expect(history.handle(.allowed(["public.utf8-plain-text"])) == [.read])
    #expect(history.mode == .watching)
    _ = history.handle(.read("from before", at: .now))
    #expect(history.entries.first?.text == "from before" && history.entries.first?.app == "com.apple.Notes")
    // A copy marked secret stays out, and a cleared history forgets the copy it waited on.
    _ = history.handle(.changed(.init(access: .denied)))
    #expect(history.handle(.allowed(["org.nspasteboard.ConcealedType"])).isEmpty && history.mode == .watching)
    _ = history.handle(.changed(.init(access: .asks)))
    _ = history.handle(.clear)
    #expect(history.handle(.allowed(["public.utf8-plain-text"])).isEmpty && history.mode == .watching)
}

@Test func aCopyOfStableBarsOwnReplacesTheOneThatWaitedForAccess() {
    var history = watching()
    _ = history.handle(.changed(.init(app: "com.apple.Notes", appName: "Notes", access: .asks)))
    // StableBar put a palette answer on the clipboard since, so there's nothing of Notes' left to read.
    #expect(history.handle(.allowed(nil)).isEmpty)
    #expect(history.mode == .watching && history.entries.isEmpty)
    #expect(history.handle(.allowed(["public.utf8-plain-text"])).isEmpty)
}

@Test func choosingACopyPastesItAndMovesItToTheTop() {
    var history = watching()
    copy("one", into: &history)
    copy("two", into: &history)
    let one = history.entries[1].id
    #expect(history.handle(.choose(one, at: Date(timeIntervalSince1970: 3000))) == [.paste(.text("one"))])
    #expect(history.entries.map(\.text) == ["one", "two"] && history.entries[0].id == one)
    #expect(history.handle(.choose(999, at: .now)).isEmpty)
}

@Test func theClipboardHistoryForgetsOldCopiesAndKeepsItsLimit() {
    var configuration = ClipboardHistoryConfiguration(enabled: true)
    configuration.limit = 5
    configuration.hours = 2
    var history = watching(configuration)
    let start = Date(timeIntervalSince1970: 0)
    for index in 0..<7 { copy("copy \(index)", into: &history, at: start.addingTimeInterval(Double(index) * 3600)) }
    #expect(history.entries.map(\.text) == ["copy 6", "copy 5", "copy 4", "copy 3", "copy 2"])
    #expect(!history.expires(at: start.addingTimeInterval(4 * 3600)))
    #expect(history.expires(at: start.addingTimeInterval(6 * 3600 + 60)))
    _ = history.handle(.expire(start.addingTimeInterval(6 * 3600 + 60)))
    #expect(history.entries.map(\.text) == ["copy 6", "copy 5"])
    #expect(!history.expires(at: start.addingTimeInterval(6 * 3600 + 60)))
    _ = history.handle(.clear)
    #expect(history.entries.isEmpty && history.mode == .watching)
}

@MainActor @Test func theClipboardHistoryForgetsOldCopiesWithoutThePaletteOpen() async {
    var configuration = ClipboardHistoryConfiguration(enabled: true)
    configuration.hours = 1
    var machine = watching(configuration)
    let start = Date(timeIntervalSince1970: 0)
    copy("old", into: &machine, at: start)
    copy("new", into: &machine, at: start.addingTimeInterval(1800))
    let history = ClipboardHistory(machine: machine)
    // Each poll expires what's past `hours`, and leaves the history untouched while nothing is, so views don't redraw.
    await confirmation("Nothing to forget yet", expectedCount: 0) { changed in
        withObservationTracking { _ = history.machine } onChange: { changed() }
        #expect(!history.expire(at: start.addingTimeInterval(3000)))
    }
    #expect(history.entries.count == 2)
    await confirmation("The old copy goes") { changed in
        withObservationTracking { _ = history.machine } onChange: { changed() }
        // It says so, which tells the poll to list the open palette's commands again.
        #expect(history.expire(at: start.addingTimeInterval(3700)))
    }
    #expect(history.entries.map(\.text) == ["new"])
}

private func image(_ byte: UInt8, bytes: Int = 4, type: String = "public.png") -> ClipboardImage {
    ClipboardImage(data: Data(repeating: byte, count: bytes), type: type, width: 1920, height: 1080)
}

/// Copies an image as `copy` describes, with `text` beside it, and returns the image type the history asked for.
private func copyImage(_ image: ClipboardImage?, text: String? = nil, _ copy: History.Copy, into history: inout History) -> History.Effect? {
    _ = history.handle(.changed(copy))
    let effects = history.handle(.read(text, at: Date(timeIntervalSince1970: 1000)))
    guard effects.count == 1, case .readImage = effects[0] else { return nil }
    _ = history.handle(.readImage(image, at: Date(timeIntervalSince1970: 1000)))
    return effects[0]
}

@Test func theClipboardHistoryKeepsImages() {
    var history = watching()
    // A screenshot is an image alone; a PNG is read before a TIFF of the same image.
    #expect(copyImage(image(1), .init(types: ["public.tiff", "public.png"], app: "com.apple.screencaptureui"), into: &history)
        == .readImage("public.png"))
    #expect(history.entries.map(\.content) == [.image(image(1))])
    // A browser's Copy Image adds the image's address as text, which the image wins over.
    #expect(copyImage(image(2, type: "public.tiff"), text: "https://example.com/cat.png", .init(types: ["public.utf8-plain-text", "public.tiff"]),
                      into: &history) == .readImage("public.tiff"))
    #expect(history.entries.first?.image == image(2, type: "public.tiff"))
    // Cells copied from a spreadsheet keep their text.
    #expect(copyImage(image(3), text: "Name\tTotal\nRent\t1200", .init(types: ["public.utf8-plain-text", "public.png"]), into: &history) == nil)
    #expect(history.entries.first?.text == "Name\tTotal\nRent\t1200")
    // A cell's text that reads like a scheme and a value isn't an address.
    for cell in ["Note:x", "Total:42"] {
        #expect(copyImage(image(5), text: cell, .init(types: ["public.utf8-plain-text", "public.png"]), into: &history) == nil, "\(cell)")
        #expect(history.entries.first?.text == cell)
    }
    // An image that can't be read keeps the address copied with it.
    _ = copyImage(nil, text: "https://example.com/broken.png", .init(types: ["public.utf8-plain-text", "public.png"]), into: &history)
    #expect(history.entries.first?.text == "https://example.com/broken.png")
    // The same image copied again moves up, and choosing it pastes it as it was copied.
    _ = copyImage(image(1), .init(types: ["public.png"]), into: &history)
    #expect(history.entries.filter { $0.image != nil }.count == 2 && history.entries[0].image == image(1))
    let first = history.entries[0].id
    #expect(history.handle(.choose(first, at: .now)) == [.paste(.image(image(1)))])
    // An image's address can be data too.
    #expect(copyImage(image(6), text: "data:image/png;base64,iVBORw0KGgo=", .init(types: ["public.utf8-plain-text", "public.png"]),
                      into: &history) == .readImage("public.png"))
}

@MainActor @Test func anImageIsReadWithItsSizeWithoutDrawingIt() throws {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("StableBarTests.\(UUID().uuidString)"))
    defer { pasteboard.releaseGlobally() }
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 3, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
                                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    pasteboard.clearContents()
    pasteboard.setData(png, forType: .png)
    #expect(ClipboardHistory.image("public.png", on: pasteboard) == ClipboardImage(data: png, type: "public.png", width: 3, height: 2))
    // macOS makes a TIFF of a PNG for an app that asks for one, so an image put back as PNG pastes there too.
    #expect(ClipboardHistory.image("public.tiff", on: pasteboard).map { [$0.width, $0.height] } == [3, 2])
    pasteboard.clearContents()
    pasteboard.setData(Data("not an image".utf8), forType: .png)
    #expect(ClipboardHistory.image("public.png", on: pasteboard) == nil)
}

@Test func theOldestImagesGoOnceTheyTakeTooMuchMemory() {
    var history = History(largestImage: 6, imageBudget: 10)
    _ = history.handle(.configure(ClipboardHistoryConfiguration(enabled: true)))
    let png = History.Copy(types: ["public.png"])
    _ = copyImage(image(1, bytes: 4), png, into: &history)
    copy("between", into: &history)
    _ = copyImage(image(2, bytes: 4), png, into: &history)
    // Too large to keep at all, in bytes or in pixels, which a small file can claim.
    _ = copyImage(image(3, bytes: 7), png, into: &history)
    _ = copyImage(ClipboardImage(data: Data([5]), type: "public.png", width: 50_000, height: 50_000), png, into: &history)
    _ = copyImage(ClipboardImage(data: Data([6]), type: "public.png", width: 0, height: 10), png, into: &history)
    #expect(history.entries.compactMap(\.image) == [image(2, bytes: 4), image(1, bytes: 4)])
    // A third image takes the budget past 10 bytes, so the oldest image goes, and the text stays.
    _ = copyImage(image(4, bytes: 4), png, into: &history)
    #expect(history.entries.compactMap(\.image) == [image(4, bytes: 4), image(2, bytes: 4)])
    #expect(history.entries.map(\.text).contains("between"))
}

@Test func pinnedCopiesComeFirstAndStay() {
    var configuration = ClipboardHistoryConfiguration(enabled: true)
    configuration.limit = 2
    configuration.hours = 1
    var history = watching(configuration)
    let start = Date(timeIntervalSince1970: 0)
    copy("a", into: &history, at: start)
    copy("b", into: &history, at: start.addingTimeInterval(60))
    let a = history.entries[1].id, b = history.entries[0].id
    _ = history.handle(.pin(a, at: start.addingTimeInterval(120)))
    _ = history.handle(.pin(b, at: start.addingTimeInterval(180)))
    // The latest pinned first, and the limit counts only the unpinned ones.
    for (index, text) in ["c", "d", "e"].enumerated() { copy(text, into: &history, at: start.addingTimeInterval(Double(240 + index * 60))) }
    #expect(history.entries.map(\.text) == ["b", "a", "e", "d"])
    // Copied again, a pinned text stays pinned, and choosing it keeps it among the pinned.
    copy("a", into: &history, at: start.addingTimeInterval(500))
    #expect(history.entries.map(\.text) == ["b", "a", "e", "d"] && history.entries[1].pinned != nil)
    _ = history.handle(.choose(history.entries[1].id, at: start.addingTimeInterval(600)))
    #expect(history.entries.map(\.text) == ["b", "a", "e", "d"])
    // Neither expiry nor clearing forgets a pinned copy.
    _ = history.handle(.expire(start.addingTimeInterval(7200)))
    #expect(history.entries.map(\.text) == ["b", "a"])
    copy("f", into: &history, at: start.addingTimeInterval(7200))
    _ = history.handle(.clear)
    #expect(history.entries.map(\.text) == ["b", "a"])
    // Unpinned, a copy goes back among the rest by its date, within the limit.
    copy("g", into: &history, at: start.addingTimeInterval(7300))
    copy("h", into: &history, at: start.addingTimeInterval(7400))
    _ = history.handle(.unpin(history.entries[0].id))
    #expect(history.entries.map(\.text) == ["a", "h", "g"])
    _ = history.handle(.unpin(history.entries[0].id))
    #expect(history.entries.map(\.text) == ["h", "g"])
    _ = history.handle(.delete(history.entries[0].id))
    #expect(history.entries.map(\.text) == ["g"])
}

@Test func theClipboardHistoryKeepsFormattingAndPastesWithoutIt() {
    var history = watching()
    let rtf = ClipboardRichText(data: Data("{\\rtf1 \\b bold}".utf8), type: "public.rtf")
    _ = history.handle(.changed(.init(types: ["public.rtf", "public.utf8-plain-text"])))
    _ = history.handle(.read("bold", rich: rtf, at: Date(timeIntervalSince1970: 1000)))
    #expect(history.entries.map(\.content) == [.text("bold", rich: rtf)])
    let id = history.entries[0].id
    #expect(history.handle(.choose(id, at: .now)) == [.paste(.text("bold", rich: rtf))])
    #expect(history.handle(.choose(id, plain: true, at: .now)) == [.paste(.text("bold"))])
    #expect(history.handle(.copy(id, at: .now)) == [.copy(.text("bold", rich: rtf))])
    // The same text copied without formatting replaces it, since copies are the same by their plain text.
    copy("bold", into: &history)
    #expect(history.entries.map(\.content) == [.text("bold")])
    // Formatting past the size limit isn't kept, but its text is.
    _ = history.handle(.changed(.init(types: ["public.html"])))
    _ = history.handle(.read("big", rich: ClipboardRichText(data: Data(count: History.longest + 1), type: "public.html"), at: .now))
    #expect(history.entries.first?.content == .text("big"))
}

@Test func aCopyOfFilesIsKeptAsFiles() {
    var history = watching()
    let files = [URL(filePath: "/Users/me/cat.png"), URL(filePath: "/Users/me/Notes")]
    // Finder adds the name as text and the icon as an image, neither of which was copied.
    #expect(copy("cat.png", .init(types: ["public.file-url", "public.utf8-plain-text", "public.tiff"]), into: &history) == [.readFiles])
    _ = history.handle(.readFiles(files, at: .now))
    #expect(history.entries.map(\.content) == [.files(files)] && history.entries[0].kind == .file)
    #expect(history.handle(.choose(history.entries[0].id, plain: true, at: .now)) == [.paste(.files(files))])
    // Without file URLs to read, the name is kept.
    _ = copy("draft.txt", .init(types: ["NSFilenamesPboardType", "public.utf8-plain-text"]), into: &history)
    _ = history.handle(.readFiles([], at: .now))
    #expect(history.entries.first?.text == "draft.txt")
}

@Test func eachCopyHasAKind() {
    let kinds: [(History.Content, History.Kind)] = [
        (.text("hello world"), .text), (.text(" https://example.com/a?b=c\n"), .link), (.text("slack://channel?id=1"), .link),
        (.text("Total:42"), .text), (.text("https://example.com and more"), .text), (.text("mailto:me@example.com"), .text),
        (.image(image(1)), .image), (.files([URL(filePath: "/tmp/a")]), .file),
    ]
    for (content, kind) in kinds {
        #expect(History.Entry(id: 1, content: content, app: nil, appName: nil, date: .now).kind == kind, "\(content)")
    }
}

@Test func aPersistedHistoryLoadsBeforeWatchingAndSavesEachChange() {
    var configuration = ClipboardHistoryConfiguration(enabled: true)
    configuration.persist = true
    var history = History()
    #expect(history.handle(.configure(configuration)) == [.load])
    #expect(history.mode == .loading)
    let saved = History.Entry(id: 7, content: .text("saved"), app: nil, appName: nil, date: Date(timeIntervalSince1970: 500))
    #expect(history.handle(.loaded([saved])) == [.watch(true), .save])
    // A new copy gets an id of its own, and each change saves.
    #expect(copy("new", into: &history) == [.save])
    #expect(history.entries.map(\.id) == [8, 7])
    #expect(history.handle(.pin(7, at: .now)) == [.save])
    #expect(history.handle(.expire(Date(timeIntervalSince1970: 0))).isEmpty)
    // Turning persist off deletes what was saved, and on again saves it.
    configuration.persist = false
    #expect(history.handle(.configure(configuration)) == [.deleteSaved])
    #expect(copy("memory", into: &history).isEmpty)
    configuration.persist = true
    #expect(history.handle(.configure(configuration)) == [.save])
    configuration.enabled = false
    #expect(history.handle(.configure(configuration)) == [.watch(false), .deleteSaved])
    // Started without persist, it deletes what an earlier run saved, once.
    var started = History()
    #expect(started.handle(.configure(ClipboardHistoryConfiguration(enabled: true))) == [.watch(true), .deleteSaved])
    #expect(started.handle(.configure(ClipboardHistoryConfiguration(enabled: true))).isEmpty)
}

@Test func eachConfigurationFileKeepsItsOwnSavedHistory() {
    let root = URL(filePath: "/tmp/Clipboard", directoryHint: .isDirectory)
    let main = ClipboardHistoryFolder(configuration: URL(filePath: "/Users/me/.config/stablebar/config.json"), root: root)
    #expect(main.url.deletingLastPathComponent().path == root.path)
    #expect(main.url == ClipboardHistoryFolder(configuration: URL(filePath: "/Users/me/.config/stablebar/../stablebar/config.json"), root: root).url)
    #expect(main.url != ClipboardHistoryFolder(configuration: URL(filePath: "/tmp/scratch/config.json"), root: root).url)
}

@MainActor @Test func quittingWaitsForTheClipboardHistoryToBeSaved() async throws {
    let folder = ClipboardHistoryFolder(url: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "Clipboard"))
    defer { try? FileManager.default.removeItem(at: folder.url.deletingLastPathComponent()) }
    var configuration = ClipboardHistoryConfiguration(enabled: true)
    configuration.persist = true
    var machine = History()
    _ = machine.handle(.configure(configuration))
    _ = machine.handle(.loaded([History.Entry(id: 1, content: .text("saved"), app: nil, appName: nil, date: .now)]))
    let history = ClipboardHistory(machine: machine, folder: folder)
    var saved = false
    #expect(!history.finishSaving { saved = true })
    history.delete(1)
    #expect(history.finishSaving { saved = true })
    try await awaitCondition { saved }
    #expect(try folder.load().isEmpty && FileManager.default.fileExists(atPath: folder.url.appending(path: "index.json").path))
    #expect(!history.finishSaving { saved = false } && saved)
}

@Test func aSavedClipboardHistoryReadsBack() throws {
    let folder = ClipboardHistoryFolder(url: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "Clipboard"))
    defer { try? FileManager.default.removeItem(at: folder.url.deletingLastPathComponent()) }
    #expect(try folder.load().isEmpty)
    let date = Date(timeIntervalSince1970: 1000)
    var entries = [
        History.Entry(id: 4, content: .text("bold", rich: ClipboardRichText(data: Data("{\\rtf1 bold}".utf8), type: "public.rtf")),
                      app: "com.apple.TextEdit", appName: "TextEdit", date: date, pinned: date),
        History.Entry(id: 3, content: .image(image(1)), app: nil, appName: nil, date: date),
        History.Entry(id: 2, content: .files([URL(filePath: "/Users/me/cat.png")]), app: "com.apple.finder", appName: "Finder", date: date),
        History.Entry(id: 1, content: .text("plain"), app: nil, appName: nil, date: date),
    ]
    try folder.save(entries)
    #expect(try folder.load() == entries)
    let attributes = { (path: String) in try FileManager.default.attributesOfItem(atPath: folder.url.appending(path: path).path)[.posixPermissions] as? Int }
    #expect(try attributes("") == 0o700 && attributes("index.json") == 0o600 && attributes("3") == 0o600)
    // The files of entries gone are removed.
    entries.remove(at: 1)
    try folder.save(entries)
    #expect(try folder.load() == entries)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).sorted() == ["4", "index.json"])
    try folder.delete()
    #expect(!FileManager.default.fileExists(atPath: folder.url.path))
}

@MainActor @Test func theClipboardRowsOfferTheirActions() {
    var machine = watching()
    copy("hello", into: &machine, at: .now)
    _ = machine.handle(.changed(.init(types: ["public.png"])))
    _ = machine.handle(.read(nil, at: .now))
    _ = machine.handle(.readImage(image(1), at: .now))
    _ = machine.handle(.pin(1, at: .now))
    let rows = PaletteSources.clipboard(ClipboardHistory(machine: machine), sharing: false).map(\.command)
    #expect(rows.map(\.id) == ["clipboard:1", "clipboard:2", "stablebar:clearClipboard"])
    #expect(rows[0].actions.map(\.id) == ["plainText", "copy", "unpin", "delete"] && rows[0].subtitle?.hasPrefix("Pinned · ") == true)
    #expect(rows[1].actions.map(\.id) == ["copy", "pin", "delete"] && rows[1].actions.map(\.shortcut) == ["⇧⌘C", "⇧⌘P", "⌃X"])
}

@Test func aClipboardPreviewIsOneShortLine() {
    #expect(ClipboardPreview.title("  let a = 1\n\n\tlet b = 2  ") == "let a = 1 let b = 2")
    #expect(ClipboardPreview.title(String(repeating: "word ", count: 100), length: 12) == "word word w…")
    #expect(ClipboardPreview.lines("one\ntwo\n\nthree") == "3 lines" && ClipboardPreview.lines("one\n") == nil)
}

// MARK: The palette's clipboard scope

@Test func thePaletteOpensOnTheClipboardAndSwitchesBack() {
    var palette = CommandPaletteStateMachine()
    #expect(palette.handle(.toggle(.clipboard)) == [.show, .loadCommands])
    #expect(palette.scope == .clipboard)
    // The palette's own shortcut switches to everything without closing.
    #expect(palette.handle(.toggle(.everything)) == [.loadCommands])
    #expect(palette.scope == .everything && palette.isLoading)
    #expect(palette.handle(.open(.everything)).isEmpty)
    #expect(palette.handle(.open(.clipboard)) == [.loadCommands])
    #expect(palette.handle(.toggle(.clipboard)) == [.hide])
    #expect(palette.mode == .closed)
}

@Test func theClipboardScopeFindsEveryWordAndKeepsTheNewestFirst() {
    var palette = CommandPaletteStateMachine()
    _ = palette.handle(.open(.clipboard))
    let copies = [
        PaletteCommand(id: "clipboard:3", title: "Café au lait", kind: .clipboard),
        PaletteCommand(id: "clipboard:2", title: "git push origin main", kind: .clipboard, keywords: ["git push origin main\n--force"]),
        PaletteCommand(id: "clipboard:1", title: "Main street 4", kind: .clipboard),
    ]
    _ = palette.handle(.commandsLoaded(copies, finished: true))
    #expect(palette.results.map(\.command.id) == ["clipboard:3", "clipboard:2", "clipboard:1"])
    _ = palette.handle(.queryChanged("MAIN"))
    #expect(palette.results.map(\.command.id) == ["clipboard:2", "clipboard:1"])
    _ = palette.handle(.queryChanged("force push"))
    #expect(palette.results.map(\.command.id) == ["clipboard:2"])
    #expect(palette.results[0].titleMatches == Array(4..<8))
    _ = palette.handle(.queryChanged("cafe"))
    #expect(palette.results.map(\.command.id) == ["clipboard:3"] && palette.results[0].titleMatches == [0, 1, 2, 3])
    // Pasting a copy isn't remembered among the commands run lately.
    #expect(palette.handle(.submit) == [.hide])
    _ = palette.handle(.hidden)
    #expect(palette.handle(.launchDelayEnded) == [.run(copies[0])])
    #expect(palette.recents.isEmpty)
}

@MainActor @Test func theClipboardHistoryHidesWhileTheScreenIsShared() {
    var machine = watching()
    copy("secret plan", into: &machine, at: .now)
    let history = ClipboardHistory(machine: machine)
    #expect(PaletteSources.clipboard(history, sharing: false).map(\.command.id) == ["clipboard:1", "stablebar:clearClipboard"])
    #expect(PaletteSources.clipboardCommands(history, sharing: false).map(\.command.subtitle) == ["1 copy", nil])
    // Shared, the history lists nothing, and the palette only offers to open it, without saying how much it holds.
    #expect(PaletteSources.clipboard(history, sharing: true).isEmpty)
    let commands = PaletteSources.clipboardCommands(history, sharing: true)
    #expect(commands.map(\.command.id) == ["stablebar:clipboard"] && commands[0].command.subtitle == nil)
    // An open palette swaps only these, keeping the menus it read around them, so the command selected stays.
    let menu = { (id: String) in PaletteEntry(command: PaletteCommand(id: id, title: id, kind: .menu)) {} }
    let listed = [menu("menu:a")] + PaletteSources.clipboardCommands(history, sharing: false) + [menu("menu:b")]
    #expect(PaletteSources.replacingClipboardCommands(in: listed, with: commands).map(\.command.id)
        == ["menu:a", "stablebar:clipboard", "menu:b"])
    // Without StableBar's own commands listed, none are left.
    #expect(PaletteSources.replacingClipboardCommands(in: listed, with: []).map(\.command.id) == ["menu:a", "menu:b"])
    // Turned off and on again while the palette is open, they come back after the rest.
    #expect(PaletteSources.replacingClipboardCommands(in: [menu("menu:a")], with: commands).map(\.command.id)
        == ["menu:a", "stablebar:clipboard"])
}

@MainActor @Test func returnPastesACopyAndRunsTheClipboardsOtherRows() {
    var machine = watching()
    copy("hello", into: &machine, at: .now)
    var palette = CommandPaletteStateMachine()
    _ = palette.handle(.open(.clipboard))
    _ = palette.handle(.commandsLoaded(PaletteSources.clipboard(ClipboardHistory(machine: machine), sharing: false).map(\.command), finished: true))
    #expect(palette.selected?.kind.action == "Paste")
    _ = palette.handle(.move(1))
    #expect(palette.selected?.id == "stablebar:clearClipboard" && palette.selected?.kind.action == "Run")
}

@MainActor @Test func theClipboardScopeSearchesTheWholeOfALongCopy() {
    var machine = watching()
    copy(String(repeating: "a", count: 40_000) + " Unique-Tail", into: &machine, at: .now)
    copy("short", into: &machine, at: .now)
    let commands = PaletteSources.clipboard(ClipboardHistory(machine: machine), sharing: false).map(\.command)
    #expect(PaletteRanking.filter(commands, query: "unique-tail", limit: 10).map(\.command.id) == ["clipboard:1"])
}

@Test func thePaletteDecodesItsClipboardHistory() throws {
    let configuration = try JSONDecoder().decode(Configuration.self, from: Data(#"""
    {"commandPalette":{"clipboard":{"enabled":true,"hotkey":"cmd+shift+v","doublePress":"right opt","limit":100,"hours":8,
     "ignoreApps":["com.tinyspeck.slackmacgap"]}},"widgets":[]}
    """#.utf8))
    let clipboard = configuration.commandPalette.clipboard
    #expect(clipboard.enabled && clipboard.hotkey?.display == "⇧⌘V" && clipboard.doublePress == DoublePressKey(.option, side: .right))
    #expect(clipboard.limit == 100 && clipboard.hours == 8 && clipboard.ignoreApps == ["com.tinyspeck.slackmacgap"])
    let defaults = try JSONDecoder().decode(Configuration.self, from: Data(#"{"widgets":[]}"#.utf8))
    #expect(!defaults.commandPalette.clipboard.enabled && defaults.commandPalette.clipboard.limit == 50)
    for document in [#"{"commandPalette":{"clipboard":{"limit":1}}}"#, #"{"commandPalette":{"clipboard":{"hours":0}}}"#,
                     #"{"commandPalette":{"clipboard":{"hotkey":"v"}}}"#, #"{"commandPalette":{"clipboard":{"images":true}}}"#] {
        #expect(throws: (any Error).self, "\(document)") { try JSONDecoder().decode(Configuration.self, from: Data(document.utf8)) }
    }
}

@Test func aDoublePressThePaletteUsesDoesntOpenTheClipboardToo() throws {
    func configuration(_ palette: String, _ clipboard: String, enabled: Bool = true) throws -> CommandPaletteConfiguration {
        try JSONDecoder().decode(CommandPaletteConfiguration.self, from: Data(#"""
        {"doublePress":"\#(palette)","clipboard":{"enabled":\#(enabled),"doublePress":"\#(clipboard)"}}
        """#.utf8))
    }
    // The same key, or one side of a key the palette takes on either side, opens the palette only.
    #expect(try configuration("right opt", "right opt").clipboardDoublePress == nil)
    #expect(try configuration("opt", "right opt").clipboardDoublePress == nil)
    #expect(try configuration("right cmd", "cmd").clipboardDoublePress == nil)
    #expect(try configuration("fn", "fn").clipboardDoublePress == nil)
    // The other side, or another modifier, opens the clipboard history.
    #expect(try configuration("right opt", "left opt").clipboardDoublePress == DoublePressKey(.option, side: .left))
    #expect(try configuration("right cmd", "right opt").clipboardDoublePress == DoublePressKey(.option, side: .right))
    #expect(try configuration("right cmd", "right opt", enabled: false).clipboardDoublePress == nil)
}

@Test func removingTheLastIgnoredAppKeepsAnIncludedListFromComingBack() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try Data(#"{"commandPalette":{"clipboard":{"enabled":true,"ignoreApps":["com.tinyspeck.slackmacgap"]}}}"#.utf8)
        .write(to: directory.appending(path: "base.json"))
    var ids: [String] = []
    let root = try CommandPaletteSettings.ignoreApps([]).applying(to: ["includes": .array([.string("base.json")]), "widgets": .array([])],
                                                                  widgetIDs: &ids)
    try JSONEncoder().encode(ConfigurationValue.object(root)).write(to: directory.appending(path: "config.json"))
    var loader = ConfigurationLoader()
    let clipboard = try loader.load(directory.appending(path: "config.json")).commandPalette.clipboard
    #expect(clipboard.enabled && clipboard.ignoreApps.isEmpty)
}

private extension ClipboardHistoryConfiguration {
    func ignoring(_ apps: [String]) -> Self {
        var configuration = self
        configuration.ignoreApps = apps
        return configuration
    }
}
