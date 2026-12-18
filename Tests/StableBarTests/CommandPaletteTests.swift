import Foundation
@testable import StableBar
import SwiftUI
import Testing

// MARK: Fuzzy matching

@Test func aQueryMatchesItsCharactersInOrderIgnoringCaseAndSpaces() throws {
    #expect(FuzzyMatcher.match("xpt", in: "Export…") != nil)
    #expect(FuzzyMatcher.match("EXP", in: "export") != nil)
    #expect(FuzzyMatcher.match("save as", in: "Save As…") != nil)
    #expect(FuzzyMatcher.match("tpx", in: "Export…") == nil)
    #expect(FuzzyMatcher.match("exports", in: "Export") == nil)
    #expect(FuzzyMatcher.match("  ", in: "Export") == FuzzyMatcher.Match(score: 0, indices: []))
}

@Test func aMatchPrefersTheStartsOfWords() throws {
    let match = try #require(FuzzyMatcher.match("sap", in: "Save As PDF…"))
    #expect(match.indices == [0, 5, 8])
    let camel = try #require(FuzzyMatcher.match("ns", in: "nightShift"))
    #expect(camel.indices == [0, 5])
}

@Test func aPrefixBeatsAWordStartWhichBeatsTheMiddle() throws {
    let prefix = try #require(FuzzyMatcher.match("exp", in: "Export…")).score
    let word = try #require(FuzzyMatcher.match("exp", in: "Quick Export")).score
    let middle = try #require(FuzzyMatcher.match("exp", in: "Unexpected")).score
    #expect(prefix > word)
    #expect(word > middle)
    let run = try #require(FuzzyMatcher.match("dark", in: "Dark Mode")).score
    let scattered = try #require(FuzzyMatcher.match("dark", in: "Duplicate and Rename Kit")).score
    #expect(run > scattered)
}

@Test func wordStartsFollowSpacesPunctuationAndCapitals() {
    #expect(FuzzyMatcher.wordStarts(Array("File › New-tab")) == [true, false, false, false, false, false, false, true, false, false, false, true, false, false])
    #expect(FuzzyMatcher.wordStarts(Array("aB1")) == [true, true, false])
}

@Test func aRunLaterInTheTitleBeatsABrokenEarlierOne() throws {
    #expect(try #require(FuzzyMatcher.match("abc", in: "xab yabc")).indices == [5, 6, 7])
}

// MARK: Ranking

private func command(_ id: String, _ title: String, kind: PaletteCommand.Kind = .menu, path: [String] = [], subtitle: String? = nil,
                     keywords: [String] = [], enabled: Bool = true) -> PaletteCommand {
    PaletteCommand(id: id, title: title, kind: kind, path: path, subtitle: subtitle, keywords: keywords, isEnabled: enabled)
}

private let sample = [
    command("export", "Export…", path: ["File"], subtitle: "Pages"),
    command("explode", "Explode View", path: ["View"], subtitle: "Pages"),
    command("dark", "Toggle Dark Mode", kind: .toggle, keywords: ["appearance night"]),
    command("quit", "Quit Pages", path: ["Pages"], subtitle: "Pages"),
    command("print", "Print…", path: ["File"], subtitle: "Pages", enabled: false),
]

@Test func rankingPutsTheBestTitleFirstAndLeavesOutWhatDoesntMatch() {
    let ranked = PaletteRanking.rank(sample, query: "exp", recents: [], limit: 10)
    #expect(ranked.map(\.command.id) == ["export", "explode"])
    #expect(ranked[0].titleMatches == [0, 1, 2])
}

@Test func theMenuPathKeywordsAndSubtitleFindACommandToo() {
    #expect(PaletteRanking.rank(sample, query: "file exp", recents: [], limit: 10).first?.command.id == "export")
    #expect(PaletteRanking.rank(sample, query: "night", recents: [], limit: 10).map(\.command.id) == ["dark"])
    #expect(PaletteRanking.rank(sample, query: "pages", recents: [], limit: 10).first?.command.id == "quit")
}

@Test func recentCommandsRiseAndDisabledOnesSink() {
    let plain = PaletteRanking.rank(sample, query: "ex", recents: [], limit: 10).map(\.command.id)
    let recent = PaletteRanking.rank(sample, query: "ex", recents: ["explode"], limit: 10).map(\.command.id)
    #expect(plain.first == "export")
    #expect(recent.first == "explode")
    let printing = PaletteRanking.rank(sample + [command("printer", "Printer Settings…")], query: "print", recents: [], limit: 10)
    #expect(printing.map(\.command.id) == ["printer", "print"])
}

@Test func withoutAQueryRecentCommandsComeFirstAndTheLimitHolds() {
    let ranked = PaletteRanking.rank(sample, query: "", recents: ["quit", "dark"], limit: 3)
    #expect(ranked.map(\.command.id) == ["quit", "dark", "export"])
}

@Test func withoutAQueryDisabledCommandsComeAfterTheOthers() {
    let printFirst = [sample[4]] + sample.dropLast()
    #expect(PaletteRanking.rank(printFirst, query: "", recents: [], limit: 2).map(\.command.id) == ["export", "explode"])
    #expect(PaletteRanking.rank(sample, query: "", recents: ["print", "quit"], limit: 10).map(\.command.id)
        == ["quit", "export", "explode", "dark", "print"])
}

@Test func aShortcutsBadgesShowFnAsTheGlobeAndKeepItsKeyWhole() throws {
    let fill = try #require(MenuShortcut(character: "F", virtualKey: nil, glyph: nil, modifiers: 28))
    #expect(MenuCommands.text(fill) == "🌐⌃F")
    #expect(MenuCommands.badges("🌐⌃F") == ["🌐", "⌃", "F"])
    #expect(MenuCommands.badges("⇧⌘F5") == ["⇧", "⌘", "F5"])
    #expect(MenuCommands.badges("⌘Space") == ["⌘", "Space"])
}

// MARK: Palette state machine

@Test func openingShowsThePanelAndLoadsCommandsOnce() {
    var palette = CommandPaletteStateMachine()
    #expect(palette.handle(.open(.everything)) == [.show, .loadCommands])
    #expect(palette.mode == .open && palette.isLoading)
    #expect(palette.handle(.open(.everything)).isEmpty)
    #expect(palette.handle(.toggle(.everything)) == [.hide])
    #expect(palette.mode == .closed)
    #expect(palette.handle(.close).isEmpty)
    #expect(palette.handle(.toggle(.everything)) == [.show, .loadCommands])
}

