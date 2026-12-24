import Foundation
@testable import StableBar
import Testing

private func command(_ id: String, _ title: String, kind: PaletteCommand.Kind = .menu, on: Bool? = nil,
                     enabled: Bool = true) -> PaletteCommand {
    PaletteCommand(id: id, title: title, kind: kind, isEnabled: enabled, isOn: on)
}

private let sampleCommands = [
    command("menu:export", "Export…"),
    command("app:safari", "Safari", kind: .app),
    command("window:1", "Inbox", kind: .window),
    command("toggle:darkMode", "Dark Mode", kind: .toggle, on: false),
    command("audio:mic", "Mute Microphone", kind: .audio, on: true),
    command("dock:music", "Reveal Music", kind: .dockedApp),
    command("popup:clock", "Open Clock", kind: .popup),
    command("stablebar:settings", "StableBar Settings", kind: .stableBar),
]

private func opened(_ commands: [PaletteCommand] = sampleCommands, recents: [String] = [],
                    scope: CommandPaletteStateMachine.Scope = .everything, limit: Int = 50,
                    clocks: Int = 0) -> CommandPaletteStateMachine {
    var palette = CommandPaletteStateMachine(recents: recents, limit: limit, clocks: clocks)
    _ = palette.handle(.open(scope))
    _ = palette.handle(.commandsLoaded(commands, finished: true))
    return palette
}

// MARK: Grouped sections & linear navigation

@Test func resultsGroupIntoSectionsOrderedByBestMatchAndStepLinearly() {
    var palette = opened()
    #expect(palette.sections.map(\.section) == [.commands, .apps])
    #expect(palette.results[palette.sections[0].range].map(\.command.id)
        == ["menu:export", "toggle:darkMode", "audio:mic", "stablebar:settings"])
    #expect(palette.results[palette.sections[1].range].map(\.command.id)
        == ["app:safari", "window:1", "dock:music", "popup:clock"])

    // Searching an app puts Apps & Windows first so index 0 is always the #1 match.
    _ = palette.handle(.queryChanged("saf"))
    #expect(palette.sections.map(\.section) == [.apps])
    #expect(palette.selected?.id == "app:safari")

    // With an answer pinned at 0, sections start at index 1 and ↓ steps straight into the first command.
    _ = palette.handle(.queryChanged("2 + 2"))
    #expect(palette.answer?.value == "4" && palette.selection == 0 && palette.listStartIndex == 1)
}

@Test func sectionAwareListLayoutAndScrubTrackSectionHeaders() {
    let palette = opened()
    let layout = PaletteCardLayout.listLayout(for: palette)
    #expect(layout.frames.count == palette.results.count)
    // First section starts after top padding (6) + section header (24) = 30.
    #expect(layout.frames[0].top == 30 && layout.frames[0].bottom == 74)
    // Second section starts after section 0's 4 rows + sectionGap (6) + section header (24).
    let expectedSecondSectionTop = layout.frames[3].bottom + PaletteCardLayout.sectionGap + PaletteCardLayout.sectionHeaderHeight
    #expect(layout.frames[4].top == expectedSecondSectionTop)

    var scrub = PaletteScrub()
    let visible: ClosedRange<CGFloat> = 0...500
    let enabled = palette.results.map(\.command.isEnabled)
    // Pointer on the section header between sections selects no row.
    let headerY = layout.frames[3].bottom + 12
    #expect(scrub.handle(.moved(CGPoint(x: 100, y: headerY), visible: visible, enabled: enabled, frames: layout.frames)) == [.press(false)])
    // Pointer on the first row of the second section selects index 4 and chooses it on release.
    let appRowY = layout.frames[4].top + 10
    #expect(scrub.handle(.moved(CGPoint(x: 100, y: appRowY), visible: visible, enabled: enabled, frames: layout.frames))
        == [.press(true), .select(4)])
    #expect(scrub.handle(.released(CGPoint(x: 100, y: appRowY), visible: visible, rowCount: enabled.count, frames: layout.frames))
        == [.press(false), .choose(4)])
}

