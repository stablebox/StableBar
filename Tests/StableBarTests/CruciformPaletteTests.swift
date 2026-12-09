import Foundation
@testable import StableBar
import Testing

// MARK: The north arm's choices

@Test func theNorthArmOffersEachNotationOfABaseOrAColorAsAChip() throws {
    let orange = try #require(PaletteAnswers.evaluate("#ff8000"))
    #expect(orange.choices.count == 4 && orange.choices[0] == "#FF8000" && orange.choices[1] == "rgb(255, 128, 0)")
    #expect(orange.choices.map { PaletteAnswer.label(of: $0, kind: .color) } == ["HEX", "RGB", "HSL", "OKLCH"])
    #expect(orange.choosing(1).value == "rgb(255, 128, 0)" && orange.choosing(1).swatch == orange.swatch)
    // An index it doesn't offer leaves the answer as it is.
    #expect(orange.choosing(9) == orange)
    let hex = try #require(PaletteAnswers.evaluate("255 in hex"))
    #expect(hex.choices == ["0xFF", "0b11111111", "0o377", "255"])
    #expect(hex.choices.map { PaletteAnswer.label(of: $0, kind: .base) } == ["HEX", "BIN", "OCT", "DEC"])
    // Each keeps the number `ans` stands for.
    #expect(hex.choosing(2).number == 255)
    // A sum or a conversion offers its value alone.
    #expect(PaletteAnswers.evaluate("6 * 7")?.choices == ["42"])
    #expect(PaletteAnswers.evaluate("90 min in h")?.choices == ["1.5 h"])
}

// MARK: The cross

private func command(_ id: String, _ title: String, kind: PaletteCommand.Kind = .menu, on: Bool? = nil,
                     enabled: Bool = true) -> PaletteCommand {
    PaletteCommand(id: id, title: title, kind: kind, isEnabled: enabled, isOn: on)
}

private let cross = [
    command("menu:export", "Export…"),
    command("app:safari", "Safari", kind: .app),
    command("window:1", "Inbox", kind: .window),
    command("app:notes", "Notes", kind: .app),
    command("dock:music", "Reveal Music", kind: .dockedApp),
    command("popup:clock", "Open Clock", kind: .popup),
    command("toggle:darkMode", "Dark Mode", kind: .toggle, on: false),
    command("audio:mic", "Mute Microphone", kind: .audio, on: true),
    command("stablebar:settings", "StableBar Settings", kind: .stableBar),
    command("stablebar:clearClipboard", "Clear Clipboard History", kind: .stableBar),
    command("clipboard:2", "hello world", kind: .clipboard),
    command("clipboard:1", "git push", kind: .clipboard),
]

private func opened(_ commands: [PaletteCommand] = cross, recents: [String] = [], scope: CommandPaletteStateMachine.Scope = .everything,
                    limit: Int = 50, clocks: Int = 0) -> CommandPaletteStateMachine {
    var palette = CommandPaletteStateMachine(recents: recents, limit: limit, clocks: clocks)
    _ = palette.handle(.open(scope))
    _ = palette.handle(.commandsLoaded(commands, finished: true))
    return palette
}

private func ids(_ palette: CommandPaletteStateMachine, _ axis: CommandPaletteStateMachine.Axis) -> [String] {
    palette.arms[axis].map { palette.results[$0].command.id }
}

private let edges = CommandPaletteStateMachine.Caret(atStart: true, atEnd: true)

@Test func eachCommandSitsOnItsArm() {
    let palette = opened()
    #expect(ids(palette, .south) == ["app:safari", "window:1", "app:notes", "dock:music", "popup:clock"])
    #expect(ids(palette, .east) == ["menu:export", "toggle:darkMode", "audio:mic", "stablebar:settings"])
    // The copies come after StableBar's commands about them, searched as their own scope does.
    #expect(ids(palette, .west) == ["stablebar:clearClipboard", "clipboard:2", "clipboard:1"])
    #expect(palette.axis == .center && palette.selection == 0)
}

@Test func theArrowsMoveTheFocusOutFromTheSearchField() {
    var palette = opened()
    #expect(palette.handle(.arrow(.up, caret: edges)) == [.edge])
    #expect(palette.axis == .center)
    _ = palette.handle(.arrow(.down, caret: edges))
    #expect(palette.axis == .south && palette.selected?.id == "app:safari")
    _ = palette.handle(.escape)
    // ← and → leave the field only from the end they point to.
    let middle = CommandPaletteStateMachine.Caret(atStart: false, atEnd: false)
    #expect(!palette.takes(.left, caret: middle) && !palette.takes(.right, caret: middle))
    #expect(palette.handle(.arrow(.left, caret: middle)).isEmpty && palette.axis == .center)
    #expect(palette.takes(.left, caret: .init(atStart: true, atEnd: false)))
    _ = palette.handle(.arrow(.left, caret: edges))
    #expect(palette.axis == .west && palette.selected?.id == "stablebar:clearClipboard")
    _ = palette.handle(.arrow(.right, caret: edges))
    #expect(palette.axis == .center && palette.selection == 0)
    _ = palette.handle(.arrow(.right, caret: edges))
    #expect(palette.axis == .east && palette.selected?.id == "menu:export")
    // In an arm, ← and → are the focus's, wherever the caret is.
    #expect(palette.takes(.left, caret: middle))
    _ = palette.handle(.arrow(.left, caret: middle))
    #expect(palette.axis == .center)
}