@Test func aPaletteThatsOffOpensOnlyOnceTurnedOn() {
    var palette = CommandPaletteStateMachine(enabled: false)
    #expect(palette.handle(.open(.everything)).isEmpty && palette.handle(.toggle(.everything)).isEmpty)
    #expect(palette.handle(.open(.clipboard)).isEmpty && palette.handle(.toggle(.clipboard)).isEmpty)
    #expect(palette.mode == .off)
    #expect(palette.handle(.configure(limit: 50, enabled: true)).isEmpty)
    #expect(palette.mode == .closed)
    #expect(palette.handle(.open(.clipboard)) == [.show, .loadCommands])
}

@Test func turningThePaletteOffClosesItAndDropsTheChosenCommand() {
    var palette = CommandPaletteStateMachine()
    _ = palette.handle(.open(.everything))
    #expect(palette.handle(.configure(limit: 50, enabled: false)) == [.hide])
    #expect(palette.mode == .off)
    _ = palette.handle(.configure(limit: 50, enabled: true))
    _ = palette.handle(.open(.everything))
    _ = palette.handle(.commandsLoaded(sample, finished: true))
    _ = palette.handle(.submit)
    #expect(palette.handle(.configure(limit: 50, enabled: false)).isEmpty)
    #expect(palette.handle(.hidden).isEmpty && palette.handle(.launchDelayEnded).isEmpty)
    #expect(palette.mode == .off && palette.recents.isEmpty)
}

@Test func commandsArrivingWhileClosedAreIgnored() {
    var palette = CommandPaletteStateMachine()
    #expect(palette.handle(.commandsLoaded(sample, finished: true)).isEmpty)
    #expect(palette.commands.isEmpty)
}

@Test func typingRanksTheCommandsAndSelectsTheFirst() {
    var palette = CommandPaletteStateMachine()
    _ = palette.handle(.open(.everything))
    _ = palette.handle(.commandsLoaded(sample, finished: false))
    #expect(palette.results.count == sample.count)
    _ = palette.handle(.move(2))
    _ = palette.handle(.queryChanged("exp"))
    #expect(palette.results.map(\.command.id) == ["export", "explode"])
    #expect(palette.selection == 0)
}

@Test func theSelectionWrapsAndFollowsItsCommandWhenMoreArrive() {
    var palette = CommandPaletteStateMachine()
    _ = palette.handle(.open(.everything))
    _ = palette.handle(.commandsLoaded(Array(sample.prefix(3)), finished: false))
    _ = palette.handle(.move(-1))
    #expect(palette.selected?.id == "dark")
    _ = palette.handle(.move(1))
    #expect(palette.selected?.id == "export")
    _ = palette.handle(.select(1))
    _ = palette.handle(.commandsLoaded([command("first", "A New First")] + sample, finished: true))
    #expect(palette.selected?.id == "explode")
    #expect(!palette.isLoading)
    _ = palette.handle(.select(99))
    #expect(palette.selected?.id == "explode")
}

@Test func menuItemsWithTheSameTitleGetTheirOwnIDs() {
    #expect(PaletteSources.numbered(["a", "b", "a", "a"]) == ["a", "b", "a#2", "a#3"])
    #expect(PaletteSources.numbered(["a", "a#2", "a"]) == ["a", "a#2", "a#3"])
}

@Test func anAppWithOneWindowListsItOnItsOwnRowOnly() {
    let windows = [(id: 1, app: "com.spotify.client"), (id: 2, app: "com.apple.Safari"), (id: 3, app: "com.apple.Safari"),
                   (id: 4, app: "org.closed.app")]
    #expect(PaletteSources.soleWindows(windows, running: ["com.spotify.client", "com.apple.Safari"]) == ["com.spotify.client": 1])
}

@Test func aWindowOnEverySpaceStillCountsAsTheAppsOnlyWindow() {
    let windows = [(id: 1, app: "com.apple.Notes"), (id: 1, app: "com.apple.Notes"), (id: 2, app: "com.apple.Safari")]
    #expect(PaletteSources.soleWindows(windows, running: ["com.apple.Notes", "com.apple.Safari"])
        == ["com.apple.Notes": 1, "com.apple.Safari": 2])
}

@Test func choosingADockedAppBringsItForwardOrTucksItWhenItsAlreadyActive() {
    #expect(PaletteSources.dockedAppChoice(isOut: false, isActive: false) == .reveal)
    #expect(PaletteSources.dockedAppChoice(isOut: false, isActive: true) == .reveal)
    #expect(PaletteSources.dockedAppChoice(isOut: true, isActive: false) == .bringForward)
    #expect(PaletteSources.dockedAppChoice(isOut: true, isActive: true) == .tuck)
}

@Test func aLateSourceThatPushesTheSelectionOutLeavesNothingSelected() {
    var palette = CommandPaletteStateMachine(recents: ["quit", "dark"], limit: 2)
    _ = palette.handle(.open(.everything))
    _ = palette.handle(.commandsLoaded([command("settings", "Settings")], finished: false))
    #expect(palette.selected?.id == "settings")
    _ = palette.handle(.commandsLoaded([command("settings", "Settings")] + sample, finished: false))
    #expect(palette.results.map(\.command.id) == ["quit", "dark"])
    #expect(palette.selection == nil && palette.handle(.submit).isEmpty)
    _ = palette.handle(.commandsLoaded([command("settings", "Settings")] + sample, finished: true))
    #expect(palette.selection == nil)
    _ = palette.handle(.move(1))
    #expect(palette.selected?.id == "quit")
}

@Test func returnRunsTheSelectedCommandAfterClosingAndRemembersIt() throws {
    var palette = CommandPaletteStateMachine()
    _ = palette.handle(.open(.everything))
    _ = palette.handle(.commandsLoaded(sample, finished: true))
    _ = palette.handle(.queryChanged("quit"))
    let quit = try #require(palette.selected)
    #expect(palette.handle(.submit) == [.hide])
    #expect(palette.mode == .closing(quit) && palette.query.isEmpty && palette.results.isEmpty)
    #expect(palette.handle(.submit).isEmpty && palette.handle(.launchDelayEnded).isEmpty)
    #expect(palette.handle(.hidden) == [.startLaunchDelay])
    #expect(palette.recents.isEmpty)
    #expect(palette.handle(.launchDelayEnded) == [.used("quit"), .run(quit)])
    #expect(palette.mode == .closed && palette.recents == ["quit"])

    // Only a menu item or a paste waits for the app in front to get the keyboard back.
    let safari = command("safari", "Safari", kind: .app)
    _ = palette.handle(.open(.everything))
    _ = palette.handle(.commandsLoaded([safari], finished: true))
    #expect(palette.handle(.submit) == [.hide])
    #expect(palette.handle(.hidden) == [.used("safari"), .run(safari)])
    #expect(palette.mode == .closed && palette.recents == ["safari", "quit"])
}

