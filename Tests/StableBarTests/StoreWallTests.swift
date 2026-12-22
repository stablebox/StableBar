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

@MainActor private func clockDrawing(_ picture: StorePictures.Picture, version: String = "") -> StorePictures.Drawing {
    let clock = WidgetAddCatalog.builtIns.first { $0.id == "clock" }!
    return StorePictures.Drawing(picture: picture, content: .widgets(PackagePreviewData(widgets: [clock.sampleWidget]), symbol: clock.symbol),
                                 version: version)
}

@MainActor private func job(_ drawings: [StorePictures.Drawing], height: Double = 30) throws -> StorePictures.Job {
    let look = try JSONDecoder().decode(Configuration.self, from: Data(#"{"widgets":[]}"#.utf8))
    let style = StorePictures.Style(document: ["bar": .object(["height": .number(height)])], dark: true, scale: 1)
    return StorePictures.Job(drawings: drawings, isLoading: false, look: look, style: style)
}

@MainActor @Test func aPictureIsDrawnAgainOnlyForAnotherLookOrVersionAndKeepsItsPlaceUntilThen() async throws {
    let pictures = StorePictures()
    let picture = pictures.picture("builtIn:clock", isTheme: false)
    #expect(picture.size == nil)
    pictures.draw(try job([clockDrawing(picture)]))
    try await awaitCondition { pictures.isComplete }
    let size = try #require(picture.size)
    #expect(size.tile!.width > 0 && size.popup!.height > 0)
    var image = try #require(picture.images?.popup)

    pictures.draw(try job([clockDrawing(picture)]))
    try await awaitCondition { pictures.isComplete }
    #expect(picture.images?.popup === image)

    for next in [try job([clockDrawing(picture)], height: 40), try job([clockDrawing(picture, version: "2")], height: 40)] {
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
    let picture = pictures.picture("builtIn:clock", isTheme: false)
    pictures.draw(try job([clockDrawing(picture)]))
    pictures.stop()
    #expect(!pictures.isComplete)
    pictures.draw(try job([clockDrawing(picture)]))
    try await awaitCondition { pictures.isComplete }
    #expect(picture.images != nil)
}

@Test func whatIsOnTheBarDoesNotChangeAPicture() {
    func style(_ document: [String: ConfigurationValue]) -> StorePictures.Style { StorePictures.Style(document: document, dark: true, scale: 2) }
    #expect(style(["bar": .object([:]), "widgets": .array([])]) == style(["bar": .object([:])]))
    #expect(style(["bar": .object([:])]) != style([:]))
}

@MainActor @Test func theListShowsEachCategoryByNameUnderItsTitle() async throws {
    let pictures = StorePictures()
    let widgets = WidgetAddCatalog.builtIns.filter { ["disk", "clock", "battery", "spacer"].contains($0.id) }.map(StoreItem.builtIn)
    let entries = StoreCatalog.listed(widgets).map { item in
        StoreWallEntry(item: item, picture: pictures.picture(item.id, isTheme: false), content: .loading, version: "")
    }
    func sections(_ entries: [StoreWallEntry]) -> [StoreWallArrangement.Section] {
        StoreWallArrangement(entries, layout: .list, loading: false, waiting: true).sections
    }
    pictures.draw(try job([clockDrawing(entries[0].picture)]))
    try await awaitCondition { pictures.isComplete }
    #expect(sections(entries).map(\.title) == ["System"], "The title is there before the next category's first row, so no row moves")
    pictures.draw(try job(entries.map { clockDrawing($0.picture) }))
    try await awaitCondition { pictures.isComplete }
    #expect(sections(entries).map(\.title) == ["System", "Time & calendar", "Basics"])
    #expect(sections(entries).map { $0.entries.map(\.item.name) } == [["Battery", "Disk"], ["Clock & date"], ["Spacer"]])
    #expect(sections(Array(entries.prefix(2))).map(\.title) == [nil])
}

@MainActor @Test func theWallWaitsForTheItemsBeforeOneSoNoneMoves() async throws {
    let pictures = StorePictures()
    let items = WidgetAddCatalog.builtIns.filter { ["clock", "battery", "disk"].contains($0.id) }.map(StoreItem.builtIn)
    let entries = items.map { item in
        StoreWallEntry(item: item, picture: pictures.picture(item.id, isTheme: false), content: .loading, version: "")
    }
    func placed(loading: Bool = false, waiting: Bool = true) -> [String] {
        StoreWallArrangement(entries, loading: loading, waiting: waiting).placed.map(\.id)
    }
    #expect(placed().isEmpty)
    // The second one's picture arrives first.
    pictures.draw(try job([clockDrawing(entries[1].picture)]))
    try await awaitCondition { pictures.isComplete }
    #expect(placed().isEmpty)
    #expect(placed(waiting: false) == [entries[1].id], "It no longer waits after a while")
    pictures.draw(try job([clockDrawing(entries[0].picture)]))
    try await awaitCondition { pictures.isComplete }
    #expect(placed() == [entries[0].id, entries[1].id])
    #expect(StoreWallArrangement(entries, loading: false, waiting: true).waits)
    #expect(placed(loading: true).isEmpty, "Another item can still come before these")
}

@MainActor @Test func aWallThatGotShorterSinceItWasScrolledStillShowsItsItems() async throws {
    let pictures = StorePictures()
    let entries = WidgetAddCatalog.builtIns.filter { ["battery", "disk"].contains($0.id) }.map(StoreItem.builtIn).map { item in
        StoreWallEntry(item: item, picture: pictures.picture(item.id, isTheme: false), content: .loading, version: "")
    }
    pictures.draw(try job(entries.map { clockDrawing($0.picture) }))
    try await awaitCondition { pictures.isComplete }
    let page = StoreWallPage(tab: .installed, layout: .list)
    pictures.offsets[page] = 900
    let wall = StoreWall(arrangement: StoreWallArrangement(entries, layout: .list, loading: false, waiting: true), pictures: pictures,
                         page: page, away: nil, highlighted: nil, revealed: .constant(nil), open: { _ in }) {} marks: { _ in } offer: { _, _ in }
        describe: { _ in ("", []) } empty: {}
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 500), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: wall)
    try await awaitCondition {
        window.contentView!.layoutSubtreeIfNeeded()
        return entries.allSatisfy { $0.picture.place.map(pictures.visible.contains) == true }
    }
}