@Test func theSouthArmIsAGridOfTwoColumns() {
    var palette = opened()
    _ = palette.handle(.arrow(.down, caret: edges))
    // Safari and Inbox, Notes and Music, then Clock.
    #expect(palette.handle(.arrow(.left, caret: edges)) == [.edge])
    _ = palette.handle(.arrow(.right, caret: edges))
    #expect(palette.selected?.id == "window:1")
    #expect(palette.handle(.arrow(.right, caret: edges)) == [.edge])
    _ = palette.handle(.arrow(.down, caret: edges))
    #expect(palette.selected?.id == "dock:music")
    // Down from a column the last row doesn't reach lands on its last tile.
    _ = palette.handle(.arrow(.down, caret: edges))
    #expect(palette.selected?.id == "popup:clock")
    #expect(palette.handle(.arrow(.down, caret: edges)) == [.edge])
    _ = palette.handle(.arrow(.up, caret: edges))
    #expect(palette.selected?.id == "app:notes")
    _ = palette.handle(.arrow(.up, caret: edges))
    #expect(palette.selected?.id == "app:safari")
    // Up from the top row goes back to the field, with the best match selected again.
    _ = palette.handle(.arrow(.up, caret: edges))
    #expect(palette.axis == .center && palette.selected?.id == "menu:export")
}

@Test func theSideArmsListRowsAndPushBackAtTheirEnds() {
    var palette = opened()
    _ = palette.handle(.arrow(.right, caret: edges))
    #expect(palette.handle(.arrow(.up, caret: edges)) == [.edge])
    #expect(palette.handle(.arrow(.right, caret: edges)) == [.edge])
    _ = palette.handle(.arrow(.down, caret: edges))
    _ = palette.handle(.arrow(.down, caret: edges))
    _ = palette.handle(.arrow(.down, caret: edges))
    #expect(palette.selected?.id == "stablebar:settings")
    #expect(palette.handle(.arrow(.down, caret: edges)) == [.edge])
    // ⌃N wraps within the arm in focus.
    _ = palette.handle(.move(1))
    #expect(palette.selected?.id == "menu:export" && palette.axis == .east)
    _ = palette.handle(.arrow(.left, caret: edges))
    _ = palette.handle(.arrow(.left, caret: edges))
    _ = palette.handle(.arrow(.down, caret: edges))
    #expect(palette.axis == .west && palette.selected?.id == "clipboard:2")
    #expect(palette.handle(.arrow(.left, caret: edges)) == [.edge])
}

@Test func escapeComesBackToTheFieldBeforeItCloses() {
    var palette = opened()
    _ = palette.handle(.arrow(.right, caret: edges))
    _ = palette.handle(.arrow(.down, caret: edges))
    #expect(palette.handle(.escape).isEmpty)
    #expect(palette.mode == .open && palette.axis == .center && palette.selection == 0)
    #expect(palette.handle(.escape) == [.hide])
    #expect(palette.mode == .closed)
}

@Test func tabVisitsTheArmsThatShowSomethingClockwise() {
    var palette = opened()
    _ = palette.handle(.queryChanged("2 + 2"))
    // Nothing matches 2 + 2 but the answer.
    #expect(palette.results.map(\.command.kind) == [.answer] && palette.answer?.value == "4")
    _ = palette.handle(.cycle(1))
    #expect(palette.axis == .north)
    _ = palette.handle(.cycle(1))
    #expect(palette.axis == .center)
    _ = palette.handle(.queryChanged(""))
    let visits = (0..<5).map { _ in
        _ = palette.handle(.cycle(1))
        return palette.axis
    }
    #expect(visits == [.east, .south, .west, .center, .east])
    _ = palette.handle(.cycle(-1))
    #expect(palette.axis == .center)
}

@Test func returnCopiesTheAnswerAndRunsTheBestMatchWithoutOne() throws {
    var palette = opened(cross + [command("menu:km", "10 km Run", kind: .menu)])
    _ = palette.handle(.queryChanged("240 * 1.19"))
    let answer = try #require(palette.answer)
    #expect(answer.value == "285.6" && palette.arms.north == [0] && palette.selection == 0)
    #expect(palette.handle(.submit) == [.hide, .copy(answer)])
    #expect(palette.mode == .closed && palette.handle(.hidden).isEmpty && palette.lastAnswer == answer.number)
    // A quantity alone asks nothing, so Return runs the best match.
    palette = opened(cross + [command("menu:km", "10 km Run", kind: .menu)])
    _ = palette.handle(.queryChanged("10 km"))
    #expect(palette.answer == nil && palette.selected?.id == "menu:km")
    #expect(palette.handle(.submit) == [.hide])
    #expect(palette.mode == .closing(command("menu:km", "10 km Run")))
}

@Test func theNorthArmCyclesItsChipsAndCopiesTheOneChosen() throws {
    var palette = opened()
    _ = palette.handle(.queryChanged("#ff8000"))
    let orange = try #require(palette.answer)
    _ = palette.handle(.arrow(.up, caret: edges))
    #expect(palette.axis == .north && palette.chip == 0 && palette.selected?.kind == .answer)
    _ = palette.handle(.arrow(.right, caret: edges))
    _ = palette.handle(.arrow(.right, caret: edges))
    _ = palette.handle(.arrow(.right, caret: edges))
    #expect(palette.chip == 3)
    _ = palette.handle(.arrow(.right, caret: edges))
    #expect(palette.chip == 0)
    _ = palette.handle(.arrow(.left, caret: edges))
    #expect(palette.chip == 3)
    #expect(palette.handle(.arrow(.up, caret: edges)) == [.edge])
    #expect(palette.handle(.submit) == [.hide, .copy(orange.choosing(3))])
    // A click on a chip copies it from anywhere, and `ans` keeps its number.
    palette = opened()
    _ = palette.handle(.queryChanged("10 km to mi"))
    let miles = try #require(palette.answer)
    #expect(palette.handle(.copyAnswer(9)).isEmpty)
    #expect(palette.handle(.copyAnswer(0)) == [.hide, .copy(miles)])
    #expect(palette.lastAnswer == miles.number)
    // ⌘Return pastes the chip chosen once the panel is gone.
    palette = opened()
    _ = palette.handle(.queryChanged("255 in hex"))
    let hex = try #require(palette.answer)
    _ = palette.handle(.arrow(.up, caret: edges))
    _ = palette.handle(.arrow(.left, caret: edges))
    #expect(palette.handle(.submitPasting) == [.hide])
    _ = palette.handle(.hidden)
    #expect(palette.handle(.launchDelayEnded) == [.paste(hex.choosing(3))])
    #expect(palette.lastAnswer == 255 && palette.recents.isEmpty)
    // Typing again brings the focus back to the field.
    palette = opened()
    _ = palette.handle(.queryChanged("1 + 1"))
    _ = palette.handle(.arrow(.up, caret: edges))
    _ = palette.handle(.queryChanged("1 + 2"))
    #expect(palette.axis == .center && palette.chip == 0)
}