@Test func openingThePaletteAgainBeforeACommandRunsDropsIt() {
    var palette = CommandPaletteStateMachine()
    _ = palette.handle(.open(.everything))
    _ = palette.handle(.commandsLoaded(sample, finished: true))
    _ = palette.handle(.submit)
    #expect(palette.handle(.open(.everything)) == [.show, .loadCommands])
    #expect(palette.handle(.hidden).isEmpty)
    _ = palette.handle(.commandsLoaded(sample, finished: true))
    _ = palette.handle(.submit)
    _ = palette.handle(.hidden)
    #expect(palette.handle(.toggle(.everything)) == [.show, .loadCommands])
    #expect(palette.handle(.launchDelayEnded).isEmpty)
    #expect(palette.mode == .open && palette.recents.isEmpty)
}

@Test func aDisabledCommandDoesntRun() {
    var palette = CommandPaletteStateMachine()
    _ = palette.handle(.open(.everything))
    _ = palette.handle(.commandsLoaded(sample, finished: true))
    #expect(palette.handle(.choose("print")) == [.edge])
    #expect(palette.mode == .open)
    #expect(palette.handle(.choose("missing")).isEmpty)
    #expect(palette.handle(.choose("dark")) == [.hide])
    #expect(palette.handle(.hidden) == [.used("dark"), .run(sample[2])])
    #expect(palette.recents == ["dark"])
}

@Test func recentCommandsAreKeptToTheirLimit() {
    var palette = CommandPaletteStateMachine(recents: (0..<30).map(String.init))
    #expect(palette.recents.count == CommandPaletteStateMachine.recentLimit)
    _ = palette.handle(.open(.everything))
    _ = palette.handle(.commandsLoaded([command("5", "Five")], finished: true))
    _ = palette.handle(.submit)
    _ = palette.handle(.hidden)
    _ = palette.handle(.launchDelayEnded)
    #expect(palette.recents.first == "5" && palette.recents.count == CommandPaletteStateMachine.recentLimit)
    #expect(palette.recents.filter { $0 == "5" }.count == 1)
}

@Test func aSmallerLimitShortensTheOpenList() {
    var palette = CommandPaletteStateMachine()
    _ = palette.handle(.open(.everything))
    _ = palette.handle(.commandsLoaded(sample, finished: true))
    _ = palette.handle(.move(4))
    _ = palette.handle(.configure(limit: 2, enabled: true))
    #expect(palette.results.count == 2 && palette.selection == 1)
    #expect(palette.handle(.queryChanged("exp")).isEmpty)
    #expect(palette.handle(.queryChanged("exp")).isEmpty)
}

// MARK: Hotkeys

@Test func theShortcutRecorderSavesRefusesAndStops() {
    var recorder = ShortcutRecorderStateMachine()
    #expect(recorder.handle(.keyDown(keyCode: 49, modifiers: HotKeyShortcut.command)).isEmpty)
    #expect(recorder.handle(.toggle(.palette)) == [.listen])
    #expect(recorder.handle(.keyDown(keyCode: 0, modifiers: 0)) == [.beep])
    #expect(recorder.mode == .recording(.palette, refused: true))
    #expect(recorder.handle(.keyDown(keyCode: 49, modifiers: HotKeyShortcut.command | HotKeyShortcut.shift))
        == [.stopListening, .save("shift+cmd+space", .palette)])
    #expect(recorder.mode == .idle)
    _ = recorder.handle(.toggle(.palette))
    #expect(recorder.handle(.keyDown(keyCode: 51, modifiers: 0)) == [.stopListening, .save(nil, .palette)])
    _ = recorder.handle(.toggle(.palette))
    #expect(recorder.handle(.keyDown(keyCode: 53, modifiers: 0)) == [.stopListening])
    _ = recorder.handle(.toggle(.palette))
    #expect(recorder.handle(.toggle(.palette)) == [.stopListening])
    _ = recorder.handle(.toggle(.palette))
    #expect(recorder.handle(.stop) == [.stopListening])
    #expect(recorder.handle(.stop).isEmpty)
}

@Test func anotherShortcutFieldTakesOverRecording() {
    var recorder = ShortcutRecorderStateMachine()
    _ = recorder.handle(.toggle(.palette))
    #expect(recorder.handle(.toggle(.clipboard)).isEmpty)
    #expect(recorder.isRecording(.clipboard) && !recorder.isRecording(.palette))
    #expect(recorder.handle(.keyDown(keyCode: 9, modifiers: HotKeyShortcut.command | HotKeyShortcut.shift))
        == [.stopListening, .save("shift+cmd+v", .clipboard)])
}

@Test func aShortcutFieldThatGoesAwayStopsRecording() {
    var recorder = ShortcutRecorderStateMachine()
    _ = recorder.handle(.toggle(.palette))
    // The clipboard's field going away leaves the palette's recording.
    #expect(recorder.handle(.removed(.clipboard)).isEmpty && recorder.isRecording(.palette))
    _ = recorder.handle(.toggle(.clipboard))
    #expect(recorder.handle(.removed(.clipboard)) == [.stopListening] && recorder.mode == .idle)
    #expect(recorder.handle(.removed(.clipboard)).isEmpty)
}

@Test func aHotkeyParsesModifiersAndAKey() throws {
    let space = try #require(HotKeyShortcut("cmd+shift+space"))
    #expect(space.keyCode == 49 && space.modifiers == HotKeyShortcut.command | HotKeyShortcut.shift && space.display == "⇧⌘Space")
    let symbols = try #require(HotKeyShortcut("⌥⌘K"))
    #expect(symbols.keyCode == 40 && symbols.modifiers == HotKeyShortcut.command | HotKeyShortcut.option && symbols.display == "⌥⌘K")
    #expect(HotKeyShortcut("Ctrl + Opt + P")?.display == "⌃⌥P")
    #expect(HotKeyShortcut("f5")?.modifiers == 0)
    for text in ["shift+a", "a", "cmd+", "cmd+foo", "hyper+a", "", "cmd+shift"] {
        #expect(HotKeyShortcut(text) == nil, "\(text)")
    }
}

