@testable import StableBar
import Testing

private typealias Machine = AppMenuTrackingStateMachine
private typealias Place = AppMenuTrackingStateMachine.Place

private let file: [Machine.Row] = [
    .init(title: "New"), .init(title: ""), .init(title: "Open Recent", hasSubmenu: true), .init(title: "Close", isEnabled: false), .init(title: "Open Quickly"),
]
private let recent: [Machine.Row] = [.init(title: "Clear Menu", isEnabled: false), .init(title: "Notes"), .init(title: "Budget")]

private func opened(pressed: Bool = false) -> Machine {
    var machine = Machine()
    _ = machine.handle(.opened(file, pressed: pressed))
    return machine
}

@Test func arrowKeysSkipSeparatorsAndDisabledRowsAndStopAtTheEnds() {
    var machine = opened()
    var selected: [Int?] = []
    for key in [Machine.Key.down, .down, .down, .down, .up, .up, .up] {
        _ = machine.handle(.key(key))
        selected.append(machine.menus[0].selected)
    }
    #expect(selected == [0, 2, 4, 4, 2, 0, 0])
    var fromTheEnd = opened()
    #expect(fromTheEnd.handle(.key(.up)) == [.cancelRest, .scroll(to: Place(menu: 0, row: 4))])
}

@Test func rightOpensASubmenuOnItsFirstRowAndLeftClosesIt() {
    var machine = opened()
    _ = machine.handle(.key(.down))
    #expect(machine.handle(.key(.right)) == [.cancelRest, .step(1)], "A row without a submenu moves on to the next menu")
    _ = machine.handle(.key(.down))
    #expect(machine.handle(.key(.right)) == [.cancelRest, .openSubmenu(Place(menu: 0, row: 2), selectsFirst: true)])
    _ = machine.handle(.openedSubmenu(recent, selectsFirst: true))
    #expect(machine.menus.map(\.selected) == [2, 1])
    _ = machine.handle(.key(.down))
    #expect(machine.handle(.key(.choose)) == [.cancelRest, .choose(Place(menu: 1, row: 2))])
    #expect(machine.handle(.key(.left)) == [.cancelRest, .closeSubmenus(of: 0)])
    #expect(machine.menus.map(\.selected) == [2])
    #expect(machine.handle(.key(.left)) == [.cancelRest, .step(-1)])
}

@Test func typingSelectsTheRowThatStartsWithItUntilAPause() {
    var machine = opened()
    _ = machine.handle(.typed("o", at: 1))
    #expect(machine.menus[0].selected == 2)
    _ = machine.handle(.typed("pen q", at: 1.5))
    #expect(machine.menus[0].selected == 4)
    _ = machine.handle(.typed("n", at: 1.5 + Machine.typingPause + 0.1))
    #expect(machine.menus[0].selected == 0)
    #expect(machine.handle(.typed("x", at: 3)) == [])
    #expect(machine.menus[0].selected == 0)
}

@Test func aPressOnATitleDraggedToARowChoosesItOnRelease() {
    var machine = opened(pressed: true)
    _ = machine.handle(.dragged(Place(menu: 0, row: 0)))
    #expect(machine.menus[0].selected == 0)
    #expect(machine.handle(.dragged(Place(menu: 0, row: 4))) == [.waitForRest(Place(menu: 0, row: 4))])
    #expect(machine.handle(.released(outside: false)) == [.cancelRest, .choose(Place(menu: 0, row: 4))])
}

@Test func aReleaseClosesTheMenuUnlessTheButtonNeverLeftItsTitle() {
    var clicked = opened(pressed: true)
    #expect(clicked.handle(.released(outside: false)) == [])
    #expect(clicked.mode == .open)
    var outside = opened(pressed: true)
    #expect(outside.handle(.released(outside: true)) == [.close])
    var draggedOff = opened(pressed: true)
    _ = draggedOff.handle(.dragged(Place(menu: 0, row: 0)))
    _ = draggedOff.handle(.dragged(nil))
    #expect(draggedOff.handle(.released(outside: false)) == [.close])
    var onADisabledRow = opened(pressed: true)
    _ = onADisabledRow.handle(.dragged(Place(menu: 0, row: 3)))
    #expect(onADisabledRow.handle(.released(outside: false)) == [.close])
}

@Test func anAlternateThatReplacesTheRowOfAnOpenSubmenuClosesIt() {
    var machine = opened()
    _ = machine.handle(.key(.up))
    _ = machine.handle(.key(.up))
    _ = machine.handle(.key(.right))
    _ = machine.handle(.openedSubmenu(recent, selectsFirst: true))
    var alternates = file
    alternates[0] = .init(title: "New Window")
    #expect(machine.handle(.changedRows(alternates, menu: 0)) == [])
    alternates[2] = .init(title: "Open Recent Elsewhere")
    let inTheSubmenu = Place(menu: 1, row: 1)
    _ = machine.handle(.pressed(inTheSubmenu))
    #expect(machine.handle(.dragged(inTheSubmenu)) == [.waitForRest(inTheSubmenu)])
    #expect(machine.handle(.changedRows(alternates, menu: 0)) == [.cancelRest, .closeSubmenus(of: 0)])
    #expect(machine.menus.map(\.selected) == [2])
    #expect(machine.handle(.rested(inTheSubmenu)) == [], "The row it rested on is gone")
    #expect(machine.handle(.released(outside: false)) == [.close])
    #expect(machine.handle(.key(.down)) == [.cancelRest, .scroll(to: Place(menu: 0, row: 4))])
}

@Test func theRowOfAnOpenSubmenuStaysSelectedWhileThePointerIsInIt() {
    var machine = opened()
    let parent = Place(menu: 0, row: 2)
    #expect(machine.handle(.entered(parent)) == [.waitForRest(parent)])
    #expect(machine.handle(.rested(parent)) == [.cancelRest, .openSubmenu(parent, selectsFirst: false)])
    _ = machine.handle(.openedSubmenu(recent, selectsFirst: false))
    _ = machine.handle(.entered(Place(menu: 1, row: 1)))
    #expect(machine.menus.map(\.selected) == [2, 1])
    _ = machine.handle(.entered(Place(menu: 0, row: 0)))
    #expect(machine.menus.map(\.selected) == [0, nil])
    #expect(machine.handle(.rested(Place(menu: 0, row: 0))) == [.closeSubmenus(of: 0)])
}
