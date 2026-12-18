import Foundation
import Testing
@testable import StableBar

private let clockRule = WidgetGroupMember(type: "clock", role: nil, id: nil)

@MainActor @Test func provenanceTellsYourGroupsFromTheThemesAndHowEachWidgetIsInOne() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"glass"},"groups":{"mine":{}},"widgets":[
      {"id":"time","type":"clock","position":"right"},
      {"id":"date","type":"clock","position":"right"},
      {"id":"note","type":"text","text":"Note","position":"right","group":"mine"},
      {"id":"cpu","type":"text","text":"CPU","position":"right"},
      {"id":"free","type":"text","text":"Free","position":"left"}
    ],
    "profiles":[{"name":"Glass edits","when":{"theme":"glass"},
                 "configuration":{"widgetOverrides":{"time":{"autoGroup":false},"cpu":{"group":"time"}}}}]}
    """#)
    defer { bar.close() }
    let provenance = GroupProvenance(store: bar.store)
    #expect(provenance.groups["mine"] == .user)
    #expect(provenance.groups["time"] == .theme(themeID: "glass", themeName: "Glass", customized: true))
    #expect(provenance.groups["spaces"] == .theme(themeID: "glass", themeName: "Glass", customized: false))
    #expect(provenance.memberships == [
        "time": .brokenOut(fromGroup: "time", rule: clockRule),
        "date": .themeRule(group: "time", rule: clockRule),
        "note": .userGroup("mine"),
        "cpu": .themePinned(group: "time"),
        "free": .standalone
    ])
    #expect(provenance.memberships.mapValues(\.group) == ["time": nil, "date": "time", "note": "mine", "cpu": "time", "free": nil])
    #expect(provenance.summary == GroupProvenance.Summary(definesMembers: true, paused: false, customizations: 2,
                                                          brokenOut: ["time": ["time"]]))
}

@MainActor @Test func provenanceShowsATakeOthersGroupAndAPausedTheme() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"dot"},"widgets":[
      {"id":"time","type":"clock","position":"right"},
      {"id":"note","type":"text","text":"Note","position":"right"}
    ]}
    """#)
    defer { bar.close() }
    var provenance = GroupProvenance(store: bar.store)
    #expect(provenance.groups["others"] == .themeCatchAll(themeID: "dot", themeName: "Dot", customized: false))
    #expect(provenance.groups["clock"] == .theme(themeID: "dot", themeName: "Dot", customized: false))
    #expect(provenance.groups["others"]?.isTheme == true)
    #expect(provenance.memberships == ["time": .themeRule(group: "clock", rule: clockRule), "note": .themeCatchAll(group: "others")])
    #expect(provenance.summary == GroupProvenance.Summary(definesMembers: true))

    try bar.apply(try bar.grouping.settingThemeMembers(false))
    provenance = GroupProvenance(store: bar.store)
    #expect(provenance.memberships == ["time": .standalone, "note": .standalone])
    #expect(provenance.summary == GroupProvenance.Summary(definesMembers: true, paused: true, customizations: 1))
    #expect(provenance.groups["others"] == .themeCatchAll(themeID: "dot", themeName: "Dot", customized: false))
}