@Test func aRecordedKeyIsWrittenAsTheHotkeyReadsIt() throws {
    let text = try #require(HotKeyShortcut.text(keyCode: 49, modifiers: HotKeyShortcut.command | HotKeyShortcut.shift))
    #expect(text == "shift+cmd+space")
    #expect(HotKeyShortcut(text)?.display == "⇧⌘Space")
    #expect(HotKeyShortcut.text(keyCode: 53, modifiers: HotKeyShortcut.control) == "ctrl+escape")
    #expect(HotKeyShortcut.text(keyCode: 96, modifiers: 0) == "f5")
    // Delete has no name a hotkey reads, and a letter alone could be typed by accident.
    #expect(HotKeyShortcut.text(keyCode: 51, modifiers: HotKeyShortcut.command) == nil)
    #expect(HotKeyShortcut.text(keyCode: 0, modifiers: HotKeyShortcut.shift) == nil)
}

// MARK: Placement

@Test func thePaletteOpensWhereItWasLeftOnAnyScreen() {
    let size = CGSize(width: 640, height: 392)
    let laptop = CGRect(x: 0, y: 0, width: 1512, height: 944)
    // Without a place of its own, it's centered, near the top.
    let centered = PalettePlacement.frame(size: size, visible: laptop, saved: nil)
    #expect(centered.midX == laptop.midX && centered.maxY == (laptop.maxY - laptop.height * 0.18).rounded())
    // Moved to the left, it opens there again, and at the same place on a bigger screen.
    let moved = CGRect(x: 100, y: 300, width: size.width, height: size.height)
    let saved = PalettePlacement.saved(moved, visible: laptop)
    #expect(PalettePlacement.frame(size: size, visible: laptop, saved: saved) == moved)
    let studio = CGRect(x: 1512, y: -400, width: 3008, height: 1667)
    let there = PalettePlacement.frame(size: size, visible: studio, saved: saved)
    #expect(abs((there.midX - studio.minX) / studio.width - (moved.midX - laptop.minX) / laptop.width) < 0.001)
    // Dragged half off the screen, it opens whole on it.
    let off = PalettePlacement.frame(size: size, visible: laptop, saved: PalettePlacement.saved(moved.offsetBy(dx: -500, dy: 900), visible: laptop))
    #expect(laptop.contains(off))
}

// MARK: Double press

@Test func aDoublePressNamesAModifierAndOptionallyItsSide() throws {
    let command = try #require(DoublePressKey("cmd"))
    #expect(command == DoublePressKey(.command) && command.text == "cmd" && command.keyCodes == [54, 55])
    let option = try #require(DoublePressKey(" Right Option "))
    #expect(option == DoublePressKey(.option, side: .right) && option.text == "right opt" && option.keyCodes == [61])
    #expect(DoublePressKey("left ⌃") == DoublePressKey(.control, side: .left))
    #expect(DoublePressKey("fn")?.keyCodes == [63])
    for text in ["", "a", "cmd+shift", "left fn", "right", "top cmd", "cmd cmd"] {
        #expect(DoublePressKey(text) == nil, "\(text)")
    }
}

/// `flags` as a `flagsChanged` event has them: the modifier's class and the side of each key held.
private let commandFlag: UInt = 1 << 20, shiftFlag: UInt = 1 << 17, leftCommand: UInt = 0x08, rightCommand: UInt = 0x10

@Test func aDoublePressHearsItsOwnKeyAlone() {
    let command = DoublePressKey(.command)
    #expect(command.event(keyCode: 55, flags: commandFlag | leftCommand, time: 1) == .pressed(1))
    #expect(command.event(keyCode: 55, flags: 0, time: 2) == .released(2))
    // Some events carry only the modifier's class, without the side.
    #expect(command.event(keyCode: 54, flags: commandFlag, time: 3) == .pressed(3))
    #expect(command.event(keyCode: 56, flags: shiftFlag, time: 4) == .interrupted)
    #expect(command.event(keyCode: 55, flags: commandFlag | leftCommand | shiftFlag, time: 5) == .interrupted)
    #expect(command.event(keyCode: 54, flags: commandFlag | leftCommand | rightCommand, time: 6) == .interrupted)
    let right = DoublePressKey(.command, side: .right)
    #expect(right.event(keyCode: 55, flags: commandFlag | leftCommand, time: 7) == .interrupted)
    #expect(right.event(keyCode: 54, flags: commandFlag | rightCommand, time: 8) == .pressed(8))
}

private func presses(_ events: [DoublePressStateMachine.Event]) -> [DoublePressStateMachine.Effect] {
    var machine = DoublePressStateMachine()
    return events.flatMap { machine.handle($0) }
}

@Test func twoQuickPressesOfTheKeyOpenThePalette() {
    #expect(presses([.pressed(0), .released(0.1), .pressed(0.3), .released(0.4)]) == [.trigger])
    // A third press starts over rather than counting as a second double press.
    #expect(presses([.pressed(0), .released(0.1), .pressed(0.3), .released(0.4), .pressed(0.5), .released(0.6)]) == [.trigger])
    #expect(presses([.pressed(0), .released(0.1), .pressed(0.3), .released(0.4), .pressed(0.5), .released(0.6),
                     .pressed(0.7), .released(0.8)]) == [.trigger, .trigger])
}

@Test func aHeldSlowOrInterruptedPressDoesntCount() {
    // Held as for a shortcut.
    #expect(presses([.pressed(0), .released(0.6), .pressed(0.7), .released(0.8)]).isEmpty)
    #expect(presses([.pressed(0), .released(0.1), .pressed(0.2), .released(0.9)]).isEmpty)
    // Too long a pause between the presses.
    #expect(presses([.pressed(0), .released(0.1), .pressed(0.8), .released(0.9)]).isEmpty)
    // Another key, modifier or click in between, as in ⌘C then ⌘V.
    #expect(presses([.pressed(0), .interrupted, .released(0.1), .pressed(0.2), .released(0.3)]).isEmpty)
    #expect(presses([.pressed(0), .released(0.1), .interrupted, .pressed(0.2), .released(0.3)]).isEmpty)
    #expect(presses([.pressed(0), .released(0.1), .pressed(0.2), .interrupted, .released(0.3)]).isEmpty)
    // After a slow pause, the late press can still start a double press.
    #expect(presses([.pressed(0), .released(0.1), .pressed(0.8), .released(0.9), .pressed(1), .released(1.1)]) == [.trigger])
}