@Test func aSwitchFlipsInPlaceAndThePaletteStaysOpen() {
    var palette = opened()
    _ = palette.handle(.arrow(.right, caret: edges))
    _ = palette.handle(.arrow(.down, caret: edges))
    #expect(palette.selected?.id == "toggle:darkMode" && palette.selected?.isOn == false)
    #expect(palette.handle(.submit) == [.flip("toggle:darkMode", on: true, generation: 1)])
    #expect(palette.mode == .open && palette.axis == .east && palette.selected?.isOn == true)
    #expect(palette.recents == ["toggle:darkMode"])
    // Flipping again while the previous flip is still running pushes back without changing state.
    #expect(palette.handle(.choose("toggle:darkMode")) == [.edge])
    #expect(palette.selected?.isOn == true)
    // Once the flip finishes, clicking the row or switch flips it back, and another switch flips on its own.
    #expect(palette.handle(.flipSucceeded("toggle:darkMode", generation: 1)).isEmpty)
    #expect(palette.handle(.choose("toggle:darkMode")) == [.flip("toggle:darkMode", on: false, generation: 2)])
    #expect(palette.handle(.flip("audio:mic")) == [.flip("audio:mic", on: false, generation: 3)])
    #expect(palette.commands.first { $0.id == "audio:mic" }?.isOn == false)
    #expect(palette.handle(.flip("menu:export")).isEmpty)
    // A late source keeps the focus and the selection on the switch, and the switches as they were flipped, though it
    // read them before.
    _ = palette.handle(.commandsLoaded(cross + [command("menu:import", "Import…")], finished: true))
    #expect(palette.axis == .east && palette.selected?.id == "toggle:darkMode")
    #expect(palette.selected?.isOn == false && palette.commands.first { $0.id == "audio:mic" }?.isOn == false)
    // Opened again, the sources' states hold.
    _ = palette.handle(.close)
    _ = palette.handle(.open(.everything))
    _ = palette.handle(.commandsLoaded(cross, finished: true))
    #expect(palette.commands.first { $0.id == "audio:mic" }?.isOn == true)
    // A disabled switch pushes back instead of flipping, and a command without one still closes the palette first.
    var disabled = opened([command("toggle:wifi", "Wi-Fi", kind: .toggle, on: true, enabled: false)])
    #expect(disabled.handle(.flip("toggle:wifi")) == [.edge] && disabled.handle(.submit) == [.edge])
    #expect(disabled.selected?.isOn == true && disabled.recents.isEmpty)
    #expect(palette.handle(.choose("menu:export")) == [.hide])
}

@Test func theClipboardScopeOpensOnTheWestArm() {
    var palette = CommandPaletteStateMachine()
    _ = palette.handle(.open(.clipboard))
    #expect(palette.axis == .west && palette.home == .west)
    let copies = [command("clipboard:2", "hello world", kind: .clipboard), command("clipboard:1", "git push", kind: .clipboard),
                  command("stablebar:clearClipboard", "Clear Clipboard History", kind: .stableBar)]
    _ = palette.handle(.commandsLoaded(copies, finished: true))
    #expect(ids(palette, .west) == ["clipboard:2", "clipboard:1", "stablebar:clearClipboard"])
    #expect(palette.selected?.id == "clipboard:2" && palette.arms.east.isEmpty && palette.arms.south.isEmpty)
    // ← and → stay in the field, which the copies' arm never leaves.
    #expect(!palette.takes(.left, caret: edges) && !palette.takes(.right, caret: edges))
    #expect(palette.handle(.cycle(1)).isEmpty)
    _ = palette.handle(.arrow(.down, caret: edges))
    #expect(palette.selected?.id == "clipboard:1")
    _ = palette.handle(.queryChanged("hello"))
    #expect(palette.axis == .west && palette.selected?.id == "clipboard:2" && palette.answer == nil)
    // Escape closes it at once, and a copy pasted isn't remembered among the commands.
    #expect(palette.handle(.escape) == [.hide])
    palette = opened(cross)
    _ = palette.handle(.arrow(.left, caret: edges))
    _ = palette.handle(.arrow(.down, caret: edges))
    _ = palette.handle(.submit)
    _ = palette.handle(.hidden)
    #expect(palette.handle(.launchDelayEnded) == [.run(command("clipboard:2", "hello world", kind: .clipboard))])
    #expect(palette.recents.isEmpty)
}