@MainActor @Test func aThemesGroupWithYourOwnMembersHoldsYourWidgets() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"glass"},"groups":{"time":{"members":[{"type":"text"}]}},"widgets":[
      {"id":"time","type":"clock","position":"right"},
      {"id":"note","type":"text","text":"Note","position":"right"}
    ]}
    """#)
    defer { bar.close() }
    let provenance = GroupProvenance(store: bar.store)
    // The theme defines the group, but its members are the main file's under every theme.
    #expect(provenance.groups["time"] == .theme(themeID: "glass", themeName: "Glass", customized: false))
    #expect(provenance.memberships == ["time": .standalone, "note": .userGroup("time")])
}

@MainActor @Test func aPausedThemesGroupKeepsTheMembersItsProfilesGiveIt() throws {
    let bar = try GroupingFixture(#"{"widgets":[]}"#)
    defer { bar.close() }
    _ = try bar.fixture.theme(#"""
    {"groups":{"pill":{"members":[{"type":"clock"}]}},
     "profiles":[{"name":"wide","configuration":{"groups":{"pill":{"members":[{"others":true}]}}}}]}
    """#)
    try bar.fixture.write(#"""
    {"theme":{"id":"test-theme","version":"1"},"themeMembers":false,"groups":{"pill":{"members":[{"id":"note"}]}},"widgets":[
      {"id":"time","type":"clock","position":"right"},
      {"id":"note","type":"text","text":"Note","position":"right"}
    ]}
    """#, to: bar.fixture.url)
    bar.store.configurationStore.reloadConfiguration()
    #expect(bar.store.configurationError == nil)
    let provenance = GroupProvenance(store: bar.store)
    #expect(provenance.groups["pill"] == .themeCatchAll(themeID: "test-theme", themeName: "Test theme", customized: false))
    #expect(provenance.summary.definesMembers)
}

@MainActor @Test func aThemesMembersGivenThroughATokenCountAsItsRules() throws {
    let bar = try GroupingFixture(#"{"widgets":[]}"#)
    defer { bar.close() }
    _ = try bar.fixture.theme(#"{"tokens":{"rules":[{"others":true}]},"groups":{"more":{"members":"@token.rules"}}}"#)
    try bar.fixture.write(#"""
    {"theme":{"id":"test-theme","version":"1"},"widgets":[{"id":"note","type":"text","text":"Note","position":"right"}]}
    """#, to: bar.fixture.url)
    bar.store.configurationStore.reloadConfiguration()
    #expect(bar.store.configurationError == nil)
    let provenance = GroupProvenance(store: bar.store)
    #expect(provenance.groups["more"] == .themeCatchAll(themeID: "test-theme", themeName: "Test theme", customized: false))
    #expect(provenance.memberships["note"] == .themeCatchAll(group: "more"))
    #expect(provenance.summary.definesMembers)
}

@MainActor @Test func provenanceNamesTheThemeOfAScreenWithItsOwnLook() throws {
    let bar = try GroupingFixture(#"""
    {"screens":{"laptop":{"theme":{"id":"glass"}}},"widgets":[{"id":"time","type":"clock","position":"right"}]}
    """#)
    defer { bar.close() }
    let provenance = GroupProvenance(store: bar.store)
    #expect(provenance.groups["time"] == .screenTheme(screen: .laptop, themeID: "glass", themeName: "Glass"))
    #expect(provenance.memberships == ["time": .standalone])
    #expect(provenance.summary == GroupProvenance.Summary())
}

@MainActor @Test func provenanceNamesTheProfileOfAnotherFileThatDefinesAGroup() throws {
    let bar = try GroupingFixture(#"""
    {"includes":["included.json"],"widgets":[{"id":"a","type":"text","text":"A","position":"right"}]}
    """#, includes: #"""
    {"profiles":[{"name":"desk","configuration":{"groups":{"desk":{}},"widgetOverrides":{"a":{"group":"desk"}}}}]}
    """#)
    defer { bar.close() }
    let provenance = GroupProvenance(store: bar.store)
    guard case let .profile(name, file)? = provenance.groups["desk"] else {
        Issue.record("Expected a profile's group, got \(String(describing: provenance.groups["desk"]))")
        return
    }
    #expect(name == "desk")
    #expect(URL(filePath: file).lastPathComponent == "included.json")
    #expect(provenance.memberships == ["a": .userGroup("desk")])
}

@MainActor @Test func groupingChangesExplainTheCountAndKeepStyleEditsInTheirGroup() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"glass"},"widgets":[
      {"id":"date","type":"clock","position":"right"},
      {"id":"clock","type":"clock","position":"right"},
      {"id":"note","type":"text","text":"Note","position":"right"}
    ],"profiles":[{"name":"Glass edits","when":{"theme":"glass"},"configuration":{
      "groups":{"time":{"style":{"cornerRadius":7}},"spaces":{"members":[]}},
      "widgetOverrides":{"note":{"group":"time","style":{"fontSize":12}},"date":{"autoGroup":false}}
    }}]}
    """#)
    defer { bar.close() }
    let provenance = GroupProvenance(store: bar.store)
    #expect(provenance.groupingChanges.map(\.path) == [
        ["groups", "spaces", "members"], ["widgetOverrides", "date", "autoGroup"], ["widgetOverrides", "note", "group"]
    ])
    #expect(provenance.summary.customizations == provenance.groupingChanges.count)
    #expect(provenance.changesByGroup["time"]?.map(\.path) == [
        ["groups", "time", "style", "cornerRadius"], ["widgetOverrides", "date", "autoGroup"], ["widgetOverrides", "note", "group"]
    ])
    #expect(provenance.changesByGroup["spaces"]?.map(\.path) == [["groups", "spaces", "members"]])
    try bar.apply(try bar.grouping.resettingThemeGrouping())
    let reset = GroupProvenance(store: bar.store)
    #expect(reset.groupingChanges.isEmpty)
    #expect(reset.changesByGroup["time"]?.map(\.path) == [["groups", "time", "style", "cornerRadius"]])
    #expect(reset.regrouped.isEmpty)
}

@MainActor @Test func themeGroupCountUsesVisiblePositionsAndExcludesPersonalGroups() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"dot"},"groups":{"mine":{}},"widgets":[
      {"id":"one","type":"text","text":"A","position":"left"},
      {"id":"two","type":"text","text":"B","position":"left"},
      {"id":"three","type":"text","text":"C","position":"right"},
      {"id":"four","type":"text","text":"D","group":"mine","position":"right"}
    ]}
    """#)
    defer { bar.close() }
    let provenance = GroupProvenance(store: bar.store)
    #expect(provenance.themeGroupCount(in: bar.widgets) == 2)
    #expect(provenance.themeGroupCount(in: bar.widgets.filter { $0.id != "three" }) == 1)
    #expect(provenance.themeGroupCount(in: []) == 0)
}
