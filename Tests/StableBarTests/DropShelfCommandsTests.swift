import AppKit
@testable import StableBar
import SwiftUI
import Testing

/// Runs `body` with an empty shelf, zone and runner in place of the app's, and a folder for the shelf's files.
@MainActor private func withShelf(_ configuration: String = "{}", _ body: (DropShelfStore, URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "stablebar-shelf-commands-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let (zone, shelf, runner) = (DropZone.shared, DropShelfStore.shared, DropShelfActionRunner.shared)
    defer {
        DropShelfActionRunner.shared.reset()
        (DropZone.shared, DropShelfStore.shared, DropShelfActionRunner.shared) = (zone, shelf, runner)
        try? FileManager.default.removeItem(at: folder)
    }
    DropShelfActionRunner.shared = DropShelfActionRunner()
    DropShelfStore.shared = DropShelfStore(folder: folder)
    DropZone.shared = DropZone()
    // Sets the configuration alone: `configure` would read the pinned items on disk and watch for drags.
    DropZone.shared.showSample(SceneFile.DropZone(), configuration: try JSONDecoder().decode(DropZoneConfiguration.self, from: Data(configuration.utf8)))
    try body(DropShelfStore.shared, folder)
}

@MainActor private func ids(_ item: ShelfItem) -> [String] { DropShelfCommands.commands(for: item).map(\.id) }

private func file(_ name: String) -> ShelfItem { ShelfItem(.file(URL(filePath: "/nonexistent/\(name)"))) }

private let link = ShelfItem(.link(URL(string: "https://example.com/?utm_source=a")!))

// MARK: The list

@MainActor @Test func eachKindOfItemListsWhatFitsIt() throws {
    try withShelf { _, _ in
        let universal = ["quickLook", "zip", "reveal", "open", "share", "airDrop", "copy", "copyPath", "pin", "remove"]
        let image = ids(file("a.png"))
        #expect(image.starts(with: ["removeBackground", "extractText"]))
        #expect(Set(image).isSuperset(of: ["convert:png", "convert:jpeg", "resize:1920", "resize:1080", "resize:half", "stripMetadata",
                                           "rotate", "saveAsPDF", "scanCode"]))
        #expect(Array(image.suffix(universal.count)) == universal)
        #expect(ids(file("a.pdf")) == ["reducePDF:light", "reducePDF:balanced", "reducePDF:small", "extractText", "exportPages", "splitPages",
                                       "rotate", "stripMetadata", "lockPDF"] + universal)
        #expect(ids(file("a.mov")) == ["compressVideo:hd1080", "compressVideo:hd720", "compressVideo:hevc", "videoToGIF", "stripAudio",
                                       "extractAudio"] + universal)
        #expect(ids(file("a.zip")) == ["unzip"] + universal.filter { $0 != "zip" })
        #expect(ids(file("a.xyz")) == universal)
        #expect(ids(link) == ["cleanLink", "generateQR", "copyMarkdown", "open", "share", "airDrop", "copy", "pin", "remove"])
        #expect(ids(ShelfItem(.text("hi"))) == ["saveText:txt", "saveText:md", "generateQR", "share", "copy", "pin", "remove"])
        #expect(ids(ShelfItem(.text("{\"a\": 1}"))).contains("formatJSON"))
    }
}

@MainActor @Test func aRowsOwnActionIsOneOfItsMenus() throws {
    try withShelf(#"{ "shelf": { "pdfQuality": "small", "videoPreset": "hevc" } }"#) { _, _ in
        for (item, id) in [(file("a.png"), "removeBackground"), (file("a.pdf"), "reducePDF:small"), (file("a.mov"), "compressVideo:hevc"),
                           (file("a.zip"), "unzip"), (link, "cleanLink"), (ShelfItem(.text("hi")), "saveText:txt")] {
            #expect(DropShelfCommands.primary(for: item)?.id == id)
            #expect(ids(item).contains(id))
        }
        #expect(DropShelfCommands.primary(for: file("a.xyz")) == nil)
    }
}

