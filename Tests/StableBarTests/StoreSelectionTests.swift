@testable import StableBar
import Testing

private let rows = ["a", "b", "c"].map { StoreSelection.Row(id: "entry:stablebar:\($0)", package: $0) } + [StoreSelection.Row(id: "builtIn:clock")]

private func wall() -> StoreSelection {
    var selection = StoreSelection()
    _ = selection.handle(.listed(rows))
    return selection
}

@Test func anItemComesForwardAndGoesBackToItsPlace() {
    var selection = wall()
    #expect(selection.handle(.opened(rows[1])).isEmpty)
    #expect(selection.mode == .forward(rows[1]))
    #expect(selection.handle(.closed).isEmpty)
    #expect(selection.mode == .returning(rows[1]))
    #expect(selection.front == rows[1])
    _ = selection.handle(.settled)
    #expect(selection.mode == .wall)
    // The arrow keys go on from the item that was in front.
    #expect(selection.highlighted == rows[1])
}

@Test func anItemOpenedWhileTheLastOneReturnsStaysInFront() {
    var selection = wall()
    _ = selection.handle(.opened(rows[1]))
    _ = selection.handle(.closed)
    _ = selection.handle(.opened(rows[2]))
    // The last one's way back ends after the next one came forward.
    _ = selection.handle(.settled)
    #expect(selection.mode == .forward(rows[2]))
}

@Test func arrowsStepThroughTheWallAndStopAtItsEnds() {
    var selection = wall()
    #expect(selection.handle(.moved(1)).isEmpty)
    #expect(selection.mode == .wall)
    _ = selection.handle(.opened(rows[0]))
    #expect(selection.handle(.moved(-1)).isEmpty)
    #expect(selection.handle(.moved(1)) == [.reveal(rows[1])])
    #expect(selection.mode == .forward(rows[1]))
    #expect(selection.movedForward)
    #expect(selection.handle(.moved(-1)) == [.reveal(rows[0])])
    #expect(!selection.movedForward)
    _ = selection.handle(.opened(rows[3]))
    #expect(selection.handle(.moved(1)).isEmpty)
    #expect(selection.front == rows[3])
    // One on its way back stays there.
    _ = selection.handle(.closed)
    #expect(selection.handle(.moved(-1)).isEmpty)
    #expect(selection.front == rows[3])
}

@Test func anItemTheWallNoLongerShowsLeavesTheFront() {
    var selection = wall()
    _ = selection.handle(.opened(rows[1]))
    _ = selection.handle(.listed([rows[0], rows[2]]))
    #expect(selection.mode == .wall)
    #expect(selection.highlighted == nil)
}

@Test func anotherItemOfTheSamePackageTakesItsPlace() {
    // As when the Store loads and lists an installed package under its source.
    var selection = StoreSelection()
    let installed = StoreSelection.Row(id: "unlisted:b", package: "b")
    _ = selection.handle(.listed([rows[0], installed]))
    _ = selection.handle(.opened(installed))
    _ = selection.handle(.listed(rows))
    #expect(selection.mode == .forward(rows[1]))
    _ = selection.handle(.closed)
    _ = selection.handle(.listed([rows[0], installed]))
    #expect(selection.mode == .returning(installed))
}

@Test func anItemWhoseSourceIsGoneIsNotReplacedByAnotherSourcesPackage() {
    var selection = StoreSelection()
    let acme = StoreSelection.Row(id: "entry:acme:b", package: "b")
    _ = selection.handle(.listed(rows + [acme]))
    _ = selection.handle(.opened(acme))
    _ = selection.handle(.listed(rows))
    #expect(selection.mode == .wall)
}

@Test func aPageKeepsItsItemWhateverTheWallShows() {
    var selection = wall()
    _ = selection.handle(.opened(rows[2]))
    #expect(selection.handle(.openedPage(rows[2])) == [.showPage])
    #expect(selection.front == nil)
    _ = selection.handle(.listed([rows[0]]))
    _ = selection.handle(.closed)
    #expect(selection.mode == .page(rows[2]))
    #expect(selection.handle(.returned).isEmpty)
    #expect(selection.mode == .wall)
    // A folder's package has no item.
    #expect(selection.handle(.openedPage(nil)) == [.showPage])
    #expect(selection.mode == .page(nil))
}
