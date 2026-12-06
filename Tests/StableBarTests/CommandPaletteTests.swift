import Foundation
@testable import StableBar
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

// MARK: Palette state machine

@Test func openingShowsThePanelAndLoadsCommandsOnce() {
    var palette = CommandPaletteStateMachine()
    #expect(palette.handle(.open) == [.show, .loadCommands])
    #expect(palette.mode == .open && palette.isLoading)
    #expect(palette.handle(.open).isEmpty)
    #expect(palette.handle(.toggle) == [.hide])
    #expect(palette.mode == .closed)
    #expect(palette.handle(.close).isEmpty)
    #expect(palette.handle(.toggle) == [.show, .loadCommands])
}

@Test func commandsArrivingWhileClosedAreIgnored() {
    var palette = CommandPaletteStateMachine()
    #expect(palette.handle(.commandsLoaded(sample, finished: true)).isEmpty)
    #expect(palette.commands.isEmpty)
}

@Test func typingRanksTheCommandsAndSelectsTheFirst() {
    var palette = CommandPaletteStateMachine()
    _ = palette.handle(.open)
    _ = palette.handle(.commandsLoaded(sample, finished: false))
    #expect(palette.results.count == sample.count)
    _ = palette.handle(.move(2))
    _ = palette.handle(.queryChanged("exp"))
    #expect(palette.results.map(\.command.id) == ["export", "explode"])
    #expect(palette.selection == 0)
}