// MARK: Contextual HUD

private let zoom = ContextualHUDApp(bundleID: "us.zoom.xos")
private let safari = ContextualHUDApp(bundleID: "com.apple.Safari")
private let finder = ContextualHUDApp(bundleID: "com.apple.finder")
private let rules = ContextualHUDConfiguration().allRules
private let call = ContextualHUDStrip(ContextualHUDConfiguration.Preset.call.rule)
private let browser = ContextualHUDStrip(ContextualHUDConfiguration.Preset.browser.rule)

private func configured(settle: Double = 0.3) -> ContextualHUDStateMachine {
    var hud = ContextualHUDStateMachine()
    _ = hud.handle(.configure(rules: rules, settle: settle, active: true))
    return hud
}

@Test func aStripShowsOnceItsAppSettlesInFront() {
    var hud = configured()
    #expect(hud.handle(.frontAppChanged(zoom)) == [.startSettleTimer(seconds: 0.3, 1)])
    #expect(hud.strip == nil)
    #expect(hud.handle(.settled(1)) == [.show(call)])
    #expect(hud.strip == call)
    #expect(hud.handle(.frontAppChanged(zoom)).isEmpty)
}

@Test func switchingQuicklyThroughAppsShowsOnlyTheLastOnesStrip() {
    var hud = configured()
    _ = hud.handle(.frontAppChanged(zoom))
    #expect(hud.handle(.frontAppChanged(safari)) == [.startSettleTimer(seconds: 0.3, 2)])
    #expect(hud.handle(.settled(1)).isEmpty)
    #expect(hud.handle(.settled(2)) == [.show(browser)])
}

@Test func anAppWithoutARuleHidesTheStripAtOnce() {
    var hud = configured()
    _ = hud.handle(.frontAppChanged(safari))
    _ = hud.handle(.settled(1))
    #expect(hud.handle(.frontAppChanged(finder)) == [.hide])
    #expect(hud.mode == .hidden)
    #expect(hud.handle(.frontAppChanged(nil)).isEmpty)
    #expect(hud.handle(.frontAppChanged(zoom)) == [.startSettleTimer(seconds: 0.3, 2)])
    #expect(hud.handle(.frontAppChanged(finder)).isEmpty)
    #expect(hud.handle(.settled(2)).isEmpty)
}

@Test func anotherAppsStripReplacesTheShownOne() {
    var hud = configured(settle: 0)
    #expect(hud.handle(.frontAppChanged(zoom)) == [.show(call)])
    #expect(hud.handle(.frontAppChanged(safari)) == [.hide, .show(browser)])
}

@Test func autopilotsStripStaysOverEveryAppUntilCleared() {
    let onAir = ContextualHUDStrip(id: "autopilot", items: [.builtIn(.onAir), .builtIn(.micMute)])
    var hud = configured()
    _ = hud.handle(.frontAppChanged(safari))
    _ = hud.handle(.settled(1))
    #expect(hud.handle(.override(onAir)) == [.hide, .show(onAir)])
    #expect(hud.handle(.frontAppChanged(finder)).isEmpty)
    #expect(hud.handle(.frontAppChanged(zoom)).isEmpty)
    #expect(hud.strip == onAir)
    #expect(hud.handle(.override(nil)) == [.hide, .show(call)])
}

@Test func aDismissedStripStaysHiddenUntilAnotherAppComesToTheFront() {
    var hud = configured(settle: 0)
    _ = hud.handle(.frontAppChanged(zoom))
    #expect(hud.handle(.dismiss) == [.hide])
    #expect(hud.handle(.frontAppChanged(zoom)).isEmpty)
    #expect(hud.handle(.configure(rules: rules, settle: 0, active: true)).isEmpty)
    #expect(hud.handle(.frontAppChanged(safari)) == [.show(browser)])
    #expect(hud.handle(.dismiss) == [.hide])
    #expect(hud.handle(.override(call)) == [.show(call)])
}

@Test func newRulesApplyToTheAppInFrontAtOnce() {
    var hud = configured()
    _ = hud.handle(.frontAppChanged(finder))
    let finderRule = ContextualHUDRule(id: "finder", apps: ["com.apple.finder"], items: [.builtIn(.palette)])
    #expect(hud.handle(.configure(rules: [finderRule], settle: 0.3, active: true)) == [.show(ContextualHUDStrip(finderRule))])
    #expect(hud.handle(.configure(rules: [], settle: 0.3, active: true)) == [.hide])
}

@Test func theSameConfigurationLeavesAStripWaitingForItsApp() {
    var hud = configured()
    _ = hud.handle(.frontAppChanged(zoom))
    #expect(hud.handle(.configure(rules: rules, settle: 0.3, active: true)).isEmpty)
    #expect(hud.strip == nil)
    #expect(hud.handle(.settled(1)) == [.show(call)])
}

@Test func anotherAppWaitsItsOwnSettleDelayForTheSameStrip() {
    var hud = configured()
    #expect(hud.handle(.frontAppChanged(safari)) == [.startSettleTimer(seconds: 0.3, 1)])
    #expect(hud.handle(.frontAppChanged(ContextualHUDApp(bundleID: "com.google.Chrome"))) == [.startSettleTimer(seconds: 0.3, 2)])
    #expect(hud.handle(.settled(1)).isEmpty)
    #expect(hud.handle(.settled(2)) == [.show(browser)])
    #expect(hud.handle(.frontAppChanged(safari)).isEmpty && hud.strip == browser)
}

@Test func nothingShowsWithoutAWidgetOnTheBar() {
    var hud = configured(settle: 0)
    _ = hud.handle(.frontAppChanged(zoom))
    #expect(hud.handle(.configure(rules: rules, settle: 0, active: false)) == [.hide])
    #expect(hud.handle(.override(call)).isEmpty && hud.strip == nil)
    #expect(hud.handle(.frontAppChanged(safari)).isEmpty && hud.strip == nil)
    #expect(hud.handle(.configure(rules: rules, settle: 0, active: true)) == [.show(call)])
    #expect(hud.handle(.override(nil)) == [.hide, .show(browser)])
}