@Test func theWestArmRemembersCommandsWhileNothingWasCopied() {
    let commands = cross.filter { CommandPaletteStateMachine.arm(of: $0) != .west }
    var palette = opened(commands, recents: ["popup:clock", "menu:export"])
    #expect(ids(palette, .west) == ["popup:clock", "menu:export"])
    // They stay on their own arms too, and leave the west arm once something is typed.
    #expect(ids(palette, .east).contains("menu:export"))
    _ = palette.handle(.queryChanged("exp"))
    #expect(palette.arms.west.isEmpty)
}

@Test func eachArmListsUpToTheLimitAndCopiesFillWhatsLeftOfTheirs() {
    let palette = opened(limit: 2)
    #expect(ids(palette, .south) == ["app:safari", "window:1"])
    #expect(ids(palette, .east) == ["menu:export", "toggle:darkMode"])
    #expect(ids(palette, .west) == ["stablebar:clearClipboard", "clipboard:2"])
}

@Test func theCopiesAreSearchedForEveryWordAsTheirScopeDoes() {
    var palette = opened()
    _ = palette.handle(.queryChanged("push git"))
    #expect(ids(palette, .west) == ["clipboard:1"])
    // A fuzzy match would find hello world's letters in order; the copies need the word.
    _ = palette.handle(.queryChanged("hwd"))
    #expect(!ids(palette, .west).contains("clipboard:2"))
}

@Test func aLateSourceKeepsTheFocusOrGivesItBackWhenItsArmEmpties() {
    var palette = opened([command("app:safari", "Safari", kind: .app), command("menu:a", "Alpha")])
    _ = palette.handle(.arrow(.down, caret: edges))
    _ = palette.handle(.commandsLoaded([command("app:notes", "Notes", kind: .app), command("app:safari", "Safari", kind: .app),
                                        command("menu:a", "Alpha")], finished: false))
    #expect(palette.axis == .south && palette.selected?.id == "app:safari")
    _ = palette.handle(.commandsLoaded([command("menu:a", "Alpha")], finished: true))
    #expect(palette.axis == .center && palette.selection == nil)
}

@Test func theWorldClockTakesTheFocusWhileNothingIsTyped() {
    var palette = opened(clocks: 3)
    #expect(palette.showsClocks && palette.available(.north) && palette.northCount == 3)
    _ = palette.handle(.arrow(.up, caret: edges))
    #expect(palette.axis == .north && palette.chip == 0)
    // ← and → step through the places, wrapping around, and ↑ pushes back at the top.
    _ = palette.handle(.arrow(.right, caret: edges))
    _ = palette.handle(.arrow(.right, caret: edges))
    #expect(palette.chip == 2)
    _ = palette.handle(.arrow(.right, caret: edges))
    #expect(palette.chip == 0)
    _ = palette.handle(.arrow(.left, caret: edges))
    #expect(palette.chip == 2)
    #expect(palette.handle(.arrow(.up, caret: edges)) == [.edge])
    // Return copies the place's time and closes the palette.
    #expect(palette.handle(.submit) == [.hide, .copyClock(2)])
    #expect(palette.mode == .closed)
    // A click on a place copies it from anywhere, and a place that isn't shown copies nothing.
    palette = opened(clocks: 3)
    #expect(palette.handle(.copyAnswer(5)).isEmpty)
    #expect(palette.handle(.copyAnswer(1)) == [.hide, .copyClock(1)])
    // Tab visits it first.
    palette = opened(clocks: 3)
    _ = palette.handle(.cycle(1))
    #expect(palette.axis == .north)
    // Typing hides it and brings the focus back to the field, where ↑ pushes back.
    _ = palette.handle(.queryChanged("safari"))
    #expect(palette.axis == .center && !palette.showsClocks && !palette.available(.north))
    #expect(palette.handle(.arrow(.up, caret: edges)) == [.edge])
    // Without places, as in the clipboard history's scope, there's nothing to the north.
    #expect(!opened().available(.north))
    #expect(!opened(scope: .clipboard).available(.north) && !opened(scope: .clipboard, clocks: 3).showsClocks)
}

@Test func fewerPlacesKeepTheWorldClocksChoiceInRange() {
    var palette = opened(clocks: 3)
    _ = palette.handle(.arrow(.up, caret: edges))
    _ = palette.handle(.arrow(.left, caret: edges))
    #expect(palette.chip == 2)
    _ = palette.handle(.clocksChanged(2))
    #expect(palette.axis == .north && palette.chip == 0)
    _ = palette.handle(.clocksChanged(0))
    #expect(palette.axis == .center && palette.handle(.submit) == [.hide])
}

@Test func theWorldClockLeavesOutPlacesWithTheTimeHere() throws {
    let utc = try #require(TimeZone(identifier: "UTC"))
    let date = Date(timeIntervalSince1970: 1_780_000_000)
    let places = PaletteWorldClock.places(here: utc, at: date)
    #expect(places.map(\.name) == ["Here", "New York", "Tokyo"])
    #expect(places.map(\.prominent) == [true, false, false])
    let zurich = try #require(TimeZone(identifier: "Europe/Zurich"))
    #expect(PaletteWorldClock.places(here: zurich, at: date).map(\.name) == ["Here", "UTC", "New York", "Tokyo"])
    // 2026-05-28 20:26:40 UTC.
    #expect(PaletteWorldClock.time(places[0], at: date, locale: Locale(identifier: "en_GB")) == "20:26")
    // Tokyo is a day ahead; how an early hour is padded is the locale's.
    #expect(PaletteWorldClock.time(places[2], at: date, locale: Locale(identifier: "en_GB")).hasSuffix("5:26"))
}

