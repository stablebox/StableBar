import Foundation
import Testing
@testable import StableBar

private func configuration(_ json: String) throws -> Configuration {
    try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))
}

private func groups(_ members: String) throws -> [String: WidgetGroupConfiguration] {
    try configuration(#"{"groups":{"pill":{"members":\#(members)}},"widgets":[]}"#).groups
}

@Test func groupMembersDecodeTypeRoleAndID() throws {
    let members = try groups(#"[{"type":"aerospace"},{"type":"clock","role":"time"},{"id":"now-playing"}]"#)["pill"]?.members
    #expect(members == [WidgetGroupMember(type: "workspaces", role: nil, id: nil),
                        WidgetGroupMember(type: "clock", role: .time, id: nil),
                        WidgetGroupMember(type: nil, role: nil, id: "now-playing")])
    #expect(try groups("null")["pill"]?.members == [])
    #expect(try configuration(#"{"groups":{"pill":{}},"widgets":[]}"#).groups["pill"]?.members == [])
}

@Test(arguments: [#"[{}]"#, #"[{"type":"clock","widget":"date"}]"#, #"[{"type":"sundial"}]"#, #"[{"role":"hero"}]"#])
func groupMembersRejectAnEmptyOrUnknownSelector(members: String) {
    #expect(throws: (any Error).self) { try groups(members) }
}

@Test func aSelectorMatchesOnlyWidgetsWithEveryKeyItNames() throws {
    let widgets = try configuration(#"""
    {"widgets":[
      {"id":"time","type":"clock","role":"time","position":"right"},
      {"id":"date","type":"clock","position":"right"},
      {"id":"spaces","type":"aerospace","position":"left"}
    ]}
    """#).widgets
    func matched(_ member: WidgetGroupMember) -> [String] { widgets.filter(member.matches).map(\.id) }
    #expect(matched(WidgetGroupMember(type: "clock", role: nil, id: nil)) == ["time", "date"])
    #expect(matched(WidgetGroupMember(type: "clock", role: .time, id: nil)) == ["time"])
    #expect(matched(WidgetGroupMember(type: nil, role: .time, id: "date")) == [])
    #expect(matched(WidgetGroupMember(type: "workspaces", role: nil, id: nil)) == ["spaces"])
    #expect(matched(WidgetGroupMember(type: "clock", role: nil, id: "date")) == ["date"])
}

private func groupsByWidget(_ json: String) throws -> [String: String] {
    Dictionary(uniqueKeysWithValues: try configuration(json).widgets.map { ($0.id, $0.group ?? "-") })
}

@Test func aWidgetJoinsTheGroupItsTypeMatchesWhereTheFirstMemberAppears() throws {
    let config = try configuration(#"""
    {"groups":{"status":{"members":[{"type":"battery"},{"type":"network"}]}},"widgets":[
      {"id":"battery","type":"battery","position":"right"},
      {"id":"clock","type":"clock","position":"right"},
      {"id":"network","type":"network","position":"right"}
    ]}
    """#)
    let units = BarUnit.make(widgets: config.widgets, groups: config.groups)
    #expect(units.map(\.id) == ["group:status", "widget:clock"])
    #expect(units[0].widgets.map(\.id) == ["battery", "network"])
}

@Test func aWidgetsOwnGroupWins() throws {
    #expect(try groupsByWidget(#"""
    {"groups":{"status":{"members":[{"type":"battery"}]},"mine":{}},"widgets":[
      {"id":"battery","type":"battery","position":"right","group":"mine"},
      {"id":"spare","type":"battery","position":"right"}
    ]}
    """#) == ["battery": "mine", "spare": "status"])
}

@Test func aMatchInAnotherPositionStaysOut() throws {
    #expect(try groupsByWidget(#"""
    {"groups":{"status":{"members":[{"type":"battery"}]}},"widgets":[
      {"id":"main","type":"battery","position":"right"},
      {"id":"other","type":"battery","position":"left"}
    ]}
    """#) == ["main": "status", "other": "-"])
}

@Test func anExplicitMemberLaterInTheListDecidesThePosition() throws {
    #expect(try groupsByWidget(#"""
    {"groups":{"status":{"members":[{"type":"battery"}]}},"widgets":[
      {"id":"left","type":"battery","position":"left"},
      {"id":"pinned","type":"network","position":"right","group":"status"},
      {"id":"right","type":"battery","position":"right"}
    ]}
    """#) == ["left": "-", "pinned": "status", "right": "status"])
}

@Test func aDisabledMatchDoesNotClaimTheGroupsPosition() throws {
    #expect(try groupsByWidget(#"""
    {"groups":{"status":{"members":[{"type":"battery"}]}},"widgets":[
      {"id":"off","type":"battery","position":"left","enabled":false},
      {"id":"on","type":"battery","position":"right"}
    ]}
    """#) == ["off": "-", "on": "status"])
}

@Test func anIDBeatsMoreKeysWhichBeatFewerAndATieGoesToTheLowerGroupID() throws {
    #expect(try groupsByWidget(#"""
    {"groups":{"b":{"members":[{"type":"clock"}]},"a":{"members":[{"type":"clock"}]},
               "c":{"members":[{"type":"clock","role":"time"}]},"d":{"members":[{"id":"date"}]}},
     "widgets":[
      {"id":"date","type":"clock","role":"time","position":"right"},
      {"id":"time","type":"clock","role":"time","position":"right"},
      {"id":"other","type":"clock","position":"right"}
    ]}
    """#) == ["date": "d", "time": "c", "other": "a"])
}

@Test func othersTakesOnlyWidgetsWithoutAGroupThatNoOtherSelectorNames() throws {
    #expect(try groupsByWidget(#"""
    {"groups":{"more":{"members":[{"others":true}]},"rest":{"members":[{"others":true}]},
               "status":{"members":[{"type":"battery"}]},"mine":{}},
     "widgets":[
      {"id":"note","type":"text","text":"Note","position":"left"},
      {"id":"battery","type":"battery","position":"right"},
      {"id":"spare","type":"battery","position":"left"},
      {"id":"pinned","type":"text","text":"Pinned","position":"left","group":"mine"},
      {"id":"gap","type":"spacer","position":"left"},
      {"id":"far","type":"text","text":"Far","position":"right"}
    ]}
    """#) == ["note": "more", "battery": "status", "spare": "-", "pinned": "mine", "gap": "-", "far": "more"])
}

@Test func othersMakesOnePillInEachPositionAroundItsSpacers() throws {
    let config = try configuration(#"""
    {"groups":{"more":{"members":[{"others":true}]}},"widgets":[
      {"id":"note","type":"text","text":"Note","position":"left"},
      {"id":"gap","type":"spacer","position":"left"},
      {"id":"task","type":"text","text":"Task","position":"left"},
      {"id":"song","type":"text","text":"Song","position":"center"},
      {"id":"far","type":"text","text":"Far","position":"right"}
    ]}
    """#)
    let units = BarUnit.make(widgets: config.widgets, groups: config.groups)
    #expect(units.map(\.id) == ["group-left:more", "widget:gap", "group-center:more", "group-right:more"])
    #expect(units.map { $0.widgets.map(\.id) } == [["note", "task"], ["gap"], ["song"], ["far"]])
    let moved = try WidgetPlacement.arrangement(moving: "note", by: 1, widgets: config.widgets)
    #expect(moved.filter { $0.position == .left }.map(\.id) == ["gap", "note", "task"])
}

@Test func movingUpStepsOverTheSpacerInsideAPillThatTakesOthers() throws {
    let config = try configuration(#"""
    {"groups":{"more":{"members":[{"others":true}]},"time":{"members":[{"type":"clock"}]}},"widgets":[
      {"id":"note","type":"text","text":"Note","position":"left"},
      {"id":"gap","type":"spacer","position":"left"},
      {"id":"task","type":"text","text":"Task","position":"left"},
      {"id":"clock","type":"clock","position":"left"}
    ]}
    """#)
    let moved = try WidgetPlacement.arrangement(moving: "clock", by: -1, widgets: config.widgets)
    #expect(moved.map(\.id) == ["note", "clock", "gap", "task"])
}

@Test func aScreensOwnLayoutDecidesWhichWidgetsJoin() throws {
    let config = try configuration(#"""
    {"groups":{"pill":{"members":[{"type":"clock"}]}},
     "screens":{"laptop":{"layout":{"left":["time"],"right":["date"]}}},
     "widgets":[{"id":"time","type":"clock","position":"right"},{"id":"date","type":"clock","position":"right"}]}
    """#)
    #expect(config.onScreen(.monitor).widgets.map(\.group) == ["pill", "pill"])
    let laptop = config.onScreen(.laptop)
    #expect(laptop.widgets.map(\.group) == ["pill", nil])
    #expect(BarUnit.make(widgets: laptop.widgets, groups: laptop.groups).map(\.position) == [.left, .right])
}

@Test func aGroupWhoseSelectorsMatchNothingDrawsNothing() throws {
    let config = try configuration(#"""
    {"groups":{"media":{"members":[{"id":"now-playing"}]}},"widgets":[{"id":"clock","type":"clock","position":"right"}]}
    """#)
    #expect(BarUnit.make(widgets: config.widgets, groups: config.groups).map(\.id) == ["widget:clock"])
}

@Test func anIDSelectorPutsAPackageWidgetInTheGroup() throws {
    let fixture = try ThemeGalleryFixture(#"""
    {"packages":[{"id":"now-playing","version":"1"}],
     "groups":{"media":{"members":[{"id":"now-playing"}]}},
     "widgets":[{"id":"clock","type":"clock","position":"right"}]}
    """#)
    defer { fixture.close() }
    let source = fixture.directory.appending(path: "source")
    try fixture.write(#"{"id":"now-playing","name":"Now Playing","version":"1","kind":"widgets","entry":"config.json"}"#,
                      to: source.appending(path: "package.json"))
    try fixture.write(#"{"widgets":[{"id":"now-playing","type":"text","text":"Song","position":"right"}]}"#,
                      to: source.appending(path: "config.json"))
    _ = try fixture.packages.install(source)
    var loader = ConfigurationLoader()
    let config = try loader.load(fixture.url)
    #expect(config.widgets.map(\.id).sorted() == ["clock", "now-playing"])
    #expect(config.widgets.first { $0.id == "now-playing" }?.group == "media")
}

private let pillTheme = #"{"groups":{"pill":{"style":{"cornerRadius":12},"members":[{"type":"clock"}]}}}"#
private let clocks = #"""
"widgets":[{"id":"time","type":"clock","role":"time","position":"right"},
           {"id":"note","type":"text","text":"Note","position":"right"},
           {"id":"date","type":"clock","position":"right"}]
"""#

private func loaded(_ fixture: ThemeGalleryFixture) throws -> Configuration {
    var loader = ConfigurationLoader()
    loader.themesDirectory = fixture.themes
    return try loader.load(fixture.url)
}

private func inPill(_ configuration: Configuration?) -> [String] {
    configuration?.widgets.filter { $0.group == "pill" }.map(\.id) ?? []
}

@MainActor @Test func aThemesMembersJoinWhileItIsSelectedAndLeaveWithIt() throws {
    let fixture = try ThemeGalleryFixture()
    defer { fixture.close() }
    _ = try fixture.theme(pillTheme)
    let other = try fixture.theme(#"{"bar":{"margin":2}}"#, id: "other-theme")
    try fixture.write(#"{"theme":{"id":"test-theme","version":"1"},\#(clocks)}"#, to: fixture.url)
    let store = BarStore(configurationURL: fixture.url, themesDirectory: fixture.themes, customizationSaveDelay: .zero)
    defer { store.stop() }
    store.configurationStore.reloadConfiguration()
    #expect(store.configurationError == nil)
    #expect(inPill(store.configuration) == ["time", "date"])

    try store.configurationStore.tryTheme(other)
    #expect(store.configurationError == nil)
    #expect(inPill(store.configuration) == [])
    store.configurationStore.endThemeTrial()
    #expect(inPill(store.configuration) == ["time", "date"])

    try fixture.write(#"{"theme":{"id":"test-theme","version":"1","enabled":false},\#(clocks)}"#, to: fixture.url)
    #expect(inPill(try loaded(fixture)) == [])
}

@Test(arguments: [(#"[{"type":"clock","role":"time"}]"#, ["time"]), ("[]", []), ("null", [])])
func aThemeProfileNarrowsOrClearsTheThemesMembers(members: String, joined: [String]) throws {
    let fixture = try ThemeGalleryFixture()
    defer { fixture.close() }
    _ = try fixture.theme(pillTheme)
    try fixture.write(#"""
    {"theme":{"id":"test-theme","version":"1"},\#(clocks),
     "profiles":[{"name":"narrow","when":{"theme":"test-theme"},"configuration":{"groups":{"pill":{"members":\#(members)}}}}]}
    """#, to: fixture.url)
    #expect(inPill(try loaded(fixture)) == joined)
}

@Test func aScreensOwnThemeFillsItsGroupsOnlyOnThatScreen() throws {
    let fixture = try ThemeGalleryFixture()
    defer { fixture.close() }
    _ = try fixture.theme(pillTheme)
    try fixture.write(#"{"screens":{"laptop":{"theme":{"id":"test-theme","version":"1"}}},\#(clocks)}"#, to: fixture.url)
    let configuration = try loaded(fixture)
    #expect(inPill(configuration) == [])
    #expect(inPill(configuration.screenLooks["laptop"]) == ["time", "date"])
}

@Test func movingAWidgetAThemePlacedMovesItsGroupAndSavesNoGroup() throws {
    let fixture = try ThemeGalleryFixture()
    defer { fixture.close() }
    _ = try fixture.theme(pillTheme)
    try fixture.write(#"{"theme":{"id":"test-theme","version":"1"},\#(clocks)}"#, to: fixture.url)
    let edits = try WidgetPlacement.move("time", to: .left, widgets: try loaded(fixture).widgets)
    #expect(edits.filter { $0.action == .set }.compactMap(\.id) == ["time", "date"])
    #expect(edits.allSatisfy { $0.properties?["group"] == nil })
}

@Test func movingAnOthersPillLeavesThoseOfOtherPositions() throws {
    let widgets = try configuration(#"""
    {"groups":{"more":{"members":[{"others":true}]},"clock":{"members":[{"type":"clock"}]}},"widgets":[
      {"id":"song","type":"text","text":"Song","position":"center"},
      {"id":"note","type":"text","text":"Note","position":"right"},
      {"id":"far","type":"text","text":"Far","position":"right"},
      {"id":"time","type":"clock","position":"right"}
    ]}
    """#).widgets
    #expect(try WidgetPlacement.move("note", to: .left, widgets: widgets).filter { $0.action == .set }.compactMap(\.id) == ["note", "far"])
    #expect(try WidgetPlacement.move("note", by: 1, widgets: widgets).map(\.action) == [.reorder])
}

@Test func aMembersListInTheMainFileIsOneValueThatAppliesToEveryTheme() throws {
    let main = try JSONDecoder().decode([String: ConfigurationValue].self, from: Data(#"""
    {"groups":{"pill":{"members":[{"type":"clock","role":"time"}]}}}
    """#.utf8))
    let theme = try JSONDecoder().decode([String: ConfigurationValue].self, from: Data(pillTheme.utf8))
    #expect(ThemeEdits(main: main, themeID: "test-theme", theme: theme).everyTheme.map(\.title) == ["Pill group: members"])
}

// MARK: - autoGroup and themeMembers

@Test func aWidgetWithAutoGroupOffJoinsNoGroupByItsMembersButKeepsItsOwn() throws {
    let config = try configuration(#"""
    {"groups":{"time":{"members":[{"type":"clock"}]},"named":{"members":[{"id":"x"}]},"more":{"members":[{"others":true}]},"mine":{}},
     "widgets":[
      {"id":"clock","type":"clock","position":"right","autoGroup":false},
      {"id":"date","type":"clock","position":"right"},
      {"id":"x","type":"text","text":"X","position":"right","autoGroup":false},
      {"id":"note","type":"text","text":"Note","position":"right","autoGroup":false},
      {"id":"task","type":"text","text":"Task","position":"right"},
      {"id":"pinned","type":"text","text":"Pinned","position":"right","group":"mine","autoGroup":false}
    ]}
    """#)
    #expect(config.widgets.map { $0.group ?? "-" } == ["-", "time", "-", "-", "more", "mine"])
    #expect(config.widgets.map(\.autoGroup) == [false, true, false, false, true, false])
    #expect(config.widgets.map(\.joinedRule) == [nil, WidgetGroupMember(type: "clock", role: nil, id: nil), nil, nil,
                                                 WidgetGroupMember(type: nil, role: nil, id: nil, others: true), nil])
    #expect(throws: (any Error).self) {
        try configuration(#"{"widgets":[{"id":"a","type":"clock","position":"right","autoGroup":"no"}]}"#)
    }
}

@Test func joiningRecordsTheRuleThatTookAWidgetInAndCanIgnoreAutoGroup() throws {
    let config = try configuration(#"""
    {"groups":{"time":{"members":[{"type":"clock"},{"type":"clock","role":"time"}]}},"widgets":[
      {"id":"now","type":"clock","role":"time","position":"right","autoGroup":false},
      {"id":"date","type":"clock","position":"right"}
    ]}
    """#)
    #expect(config.widgets.map(\.joinedGroup) == [nil, "time"])
    let everyone = WidgetGroupConfiguration.joining(config.widgets, groups: config.groups, joins: { _ in true })
    #expect(everyone.map(\.joinedGroup) == ["time", "time"])
    #expect(everyone.map(\.joinedRule) == [WidgetGroupMember(type: "clock", role: .time, id: nil), WidgetGroupMember(type: "clock", role: nil, id: nil)])
}

private let pausableTheme = #"""
{"groups":{"pill":{"members":[{"type":"clock"}]},"texts":{"members":[{"type":"text"}]}},
 "profiles":[{"name":"always","configuration":{"groups":{"power":{"members":[{"type":"battery"}]}}}}]}
"""#

private func pausable(_ pause: String, edits: String = "") -> String {
    #"""
    {"theme":{"id":"test-theme","version":"1"},\#(pause)"groups":{"mine":{"members":[{"id":"note"}]}},
     "widgets":[{"id":"time","type":"clock","role":"time","position":"right"},
                {"id":"date","type":"clock","position":"right"},
                {"id":"note","type":"text","text":"Note","position":"right"},
                {"id":"task","type":"text","text":"Task","position":"right"},
                {"id":"battery","type":"battery","position":"right"}],
     "profiles":[{"name":"Test theme edits","when":{"theme":"test-theme"},"configuration":{\#(edits)
       "groups":{"pill":{"members":[{"type":"clock","role":"time"}]}}}}]}
    """#
}

private func joined(_ configuration: Configuration?) -> [String: String] {
    Dictionary(uniqueKeysWithValues: (configuration?.widgets ?? []).map { ($0.id, $0.group ?? "-") })
}

@Test(arguments: [("", ""), (#""themeMembers":false,"#, ""), ("", #""themeMembers":false,"#)])
func pausingThemeMembersDropsTheThemesAndKeepsYoursAndItsEdits(main: String, edits: String) throws {
    let fixture = try ThemeGalleryFixture()
    defer { fixture.close() }
    _ = try fixture.theme(pausableTheme)
    try fixture.write(pausable(main, edits: edits), to: fixture.url)
    let configuration = try loaded(fixture)
    if main.isEmpty, edits.isEmpty {
        #expect(configuration.themeMembers)
        #expect(joined(configuration) == ["time": "pill", "date": "-", "note": "mine", "task": "texts", "battery": "power"])
    } else {
        #expect(!configuration.themeMembers)
        // The theme's edits are yours, so their members stay; the theme's file and its profile's go.
        #expect(joined(configuration) == ["time": "pill", "date": "-", "note": "mine", "task": "-", "battery": "-"])
        #expect(configuration.groups["texts"]?.members == [])
        #expect(configuration.groups["power"]?.members == [])
    }
}

@MainActor @Test func pausingThemeMembersRecordsWhatItTookAndTheOriginsOfWhatStays() throws {
    let fixture = try ThemeGalleryFixture()
    defer { fixture.close() }
    _ = try fixture.theme(pausableTheme)
    try fixture.write(pausable(#""themeMembers":false,"#), to: fixture.url)
    var loader = ConfigurationLoader()
    loader.themesDirectory = fixture.themes
    _ = try loader.load(fixture.url)
    #expect(Set(loader.pausedThemeMembers.keys) == ["texts", "power"])
    #expect(loader.pausedThemeMembers["texts"] == .array([.object(["type": .string("text")])]))
    #expect(loader.origins["groups.texts.members"] == nil)
    #expect(loader.origins["groups.pill.members"]?.profile == "Test theme edits")
    #expect(loader.groupsKeepingPositions.isEmpty)
}

@MainActor @Test(arguments: [false, true])
func aTriedThemesMembersPauseToo(paused: Bool) throws {
    let fixture = try ThemeGalleryFixture()
    defer { fixture.close() }
    let pill = try fixture.theme(pillTheme)
    try fixture.write(#"{\#(paused ? #""themeMembers":false,"# : "")\#(clocks)}"#, to: fixture.url)
    let store = BarStore(configurationURL: fixture.url, themesDirectory: fixture.themes, customizationSaveDelay: .zero)
    defer { store.stop() }
    store.configurationStore.reloadConfiguration()
    #expect(store.configurationError == nil)
    try store.configurationStore.tryTheme(pill)
    #expect(inPill(store.configuration) == (paused ? [] : ["time", "date"]))
    store.configurationStore.endThemeTrial()
}

@Test func aScreensOwnThemePausesWithTheRest() throws {
    let fixture = try ThemeGalleryFixture()
    defer { fixture.close() }
    _ = try fixture.theme(pillTheme)
    try fixture.write(#"{"themeMembers":false,"screens":{"laptop":{"theme":{"id":"test-theme","version":"1"}}},\#(clocks)}"#,
                      to: fixture.url)
    let configuration = try loaded(fixture)
    #expect(inPill(configuration.screenLooks["laptop"]) == [])
    #expect(configuration.screenLooks["laptop"]?.groups["pill"] != nil)
}

private let dotWithOthersInTwoPositions = #"""
{"theme":{"id":"dot"},THEME_MEMBERS"widgets":[
  {"id":"note","type":"text","text":"Note","position":"left","group":"others"},
  {"id":"task","type":"text","text":"Task","position":"right","group":"others"},
  {"id":"song","type":"text","text":"Song","position":"right"}
]}
"""#

@Test func aPausedOthersGroupKeepsAPillInEachPositionForTheWidgetsYouPutInIt() throws {
    let fixture = try ThemeGalleryFixture(dotWithOthersInTwoPositions.replacingOccurrences(of: "THEME_MEMBERS", with: #""themeMembers":false,"#))
    defer { fixture.close() }
    var loader = ConfigurationLoader()
    loader.themesDirectory = fixture.themes
    let config = try loader.load(fixture.url)
    #expect(loader.groupsKeepingPositions == ["others"])
    let others = try #require(config.groups["others"])
    #expect(!others.takesOthers && others.keepsPositions && others.hasPillPerPosition)
    #expect(config.widgets.map { $0.group ?? "-" } == ["others", "others", "-"])
    let units = BarUnit.make(widgets: config.widgets, groups: config.groups)
    #expect(units.map(\.id) == ["group-left:others", "group-right:others", "widget:song"])
    #expect(WidgetGroupConfiguration.bakingBlocker(config.widgets, groups: config.groups)
            == "The group “Others” holds widgets in more than one position, which works only while the theme’s grouping is paused. "
               + "Move them into one position, then try again.")
    #expect(WidgetGroupConfiguration.bakingBlocker(config.widgets.filter { $0.id != "note" }, groups: config.groups) == nil)

    try fixture.write(dotWithOthersInTwoPositions.replacingOccurrences(of: "THEME_MEMBERS", with: ""), to: fixture.url)
    let running = try loader.load(fixture.url)
    #expect(loader.groupsKeepingPositions.isEmpty)
    #expect(running.groups["others"]?.keepsPositions == false)
    #expect(running.widgets.map { $0.group ?? "-" } == ["others", "others", "others"])
}

@Test func aPausedCatchAllGivenThroughATokenKeepsAPillInEachPosition() throws {
    let fixture = try ThemeGalleryFixture()
    defer { fixture.close() }
    _ = try fixture.theme(#"{"tokens":{"rules":[{"others":true}]},"groups":{"more":{"members":"@token.rules"}}}"#)
    try fixture.write(#"""
    {"theme":{"id":"test-theme","version":"1"},"themeMembers":false,"widgets":[
      {"id":"note","type":"text","text":"Note","position":"left","group":"more"},
      {"id":"task","type":"text","text":"Task","position":"right","group":"more"}
    ]}
    """#, to: fixture.url)
    var loader = ConfigurationLoader()
    loader.themesDirectory = fixture.themes
    let config = try loader.load(fixture.url)
    #expect(loader.groupsKeepingPositions == ["more"])
    #expect(loader.pausedThemeMembers["more"] == .array([.object(["others": .bool(true)])]))
    #expect(config.widgets.map { $0.group ?? "-" } == ["more", "more"])
}

@Test func aGroupOfYoursInTwoPositionsStillFailsToLoad() throws {
    #expect(throws: (any Error).self) {
        try configuration(#"""
        {"groups":{"mine":{}},"widgets":[
          {"id":"a","type":"text","text":"A","position":"left","group":"mine"},
          {"id":"b","type":"text","text":"B","position":"right","group":"mine"}
        ]}
        """#)
    }
}

@Test func theThemeMembersEditSetsAndClearsTheTopLevelValue() throws {
    var ids: [String] = []
    let paused = try ConfigurationEdit(action: .themeMembers, properties: ["themeMembers": .bool(false)]).applying(to: [:], widgetIDs: &ids)
    #expect(paused == ["themeMembers": .bool(false)])
    let cleared = try ConfigurationEdit(action: .themeMembers, properties: ["themeMembers": .null]).applying(to: paused, widgetIDs: &ids)
    #expect(cleared == [:])
    #expect(throws: CommandFailure.self) {
        try ConfigurationEdit(action: .themeMembers, properties: ["themeMembers": .string("off")]).applying(to: [:], widgetIDs: &ids)
    }
}

@Test func aRuleNamesItsWidgetTypeAsTheCatalogDoes() {
    #expect(WidgetGroupMember(type: "wifi", role: nil, id: nil).title() == "Type: Wi-Fi")
    #expect(WidgetGroupMember(type: "audio", role: nil, id: nil).title() == "Type: Sound")
    #expect(WidgetGroupMember(type: "aerospace", role: nil, id: nil).title() == "Type: Workspaces")
    #expect(WidgetGroupMember(type: "clock", role: nil, id: nil).title() == "Type: Clock & date")
    #expect(memberText(.object(["type": .string("wifi")])) == "Wi-Fi widgets")
}

@Test func aPresetMatchesItsLookHoweverItsColorsAreWritten() throws {
    let solid = try #require(GroupStylePreset.all.first { $0.id == "solid" })
    var own = solid.properties
    own["background"] = .object(["light": .string("#FFFFFFFF"), "dark": .string("#1c1c1eff")])
    own["foreground"] = nil
    own["flare"] = nil
    #expect(solid.matches(own))
    own["background"] = .string("#ffffff")
    #expect(!solid.matches(own))

    let flare = try #require(GroupStylePreset.all.first { $0.id == "flare" })
    #expect(flare.matches(["background": .string("#000000ff"), "foreground": .string("#ffffffff"), "cornerRadius": .number(10),
                           "flare": .number(8), "paddingHorizontal": .number(8)]))
}

@Test func theAccentPresetUsesTheThemesAccentOrAPlainColor() throws {
    let accent = try #require(GroupStylePreset.all.first { $0.id == "accent" })
    let tokens: [String: ConfigurationValue] = ["accent": .string("#ff375f"), "accentText": .string("#000000")]
    #expect(accent.properties(tokens: tokens)["background"] == .string("@token.accent"))
    #expect(accent.properties(tokens: tokens)["foreground"] == .string("@token.accentText"))
    let plain = accent.properties(tokens: ["accent": .string("#ff375f")])
    #expect(plain["background"] == .string("@token.accent"))
    #expect(plain["foreground"] == .string("#ffffff"))
    #expect(accent.matches(accent.properties(tokens: tokens), tokens: tokens))
    // A theme color written out matches the preset under that theme.
    var resolved = accent.properties(tokens: tokens)
    resolved["background"] = .string("#ff375f")
    #expect(accent.matches(resolved, tokens: tokens))
    #expect(accent.style(over: WidgetStyle(), tokens: tokens).background == .color(HexColor(0xff375fff)))
}