@Test func cardHeightShrinksToContentAndClampsAtMaxHeight() {
    var palette = opened()
    let fullHeight = PaletteCardLayout.cardHeight(for: palette)
    #expect(fullHeight == PaletteCardLayout.maxHeight)

    _ = palette.handle(.queryChanged("15% of 240"))
    let mathHeight = PaletteCardLayout.cardHeight(for: palette)
    #expect(mathHeight < 200)

    _ = palette.handle(.queryChanged("#ff8800 in oklch"))
    let colorHeight = PaletteCardLayout.cardHeight(for: palette)
    #expect(colorHeight > mathHeight && colorHeight < 240)
}

// MARK: Hero answer chips & world clock

@Test func multiNotationAnswerCyclesChipsAndCopiesOrPastesChosenNotation() throws {
    let orange = try #require(PaletteAnswers.evaluate("#ff8000"))
    #expect(orange.choices.count == 4 && orange.choices[0] == "#FF8000" && orange.choices[1] == "rgb(255, 128, 0)")
    #expect(orange.choices.map { PaletteAnswer.label(of: $0, kind: .color) } == ["HEX", "RGB", "HSL", "OKLCH"])

    var palette = opened()
    _ = palette.handle(.queryChanged("#ff8000"))
    #expect(palette.canCycleChips && palette.chip == 0)
    _ = palette.handle(.cycleChip(1))
    #expect(palette.chip == 1)
    #expect(palette.handle(.submit) == [.hide, .copy(orange.choosing(1))])

    _ = palette.handle(.open(.everything))
    _ = palette.handle(.commandsLoaded(sampleCommands, finished: true))
    _ = palette.handle(.queryChanged("255 in hex"))
    _ = palette.handle(.cycleChip(-1))
    #expect(palette.chip == 3)
    #expect(palette.handle(.submitPasting) == [.hide])
    _ = palette.handle(.hidden)
    let effects = palette.handle(.launchDelayEnded)
    guard case let .paste(pasted) = effects.first else {
        Issue.record("expected paste effect")
        return
    }
    #expect(pasted.value == "255" && palette.lastAnswer == 255)
}

@Test func worldClockLeavesOutMatchingZoneAndCopiesClickedPlace() {
    let utc = TimeZone(identifier: "UTC")!
    let places = PaletteWorldClock.places(here: utc, at: Date(timeIntervalSince1970: 1_700_000_000))
    #expect(places.first?.name == "Here" && !places.contains { $0.name == "UTC" })

    var palette = opened(clocks: places.count)
    #expect(palette.showsClocks)
    #expect(palette.handle(.copyClock(1)) == [.hide, .copyClock(1)])
    #expect(palette.mode == .closed)

    var typing = opened(clocks: places.count)
    _ = typing.handle(.queryChanged("saf"))
    #expect(!typing.showsClocks && typing.handle(.copyClock(0)).isEmpty)
}

// MARK: Live in-place switches

@Test func switchesFlipInPlaceSerializeOverlapsAndRollBackOnFailure() {
    var palette = opened()
    #expect(palette.handle(.choose("toggle:darkMode")) == [.used("toggle:darkMode"), .flip("toggle:darkMode", on: true, generation: 1)])
    #expect(palette.mode == .open)
    #expect(palette.commands.first { $0.id == "toggle:darkMode" }?.isOn == true)
    #expect(palette.recents.first == "toggle:darkMode")

    // Overlapping flip while first is in flight pushes back instead of racing.
    #expect(palette.handle(.flip("toggle:darkMode")) == [.edge])

    // Late sources preserve the optimistic switch state.
    _ = palette.handle(.commandsLoaded(sampleCommands, finished: true))
    #expect(palette.commands.first { $0.id == "toggle:darkMode" }?.isOn == true)

    // Failure for the active generation reverts the switch and records the inline error.
    _ = palette.handle(.flipFailed("toggle:darkMode", "Timed out", generation: 1))
    #expect(palette.commands.first { $0.id == "toggle:darkMode" }?.isOn == false)
    #expect(palette.errors["toggle:darkMode"] == "Timed out")

    // Succeeding frees the switch for the next flip; stale failures are ignored.
    #expect(palette.handle(.flip("audio:mic")) == [.used("audio:mic"), .flip("audio:mic", on: false, generation: 2)])
    #expect(palette.handle(.flipSucceeded("audio:mic", generation: 2)).isEmpty)
    #expect(palette.handle(.flip("audio:mic")) == [.used("audio:mic"), .flip("audio:mic", on: true, generation: 3)])
    _ = palette.handle(.flipFailed("audio:mic", "Stale", generation: 2))
    #expect(palette.commands.first { $0.id == "audio:mic" }?.isOn == true && palette.errors["audio:mic"] == nil)
}