@Test func rulesMatchBundleIdentifiersPrefixesAndCategories() {
    let rule = ContextualHUDRule(id: "dev", apps: ["com.jetbrains.*", "COM.APPLE.dt.Xcode"], categories: ["developer-tools"], items: [.builtIn(.palette)])
    #expect(rule.matches(bundleID: "com.jetbrains.intellij", category: nil))
    #expect(rule.matches(bundleID: "com.apple.dt.xcode", category: nil))
    #expect(rule.matches(bundleID: "com.example.tool", category: "public.app-category.developer-tools"))
    #expect(!rule.matches(bundleID: "com.example.tool", category: "public.app-category.games"))
    #expect(!rule.matches(bundleID: "com.jetbrain", category: nil))
    #expect(ContextualHUDStateMachine.strip(for: ContextualHUDApp(bundleID: "com.example", category: "public.app-category.developer-tools"),
                                            rules: rules)?.id == "editor")
}

@Test func theVolumeAndBoostButtonsStepRoundTheirValues() {
    #expect(ContextualHUD.next(after: 1, in: ContextualHUD.volumes) == 0.75)
    #expect(ContextualHUD.next(after: 0.25, in: ContextualHUD.volumes) == 1)
    #expect(ContextualHUD.next(after: 0.6, in: ContextualHUD.volumes) == 0.5)
    #expect(ContextualHUD.next(after: 0.1, in: ContextualHUD.volumes) == 1)
    #expect(ContextualHUD.next(after: 3, in: ContextualHUD.boosts) == 1)
    #expect(ContextualHUD.next(after: 1.5, in: ContextualHUD.boosts) == 2)
    #expect(ContextualHUD.next(after: 1.75, in: ContextualHUD.boosts) == 2)
    #expect(ContextualHUD.next(after: 2.5, in: ContextualHUD.boosts) == 3)
    #expect(ContextualHUD.next(after: 4, in: ContextualHUD.boosts) == 1)
}

@Test func aMenuButtonFindsItsItemHoweverItsPathIsWritten() {
    #expect(ContextualHUDItem.menuPath("File › Export…") == ["File", "Export…"])
    #expect(ContextualHUDItem.menuPath("File > Export > PDF...") == ["File", "Export", "PDF..."])
    #expect(MenuCommands.normalized(" Export… ") == MenuCommands.normalized("export..."))
}

@Test func theServicesMenuIsKnownByItsTitleInThePersonsLanguages() {
    #expect(MenuCommands.servicesTitles(["de-CH", "ja"]) == ["Dienste", "サービス", "Services"])
    #expect(MenuCommands.servicesTitles([]) == ["Services"])
}

// MARK: Configuration