@MainActor @Test func onlyFilesTheShelfMadeCanBeRenamedOrSavedBesideTheirOriginal() throws {
    try withShelf { shelf, folder in
        let made = folder.appending(path: "photo cutout.png")
        try Data().write(to: made)
        shelf.add([ShelfItem(.file(made), sourceURL: URL(filePath: "/nonexistent/photo.png"))], owned: [made])
        #expect(Set(ids(shelf.items[0])).isSuperset(of: ["rename", "saveBeside"]))
        #expect(Set(ids(file("photo.png"))).isDisjoint(with: ["rename", "saveBeside"]))

        DropShelfCommands.commands(for: shelf.items[0]).first { $0.id == "rename" }?.run()
        #expect(DropShelfActionRunner.shared.prompt == .rename(shelf.items[0].id))
        #expect(DropShelfActionRunner.shared.promptInput == "photo cutout.png")
        DropShelfActionRunner.shared.prompt = nil
        #expect(DropShelfActionRunner.shared.promptInput.isEmpty)
    }
}

@MainActor @Test func aBusyItemOffersOnlyToCancel() throws {
    try withShelf { shelf, _ in
        shelf.add([file("a.pdf")])
        DropShelfActionRunner.shared.run(itemID: shelf.items[0].id, status: "Busy") { ShelfActionOutput() }
        #expect(ids(shelf.items[0]) == ["cancel"])
        DropShelfCommands.commands(for: shelf.items[0])[0].run()
        #expect(ids(shelf.items[0]).count > 1)
    }
}

@MainActor @Test func severalItemsListWhatFitsTheirFilesTogether() throws {
    let targets = #"{ "targets": ["shelf", { "id": "up", "title": "Upload", "command": "true", "extensions": ["pdf"] }] }"#
    try withShelf(targets) { _, _ in
        let mixed = [file("a.pdf"), file("b.pdf"), file("c.png"), link]
        #expect(DropShelfCommands.commands(forAll: mixed).map(\.id) == ["zip", "mergePDFs", "reducePDFs", "removeBackgrounds", "optimizeImages",
                                                                        "script:up", "share", "airDrop", "copyPath"])
        #expect(DropShelfCommands.commands(forAll: [file("c.png"), file("d.png")]).map(\.id).contains("imagesToPDF"))
        #expect(DropShelfCommands.commands(forAll: [ShelfItem(.text("a")), ShelfItem(.text("b"))]).map(\.id) == ["share", "copyPath"])
        #expect(ids(file("a.pdf")).contains("script:up"))
        #expect(!ids(file("c.png")).contains("script:up"))
    }
}

@MainActor @Test func commandsInASubmenuSayAllTheyDoOnTheirOwn() throws {
    try withShelf { _, _ in
        for item in [file("a.png"), file("a.pdf"), file("a.mov")] {
            let commands = DropShelfCommands.commands(for: item)
            #expect(Set(commands.map(\.id)).count == commands.count)
            #expect(Set(commands.map(\.title)).count == commands.count)
        }
    }
}

// MARK: The palette

@MainActor @Test func thePaletteListsTheShelfWhileItsUsed() throws {
    try withShelf { shelf, _ in
        #expect(PaletteSources.shelf().isEmpty)
        shelf.add([ShelfItem(.text("Meet at 6"))])
        let one = PaletteSources.shelf().map(\.command)
        #expect(one.map(\.title) == ["Open Shelf", "Paste to Shelf", "Clear Shelf", "Meet at 6"])
        #expect(one[0].subtitle == "1 item")
        #expect(one[0].actions.isEmpty)
        shelf.add([file("a.pdf")])
        #expect(PaletteSources.shelf().first?.command.subtitle == "2 items")
        shelf.setMasked(true)
        #expect(PaletteSources.shelf().isEmpty)
    }
}

@MainActor @Test func anEmptyShelfOpensAndTakesAPasteWhileTheDropZoneIsOn() throws {
    try withShelf(#"{ "enabled": true }"#) { _, _ in
        let commands = PaletteSources.shelf().map(\.command)
        #expect(commands.map(\.id) == ["stablebar:shelf", "stablebar:pasteToShelf"])
        #expect(commands[0].subtitle == "Empty")
    }
}

@MainActor @Test func aShelfRowOffersAFewActionsAndTheWayToTheRest() throws {
    try withShelf(#"{ "shelf": { "pdfQuality": "small" }, "targets": [{ "id": "up", "title": "Upload", "command": "true" }] }"#) { shelf, _ in
        shelf.add([ShelfItem(.text("Meet at 6")), link, file("a.xyz"), file("a.pdf")])
        let rows = Dictionary(uniqueKeysWithValues: PaletteSources.shelf().map { ($0.command.title, $0.command) })
        let pdf = try #require(rows["a.pdf"]), text = try #require(rows["Meet at 6"])
        #expect(pdf.actions.map(\.id) == ["showOnShelf", "reducePDF:small", "quickLook", "reveal", "copy", "copyPath", "pin", "remove"])
        #expect(pdf.actions[1].title == "Reduce PDF Size")
        #expect(pdf.actions.filter(\.keepsOpen).map(\.id) == ["quickLook", "pin", "remove"])
        #expect(pdf.file?.path == "/nonexistent/a.pdf")
        #expect(pdf.action == "Open")
        #expect(rows["a.xyz"]?.actions.map(\.id) == ["showOnShelf", "quickLook", "reveal", "copy", "copyPath", "pin", "remove"])
        #expect(rows[link.title]?.actions.map(\.id) == ["showOnShelf", "cleanLink", "copy", "pin", "remove"])
        #expect(text.actions.map(\.id) == ["showOnShelf", "saveText:txt", "pin", "remove"])
        #expect(text.action == "Copy")
    }
}