@Test func theOnlyArmShowingSomethingIsArmedFromTheField() throws {
    var palette = opened()
    // Nothing is typed: every arm shows something, and none is armed.
    #expect(palette.soleAvailableArm == nil)
    _ = palette.handle(.queryChanged("mo"))
    #expect(palette.soleAvailableArm == .east && palette.axis == .center)
    let east = ids(palette, .east)
    #expect(east.count == 2 && palette.selected?.id == east[0])
    // Typing more keeps the focus in the field, and the first result armed.
    _ = palette.handle(.queryChanged("mod"))
    #expect(palette.soleAvailableArm == .east && palette.axis == .center && palette.selected?.id == "toggle:darkMode")
    _ = palette.handle(.queryChanged("mo"))
    // ↓ steps past the armed result, as in a list, and ↑ comes back to it, then to the field.
    _ = palette.handle(.arrow(.down, caret: edges))
    #expect(palette.axis == .east && palette.selected?.id == east[1])
    _ = palette.handle(.arrow(.up, caret: edges))
    #expect(palette.axis == .east && palette.selected?.id == east[0])
    #expect(palette.handle(.arrow(.up, caret: edges)).isEmpty)
    #expect(palette.axis == .center && palette.selected?.id == east[0])
    // → toward it focuses the armed result itself.
    _ = palette.handle(.arrow(.right, caret: edges))
    #expect(palette.axis == .east && palette.selected?.id == east[0])
    _ = palette.handle(.escape)
    // Return runs the armed result: a switch flips in place.
    let armed = try #require(palette.selected)
    #expect(palette.handle(.submit) == [.flip(armed.id, on: !(armed.isOn ?? false), generation: 1)])
    #expect(palette.mode == .open && palette.axis == .center)
}

@Test func anArmedListOfOneOrAGridStaysOnItsArmedResult() {
    var palette = opened()
    // One copy matches: ↓ focuses it, with nothing past it.
    _ = palette.handle(.queryChanged("push"))
    #expect(palette.soleAvailableArm == .west && palette.selected?.id == "clipboard:1")
    _ = palette.handle(.arrow(.down, caret: edges))
    #expect(palette.axis == .west && palette.selected?.id == "clipboard:1")
    _ = palette.handle(.arrow(.up, caret: edges))
    #expect(palette.axis == .center)
    #expect(palette.handle(.submit) == [.hide])
    #expect(palette.mode == .closing(command("clipboard:1", "git push", kind: .clipboard)))
    // In the south grid, ↓ moves a row down from the armed tile, when there's a row below.
    let apps = (1...4).map { command("app:\($0)", "Studio \($0)", kind: .app) }
    palette = opened(apps + [command("menu:export", "Export…")])
    _ = palette.handle(.queryChanged("studio"))
    #expect(palette.soleAvailableArm == .south && palette.selected?.id == "app:1")
    _ = palette.handle(.arrow(.down, caret: edges))
    #expect(palette.axis == .south && palette.selected?.id == "app:3")
    _ = palette.handle(.arrow(.up, caret: edges))
    _ = palette.handle(.arrow(.up, caret: edges))
    #expect(palette.axis == .center && palette.selected?.id == "app:1")
}

@Test func theAnswerIsArmedFromTheFieldWithResultsBesideItOrNot() throws {
    var palette = opened()
    _ = palette.handle(.queryChanged("2 + 2"))
    let four = try #require(palette.answer)
    #expect(palette.soleAvailableArm == .north && palette.selection == 0)
    // ↓ from the field with only the answer showing pushes back rather than stepping past it.
    #expect(palette.handle(.arrow(.down, caret: edges)) == [.edge])
    #expect(palette.handle(.submit) == [.hide, .copy(four)])
    // With results beside it, the answer is still selected, and ↓ reaches the others.
    palette = opened(cross + [command("menu:sum", "Note 2+2")])
    _ = palette.handle(.queryChanged("2+2"))
    #expect(palette.soleAvailableArm == nil && palette.selected?.kind == .answer)
    _ = palette.handle(.arrow(.right, caret: edges))
    #expect(palette.axis == .east && palette.selected?.id == "menu:sum")
}

@Test func aSwitchThatFailsGoesBackAndSaysWhyOnItsRow() {
    var palette = opened()
    #expect(palette.handle(.flip("toggle:darkMode")) == [.flip("toggle:darkMode", on: true, generation: 1)])
    #expect(palette.flipped["toggle:darkMode"] == true)
    // A stale generation never reverts a newer flip.
    _ = palette.handle(.flipFailed("toggle:darkMode", "Stale", generation: 99))
    #expect(palette.commands.first { $0.id == "toggle:darkMode" }?.isOn == true && palette.errors.isEmpty)
    _ = palette.handle(.flipFailed("toggle:darkMode", "Needs Automation access", generation: 1))
    #expect(palette.commands.first { $0.id == "toggle:darkMode" }?.isOn == false)
    #expect(palette.results.first { $0.command.id == "toggle:darkMode" }?.command.isOn == false)
    #expect(palette.flipped["toggle:darkMode"] == nil && palette.inFlightFlips["toggle:darkMode"] == nil)
    #expect(palette.errors == ["toggle:darkMode": "Needs Automation access"])
    // A late source keeps the error and reads the switch as its source does.
    _ = palette.handle(.commandsLoaded(cross, finished: true))
    #expect(palette.errors["toggle:darkMode"] != nil && palette.commands.first { $0.id == "toggle:darkMode" }?.isOn == false)
    // Flipping it again clears the error, and so does typing.
    #expect(palette.handle(.flip("toggle:darkMode")) == [.flip("toggle:darkMode", on: true, generation: 2)])
    #expect(palette.errors.isEmpty)
    _ = palette.handle(.flipFailed("toggle:darkMode", "Still no access", generation: 2))
    _ = palette.handle(.queryChanged("d"))
    #expect(palette.errors.isEmpty)
    // A failure from an earlier flip generation after a newer flip succeeded is ignored.
    #expect(palette.handle(.flip("toggle:darkMode")) == [.flip("toggle:darkMode", on: true, generation: 3)])
    _ = palette.handle(.flipSucceeded("toggle:darkMode", generation: 3))
    #expect(palette.handle(.flip("toggle:darkMode")) == [.flip("toggle:darkMode", on: false, generation: 4)])
    _ = palette.handle(.flipFailed("toggle:darkMode", "Old failure", generation: 3))
    #expect(palette.commands.first { $0.id == "toggle:darkMode" }?.isOn == false && palette.errors.isEmpty)
    _ = palette.handle(.flipSucceeded("toggle:darkMode", generation: 4))
    // A failure for a switch not flipped since the palette opened changes nothing, and closing clears what's left.
    #expect(palette.handle(.flipFailed("audio:mic", "Muted elsewhere", generation: 5)).isEmpty && palette.errors.isEmpty)
    #expect(palette.handle(.flip("audio:mic")) == [.flip("audio:mic", on: false, generation: 5)])
    _ = palette.handle(.flipFailed("audio:mic", "No input device", generation: 5))
    _ = palette.handle(.close)
    #expect(palette.errors.isEmpty && palette.inFlightFlips.isEmpty)
}

