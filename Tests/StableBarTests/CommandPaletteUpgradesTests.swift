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
    #expect(palette.handle(.choose("toggle:darkMode")) == [.flip("toggle:darkMode", on: true, generation: 1)])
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
    #expect(palette.handle(.flip("audio:mic")) == [.flip("audio:mic", on: false, generation: 2)])
    #expect(palette.handle(.flipSucceeded("audio:mic", generation: 2)).isEmpty)
    #expect(palette.handle(.flip("audio:mic")) == [.flip("audio:mic", on: true, generation: 3)])
    _ = palette.handle(.flipFailed("audio:mic", "Stale", generation: 2))
    #expect(palette.commands.first { $0.id == "audio:mic" }?.isOn == true && palette.errors["audio:mic"] == nil)
}

// MARK: Privacy, deduplication, permissions & VoiceOver

@Test func hidingClipboardStripsCopiesThumbnailsAndCopyCountsWhileKeepingOtherCommands() {
    var imageCopy = command("clipboard:2", "Image, 100 × 100", kind: .clipboard)
    imageCopy.clipboardImage = 2
    let list = [
        command("menu:export", "Export…", kind: .menu),
        command("app:safari", "Safari", kind: .app),
        PaletteCommand(id: "stablebar:clipboard", title: "Clipboard History", kind: .stableBar, subtitle: "2 copies"),
        command("stablebar:clearClipboard", "Clear Clipboard History", kind: .stableBar),
        command("clipboard:1", "secret token", kind: .clipboard),
        imageCopy,
    ]
    let palette = opened(list)
    let hidden = palette.hidingClipboard()
    #expect(!hidden.results.contains { $0.command.kind == .clipboard || $0.command.id == "stablebar:clearClipboard" })
    #expect(hidden.results.first { $0.command.id == "stablebar:clipboard" }?.command.subtitle == nil)
    #expect(hidden.results.contains { $0.command.id == "app:safari" })
    #expect(hidden.results.contains { $0.command.id == "menu:export" })
    #expect(hidden.selected?.id == "menu:export")
}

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