// MARK: Privacy, deduplication, permissions & VoiceOver

@Test @MainActor func togglesSkipMicrophoneWhenAudioAlreadyPublishesIt() {
    let sample = QuickToggles(sample: [.microphone: true, .darkMode: false],
                              displays: DisplayControls(sample: [], mirrored: false, expanded: nil),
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
    #expect(await PaletteSources.appMuteResult(permission: .denied, awaitPermission: { true })?.value != nil)
    #expect(await PaletteSources.appMuteResult(permission: .asking, awaitPermission: { true })?.value == nil)
    #expect(await PaletteSources.appMuteResult(permission: .asking, awaitPermission: { false })?.value != nil)
}

@Test @MainActor func keepAwakeFlipReportsRejectedAssertionAndPreservesWaitingForPower() async {
    let now = Date(timeIntervalSince1970: 1_000_000)
    var rejected = KeepAwakeState()
    let rejectedTask = PaletteSources.flipKeepAwake(true, turnOn: {
        _ = rejected.handle(.turnOn(.turnedOff, now: now))
        _ = rejected.handle(.holdFailed)
    }, turnOff: { _ = rejected.handle(.turnOff) }, mode: { rejected.mode })
    #expect(await rejectedTask?.value != nil)

    var waiting = KeepAwakeState(options: .init(displaySleeps: false, onPowerOnly: true))
    _ = waiting.handle(.powerChanged(onPower: false))
    let waitingTask = PaletteSources.flipKeepAwake(true, turnOn: {
        _ = waiting.handle(.turnOn(.turnedOff, now: now))
    }, turnOff: { _ = waiting.handle(.turnOff) }, mode: { waiting.mode })
    #expect(waitingTask == nil && waiting.mode != .off && waiting.holding == nil)
    #expect(PaletteSources.flipKeepAwake(false, turnOn: {}, turnOff: { _ = waiting.handle(.turnOff) }, mode: { waiting.mode }) == nil)
    #expect(waiting.mode == .off)
}

@Test func voiceOverHearsSelectionSwitchesChipsAndErrors() {
    var palette = opened()
    let before = palette
    _ = palette.handle(.move(1))
    let moved = PaletteAnnouncement.change(from: before, to: palette)
    #expect(moved?.contains("Dark Mode") == true && moved?.contains("switch") == true && moved?.contains("off") == true)

    let beforeFlip = palette
    _ = palette.handle(.submit)
    #expect(PaletteAnnouncement.change(from: beforeFlip, to: palette)?.contains("on") == true)

    let beforeFail = palette
    _ = palette.handle(.flipFailed("toggle:darkMode", "Permission denied", generation: 1))
    #expect(PaletteAnnouncement.change(from: beforeFail, to: palette) == "Dark Mode, Permission denied")

    _ = palette.handle(.queryChanged("#ff8000"))
    let beforeChip = palette
    _ = palette.handle(.cycleChip(1))
    let chipMessage = PaletteAnnouncement.change(from: beforeChip, to: palette)
    #expect(chipMessage?.contains("rgb(255, 128, 0)") == true && chipMessage?.contains("2 of 4") == true)

    // ⌘K's actions are heard as they open and as their selection moves.
    var actions = opened()
    let beforeActions = actions
    _ = actions.handle(.toggleActions)
    #expect(PaletteAnnouncement.change(from: beforeActions, to: actions) == "Actions, Add to Favorites, 1 of 3")
    let beforeMove = actions
    _ = actions.handle(.moveAction(1))
    #expect(PaletteAnnouncement.change(from: beforeMove, to: actions) == "Actions, Set Alias…, 2 of 3")
}

@Test func voiceOverReportsPositionWithinContainingSection() {
    var palette = opened()
    #expect(palette.sections.count == 2)
    let secondGroup = palette.sections[1]
    // First row under the second section announces 1 of N within its section, not across all sections.
    let before = palette
    _ = palette.handle(.select(secondGroup.range.lowerBound))
    let announced = PaletteAnnouncement.change(from: before, to: palette)
    #expect(announced?.contains("Apps & Windows") == true)
    #expect(announced?.contains("1 of \(secondGroup.count)") == true)
    #expect(announced?.contains("\(secondGroup.range.lowerBound + 1) of \(palette.results.count)") == false)

    // Ungrouped clipboard scope still reports position across the whole list.
    let clipboard = opened([
        command("clip:1", "First clip", kind: .clipboard),
        command("clip:2", "Second clip", kind: .clipboard),
    ], scope: .clipboard)
    #expect(PaletteAnnouncement.focus(clipboard)?.contains("1 of 2") == true)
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
    #expect(FuzzyMatcher.mayMatch(FuzzyMatcher.Query("fexp"), in: ["File", "Export…"]))
    for (text, word) in [("Hello World", "world"), ("git PUSH origin", "push o"), ("abc", "abcd"), ("aaab", "aab"), ("", "a"),
                         ("WORLD", "World")] {
        let ns = (text as NSString).range(of: word, options: [.caseInsensitive, .diacriticInsensitive]).location != NSNotFound
        #expect(PaletteRanking.asciiContains(text, word) == ns, "\(word) in \(text)")
    }
    #expect(PaletteRanking.asciiContains("café", "cafe") == nil)
    #expect(PaletteRanking.asciiContains("before\0after", "after") == nil)
}

// MARK: Favorites, aliases, actions and the commands that take the search

@Test func favoritesComeFirstAndAnAliasFindsItsCommandOrTypesForIt() {
    var search = command("script:Search GitHub", "Search GitHub", kind: .script)
    search.argument = "Query"
    var palette = opened(sampleCommands + [search])
    _ = palette.handle(.configure(limit: 50, enabled: true, favorites: ["popup:clock"],
                                  aliases: ["gh": "script:Search GitHub", "sf": "app:safari"]))
    #expect(palette.sections.first?.section == .favorites && palette.results.first?.command.id == "popup:clock")

    // Typed alone, an alias finds its command first; with a space after it, it types what the command asks for.
    _ = palette.handle(.queryChanged("sf"))
    #expect(palette.selected?.id == "app:safari")
    _ = palette.handle(.queryChanged("gh "))
    #expect(palette.asking == .input(search) && palette.query.isEmpty)
    #expect(palette.handle(.submit) == [.edge])
    _ = palette.handle(.queryChanged("stablebar"))
    var typed = search
    typed.input = "stablebar"
    #expect(palette.handle(.submit) == [.hide] && palette.mode == .closing(typed))
    #expect(palette.handle(.hidden) == [.used("script:Search GitHub"), .run(typed)])

    // The alias's command comes first within the limit, even when it doesn't match what's typed.
    palette = opened(limit: 2)
    _ = palette.handle(.configure(limit: 2, enabled: true, aliases: ["o": "app:safari"]))
    _ = palette.handle(.queryChanged("o"))
    #expect(palette.results.count == 2 && palette.selected?.id == "app:safari")
}

@Test func commandsThatTakeTheSearchFollowAnySearch() throws {
    var web = command("script:Search Google", "Search Google", kind: .script)
    web.argument = "Query"
    web.isFallback = true
    var palette = opened(sampleCommands + [web])
    #expect(!palette.sections.contains { $0.section == .fallbacks })
    _ = palette.handle(.queryChanged("zzz"))
    #expect(palette.sections.map(\.section) == [.fallbacks])
    let row = try #require(palette.selected)
    #expect(row.id == "fallback:script:Search Google" && row.input == "zzz")
    #expect(palette.handle(.submit) == [.hide])
    // It isn't counted as a run, so a command run only that way isn't suggested before typing.
    #expect(palette.handle(.hidden) == [.run(row)])
}

@Test func beforeTypingFavoritesThenTheCommandsRunLatelyAreListed() {
    var quit = command("stablebar:quit", "Quit StableBar", kind: .stableBar)
    quit.listedBeforeTyping = .never
    let commands = sampleCommands + [quit]
    // With no favorite and nothing run yet, everything is listed.
    #expect(opened(commands).sections.map(\.section) == [.commands, .apps])

    var palette = opened(commands, recents: ["stablebar:quit", "app:safari", "popup:clock", "menu:export", "toggle:darkMode"])
    // A favorite listed twice in the file is listed once.
    _ = palette.handle(.configure(limit: 50, enabled: true, favorites: ["popup:clock", "popup:clock"], suggestions: 2))
    #expect(palette.sections.map(\.section) == [.favorites, .suggestions])
    #expect(palette.results.map(\.command.id) == ["popup:clock", "app:safari", "menu:export"])
    _ = palette.handle(.select(1))
    _ = palette.handle(.toggleActions)
    #expect(palette.actions.last?.id == "palette:forget")
    #expect(palette.handle(.chooseAction("palette:forget")) == [.forget("app:safari")])
    #expect(palette.results.map(\.command.id) == ["popup:clock", "menu:export", "toggle:darkMode"])
    // A favorite isn't among the suggestions, so ⌘K doesn't offer to take it out of them.
    _ = palette.handle(.select(0))
    #expect(!palette.actions.contains { $0.id == "palette:forget" })
    // Nor is a window, whose id lasts only while it's open, so switching to one isn't counted.
    _ = palette.handle(.queryChanged("inbox"))
    #expect(palette.handle(.submit) == [.hide])
}

@Test func escapeGoesBackFromTheClipboardHistoryOpenedFromTheSearch() {
    var history = command("stablebar:clipboard", "Clipboard History", kind: .stableBar)
    history.opens = .clipboard
    var palette = opened([history])
    _ = palette.handle(.queryChanged("clip"))
    #expect(palette.handle(.submit) == [.used("stablebar:clipboard"), .loadCommands])
    #expect(palette.mode == .open && palette.scope == .clipboard)
    #expect(palette.handle(.back) == [.loadCommands])
    #expect(palette.scope == .everything && palette.query.isEmpty)
    #expect(palette.handle(.back) == [.hide])
    // Opened on its own, the history closes.
    palette = opened(scope: .clipboard)
    #expect(palette.handle(.back) == [.hide])
}

@Test func commandKListsActionsAndTheOnesThatNeedSomethingAskForIt() {
    var safari = command("app:safari", "Safari", kind: .app)
    safari.actions = [PaletteCommand.Action(id: "reveal", title: "Show in Finder", symbol: "folder"),
                      PaletteCommand.Action(id: "hide", title: "Hide", symbol: "eye.slash", keepsOpen: true)]
    var palette = opened([safari])
    _ = palette.handle(.toggleActions)
    #expect(palette.actionSelection == 0)
    #expect(palette.actions.map(\.id) == ["reveal", "hide", "palette:favorite", "palette:alias", "palette:hotkey"])
    _ = palette.handle(.moveAction(-1))
    #expect(palette.actionSelection == 4)
    // An action that keeps the palette open runs at once; the others run as it closes.
    #expect(palette.handle(.chooseAction("hide")) == [.perform(safari, "hide")])
    #expect(palette.mode == .open && palette.actionSelection == nil)
    #expect(palette.handle(.chooseAction("palette:favorite")) == [.favorite(safari, true)])
    #expect(palette.handle(.chooseAction("palette:alias")) == [] && palette.asking == .alias(safari))
    _ = palette.handle(.queryChanged("two words"))
    #expect(palette.handle(.submit) == [.edge])
    _ = palette.handle(.queryChanged("SF"))
    #expect(palette.handle(.submit) == [.hide, .alias(safari, "sf")])
    // A command without actions of its own still has the palette's.
    palette = opened([command("menu:export", "Export…")])
    #expect(palette.handle(.toggleActions) == [] && palette.actions.count == 3)
    // A window keeps its id only while it's open, so it can't be a favorite or have an alias or a hotkey.
    palette = opened([command("window:1", "Inbox", kind: .window)])
    #expect(palette.handle(.toggleActions) == [.edge] && palette.actions.isEmpty)
    // Nor can the clipboard history's rows, such as the one asking for access, which a hotkey wouldn't find.
    palette = opened([command("clipboard:access", "Allow StableBar to Read What You Copy", kind: .stableBar)], scope: .clipboard)
    #expect(palette.handle(.toggleActions) == [.edge] && palette.actions.isEmpty)
}

@Test func equalsListsTheAnswersCopiedLately() throws {
    var palette = opened()
    _ = palette.handle(.queryChanged("2 + 2"))
    _ = palette.handle(.submit)
    _ = palette.handle(.open(.everything))
    _ = palette.handle(.commandsLoaded(sampleCommands, finished: true))
    _ = palette.handle(.queryChanged("="))
    let row = try #require(palette.selected)
    #expect(palette.results.count == 1 && row.title == "4")
    #expect(palette.handle(.submit) == [.hide, .copy(try #require(row.answer))])
}

@Test func filesFoundForTheSearchListAfterTheCommands() {
    var palette = opened()
    _ = palette.handle(.configure(limit: 50, enabled: true, searchesFiles: true))
    #expect(palette.handle(.queryChanged("e")) == [])
    #expect(palette.handle(.queryChanged("ex")) == [.searchFiles("ex")])
    let file = command("file:/Users/me/export.pdf", "export.pdf", kind: .file)
    // What Spotlight found for an older search is dropped.
    _ = palette.handle(.filesFound("e", [file]))
    #expect(!palette.sections.contains { $0.section == .files })
    _ = palette.handle(.filesFound("ex", [file]))
    #expect(palette.sections.map(\.section) == [.commands, .files])
    #expect(palette.selected?.id == "menu:export")
}

@Test func aQuestionForAnAgentWaitsForItsAnswerInThePalette() {
    var ask = command("agent:ask:claude", "Ask Claude Code", kind: .agent)
    ask.argument = "Question"
    var palette = opened([ask])
    #expect(palette.handle(.submit) == [] && palette.asking == .input(ask))
    _ = palette.handle(.queryChanged("why"))
    var asked = ask
    asked.input = "why"
    #expect(palette.handle(.submit) == [.used("agent:ask:claude"), .ask(asked)])
    #expect(palette.reply == CommandPaletteStateMachine.Reply(agent: "Ask Claude Code", question: "why"))
    // Return waits for the answer, then copies it.
    #expect(palette.handle(.submit) == [])
    _ = palette.handle(.replied("Because."))
    #expect(palette.handle(.submit) == [.hide, .put("Because.", pasting: false)])

    // One that isn't signed in takes Return to where the person signs in, and any other failure stays.
    for isSignedOut in [true, false] {
        palette = opened([ask])
        _ = palette.handle(.submit)
        _ = palette.handle(.queryChanged("why"))
        _ = palette.handle(.submit)
        _ = palette.handle(.replyFailed("No answer.", isSignedOut: isSignedOut))
        #expect(palette.handle(.submit) == (isSignedOut ? [.hide, .openAssistants] : []))
    }

    // Asked from a search, the answer takes the list's place, so no hidden row takes ⌘K or the arrows.
    var fallback = ask
    fallback.isFallback = true
    palette = opened([command("app:safari", "Safari", kind: .app), fallback])
    _ = palette.handle(.queryChanged("safari"))
    _ = palette.handle(.select(palette.results.count - 1))
    _ = palette.handle(.submit)
    #expect(palette.reply != nil && palette.results.isEmpty && palette.selected == nil)
    #expect(palette.handle(.toggleActions) == [.edge])
    _ = palette.handle(.page(.min))
    #expect(palette.selected == nil)
}

@Test func aColonFindsEmojiAndPastesOneLikeACopy() throws {
    var palette = opened()
    _ = palette.handle(.queryChanged(":thumbs"))
    let thumbs = try #require(palette.selected)
    #expect(thumbs.emoji == "👍" && palette.sections.isEmpty)
    #expect(palette.handle(.submit) == [.hide])
    #expect(palette.handle(.hidden) == [.startLaunchDelay])
    #expect(palette.handle(.launchDelayEnded) == [.run(thumbs)])
}

@Test func tabListsOneKindOfCopyAtATime() {
    var text = command("clipboard:1", "hello", kind: .clipboard)
    text.clipboardKind = .text
    var link = command("clipboard:2", "https://example.com", kind: .clipboard)
    link.clipboardKind = .link
    var palette = opened([text, link], scope: .clipboard)
    _ = palette.handle(.filterClipboard(1))
    #expect(palette.clipboardKind == .text && palette.results.map(\.command.id) == ["clipboard:1"])
    _ = palette.handle(.filterClipboard(1))
    #expect(palette.clipboardKind == .link && palette.results.map(\.command.id) == ["clipboard:2"])
    _ = palette.handle(.filterClipboard(-2))
    #expect(palette.clipboardKind == nil && palette.results.count == 2)
}

@Test func aCurrencyConversionFetchesTheRatesOnlyWhenItHasNone() {
    var palette = opened()
    #expect(palette.handle(.queryChanged("10 usd in eur")) == [.loadRates])
    #expect(palette.answer == nil)
    _ = palette.handle(.ratesLoaded(PaletteRates(base: "USD", rates: ["USD": 1, "EUR": 0.5], fetched: .now)))
    #expect(palette.answer?.kind == .currency && palette.selection == 0)
    #expect(palette.handle(.queryChanged("20 usd in eur")) == [])

    // Rates that arrive after the person moved the selection leave it on the row they chose.
    var google = command("script:Search Google", "Search Google", kind: .script)
    google.argument = "Query"
    google.isFallback = true
    var docs = command("script:Search Docs", "Search Docs", kind: .script)
    docs.argument = "Query"
    docs.isFallback = true
    var moved = opened(sampleCommands + [google, docs])
    _ = moved.handle(.queryChanged("10 usd in eur"))
    _ = moved.handle(.move(1))
    _ = moved.handle(.move(-1))
    _ = moved.handle(.ratesLoaded(PaletteRates(base: "USD", rates: ["USD": 1, "EUR": 0.5], fetched: .now)))
    #expect(moved.answer != nil && moved.selected?.id == "fallback:script:Search Google")

    // Offline, a failed fetch isn't tried again for every key typed.
    var offline = opened()
    #expect(offline.handle(.queryChanged("10 usd in eur")) == [.loadRates])
    _ = offline.handle(.ratesFailed)
    #expect(offline.handle(.queryChanged("10 usd in gbp")) == [])
}

@Test func commandsRunOftenAndLatelyRankFirstAndOldCountsFade() {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    var usage = PaletteUsage()
    for _ in 0..<5 { usage.record("old", at: now.addingTimeInterval(-10 * 86_400)) }
    usage.record("new", at: now.addingTimeInterval(-60))
    #expect(usage.ranked(at: now) == ["new", "old"])
    #expect(usage.ranked(at: now.addingTimeInterval(30 * 86_400)) == ["old", "new"])
    // Past a thousand runs in all, every count fades, and a command left with less than one run is forgotten.
    for _ in 0..<995 { usage.record("old", at: now) }
    #expect(usage.runs["new"] == nil && usage.runs["old"]?.count == 900)
}
