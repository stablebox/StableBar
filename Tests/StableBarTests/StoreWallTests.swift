import AppKit
@testable import StableBar
import SwiftUI
import Testing

@Test func eachItemGoesInTheShortestColumn() {
    // Three columns of 310 points.
    let frames = StoreColumns.frames([400, 200, 300, 100, 100], in: 960)
    #expect(frames.map(\.minX) == [0, 324, 648, 324, 648])
    #expect(frames.map(\.minY) == [0, 0, 0, 214, 314])
    #expect(frames.allSatisfy { $0.width == 310 })
}

@Test func theWallHasThreeOrFourColumnsAndFewerInANarrowWindow() {
    #expect([500, 660, 960, 1072, 1432].map { (width: CGFloat) in ((width + 14) / (StoreColumns.width(in: width) + 14)).rounded(.down) } == [1, 2, 3, 4, 4])
}

@Test func arrowKeysFollowTheColumns() {
    let places = StoreColumns.frames([400, 200, 300, 100, 100], in: 960)
    func next(_ index: Int, _ key: KeyEquivalent) -> Int? { StoreColumns.neighbor(of: places[index], towards: key, among: places) }
    #expect(next(0, .rightArrow) == 3)
    #expect(next(1, .downArrow) == 3)
    #expect(next(3, .upArrow) == 1)
    #expect(next(3, .leftArrow) == 0)
    #expect(next(0, .leftArrow) == nil)
    #expect(next(0, .upArrow) == nil)
    #expect(next(4, .downArrow) == nil)
}

@MainActor private func entry(_ id: String, in pictures: StorePictures, version: String = "", loaded: Bool = true) -> StoreWallEntry {
    entry(WidgetAddCatalog.builtIns.first { $0.id == id }!, in: pictures, version: version, loaded: loaded)
}

@MainActor private func entry(_ choice: WidgetAddChoice, in pictures: StorePictures, version: String = "", loaded: Bool = true) -> StoreWallEntry {
    let item = StoreItem.builtIn(choice)
    return StoreWallEntry(item: item, picture: pictures.picture(item.id, isTheme: false),
                          content: loaded ? .widgets(PackagePreviewData(widgets: [choice.sampleWidget]), symbol: choice.symbol) : .loading, version: version)
}