@Test func thePaletteAndHUDDecodeTheirSettings() throws {
    let configuration = try JSONDecoder().decode(Configuration.self, from: Data(#"""
    {"commandPalette":{"hotkey":"cmd+shift+space","doublePress":"right cmd","sources":["menus","apps"],"limit":20},
     "contextualHUD":{"presets":["call"],"settle":0,"rules":[{"id":"figma","title":"Figma","apps":["com.figma.Desktop"],
       "items":["appMute",{"title":"Export","symbol":"square.and.arrow.up","menu":"File › Export…"},{"title":"Sync","command":"echo sync"}]}]},
     "widgets":[{"id":"hud","type":"contextualHUD","position":"right"}]}
    """#.utf8))
    #expect(configuration.commandPalette.hotkey?.display == "⇧⌘Space")
    #expect(configuration.commandPalette.doublePress == DoublePressKey(.command, side: .right))
    #expect(configuration.commandPalette.sources == [.menus, .apps])
    #expect(configuration.commandPalette.limit == 20)
    let hud = configuration.contextualHUD
    #expect(hud.settle == 0)
    #expect(hud.allRules.map(\.id) == ["figma", "call"])
    #expect(hud.rules[0].items == [.builtIn(.appMute), .custom(title: "Export", symbol: "square.and.arrow.up", command: nil, menu: "File › Export…"),
                                   .custom(title: "Sync", symbol: nil, command: "echo sync", menu: nil)])
    #expect(configuration.widgets[0].content == .contextualHUD)
    let defaults = try JSONDecoder().decode(Configuration.self, from: Data(#"{"widgets":[]}"#.utf8))
    #expect(defaults.commandPalette == CommandPaletteConfiguration())
    #expect(defaults.contextualHUD.allRules.map(\.id) == ["call", "browser", "editor"])
}

@Test func thePalettesOwnCommandsAndSnippetsDecodeAndRefuseWhatTheyCantUse() throws {
    let palette = try JSONDecoder().decode(Configuration.self, from: Data(#"""
    {"commandPalette":{"commands":[{"title":"Search GitHub","url":"https://github.com/search?q={query}","fallback":true}],
       "snippets":[{"name":"Sign-off","text":"Best, {cursor}","keyword":";bye"}],
       "aliases":{"gh":"script:Search GitHub"},"favorites":["script:Search GitHub"],"hotkeys":{"snippet:Sign-off":"ctrl+opt+s"}},
     "widgets":[]}
    """#.utf8)).commandPalette
    #expect(palette.commands.map(\.id) == ["script:Search GitHub"] && palette.commands[0].fallback)
    #expect(palette.snippets.map(\.id) == ["snippet:Sign-off"])
    #expect(palette.hotkeys["snippet:Sign-off"]?.display == "⌃⌥S")
    for document in [#"{"commands":[{"title":"Both","command":"true","url":"https://example.com"}]}"#,
                     #"{"commands":[{"title":" ","open":"~"}]}"#, #"{"aliases":{"two words":"app:x"}}"#,
                     #"{"snippets":[{"name":"x","text":"y","keyword":"a b"}]}"#, #"{"hotkeys":{"app:x":"a"}}"#,
                     #"{"commands":[{"title":"Home","open":"~"},{"title":"Home","url":"https://example.com"}]}"#,
                     #"{"snippets":[{"name":"Sign-off","text":"Best"},{"name":"Sign-off","text":"Thanks"}]}"#] {
        #expect(throws: (any Error).self, "\(document)") {
            try JSONDecoder().decode(Configuration.self, from: Data(#"{"widgets":[],"commandPalette":\#(document)}"#.utf8))
        }
    }
}

@Test func anIncludedFilesPaletteCommandsAndSnippetsJoinTheMainFiles() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try Data(#"{"commandPalette":{"commands":[{"title":"Deploy","command":"make deploy"}],"snippets":[{"name":"Team","text":"t"}]}}"#.utf8)
        .write(to: directory.appending(path: "team.json"))
    var loader = ConfigurationLoader()
    let palette = try loader.load(directory.appending(path: "config.json"), data: Data(#"""
    {"includes":["team.json"],"commandPalette":{"commands":[{"title":"Home","open":"~"}],"snippets":[{"name":"Mine","text":"m"}]},"widgets":[]}
    """#.utf8)).commandPalette
    #expect(palette.commands.map(\.title) == ["Deploy", "Home"])
    #expect(palette.snippets.map(\.name) == ["Team", "Mine"])
    #expect(throws: (any Error).self) {
        try loader.load(directory.appending(path: "config.json"), data: Data(#"""
        {"includes":["team.json"],"commandPalette":{"commands":[{"title":"Deploy","command":"./deploy.sh"}]},"widgets":[]}
        """#.utf8))
    }
}

@Test func aPackageListsWhatItsPaletteCommandsRunAndOpenBeforeItInstalls() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = directory.appending(path: "source")
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    try Data(#"{"id":"team","name":"Team","version":"1.0.0","entry":"config.json"}"#.utf8).write(to: source.appending(path: "package.json"))
    try Data(#"""
    {"commandPalette":{"commands":[{"title":"Deploy","command":"make deploy"},{"title":"Docs","url":"https://example.com/{query}"},
                                   {"title":"Projects","open":"~/Projects"}]},"widgets":[]}
    """#.utf8).write(to: source.appending(path: "config.json"))
    let store = WidgetPackageStore(directory: directory.appending(path: "packages"))
    #expect(try store.inspect(source).commands == ["Opens https://example.com/{query}", "Opens ~/Projects", "make deploy"])
    for document in [#"{"commandPalette":{"clipboard":{"persist":true}},"widgets":[]}"#,
                     #"{"profiles":[{"name":"x","configuration":{"commandPalette":{"expandSnippets":true}}}],"widgets":[]}"#] {
        try Data(document.utf8).write(to: source.appending(path: "config.json"))
        #expect(throws: WidgetPackageError.self, "\(document)") { try store.inspect(source) }
    }
}

@Test func thePaletteIsOffUntilTurnedOnOrGivenAWayToOpenIt() throws {
    func enabled(_ palette: String) throws -> Bool {
        try JSONDecoder().decode(Configuration.self, from: Data(#"{"widgets":[],"commandPalette":\#(palette)}"#.utf8)).commandPalette.enabled
    }
    #expect(try JSONDecoder().decode(Configuration.self, from: Data(#"{"widgets":[]}"#.utf8)).commandPalette.enabled == false)
    #expect(try !enabled("{}"))
    #expect(try enabled(#"{"enabled":true}"#))
    #expect(try !enabled(#"{"hotkey":null,"doublePress":null}"#))
    // A file written before `enabled` existed keeps the palette it gave a shortcut or a double press.
    #expect(try enabled(#"{"hotkey":"cmd+shift+space"}"#))
    #expect(try enabled(#"{"doublePress":"right cmd"}"#))
    #expect(try !enabled(#"{"hotkey":"cmd+shift+space","enabled":false}"#))
}

@Test func thePaletteAndHUDRefuseWhatTheyCantUse() {
    let documents = [
        #"{"commandPalette":{"hotkey":"shift+a"}}"#, #"{"commandPalette":{"doublePress":"space"}}"#, #"{"commandPalette":{"limit":1}}"#, #"{"commandPalette":{"sources":["photos"]}}"#,
        #"{"commandPalette":{"color":"red"}}"#, #"{"commandPalette":{"enabled":"yes"}}"#, #"{"contextualHUD":{"settle":9}}"#, #"{"contextualHUD":{"presets":["games"]}}"#,
        #"{"contextualHUD":{"rules":[{"id":"a","items":["palette"]}]}}"#,
        #"{"contextualHUD":{"rules":[{"id":"a","apps":["x"],"items":[]}]}}"#,
        #"{"contextualHUD":{"rules":[{"id":"a","apps":["x"],"items":["sparkles"]}]}}"#,
        #"{"contextualHUD":{"rules":[{"id":"a","apps":["x"],"items":[{"title":"Both","command":"true","menu":"File"}]}]}}"#,
        #"{"contextualHUD":{"rules":[{"id":"a","apps":["x"],"items":[{"title":"Neither"}]}]}}"#,
        #"{"contextualHUD":{"rules":[{"id":"a","apps":["x"],"items":["palette"]},{"id":"a","apps":["y"],"items":["palette"]}]}}"#,
    ]
    for document in documents {
        #expect(throws: (any Error).self, "\(document)") { try JSONDecoder().decode(Configuration.self, from: Data(document.utf8)) }
    }
}

@MainActor @Test func aPaletteThatsOffIgnoresEveryWayToOpenIt() throws {
    let defaults = try #require(UserDefaults(suiteName: "stablebar-palette-off-\(UUID().uuidString)"))
    let palette = CommandPalette(defaults: defaults)
    palette.open()
    palette.toggle()
    palette.open(.clipboard)
    #expect(!palette.isEnabled && !palette.isOpen)
    let hud = ContextualHUD()
    hud.palette = palette
    #expect(!hud.shows(.builtIn(.palette)))
    palette.configure(CommandPaletteConfiguration(enabled: true))
    #expect(palette.isEnabled && hud.shows(.builtIn(.palette)))
    palette.configure(CommandPaletteConfiguration())
    #expect(!palette.isEnabled && !hud.shows(.builtIn(.palette)))
}

@MainActor @Test func turnedOnFromStableBarThePaletteListsTheMenusOfTheAppBehindIt() {
    #expect(CommandPalette.previousApp(front: 7, windowOwners: [1, 9], ours: 1) == 7)
    #expect(CommandPalette.previousApp(front: 1, windowOwners: [1, 1, 9, 7], ours: 1) == 9)
    #expect(CommandPalette.previousApp(front: 1, windowOwners: [1], ours: 1) == nil)
    #expect(CommandPalette.previousApp(front: nil, windowOwners: [9], ours: 1) == nil)
}

@MainActor @Test func theCommandLineCantOpenAPaletteThatsOff() throws {
    let fixture = try ThemeGalleryFixture(#"{"widgets":[]}"#)
    defer { fixture.close() }
    let store = try fixture.store()
    defer { store.stop() }
    #expect(throws: CommandFailure.self) { try store.handle(RuntimeRequest(action: .palette, mode: "open")) }
    #expect(!CommandPalette.shared.isOpen)
}

@Test func editsMergeIntoThePaletteAndHUD() throws {
    var root: [String: ConfigurationValue] = ["commandPalette": .object(["limit": .number(20)])]
    let palette = ConfigurationEdit(action: .commandPalette, properties: ["hotkey": .string("ctrl+opt+p")])
    let hud = ConfigurationEdit(action: .contextualHUD, properties: ["presets": .array([.string("call")])])
    var ids: [String] = []
    for edit in [palette, hud] { root = try edit.applying(to: root, widgetIDs: &ids) }
    #expect(root["commandPalette"] == .object(["limit": .number(20), "hotkey": .string("ctrl+opt+p")]))
    #expect(root["contextualHUD"] == .object(["presets": .array([.string("call")])]))
}

@Test func aWidgetsPackageCannotAddAHUDCommand() {
    let document: [String: ConfigurationValue] = ["contextualHUD": .object(["rules": .array([.object([
        "id": .string("x"), "apps": .array([.string("x")]), "items": .array([.object(["title": .string("Go"), "command": .string("rm -rf ~")])]),
    ])])])]
    #expect(throws: WidgetPackageError.self) { try validateWidgetsDocument(document) }
}

@Test func theAddMenuMakesAValidContextualHUD() throws {
    let choice = try #require(WidgetAddCatalog.builtIns.first { $0.id == "contextualHUD" })
    var properties = try #require(choice.properties)
    properties["id"] = .string("hud")
    properties["position"] = .string("right")
    let document = ConfigurationValue.object(["widgets": .array([.object(properties)])])
    let configuration = try JSONDecoder().decode(Configuration.self, from: JSONEncoder().encode(document))
    #expect(configuration.widgets[0].content == .contextualHUD)
}

/// The Store and theme cards draw a package's or theme's widgets with sample content, the HUD's too.
@MainActor @Test func aContextualHUDHasASampleForPreviews() throws {
    let configuration = try JSONDecoder().decode(Configuration.self, from: Data(#"{"widgets":[{"id":"hud","type":"contextualHUD","position":"right"}]}"#.utf8))
    let renderer = ImageRenderer(content: WidgetSampleContent(widget: configuration.widgets[0], inheritedStyle: WidgetStyle()))
    #expect(renderer.cgImage != nil)
}

@MainActor @Test func hudButtonsDoNothingWhileTheBarIsEdited() throws {
    let fixture = try ThemeGalleryFixture(#"{"widgets":[{"id":"hud","type":"contextualHUD","position":"right"}]}"#)
    defer { fixture.close() }
    let store = try fixture.store()
    defer { store.stop() }
    let hud = ContextualHUD()
    hud.store = store
    #expect(hud.runsButtons)
    store.barEditing.begin()
    #expect(!hud.runsButtons)
    store.barEditing.end()
    #expect(hud.runsButtons)
}

@Test func theCommandLineOpensThePaletteAndSetsTheHUD() throws {
    func request(_ arguments: [String]) throws -> RuntimeRequest? {
        guard case let .control(_, request) = try LaunchCommand(arguments: arguments) else { return nil }
        return request
    }
    #expect(try request(["--palette"]).map { $0.action == .palette && $0.mode == nil } == true)
    #expect(try request(["--palette", "--open"])?.mode == "open")
    #expect(try request(["--palette", "--close"])?.mode == "close")
    #expect(try request(["--palette", "--clipboard"])?.mode == "clipboard")
    #expect(try request(["--hud", "call"]).map { $0.action == .hud && $0.id == "call" && $0.mode == nil } == true)
    #expect(try request(["--hud", "--clear"]).map { $0.id == nil && $0.mode == "clear" } == true)
    #expect(try request(["--hud", "--dismiss"])?.mode == "dismiss")
    #expect(try request(["--hud"]).map { $0.id == nil && $0.mode == nil } == true)
    for arguments in [["--palette", "--toggle"], ["--palette", "a", "b"], ["--hud", "--open"], ["--hud", "a", "b"]] {
        #expect(throws: CommandFailure.self, "\(arguments)") { try LaunchCommand(arguments: arguments) }
    }
}

// MARK: Settings

@Test func settingsSearchFindsThePaletteAndTheHUDInTheirOwnGroups() {
    #expect(SettingsSearchResult.allCases.filter { $0.matches("hud") } == [.contextualHUD])
    #expect(SettingsSearchResult.allCases.filter { $0.matches("settle delay") } == [.contextualHUD])
    #expect(SettingsSearchResult.allCases.filter { $0.matches("palette shortcut") } == [.commandPalette])
}

/// Applies `edits` one after another, as a slider dragged in Settings makes them, and returns how many undo steps there
/// were during the burst and once it's saved, and the file saved.
@MainActor func undoSteps(afterBurstOf edits: [ConfigurationEdit]) async throws
    -> (during: Int, after: Int, saved: [String: ConfigurationValue]) {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appending(path: "config.json")
    try Data(#"{"widgets":[{"id":"a","type":"text","position":"left","text":"A"}]}"#.utf8).write(to: url)
    let store = BarStore(configurationURL: url, themesDirectory: nil, customizationSaveDelay: .zero)
    defer {
        store.stop()
        try? FileManager.default.removeItem(at: directory)
    }
    store.configurationStore.reloadConfiguration()
    let history = store.customizationHistory
    var during = 0
    for edit in edits {
        try history.change(edit)
        during = max(during, history.undoSteps.count)
    }
    await history.writeTask?.value
    let saved = try JSONDecoder().decode([String: ConfigurationValue].self, from: Data(contentsOf: url))
    return (during, history.undoSteps.count, saved)
}

@MainActor @Test func aBurstOfPaletteOrHUDEditsSavesOnceAsOneUndoStep() async throws {
    for (action, key, values) in [(ConfigurationEdit.Action.commandPalette, "limit", [10.0, 20, 30]),
                                  (.contextualHUD, "settle", [0.5, 1, 1.5])] {
        let steps = try await undoSteps(afterBurstOf: values.map {
            ConfigurationEdit(action: action, properties: [key: .number($0)])
        })
        #expect(steps.during == 0 && steps.after == 1, "\(action)")
        #expect(steps.saved[action.rawValue] == .object([key: .number(values[2])]), "\(action)")
    }
}