@Test func theSelectionWrapsAndFollowsItsCommandWhenMoreArrive() {
    var palette = CommandPaletteStateMachine()
    _ = palette.handle(.open)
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

@Test func returnRunsTheSelectedCommandAfterClosingAndRemembersIt() throws {
    var palette = CommandPaletteStateMachine()
    _ = palette.handle(.open)
    _ = palette.handle(.commandsLoaded(sample, finished: true))
    _ = palette.handle(.queryChanged("quit"))
    let quit = try #require(palette.selected)
    #expect(palette.handle(.submit) == [.hide, .run(quit)])
    #expect(palette.mode == .closed && palette.query.isEmpty && palette.results.isEmpty)
    #expect(palette.recents == ["quit"])
    #expect(palette.handle(.submit).isEmpty)
}

@Test func aDisabledCommandDoesntRun() {
    var palette = CommandPaletteStateMachine(recents: ["export"])
    _ = palette.handle(.open)
    _ = palette.handle(.commandsLoaded(sample, finished: true))
    #expect(palette.handle(.choose("print")).isEmpty)
    #expect(palette.mode == .open)
    #expect(palette.handle(.choose("missing")).isEmpty)
    #expect(palette.handle(.choose("dark")) == [.hide, .run(sample[2])])
    #expect(palette.recents == ["dark", "export"])
}

@Test func recentCommandsAreKeptToTheirLimit() {
    var palette = CommandPaletteStateMachine(recents: (0..<30).map(String.init))
    #expect(palette.recents.count == CommandPaletteStateMachine.recentLimit)
    _ = palette.handle(.open)
    _ = palette.handle(.commandsLoaded([command("5", "Five")], finished: true))
    _ = palette.handle(.submit)
    #expect(palette.recents.first == "5" && palette.recents.count == CommandPaletteStateMachine.recentLimit)
    #expect(palette.recents.filter { $0 == "5" }.count == 1)
}

@Test func aSmallerLimitShortensTheOpenList() {
    var palette = CommandPaletteStateMachine()
    _ = palette.handle(.open)
    _ = palette.handle(.commandsLoaded(sample, finished: true))
    _ = palette.handle(.move(4))
    _ = palette.handle(.configure(limit: 2))
    #expect(palette.results.count == 2 && palette.selection == 1)
    #expect(palette.handle(.queryChanged("exp")).isEmpty)
    #expect(palette.handle(.queryChanged("exp")).isEmpty)
}

// MARK: Hotkeys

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

// MARK: Contextual HUD

private let zoom = ContextualHUDApp(bundleID: "us.zoom.xos")
private let safari = ContextualHUDApp(bundleID: "com.apple.Safari")
private let finder = ContextualHUDApp(bundleID: "com.apple.finder")
private let rules = ContextualHUDConfiguration().allRules
private let call = ContextualHUDStrip(ContextualHUDConfiguration.Preset.call.rule)
private let browser = ContextualHUDStrip(ContextualHUDConfiguration.Preset.browser.rule)

private func configured(settle: Double = 0.3) -> ContextualHUDStateMachine {
    var hud = ContextualHUDStateMachine()
    _ = hud.handle(.configure(rules: rules, settle: settle))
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
    #expect(hud.handle(.configure(rules: rules, settle: 0)).isEmpty)
    #expect(hud.handle(.frontAppChanged(safari)) == [.show(browser)])
    #expect(hud.handle(.dismiss) == [.hide])
    #expect(hud.handle(.override(call)) == [.show(call)])
}

@Test func newRulesApplyToTheAppInFrontAtOnce() {
    var hud = configured()
    _ = hud.handle(.frontAppChanged(finder))
    let finderRule = ContextualHUDRule(id: "finder", apps: ["com.apple.finder"], items: [.builtIn(.palette)])
    #expect(hud.handle(.configure(rules: [finderRule], settle: 0.3)) == [.show(ContextualHUDStrip(finderRule))])
    #expect(hud.handle(.configure(rules: [], settle: 0.3)) == [.hide])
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
    {"commandPalette":{"hotkey":"cmd+shift+space","sources":["menus","apps"],"limit":20},
     "contextualHUD":{"presets":["call"],"settle":0,"rules":[{"id":"figma","title":"Figma","apps":["com.figma.Desktop"],
       "items":["appMute",{"title":"Export","symbol":"square.and.arrow.up","menu":"File › Export…"},{"title":"Sync","command":"echo sync"}]}]},
     "widgets":[{"id":"hud","type":"contextualHUD","position":"right"}]}
    """#.utf8))
    #expect(configuration.commandPalette.hotkey?.display == "⇧⌘Space")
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

@Test func thePaletteAndHUDRefuseWhatTheyCantUse() {
    let documents = [
        #"{"commandPalette":{"hotkey":"shift+a"}}"#, #"{"commandPalette":{"limit":1}}"#, #"{"commandPalette":{"sources":["files"]}}"#,
        #"{"commandPalette":{"color":"red"}}"#, #"{"contextualHUD":{"settle":9}}"#, #"{"contextualHUD":{"presets":["games"]}}"#,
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

@Test func theCommandLineOpensThePaletteAndSetsTheHUD() throws {
    func request(_ arguments: [String]) throws -> RuntimeRequest? {
        guard case let .control(_, request) = try LaunchCommand(arguments: arguments) else { return nil }
        return request
    }
    #expect(try request(["--palette"]).map { $0.action == .palette && $0.mode == nil } == true)
    #expect(try request(["--palette", "--open"])?.mode == "open")
    #expect(try request(["--palette", "--close"])?.mode == "close")
    #expect(try request(["--hud", "call"]).map { $0.action == .hud && $0.id == "call" && $0.mode == nil } == true)
    #expect(try request(["--hud", "--clear"]).map { $0.id == nil && $0.mode == "clear" } == true)
    #expect(try request(["--hud", "--dismiss"])?.mode == "dismiss")
    #expect(try request(["--hud"]).map { $0.id == nil && $0.mode == nil } == true)
    for arguments in [["--palette", "--toggle"], ["--palette", "a", "b"], ["--hud", "--open"], ["--hud", "a", "b"]] {
        #expect(throws: CommandFailure.self, "\(arguments)") { try LaunchCommand(arguments: arguments) }
    }
}