@MainActor private func job(_ entries: [StoreWallEntry], height: Double = 30) throws -> StorePictures.Job {
    // Drawing a scene in another test switches the process to UTC, which a picture's name depends on.
    DocsImages.useUTC()
    let look = try JSONDecoder().decode(Configuration.self, from: Data(#"{"widgets":[]}"#.utf8))
    let style = StorePictures.Style(document: ["bar": .object(["height": .number(height)])], dark: true, scale: 1)
    return StorePictures.Job(entries: entries, isLoading: false, look: look, style: style)
}

@MainActor @Test func aPictureIsDrawnAgainOnlyForAnotherLookOrVersionAndKeepsItsPlaceUntilThen() async throws {
    let pictures = StorePictures()
    let clock = entry("clock", in: pictures), picture = clock.picture
    #expect(picture.size == nil)
    pictures.draw(try job([clock]))
    try await awaitCondition { pictures.isComplete }
    let size = try #require(picture.size)
    #expect(size.tile!.width > 0 && size.popup!.height > 0)
    var image = try #require(picture.images?.popup)

    pictures.draw(try job([clock]))
    try await awaitCondition { pictures.isComplete }
    #expect(picture.images?.popup === image)

    for next in [try job([clock], height: 40), try job([entry("clock", in: pictures, version: "2")], height: 40)] {
        pictures.draw(next)
        // The wall goes on showing the last one meanwhile.
        #expect(picture.size == size)
        #expect(picture.images?.popup === image)
        try await awaitCondition { pictures.isComplete }
        #expect(picture.images?.popup !== image)
        image = try #require(picture.images?.popup)
    }
}

@MainActor @Test func aPictureLeftUnfinishedIsDrawnTheNextTime() async throws {
    let pictures = StorePictures()
    let clock = entry("clock", in: pictures)
    pictures.draw(try job([clock]))
    pictures.stop()
    #expect(!pictures.isComplete)
    pictures.draw(try job([clock]))
    try await awaitCondition { pictures.isComplete }
    #expect(clock.picture.images != nil)
}

@MainActor @Test func thePicturesOfTheLastTimeNeedNothingToLoad() async throws {
    let files = StorePictureFiles(folder: FileManager.default.temporaryDirectory.appending(path: "store-pictures-\(UUID().uuidString)"))
    defer { try? FileManager.default.removeItem(at: files.folder) }
    let first = StorePictures(files: files)
    let clock = entry("clock", in: first)
    first.draw(try job([clock]))
    try await awaitCondition { first.isComplete && (try? FileManager.default.contentsOfDirectory(atPath: files.folder.path).count) == 1 }
    let drawn = try #require(clock.picture.images)

    // The clock's content isn't there yet, nor is the battery's, which was never drawn.
    let second = StorePictures(files: files)
    let entries = ["clock", "battery"].map { entry($0, in: second, loaded: false) }
    second.draw(try job(entries))
    try await awaitCondition { entries[0].picture.images != nil }
    let kept = try #require(entries[0].picture.images)
    #expect(kept.size == drawn.size)
    #expect(kept.popup?.width == drawn.popup?.width && kept.tile?.height == drawn.tile?.height)
    #expect(entries.map(\.picture.needsContent) == [false, true])
    #expect(!second.isComplete)

    // For another look or version it's drawn again.
    for other in [try job([entries[0]], height: 40), try job([entry("clock", in: second, version: "2", loaded: false)])] {
        second.draw(other)
        try await awaitCondition { entries[0].picture.needsContent }
        #expect(entries[0].picture.images != nil, "The last picture stays until there's another")
        second.draw(try job([entries[0]]))
        try await awaitCondition { second.isComplete }
    }
}

@MainActor @Test func aPackageFromAFolderIsDrawnAgainWhenItLoadsAgainUnderTheSameVersion() async throws {
    let manifest = try JSONDecoder().decode(WidgetPackageManifest.self, from: Data(
        #"{"id":"mine","name":"Mine","version":"1","entry":"config.json"}"#.utf8))
    let item = StoreItem.unlisted(manifest), pictures = StorePictures(), picture = pictures.picture(item.id, isTheme: false)
    func entry(_ text: String?) throws -> StoreWallEntry {
        let widget = try text.map {
            try JSONDecoder().decode(WidgetConfiguration.self, from: Data(#"{"id":"mine","type":"text","text":"\#($0)","position":"right"}"#.utf8))
        }
        return StoreWallEntry(item: item, picture: picture, content: widget.map { .widgets(PackagePreviewData(widgets: [$0]), symbol: "clock") } ?? .loading,
                              version: "1")
    }
    pictures.draw(try job([entry("Short")]))
    try await awaitCondition { pictures.isComplete }
    let width = try #require(picture.size?.tile).width
    pictures.draw(try job([entry(nil)]))
    #expect(picture.images != nil, "The last picture stays until there's another")
    pictures.draw(try job([entry("A much longer text")]))
    try await awaitCondition { pictures.isComplete }
    #expect(try #require(picture.size?.tile).width > width)
}

@MainActor @Test func theSymbolOfAPackageThatDidNotLoadIsNotKept() async throws {
    let files = StorePictureFiles(folder: FileManager.default.temporaryDirectory.appending(path: "store-pictures-\(UUID().uuidString)"))
    defer { try? FileManager.default.removeItem(at: files.folder) }
    let pictures = StorePictures(files: files)
    var clock = entry("clock", in: pictures, version: "failed")
    clock.isStandIn = true
    pictures.draw(try job([clock]))
    #expect(clock.picture.needsContent, "The Store would take the package for one that has its picture, and wait for it again")
    try await awaitCondition { pictures.isComplete }
    #expect(clock.picture.images != nil && clock.picture.needsContent)
    #expect(!FileManager.default.fileExists(atPath: files.folder.path))
}

@MainActor @Test func aWidgetIsDrawnInTheLooksGroupInsteadOfItsPackages() async throws {
    let widget = try JSONDecoder().decode(WidgetConfiguration.self, from: Data(
        #"{"id":"hello","type":"text","text":"Hello","position":"right","group":"mine"}"#.utf8))
    func width(_ groups: String) async throws -> CGFloat {
        let look = try JSONDecoder().decode(Configuration.self, from: Data(#"{"widgets":[],"groups":\#(groups)}"#.utf8))
        let pictures = StorePictures(), choice = WidgetAddCatalog.builtIns[0]
        let item = StoreItem.builtIn(choice)
        let entry = StoreWallEntry(item: item, picture: pictures.picture(item.id, isTheme: false),
                                   content: .widgets(PackagePreviewData(widgets: [widget]), symbol: choice.symbol), version: "")
        pictures.draw(StorePictures.Job(entries: [entry], isLoading: false, look: look, style: try job([]).style))
        try await awaitCondition { pictures.isComplete }
        return try #require(entry.picture.size?.tile).width
    }
    let alone = try await width("{}")
    #expect(try await width(#"{"pill":{"members":[{"id":"hello"}],"style":{"paddingHorizontal":40}}}"#) >= alone + 40)
}

@Test func whatIsOnTheBarDoesNotChangeAPicture() {
    func style(_ document: [String: ConfigurationValue]) -> StorePictures.Style { StorePictures.Style(document: document, dark: true, scale: 2) }
    #expect(style(["bar": .object([:]), "widgets": .array([])]) == style(["bar": .object([:])]))
    #expect(style(["bar": .object([:])]) != style([:]))
}

@MainActor @Test func theListShowsEachCategoryByNameUnderItsTitle() async throws {
    let pictures = StorePictures()
    let entries = ["battery", "disk", "clock", "spacer"].map { entry($0, in: pictures) }
    let listed = StoreCatalog.listed([entries[3], entries[1], entries[2], entries[0]].map(\.item))
    #expect(listed.map(\.id) == entries.map(\.id))
    func sections(_ entries: [StoreWallEntry]) -> [StoreWallArrangement.Section] {
        StoreWallArrangement(entries, layout: .list, loading: false, waiting: true).sections
    }
    pictures.draw(try job([entries[0]]))
    try await awaitCondition { pictures.isComplete }
    #expect(sections(entries).map(\.title) == ["System"], "The title is there before the next category's first row, so no row moves")
    pictures.draw(try job(entries))
    try await awaitCondition { pictures.isComplete }
    #expect(sections(entries).map(\.title) == ["System", "Time & calendar", "Basics"])
    #expect(sections(entries).map { $0.entries.map(\.item.name) } == [["Battery", "Disk"], ["Clock & date"], ["Spacer"]])
    #expect(sections(Array(entries.prefix(2))).map(\.title) == [nil])
}

@MainActor @Test func theWallWaitsForTheItemsBeforeOneSoNoneMoves() async throws {
    let pictures = StorePictures()
    let entries = ["clock", "battery", "disk"].map { entry($0, in: pictures) }
    func placed(loading: Bool = false, waiting: Bool = true) -> [String] {
        StoreWallArrangement(entries, loading: loading, waiting: waiting).placed.map(\.id)
    }
    #expect(placed().isEmpty)
    // The second one's picture arrives first.
    pictures.draw(try job([entries[1]]))
    try await awaitCondition { pictures.isComplete }
    #expect(placed().isEmpty)
    #expect(placed(waiting: false) == [entries[1].id], "It no longer waits after a while")
    pictures.draw(try job([entries[0]]))
    try await awaitCondition { pictures.isComplete }
    #expect(placed() == [entries[0].id, entries[1].id])
    #expect(StoreWallArrangement(entries, loading: false, waiting: true).waits)
    #expect(placed(loading: true).isEmpty, "Another item can still come before these")
}

@MainActor @Test func aWallThatGotShorterSinceItWasScrolledStillShowsItsItems() async throws {
    let pictures = StorePictures()
    let entries = WidgetAddCatalog.builtIns.filter { $0.category == .system }.map { entry($0, in: pictures) }
    pictures.draw(try job(entries))
    try await awaitCondition { pictures.isComplete }
    let page = StoreWallPage(tab: .installed, layout: .list)
    func window(_ entries: [StoreWallEntry]) -> NSWindow {
        let wall = StoreWall(arrangement: StoreWallArrangement(entries, layout: .list, loading: false, waiting: true), pictures: pictures,
                             page: page, search: "", away: nil, highlighted: nil, revealed: .constant(nil), open: { _ in }) {} marks: { _ in }
            offer: { _, _ in } describe: { _ in ("", []) } empty: {}
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: wall)
        return window
    }
    pictures.offsets[page] = 9000
    let long = window(entries)
    try await awaitCondition {
        long.contentView!.layoutSubtreeIfNeeded()
        return entries.last!.picture.place.map(pictures.visible.contains) == true
    }
    #expect(pictures.visible.minY > 0, "It starts at its end")
    long.contentView = nil

    let short = window(Array(entries.prefix(2)))
    try await awaitCondition {
        short.contentView!.layoutSubtreeIfNeeded()
        return pictures.visible.minY == 0 && entries.prefix(2).allSatisfy { $0.picture.place.map(pictures.visible.contains) == true }
    }
}