@Test func voiceOverHearsWhereTheFocusMovesAndWhatChanged() {
    var palette = opened()
    var before = palette
    _ = palette.handle(.arrow(.right, caret: edges))
    #expect(PaletteAnnouncement.change(from: before, to: palette) == "Commands, Export…, 1 of 4")
    before = palette
    _ = palette.handle(.arrow(.down, caret: edges))
    #expect(PaletteAnnouncement.change(from: before, to: palette) == "Commands, Dark Mode, switch, off, 2 of 4")
    before = palette
    _ = palette.handle(.submit)
    #expect(PaletteAnnouncement.change(from: before, to: palette) == "Commands, Dark Mode, switch, on, 2 of 4")
    before = palette
    _ = palette.handle(.flipFailed("toggle:darkMode", "Needs Automation access", generation: 1))
    #expect(PaletteAnnouncement.change(from: before, to: palette) == "Dark Mode, Needs Automation access")
    #expect(PaletteAnnouncement.change(from: palette, to: palette) == nil)
    // The north arm says its kind, the value chosen and where it is among them.
    palette = opened()
    _ = palette.handle(.queryChanged("#ff8000"))
    before = palette
    _ = palette.handle(.arrow(.up, caret: edges))
    #expect(PaletteAnnouncement.change(from: before, to: palette) == "Color, #FF8000, 1 of 4")
    before = palette
    _ = palette.handle(.arrow(.right, caret: edges))
    #expect(PaletteAnnouncement.change(from: before, to: palette) == "Color, rgb(255, 128, 0), 2 of 4")
    palette = opened(clocks: 2)
    before = palette
    _ = palette.handle(.arrow(.up, caret: edges))
    #expect(PaletteAnnouncement.change(from: before, to: palette, clocks: ["Here, 14:05", "UTC, 13:05"])
        == "World clock, Here, 14:05, 1 of 2")
    // Closing says nothing; the results are summed up once typing pauses.
    before = palette
    _ = palette.handle(.escape)
    _ = palette.handle(.escape)
    #expect(PaletteAnnouncement.change(from: before, to: palette) == nil)
    palette = opened()
    _ = palette.handle(.queryChanged("240 * 1.19"))
    #expect(PaletteAnnouncement.summary(palette) == "Calculate, 285.6, No results")
    _ = palette.handle(.queryChanged("safari"))
    #expect(PaletteAnnouncement.summary(palette) == "1 result, best match Safari")
}

// MARK: Layout