@MainActor @Test func aBusyShelfRowOffersToCancel() throws {
    try withShelf { shelf, _ in
        shelf.add([file("a.pdf")])
        DropShelfActionRunner.shared.run(itemID: shelf.items[0].id, status: "Busy") { ShelfActionOutput() }
        let row = try #require(PaletteSources.shelf().last)
        #expect(row.command.subtitle == "Busy")
        #expect(row.command.actions.map(\.id) == ["showOnShelf", "cancel"])
        row.perform?("cancel")
        #expect(DropShelfActionRunner.shared.runningItems.isEmpty)
    }
}

@MainActor @Test func showingAnItemOnTheShelfScrollsToIt() async throws {
    // Its own, not the shared ones: other tests run while this one waits.
    let shelf = DropShelfStore(), runner = DropShelfActionRunner()
    shelf.add((1...30).map { ShelfItem(.text("Note \($0)")) })
    let host = NSHostingView(rootView: DropShelfView(shelf: shelf, runner: runner))
    host.frame = NSRect(origin: .zero, size: host.fittingSize)
    let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }

    func scrollView() -> NSScrollView? {
        host.layoutSubtreeIfNeeded()
        var views: [NSView] = [host]
        while let view = views.popLast() {
            if let scroll = view as? NSScrollView { return scroll }
            views += view.subviews
        }
        return nil
    }
    func offset() -> CGFloat? { scrollView()?.contentView.bounds.minY }
    try await awaitCondition { offset() != nil }
    let start = try #require(offset()), last = try #require(shelf.items.last?.id)
    // The second time, after it was scrolled away, shows it again.
    for _ in 0..<2 {
        runner.shownItem = .init(last)
        try await awaitCondition { (offset() ?? start) > start + DropShelfPanel.rowHeight }
        let scroll = try #require(scrollView())
        scroll.contentView.scroll(to: NSPoint(x: 0, y: start))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await awaitCondition { offset() == start }
    }
}

@MainActor @Test func theShelfTellsWhenPinningMovedAFile() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "stablebar-shelf-pin-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let made = folder.appending(path: "cutout.png")
    try Data("a".utf8).write(to: made)
    let shelf = DropShelfStore(folder: folder, persistenceFolder: folder.appending(path: "Kept", directoryHint: .isDirectory))
    shelf.add([ShelfItem(.file(made))], owned: [made])
    var told: [URL?] = []
    shelf.onItemsChange = { [weak shelf] _ in told.append(shelf?.items.first?.fileURL) }
    shelf.togglePin(shelf.items[0].id)
    #expect(told == [made])
    try await awaitCondition { told.count == 2 }
    #expect(told.last??.deletingLastPathComponent().lastPathComponent == "Pinned")
}

@MainActor @Test func aLongFileNameIsFoundByItsEnd() throws {
    try withShelf { shelf, _ in
        let name = String(repeating: "a", count: 180) + " zebra.pdf"
        shelf.add([file(name)])
        #expect(PaletteSources.shelf().last?.command.title == name)
    }
}

@MainActor @Test func aShelfRowRunsItsActionOnTheItemAsItIsNow() throws {
    try withShelf { shelf, _ in
        shelf.add([ShelfItem(.text("first")), ShelfItem(.text("second"))])
        let row = try #require(PaletteSources.shelf().first { $0.command.title == "first" })
        row.perform?("pin")
        #expect(shelf.items.first?.title == "first" && shelf.items.first?.isPinned == true)
        row.perform?("pin")
        #expect(shelf.items.allSatisfy { !$0.isPinned })
        shelf.setMasked(true)
        row.perform?("remove")
        #expect(shelf.items.count == 2)
        shelf.setMasked(false)
        row.perform?("remove")
        #expect(shelf.items.map(\.title) == ["second"])
        // What stays on the shelf isn't run from here.
        PaletteSources.shelf().last?.perform?("saveText:md")
        #expect(DropShelfActionRunner.shared.runningItems.isEmpty)
        // It's gone, so nothing is left to pin.
        row.perform?("pin")
        #expect(shelf.items.allSatisfy { !$0.isPinned })
    }
}