@Test func theArmsSitTheSameGapFromTheFieldOnEverySide() {
    let screens = [CGSize(width: 1512, height: 944), CGSize(width: 1024, height: 550), CGSize(width: 800, height: 600),
                   CGSize(width: 640, height: 400)]
    for screen in screens {
        let size = PalettePlacement.size(CruciformLayout.panel, visible: CGRect(origin: .zero, size: screen))
        let hub = CruciformLayout.hubFrame(in: size), gap = CruciformLayout.gap
        let north = CruciformLayout.slot(.north, in: size), south = CruciformLayout.slot(.south, in: size)
        let west = CruciformLayout.slot(.west, in: size), east = CruciformLayout.slot(.east, in: size)
        #expect(abs(hub.minY - north.maxY - gap) < 0.001, "\(screen)")
        #expect(abs(south.minY - hub.maxY - gap) < 0.001, "\(screen)")
        #expect(abs(hub.minX - west.maxX - gap) < 0.001, "\(screen)")
        #expect(abs(east.minX - hub.maxX - gap) < 0.001, "\(screen)")
        // The north and south arms are as wide as the field, the side arms centered on it, and none overlaps another
        // or leaves the panel.
        #expect(north.width == hub.width && south.width == hub.width && west.midY == hub.midY && east.midY == hub.midY)
        let slots = [north, south, west, east]
        for (index, slot) in slots.enumerated() {
            #expect(CGRect(origin: .zero, size: size).contains(slot), "\(screen) \(slot)")
            for other in slots[(index + 1)...] { #expect(!slot.intersects(other), "\(screen) \(slot) \(other)") }
        }
        #expect(west.width >= CruciformLayout.minimumSide && east.width == west.width, "\(screen)")
    }
}

@Test func theArmsKeepTheirSculptedProportions() {
    let size = CruciformLayout.panel
    #expect(size == CGSize(width: 996, height: 540))
    #expect(CruciformLayout.corridorWidth(in: size) == CruciformLayout.hub.width)
    #expect(CruciformLayout.sideHeight(in: size) == CruciformLayout.sideHeight && CruciformLayout.sideWidth(in: size) == CruciformLayout.side)
    // The south arm's tiles and header fit its reach, and the side arms show about five rows.
    #expect(CruciformLayout.reach(in: size) >= CruciformLayout.southMaxHeight + 32)
    // A short screen shrinks the arms instead of clipping them.
    let short = CGSize(width: 800, height: 220)
    #expect(CruciformLayout.margin(in: short) == CGFloat(12))
    #expect(CruciformLayout.sideHeight(in: short) == CGFloat(220 - 2 * 12))
    #expect(CruciformLayout.reach(in: short) == CGFloat(110 - 24 - 16 - 12))
    // The clipboard history's list sits under the field, centered on it.
    let clipboard = CruciformLayout.clipboardSlot(in: size)
    #expect(clipboard.midX == size.width / 2 && clipboard.minY == CruciformLayout.hubFrame(in: size).maxY + CruciformLayout.gap)
}

// MARK: Speed

private let fakeWords = ["Export", "Import", "Save", "Open", "Close", "Window", "Format", "Insert", "Table", "Image", "Paragraph",
                         "Style", "Bold", "Italic", "Underline", "Align", "Left", "Right", "Center", "Zoom", "Print", "Share",
                         "Duplicate", "Rename"]

/// 1,200 commands like a big app's menus, its windows and apps, and long copies.
private func manyCommands() -> [PaletteCommand] {
    (0..<1_200).map { index in
        let words = fakeWords
        let title = "\(words[index % words.count]) \(words[(index / words.count) % words.count]) \(words[(index * 7) % words.count])…"
        let kind: PaletteCommand.Kind = [.menu, .menu, .menu, .window, .app, .toggle, .clipboard][index % 7]
        return PaletteCommand(id: "c\(index)", title: title, kind: kind, path: kind == .menu ? ["File", words[index % 5]] : [],
                              subtitle: "Pages",
                              keywords: kind == .clipboard ? [String(repeating: "lorem ipsum dolor ", count: 120)] : ["k\(index)"])
    }
}

@Test func rankingAThousandCommandsKeepsUpWithTyping() {
    var palette = opened(manyCommands())
    let clock = ContinuousClock()
    var slowest = Duration.zero
    for query in ["e", "ex", "exp", "expo", "export", "export p", "export pa", "240 * 1.19", "10 km to mi", "#ff8800", "zzz"] {
        slowest = max(slowest, clock.measure { _ = palette.handle(.queryChanged(query)) })
    }
    // The app takes about 3.5 ms for the first letter and 1.5 ms after; a debug build takes about 35 ms and 12 ms alone,
    // and more beside other tests on a busy runner, so the bound only catches work that has grown many times over.
    #expect(slowest < .milliseconds(300), "slowest key took \(slowest)")
    #expect(palette.results.isEmpty)
    _ = palette.handle(.queryChanged("export"))
    #expect(palette.results.count > 50 && palette.results[0].command.title.hasPrefix("Export"))
}

@Test func theQuickChecksNeverDropAMatch() {
    let titles = ["Export…", "Save As PDF…", "nightShift", "Café au lait", "\u{212A}elvin", "Zoom In", "e\u{301}cole", "日本語",
                  "Line\r\nBreak", "Mute Microphone", "Toggle Dark Mode", "K", "über", "x-ray_vision"]
    let queries = ["e", "exp", "sap", "ns", "cafe", "café", "k", "zi", "ecole", "日本", "lb", "mm", "toggle dark", "Ü", "xrv", "-", "_v"]
    for title in titles {
        for query in queries where FuzzyMatcher.match(query, in: title) != nil {
            #expect(FuzzyMatcher.mayMatch(FuzzyMatcher.Query(query), in: [title]), "\(query) in \(title)")
            #expect(FuzzyMatcher.match(query, in: title)!.score <= FuzzyMatcher.bestScore(for: FuzzyMatcher.Query(query)))
        }
    }
    #expect(!FuzzyMatcher.mayMatch(FuzzyMatcher.Query("zz"), in: ["Export…"]))
    // A path is read across its parts as its joined title is.
    #expect(FuzzyMatcher.mayMatch(FuzzyMatcher.Query("fexp"), in: ["File", "Export…"]))
    // The copies' ASCII search finds what NSString does, and leaves other text to it.
    for (text, word) in [("Hello World", "world"), ("git PUSH origin", "push o"), ("abc", "abcd"), ("aaab", "aab"), ("", "a"),
                         ("WORLD", "World")] {
        let ns = (text as NSString).range(of: word, options: [.caseInsensitive, .diacriticInsensitive]).location != NSNotFound
        #expect(PaletteRanking.asciiContains(text, word) == ns, "\(word) in \(text)")
    }
    #expect(PaletteRanking.asciiContains("café", "cafe") == nil)
    #expect(PaletteRanking.asciiContains("before\0after", "after") == nil)
}

@Test func commandReturnOnWorldClockCopiesInsteadOfRunningSelectedCommand() {
    var palette = opened(clocks: 4)
    #expect(palette.selected?.id == "menu:export")
    _ = palette.handle(.arrow(.up, caret: .init()))
    _ = palette.handle(.arrow(.right, caret: .init()))
    #expect(palette.axis == .north && palette.chip == 1 && palette.answer == nil)
    #expect(palette.handle(.submitPasting) == [.hide, .copyClock(1)])
    #expect(palette.mode == .closed)
}

@Test func hidingClipboardStripsCopiesThumbnailsAndCopyCountsWhileKeepingOtherArms() {
    var imageCopy = command("clipboard:2", "Image, 100 × 100", kind: .clipboard)
    imageCopy.clipboardImage = 2
    let list = [
        command("menu:export", "Export…", kind: .menu),
        command("app:safari", "Safari", kind: .app),
        PaletteCommand(id: "stablebar:clipboard", title: "Clipboard History", kind: .stableBar, subtitle: "2 copies"),
        command("stablebar:clearClipboard", "Clear Clipboard History", kind: .stableBar),
        command("stablebar:shelf", "Open Shelf", kind: .stableBar),
        command("clipboard:1", "secret token", kind: .clipboard),
        imageCopy,
    ]
    let palette = opened(list)
    let hidden = palette.hidingClipboard()
    #expect(!hidden.results.contains { $0.command.kind == .clipboard || $0.command.id == "stablebar:clearClipboard" })
    #expect(!hidden.commands.contains { $0.commandKindIsClipboardOrClear })
    #expect(hidden.results.first { $0.command.id == "stablebar:clipboard" }?.command.subtitle == nil)
    #expect(ids(hidden, .west) == ["stablebar:clipboard", "stablebar:shelf"])
    #expect(ids(hidden, .south) == ["app:safari"])
    #expect(ids(hidden, .east).contains("menu:export"))
    #expect(hidden.selected?.id == "menu:export")

    // When copies were the only items on the west arm, hiding them drops west focus too.
    var copiesOnly = opened([command("menu:export", "Export…", kind: .menu), command("clipboard:1", "secret", kind: .clipboard)])
    _ = copiesOnly.handle(.arrow(.left, caret: .init()))
    #expect(copiesOnly.axis == .west)
    let redacted = copiesOnly.hidingClipboard()
    #expect(redacted.arms.west.isEmpty && redacted.axis == .center)
}

private extension PaletteCommand {
    var commandKindIsClipboardOrClear: Bool { kind == .clipboard || id == "stablebar:clearClipboard" }
}

@Test @MainActor func togglesSkipMicrophoneWhenAudioAlreadyPublishesIt() {
    let sample = QuickToggles(sample: [.microphone: true, .darkMode: false], displays: DisplayControls(sample: [], mirrored: false, expanded: nil),
                              nightShiftStrength: nil, keepAwake: KeepAwakeState(), pickedColor: nil, ejectable: [],
                              networks: nil, scanning: false, localAddress: nil, publicAddress: nil, speedTest: nil, expanded: nil)
    let withMic = PaletteSources.toggles(sample, readStates: false)
    let withoutMic = PaletteSources.toggles(sample, readStates: false, skipping: [.microphone])
    #expect(withMic.contains { $0.command.id == "toggle:microphone" })
    #expect(!withoutMic.contains { $0.command.id == "toggle:microphone" })
    #expect(withoutMic.contains { $0.command.id == "toggle:darkMode" })
}

@Test @MainActor func appMuteReportsDeniedSystemAudioRecordingInsteadOfApplied() async {
    #expect(PaletteSources.appMutePresentation(permission: .allowed, savedMuted: true) == (true, nil))
    #expect(PaletteSources.appMutePresentation(permission: .allowed, savedMuted: false) == (false, nil))
    #expect(PaletteSources.appMutePresentation(permission: .denied, savedMuted: true) == (false, "Needs System Audio Recording"))
    #expect(PaletteSources.appMutePresentation(permission: .denied, savedMuted: false) == (false, nil))
    #expect(PaletteSources.appMutePresentation(permission: .asking, savedMuted: true) == (false, "Needs System Audio Recording"))

    #expect(PaletteSources.appMuteResult(permission: .allowed, awaitPermission: { false }) == nil)
    let denied = await PaletteSources.appMuteResult(permission: .denied, awaitPermission: { true })?.value
    #expect(denied != nil)
    let granted = await PaletteSources.appMuteResult(permission: .asking, awaitPermission: { true })?.value
    #expect(granted == nil)
    let refused = await PaletteSources.appMuteResult(permission: .asking, awaitPermission: { false })?.value
    #expect(refused != nil)
}

@Test @MainActor func keepAwakeFlipReportsRejectedAssertionAndPreservesWaitingForPower() async {
    let now = Date(timeIntervalSince1970: 1_000_000)
    // Rejected assertion: turnOn transitions to .off via .holdFailed, so flip reports a failure.
    var rejected = KeepAwakeState()
    let rejectedTask = PaletteSources.flipKeepAwake(true, turnOn: {
        _ = rejected.handle(.turnOn(.turnedOff, now: now))
        _ = rejected.handle(.holdFailed)
    }, turnOff: { _ = rejected.handle(.turnOff) }, mode: { rejected.stateMode })
    #expect(await rejectedTask?.value != nil)

    // Waiting for AC power: onPowerOnly on battery holds no assertion, yet mode stays .on so flip succeeds.
    var waiting = KeepAwakeState(options: .init(displaySleeps: false, onPowerOnly: true))
    _ = waiting.handle(.powerChanged(onPower: false))
    let waitingTask = PaletteSources.flipKeepAwake(true, turnOn: {
        _ = waiting.handle(.turnOn(.turnedOff, now: now))
    }, turnOff: { _ = waiting.handle(.turnOff) }, mode: { waiting.stateMode })
    #expect(waitingTask == nil && waiting.mode != .off && waiting.holding == nil)
    #expect(PaletteSources.flipKeepAwake(false, turnOn: {}, turnOff: { _ = waiting.handle(.turnOff) }, mode: { waiting.stateMode }) == nil)
    #expect(waiting.mode == .off)
}

private extension KeepAwakeState {
    var stateMode: Mode { mode }
}