@MainActor @Test func typingShelfListsOpenShelfFirstThenAllOnIt() throws {
    try withShelf { shelf, _ in
        shelf.add([ShelfItem(.text("Meet at 6")), file("a.pdf")])
        var palette = CommandPaletteStateMachine()
        _ = palette.handle(.open(.everything))
        _ = palette.handle(.commandsLoaded(PaletteSources.shelf().map(\.command), finished: true))
        for query in ["she", "shelf", "Shelf", "drop", "drop zone"] {
            _ = palette.handle(.queryChanged(query))
            #expect(palette.selected?.title == "Open Shelf", "\(query)")
            #expect(palette.sections.map(\.section) == [.commands, .shelf], "\(query)")
            #expect(Set(palette.results.map(\.command.title)).isSuperset(of: ["Open Shelf", "Paste to Shelf", "Meet at 6", "a.pdf"]), "\(query)")
        }
    }
}

@MainActor @Test func theOpenPaletteSwapsWhatTheShelfLists() throws {
    try withShelf { shelf, _ in
        let other = PaletteEntry(command: PaletteCommand(id: "menu:a", title: "A", kind: .menu)) {}
        let last = PaletteEntry(command: PaletteCommand(id: "menu:b", title: "B", kind: .menu)) {}
        shelf.add([ShelfItem(.text("first"))])
        let listed = [other] + PaletteSources.shelf() + [last]
        shelf.add([ShelfItem(.text("second"))])
        #expect(PaletteSources.replacingShelf(in: listed, with: PaletteSources.shelf()).map(\.command.title)
            == ["A", "Open Shelf", "Paste to Shelf", "Clear Shelf", "second", "first", "B"])
        shelf.setMasked(true)
        #expect(PaletteSources.replacingShelf(in: listed, with: PaletteSources.shelf()).map(\.command.title) == ["A", "B"])
    }
}

@MainActor @Test func maskingTheShelfTakesItOutOfTheOpenPalette() throws {
    try withShelf { shelf, folder in
        let name = "stablebar-palette-mask-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        let store = BarStore(configurationURL: folder.appending(path: "config.json"))
        let palette = CommandPalette(defaults: defaults), app = CommandPalette.shared
        palette.store = store
        CommandPalette.shared = palette
        defer {
            CommandPalette.shared = app
            store.stop()
            defaults.removePersistentDomain(forName: name)
        }
        palette.showSample([PaletteCommand(id: "menu:a", title: "Shelf Life", kind: .menu)], query: "shelf")
        shelf.add([ShelfItem(.text("secret"))])
        #expect(Set(palette.machine.results.map(\.command.title)).isSuperset(of: ["Open Shelf", "secret"]))
        DropZone.shared.maskShelf(true)
        #expect(palette.isOpen && palette.machine.query == "shelf")
        #expect(!palette.machine.results.contains { $0.command.kind == .shelf || PaletteSources.shelfCommandIDs.contains($0.command.id) })
        #expect(!palette.machine.commands.contains { $0.kind == .shelf })
    }
}

@Test func shelfRowsAreFoundByTypingAndNeverKept() {
    var row = PaletteCommand(id: "shelf:1", title: "Quarterly report.pdf", kind: .shelf, keywords: ["drop zone shelf"])
    row.listedBeforeTyping = .never
    row.actions = [.init(id: "zip", title: "Compress (Zip)", symbol: "doc.zipper")]
    var palette = CommandPaletteStateMachine(recents: ["shelf:1"])
    _ = palette.handle(.open(.everything))
    _ = palette.handle(.commandsLoaded([PaletteCommand(id: "menu:a", title: "Save", kind: .menu), row], finished: true))
    #expect(palette.results.map(\.command.id) == ["menu:a"])

    for query in ["report", "shelf"] {
        _ = palette.handle(.queryChanged(query))
        #expect(palette.results.map(\.command.id) == ["shelf:1"], "\(query)")
        #expect(palette.sections.map(\.section) == [.shelf])
    }
    #expect(palette.actions.map(\.id) == ["zip"])
    _ = palette.handle(.submit)
    #expect(palette.handle(.hidden) == [.run(row)])
}
