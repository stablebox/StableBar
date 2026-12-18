import Foundation
import Testing
@testable import StableBar

@MainActor struct GroupingFixture {
    let fixture: ThemeGalleryFixture
    let store: BarStore

    init(_ json: String, includes: String? = nil) throws {
        fixture = try ThemeGalleryFixture(json)
        if let includes { try fixture.write(includes, to: fixture.directory.appending(path: "included.json")) }
        store = BarStore(configurationURL: fixture.url, themesDirectory: fixture.themes, customizationSaveDelay: .zero)
        store.configurationStore.reloadConfiguration()
    }

    var grouping: WidgetGrouping { WidgetGrouping(store: store) }
    var widgets: [WidgetConfiguration] { store.configuration?.widgets ?? [] }

    func groups() -> [String: String] {
        Dictionary(uniqueKeysWithValues: widgets.map { ($0.id, $0.group ?? "-") })
    }

    func apply(_ edits: [ConfigurationEdit]) throws {
        try store.customizationHistory.change(edits)
        #expect(store.configurationError == nil)
    }

    func close() {
        store.stop()
        fixture.close()
    }
}

private let row = #"""
{"widgets":[
  {"id":"a","type":"text","text":"A","position":"right"},
  {"id":"b","type":"text","text":"B","position":"right"},
  {"id":"c","type":"text","text":"C","position":"right"},
  {"id":"gap","type":"spacer","position":"right"},
  {"id":"d","type":"text","text":"D","position":"right"},
  {"id":"e","type":"text","text":"E","position":"left"}
]}
"""#

@MainActor @Test func aWidgetOffersToGroupWithTheWidgetsBesideItButNotASpacer() throws {
    let bar = try GroupingFixture(row)
    defer { bar.close() }
    let grouping = bar.grouping
    let groups = bar.store.configuration!.groups
    #expect(grouping.choices(for: "a", among: bar.widgets, groups: groups) == [.groupWith("b")])
    #expect(grouping.choices(for: "b", among: bar.widgets, groups: groups) == [.groupWith("a"), .groupWith("c")])
    #expect(grouping.choices(for: "c", among: bar.widgets, groups: groups) == [.groupWith("b")])
    #expect(grouping.choices(for: "d", among: bar.widgets, groups: groups) == [])
    #expect(grouping.choices(for: "gap", among: bar.widgets, groups: groups) == [])
    #expect(grouping.choices(for: "e", among: bar.widgets, groups: groups) == [])
    #expect(grouping.choices(for: "b", among: bar.widgets.filter { $0.id != "a" }, groups: groups) == [.groupWith("c")])
}

@MainActor @Test func groupingWithTheWidgetBesideStartsAStyledGroupInOneUndoStep() throws {
    let bar = try GroupingFixture(row)
    defer { bar.close() }
    try bar.apply(bar.grouping.edits(.groupWith("c"), for: "b"))
    #expect(bar.groups() == ["a": "-", "b": "group", "c": "group", "gap": "-", "d": "-", "e": "-"])
    let style = try bar.fixture.document()["groups"]?.decoded([String: [String: [String: ConfigurationValue]]].self)["group"]?["style"]
    #expect(style == ["background": .string("#8080802e"), "cornerRadius": .number(14), "paddingHorizontal": .number(4)])

    let grouping = bar.grouping
    let groups = bar.store.configuration!.groups
    #expect(grouping.choices(for: "a", among: bar.widgets, groups: groups) == [.join("group")])
    #expect(grouping.choices(for: "b", among: bar.widgets, groups: groups) == [])
    #expect(grouping.group(of: .groupWith("a")) == "group-2")
    try bar.apply(grouping.edits(.join("group"), for: "a"))
    let units = BarUnit.make(widgets: bar.widgets.filter { $0.position == .right }, groups: bar.store.configuration!.groups)
    #expect(units.map(\.id) == ["group:group", "widget:gap", "widget:d"])
    #expect(units[0].widgets.map(\.id) == ["a", "b", "c"])

    try bar.store.customizationHistory.undo()
    try bar.store.customizationHistory.undo()
    #expect(bar.groups().values.allSatisfy { $0 == "-" })
    #expect(try bar.fixture.document()["groups"] == nil)
}

@MainActor @Test func aWidgetBesideAGroupOnAScreenLayoutTakesTheGroupsPositionToJoinIt() throws {
    let bar = try GroupingFixture(#"""
    {"groups":{"status":{}},"screens":{"laptop":{"layout":{"right":["e","a"]}}},"widgets":[
      {"id":"a","type":"text","text":"A","position":"right","group":"status"},
      {"id":"e","type":"text","text":"E","position":"left"}
    ]}
    """#)
    defer { bar.close() }
    let laptop = try #require(bar.store.configuration?.onScreen(.laptop))
    #expect(bar.grouping.choices(for: "e", among: laptop.widgets, groups: laptop.groups) == [.join("status")])
    try bar.apply(bar.grouping.edits(.join("status"), for: "e"))
    #expect(bar.groups()["e"] == "status")
    #expect(bar.widgets.first { $0.id == "e" }?.position == .right)
}

@MainActor @Test func aScreensOwnThemeDrawsItsGroupsButOffersToJoinOnlyThoseSettingsEdits() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"clear"},"screens":{"laptop":{"theme":{"id":"dot"}}},"widgets":[
      {"id":"time","type":"clock","position":"right"},
      {"id":"note","type":"text","text":"Note","position":"left"},
      {"id":"date","type":"clock","position":"left"}
    ]}
    """#)
    defer { bar.close() }
    let laptop = try #require(bar.store.configuration?.onScreen(.laptop))
    #expect(BarUnit.make(widgets: laptop.widgets, groups: laptop.groups).map(\.id) == ["group:clock", "group-left:others", "widget:date"])
    #expect(bar.grouping.choices(for: "date", among: laptop.widgets, groups: laptop.groups) == [])
    #expect(bar.grouping.ungroupBlocker("others") != nil)
}

/// A screen without a layout of its own shows the shared one, and a move there takes the pill its own theme draws.
@MainActor @Test func aMoveOnAScreenWithItsOwnThemeTakesThatThemesPill() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"clear"},"screens":{"laptop":{"theme":{"id":"dot"}}},"widgets":[
      {"id":"note","type":"text","text":"Note","position":"left"},
      {"id":"memo","type":"text","text":"Memo","position":"left"}
    ]}
    """#)
    defer { bar.close() }
    try bar.apply(WidgetSetup(store: bar.store).editsMoving("note", to: .right, on: .laptop))
    #expect(bar.widgets.filter { $0.position == .right }.map(\.id) == ["note", "memo"])
}

@MainActor @Test func aWidgetJoinsTheOthersPillBesideItWhereItIs() throws {
    let bar = try GroupingFixture(#"""
    {"groups":{"more":{"members":[{"others":true}]},"status":{"members":[{"type":"battery"}]}},"widgets":[
      {"id":"note","type":"text","text":"Note","position":"right"},
      {"id":"bat","type":"battery","position":"right"},
      {"id":"task","type":"text","text":"Task","position":"left"},
      {"id":"spare","type":"battery","position":"left"}
    ]}
    """#)
    defer { bar.close() }
    #expect(bar.grouping.choices(for: "spare", among: bar.widgets, groups: bar.store.configuration!.groups) == [.join("more")])
    try bar.apply(bar.grouping.edits(.join("more"), for: "spare"))
    #expect(bar.groups()["spare"] == "more")
    #expect(bar.widgets.first { $0.id == "spare" }?.position == .left)
}

@MainActor @Test func leavingUnsetsAGroupTheMainFileSetsAndOverridesOneFromElsewhere() throws {
    let bar = try GroupingFixture(#"""
    {"includes":["included.json"],"groups":{"status":{}},"widgets":[
      {"id":"own","type":"text","text":"A","position":"right","group":"status"}
    ]}
    """#, includes: #"{"widgets":[{"id":"imported","type":"text","text":"B","position":"right","group":"status"}]}"#)
    defer { bar.close() }
    try bar.apply(try bar.grouping.leaving("own"))
    try bar.apply(try bar.grouping.leaving("imported"))
    #expect(bar.groups() == ["own": "-", "imported": "-"])
    let document = try bar.fixture.document()
    #expect(try document["widgets"]?.decoded([[String: ConfigurationValue]].self).first?["group"] == nil)
    #expect(document["widgetOverrides"] == .object(["imported": .object(["group": .null])]))
    #expect(try bar.grouping.leaving("own").isEmpty)
}

@MainActor @Test func leavingAGroupAProfileSetsChangesThatProfile() throws {
    let bar = try GroupingFixture(#"""
    {"groups":{"status":{}},"profile":"fern","profiles":[{"name":"fern","configuration":{"widgetOverrides":{"a":{"group":"status"}}}}],
     "widgets":[{"id":"a","type":"text","text":"A","position":"right"}]}
    """#)
    defer { bar.close() }
    #expect(bar.groups()["a"] == "status")
    try bar.apply(try bar.grouping.leaving("a"))
    #expect(bar.groups()["a"] == "-")
    let profiles = try bar.fixture.document()["profiles"]?.decoded([[String: ConfigurationValue]].self)
    #expect(profiles?.first?["configuration"] == .object(["widgetOverrides": .object(["a": .object(["group": .null])])]))
}

@MainActor @Test func aWidgetTakenInByMembersLeavesWithAutoGroupOff() throws {
    let bar = try GroupingFixture(#"""
    {"groups":{"time":{"members":[{"type":"clock"}]},"status":{}},"widgets":[
      {"id":"clock","type":"clock","position":"right"},
      {"id":"date","type":"clock","position":"right","group":"status"},
      {"id":"text","type":"text","text":"A","position":"right","group":"status"}
    ]}
    """#)
    defer { bar.close() }
    #expect(bar.groups() == ["clock": "time", "date": "status", "text": "status"])
    #expect(bar.grouping.canLeave("clock"))
    #expect(bar.grouping.canLeave("date"))
    #expect(bar.grouping.canLeave("text"))
    try bar.apply(try bar.grouping.leaving("date"))
    #expect(bar.groups() == ["clock": "time", "date": "-", "text": "status"])
    try bar.apply(try bar.grouping.leaving("clock"))
    #expect(bar.groups() == ["clock": "-", "date": "-", "text": "status"])
    let widgets = try bar.fixture.document()["widgets"]?.decoded([[String: ConfigurationValue]].self) ?? []
    #expect(widgets.map { $0["autoGroup"] } == [.bool(false), .bool(false), nil])
    #expect(widgets.map { $0["group"] } == [nil, nil, .string("status")])
}

@MainActor @Test func ungroupingRemovesTheGroupOnlyTheMainFileNames() throws {
    let bar = try GroupingFixture(#"""
    {"groups":{"status":{"style":{"background":"#202027"}},"kept":{}},
     "profiles":[{"name":"night","when":{"app":"com.example.never"},"configuration":{"widgetOverrides":{"c":{"group":"kept"}}}}],
     "widgets":[
      {"id":"a","type":"text","text":"A","position":"right","group":"status"},
      {"id":"b","type":"text","text":"B","position":"right","group":"status"},
      {"id":"c","type":"text","text":"C","position":"right","group":"kept"}
    ]}
    """#)
    defer { bar.close() }
    try bar.apply(try bar.grouping.dissolving("status"))
    try bar.apply(try bar.grouping.dissolving("kept"))
    #expect(bar.groups().values.allSatisfy { $0 == "-" })
    #expect(try bar.fixture.document()["groups"] == .object(["kept": .object([:])]))
}

@MainActor @Test func groupsStartFromGroupDefaultsAndNewGroupsFollowThem() throws {
    let bar = try GroupingFixture(row)
    defer { bar.close() }
    _ = try bar.fixture.theme(##"""
    {"groupDefaults":{"background":"#112233","cornerRadius":14,"paddingHorizontal":0},
     "groups":{"time":{"members":[{"type":"clock"}]}}}
    """##)
    try bar.fixture.write(##"""
    {"theme":{"id":"test-theme","version":"1"},"groups":{"own":{"style":{"background":"#445566","paddingHorizontal":6}}},"widgets":[
      {"id":"clock","type":"clock","position":"right"},
      {"id":"a","type":"text","text":"A","position":"right","group":"own"},
      {"id":"b","type":"text","text":"B","position":"right"},
      {"id":"c","type":"text","text":"C","position":"right"}
    ]}
    """##, to: bar.fixture.url)
    bar.store.configurationStore.reloadConfiguration()
    let groups = try #require(bar.store.configuration?.groups)
    #expect(groups["time"]?.style.background == .color(HexColor(0x112233ff)))
    #expect(groups["time"]?.style.cornerRadius == 14)
    #expect(groups["own"]?.style.background == .color(HexColor(0x445566ff)))
    #expect(groups["own"]?.style.cornerRadius == 14)
    #expect(groups["own"]?.style.paddingHorizontal == 6)

    try bar.apply(bar.grouping.edits(.groupWith("c"), for: "b"))
    #expect(try bar.fixture.document()["groups"]?.decoded([String: ConfigurationValue].self)["group"] == .object([:]))
    #expect(bar.store.configuration?.groups["group"]?.style.background == .color(HexColor(0x112233ff)))
}

@MainActor @Test func groupingWithKeepsTheCornersAndPaddingGroupDefaultsSets() throws {
    let bar = try GroupingFixture(#"""
    {"groupDefaults":{"cornerRadius":20},"widgets":[
      {"id":"a","type":"text","text":"A","position":"right"},
      {"id":"b","type":"text","text":"B","position":"right"}
    ]}
    """#)
    defer { bar.close() }
    try bar.apply(bar.grouping.edits(.groupWith("b"), for: "a"))
    let style = try bar.fixture.document()["groups"]?.decoded([String: [String: [String: ConfigurationValue]]].self)["group"]?["style"]
    #expect(style == ["background": .string("#8080802e"), "paddingHorizontal": .number(4)])
    #expect(bar.store.configuration?.groups["group"]?.style.cornerRadius == 20)
}

@MainActor @Test func ungroupingAThemesGroupEmptiesItsMembersInTheThemesEdits() throws {
    let bar = try GroupingFixture(#"{"widgets":[{"id":"clock","type":"clock","position":"right"}]}"#)
    defer { bar.close() }
    _ = try bar.fixture.theme(##"{"groups":{"time":{"style":{"background":"#000000"},"members":[{"type":"clock"}]}}}"##)
    try bar.fixture.write(#"{"theme":{"id":"test-theme","version":"1"},"widgets":[{"id":"clock","type":"clock","position":"right"}]}"#,
                          to: bar.fixture.url)
    bar.store.configurationStore.reloadConfiguration()
    #expect(bar.groups() == ["clock": "time"])
    try bar.apply(try bar.grouping.dissolving("time"))
    #expect(bar.groups() == ["clock": "-"])
    let document = try bar.fixture.document()
    #expect(document["groups"] == nil)
    #expect(document["profiles"] == .array([.object([
        "name": .string("Test theme edits"), "when": .object(["theme": .string("test-theme")]),
        "configuration": .object(["groups": .object(["time": .object(["members": .array([])])])])
    ])]))
}

@MainActor @Test func ungroupingRemovesTheThemesEditsOnceNothingElseIsLeftInThem() throws {
    let widgets = #"[{"id":"time","type":"clock","position":"right"},{"id":"date","type":"clock","position":"right"}]"#
    let bar = try GroupingFixture(#"{"widgets":\#(widgets)}"#)
    defer { bar.close() }
    _ = try bar.fixture.theme(#"{"groups":{"pill":{}}}"#)
    try bar.fixture.write(#"{"theme":{"id":"test-theme","version":"1"},"widgets":\#(widgets)}"#, to: bar.fixture.url)
    bar.store.configurationStore.reloadConfiguration()
    try bar.apply(bar.grouping.edits(.join("pill"), for: "time"))
    try bar.apply(bar.grouping.edits(.join("pill"), for: "date"))
    #expect(bar.groups() == ["time": "pill", "date": "pill"])
    try bar.apply(try bar.grouping.dissolving("pill"))
    #expect(bar.groups() == ["time": "-", "date": "-"])
    #expect(try bar.fixture.document()["profiles"] == nil)
}

@MainActor @Test func joiningAndLeavingAThemesGroupAreEditsOfThatTheme() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"glass"},"widgets":[
      {"id":"time","type":"clock","position":"right"},
      {"id":"note","type":"text","text":"Note","position":"right"}
    ]}
    """#)
    defer { bar.close() }
    #expect(bar.grouping.choices(for: "note", among: bar.widgets, groups: bar.store.configuration!.groups) == [.join("time")])
    try bar.apply(bar.grouping.edits(.join("time"), for: "note"))
    #expect(bar.groups() == ["time": "time", "note": "time"])
    #expect(try bar.fixture.document()["profiles"] == .array([.object([
        "name": .string("Glass edits"), "when": .object(["theme": .string("glass")]),
        "configuration": .object(["widgetOverrides": .object(["note": .object(["group": .string("time")])])])
    ])]))

    try bar.apply([ConfigurationEdit(action: .theme, properties: ["id": .string("clear")])])
    #expect(bar.groups() == ["time": "-", "note": "-"])
    try bar.apply([ConfigurationEdit(action: .theme, properties: ["id": .string("glass")])])
    #expect(bar.groups() == ["time": "time", "note": "time"])

    try bar.apply(try bar.grouping.leaving("note"))
    #expect(bar.groups()["note"] == "-")
    #expect(try bar.fixture.document()["profiles"] == nil)
}

@MainActor @Test func leavingAThemesGroupWhileEditingItsProfileTakesTheWidgetOut() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"glass"},"widgets":[
      {"id":"time","type":"clock","position":"right"},
      {"id":"note","type":"text","text":"Note","position":"right"}
    ]}
    """#)
    defer { bar.close() }
    try bar.apply(bar.grouping.edits(.join("time"), for: "note"))
    let editor = ConfigurationEditor(store: bar.store)
    editor.editBar(for: "Glass edits")
    try bar.apply(try bar.grouping.leaving("note"))
    #expect(bar.groups()["note"] == "-")
}

@MainActor @Test func leavingAThemesGroupHidesTheGroupTheWidgetHasUnderEveryTheme() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"glass"},"widgets":[
      {"id":"time","type":"clock","position":"right"},
      {"id":"note","type":"text","text":"Note","position":"right"},
      {"id":"cpu","type":"text","text":"CPU","position":"right"}
    ]}
    """#)
    defer { bar.close() }
    try bar.apply(bar.grouping.edits(.join("time"), for: "note"))
    try bar.apply([ConfigurationEdit(action: .theme, properties: ["id": .string("clear")])])
    try bar.apply(bar.grouping.edits(.groupWith("cpu"), for: "note"))
    try bar.apply([ConfigurationEdit(action: .theme, properties: ["id": .string("glass")])])
    #expect(bar.groups()["note"] == "time")

    try bar.apply(try bar.grouping.leaving("note"))
    #expect(bar.groups()["note"] == "-")
    try bar.apply([ConfigurationEdit(action: .theme, properties: ["id": .string("clear")])])
    #expect(bar.groups()["note"] == "group")
}

@MainActor @Test func ungroupingAThemesGroupHidesTheGroupAMemberHasUnderEveryTheme() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"glass"},"widgets":[
      {"id":"time","type":"clock","position":"right"},
      {"id":"note","type":"text","text":"Note","position":"right"},
      {"id":"cpu","type":"text","text":"CPU","position":"right"}
    ]}
    """#)
    defer { bar.close() }
    try bar.apply(bar.grouping.edits(.join("time"), for: "note"))
    try bar.apply([ConfigurationEdit(action: .theme, properties: ["id": .string("clear")])])
    try bar.apply(bar.grouping.edits(.groupWith("cpu"), for: "note"))
    try bar.apply([ConfigurationEdit(action: .theme, properties: ["id": .string("glass")])])

    try bar.apply(try bar.grouping.dissolving("time"))
    #expect(bar.groups()["note"] == "-")
    try bar.apply([ConfigurationEdit(action: .theme, properties: ["id": .string("clear")])])
    #expect(bar.groups()["note"] == "group")
}

@Test func theGroupsEditMergesIntoTheGroupsOfTheFile() throws {
    var ids: [String] = []
    let document: [String: ConfigurationValue] = ["groups": .object(["status": .object(["style": .object(["background": .string("#000000")])])])]
    let edited = try ConfigurationEdit(action: .groups, properties: ["status": .object(["style": .object(["cornerRadius": .number(8)])])])
        .applying(to: document, widgetIDs: &ids)
    #expect(edited["groups"] == .object(["status": .object(["style": .object(["background": .string("#000000"), "cornerRadius": .number(8)])])]))
    let decoded = try JSONDecoder().decode(ConfigurationEdit.self, from: Data(#"{"action":"groups","properties":{"pill":{}}}"#.utf8))
    #expect(decoded.action == .groups)
}

@MainActor @Test func settingsShowsAGroupItStartsAndLeavesItOnceTheGroupIsGone() throws {
    let bar = try GroupingFixture(row)
    defer { bar.close() }
    let editor = ConfigurationEditor(store: bar.store)
    editor.group("a", .groupWith("b"))
    #expect(editor.error == nil)
    #expect(editor.barItem == .group)
    #expect(editor.selectedGroup == "group")
    #expect(editor.section == .widgets)

    editor.leaveGroup("a")
    #expect(bar.groups()["a"] == "-")
    #expect(editor.barItem == .group)
    editor.ungroup("group")
    #expect(bar.groups().values.allSatisfy { $0 == "-" })
    #expect(editor.barItem == .widget)
    editor.showGroup("group")
    #expect(editor.barItem == .widget)
}

@MainActor @Test func theEditBarGroupsLeavesAndOpensAGroupInSettings() async throws {
    let bar = try GroupingFixture(row)
    defer { bar.close() }
    var opened: [CustomizationTarget] = []
    bar.store.onWindowRequest = { if case let .customizeItem(target) = $0 { opened.append(target) } }
    let editing = bar.store.barEditing
    editing.group("a", .groupWith("b"), on: 1)
    editing.editGroup("group")
    #expect(bar.groups()["a"] == "-")
    #expect(opened.isEmpty)

    editing.begin()
    defer { editing.end() }
    editing.group("a", .groupWith("b"), on: 1)
    await editing.editTask?.value
    #expect(editing.error == nil)
    #expect(bar.groups()["a"] == "group")
    #expect(bar.groups()["b"] == "group")
    editing.editGroup("group")
    editing.editGroup("missing")
    #expect(opened == [.group("group")])
    editing.leaveGroup("a", on: 1)
    await editing.editTask?.value
    #expect(bar.groups()["a"] == "-")
    #expect(bar.groups()["b"] == "group")
}

@MainActor @Test func groupingWhileEditingAProfileKeepsTheGroupInThatProfile() throws {
    let bar = try GroupingFixture(#"""
    {"profiles":[{"name":"work","when":{"app":"com.example.never"},"configuration":{}}],"widgets":[
      {"id":"a","type":"text","text":"A","position":"right"},
      {"id":"b","type":"text","text":"B","position":"right"}
    ]}
    """#)
    defer { bar.close() }
    let editor = ConfigurationEditor(store: bar.store)
    editor.editBar(for: "work")
    editor.group("a", .groupWith("b"))
    #expect(editor.error == nil)
    #expect(bar.groups() == ["a": "group", "b": "group"])
    let document = try bar.fixture.document()
    #expect(document["groups"] == nil)
    let configuration = try document["profiles"]?.decoded([[String: ConfigurationValue]].self).first?["configuration"]?
        .decoded([String: ConfigurationValue].self)
    #expect(configuration?["groups"] != nil)
    #expect(configuration?["widgetOverrides"] == .object(["a": .object(["group": .string("group")]), "b": .object(["group": .string("group")])]))
    editor.endProfileEditing()
    #expect(bar.groups() == ["a": "-", "b": "-"])
}

@MainActor @Test func resettingAGroupsLastStyleValueKeepsTheGroup() throws {
    let bar = try GroupingFixture(#"""
    {"groups":{"status":{"style":{"cornerRadius":8}}},"widgets":[
      {"id":"a","type":"text","text":"A","position":"right","group":"status"}
    ]}
    """#)
    defer { bar.close() }
    try bar.apply([ConfigurationEdit(action: .unset, properties: ["groups": .object(["status": .object(["style": .object(["cornerRadius": .null])])])])])
    #expect(bar.groups() == ["a": "status"])
    #expect(try bar.fixture.document()["groups"] == .object(["status": .object([:])]))
}

@MainActor @Test func leavingRemovesAGroupFromTheOverrideThatSetsIt() throws {
    let bar = try GroupingFixture(#"""
    {"groups":{"status":{}},"templates":{"pill":{"group":"status"}},
     "widgetOverrides":{"a":{"group":"status"}},
     "widgets":[
      {"id":"a","type":"text","text":"A","position":"right"},
      {"id":"b","type":"text","text":"B","position":"right","template":"pill"}
    ]}
    """#)
    defer { bar.close() }
    #expect(bar.groups() == ["a": "status", "b": "status"])
    try bar.apply(try bar.grouping.leaving("a"))
    try bar.apply(try bar.grouping.leaving("b"))
    #expect(bar.groups() == ["a": "-", "b": "-"])
    let document = try bar.fixture.document()
    #expect(document["widgetOverrides"] == nil)
    // The template still names the group, so the widget's own definition overrides it.
    #expect(try document["widgets"]?.decoded([[String: ConfigurationValue]].self).last?["group"] == .null)
}

@MainActor @Test func aWidgetCanLeaveWhenTheGroupItsMembersMatchSitsElsewhere() throws {
    let bar = try GroupingFixture(#"""
    {"groups":{"time":{"members":[{"type":"clock"}]},"status":{}},"widgets":[
      {"id":"left","type":"clock","position":"left","group":"time"},
      {"id":"date","type":"clock","position":"right","group":"status"}
    ]}
    """#)
    defer { bar.close() }
    #expect(bar.grouping.canLeave("date"))
    #expect(bar.grouping.canLeave("left"))
    try bar.apply(try bar.grouping.leaving("date"))
    #expect(bar.groups() == ["left": "time", "date": "-"])
    let widgets = try bar.fixture.document()["widgets"]?.decoded([[String: ConfigurationValue]].self) ?? []
    #expect(widgets.last?["autoGroup"] == nil)
    try bar.apply(try bar.grouping.leaving("left"))
    // With no widget of its own left, the group's members take the other clock where it is.
    #expect(bar.groups() == ["left": "-", "date": "time"])
    #expect(try bar.fixture.document()["widgets"]?.decoded([[String: ConfigurationValue]].self).first?["autoGroup"] == .bool(false))
}

@MainActor @Test func aNewGroupSkipsTheIDsProfilesDefine() throws {
    let bar = try GroupingFixture(#"""
    {"profiles":[{"name":"night","when":{"app":"com.example.never"},"configuration":{"groups":{"group":{}}}}],"widgets":[
      {"id":"a","type":"text","text":"A","position":"right"},
      {"id":"b","type":"text","text":"B","position":"right"}
    ]}
    """#)
    defer { bar.close() }
    #expect(bar.grouping.group(of: .groupWith("b")) == "group-2")
}

@MainActor @Test func leavingHidesAGroupAnIncludedFileSetsUnderAnOverride() throws {
    let bar = try GroupingFixture(#"""
    {"includes":["included.json"],"groups":{"status":{}},"widgetOverrides":{"imported":{"group":"status"}},"widgets":[]}
    """#, includes: #"{"widgets":[{"id":"imported","type":"text","text":"B","position":"right","group":"status"}]}"#)
    defer { bar.close() }
    try bar.apply(try bar.grouping.leaving("imported"))
    #expect(bar.groups() == ["imported": "-"])
    #expect(try bar.fixture.document()["widgetOverrides"] == .object(["imported": .object(["group": .null])]))
    try bar.store.customizationHistory.undo()
    #expect(bar.groups() == ["imported": "status"])

    // The included file still names the group under the `null`, so its definition stays.
    try bar.apply(try bar.grouping.dissolving("status"))
    #expect(bar.groups() == ["imported": "-"])
    #expect(try bar.fixture.document()["groups"] == .object(["status": .object([:])]))
}

@MainActor @Test func ungroupingKeepsAGroupAProfileFromAnIncludedFileNames() throws {
    let bar = try GroupingFixture(#"""
    {"includes":["included.json"],"groups":{"status":{}},"widgets":[
      {"id":"own","type":"text","text":"A","position":"right","group":"status"}
    ]}
    """#, includes: #"""
    {"profiles":[{"name":"night","when":{"app":"com.example.never"},"configuration":{"widgetOverrides":{"own":{"group":"status"}}}}]}
    """#)
    defer { bar.close() }
    try bar.apply(try bar.grouping.dissolving("status"))
    #expect(bar.groups() == ["own": "-"])
    #expect(try bar.fixture.document()["groups"] == .object(["status": .object([:])]))
}

@MainActor @Test func ungroupingKeepsAGroupAnIncludedWidgetNamesUnderANull() throws {
    let bar = try GroupingFixture(#"""
    {"includes":["included.json"],"groups":{"status":{}},"widgetOverrides":{"imported":{"group":null}},"widgets":[
      {"id":"own","type":"text","text":"A","position":"right","group":"status"}
    ]}
    """#, includes: #"{"widgets":[{"id":"imported","type":"text","text":"B","position":"right","group":"status"}]}"#)
    defer { bar.close() }
    #expect(bar.groups() == ["own": "status", "imported": "-"])
    try bar.apply(try bar.grouping.dissolving("status"))
    #expect(bar.groups() == ["own": "-", "imported": "-"])
    #expect(try bar.fixture.document()["groups"] == .object(["status": .object([:])]))
}

@MainActor @Test func aGroupAProfileOfAnIncludedFileSetsCanNotBeLeftHere() throws {
    let bar = try GroupingFixture(#"""
    {"includes":["included.json"],"groups":{"status":{},"other":{}},"widgets":[
      {"id":"own","type":"text","text":"A","position":"right"}
    ]}
    """#, includes: #"{"profiles":[{"name":"night","configuration":{"widgetOverrides":{"own":{"group":"status"}}}}]}"#)
    defer { bar.close() }
    #expect(bar.groups() == ["own": "status"])
    let grouping = bar.grouping
    #expect(!grouping.canLeave("own"))
    #expect(grouping.leaveBlocker("own")?.contains("“night” in included.json") == true)
    #expect(try grouping.leaving("own").isEmpty)
    #expect(grouping.ungroupBlocker("status") != nil)
    #expect(grouping.ungroupBlocker("other") == nil)
}

@MainActor @Test func aGroupsNameIsItsTitleAndItsIDIsTheFallback() throws {
    let bar = try GroupingFixture(#"""
    {"groups":{"group-2":{"name":"Status"},"group-3":{"name":"  "},"group-4":{}},"widgets":[
      {"id":"a","type":"text","text":"A","position":"right","group":"group-2"},
      {"id":"b","type":"text","text":"B","position":"right","group":"group-3"},
      {"id":"c","type":"text","text":"C","position":"right","group":"group-4"}
    ]}
    """#)
    defer { bar.close() }
    let groups = bar.store.configuration!.groups
    #expect(groups["group-2"]?.name == "Status")
    #expect(WidgetGroupConfiguration.title(of: "group-2", in: groups) == "Status")
    #expect(WidgetGroupConfiguration.title(of: "group-3", in: groups) == "Group 3")
    #expect(WidgetGroupConfiguration.title(of: "group-4", in: groups) == "Group 4")
    #expect(WidgetGroupConfiguration.title(of: "missing", in: groups) == "Missing")
}

@Test func aGroupsNameIsNotALookValue() {
    let main: [String: ConfigurationValue] = ["groups": .object(["status": .object([
        "name": .string("Status"), "style": .object(["cornerRadius": .number(8)])])])]
    let edits = ThemeEdits(main: main, themeID: "clear")
    #expect(edits.everyTheme.map(\.path) == [["groups", "status", "style", "cornerRadius"]])
}

@MainActor @Test func renamingAGroupSavesItsNameInOneUndoStepAndClearingRemovesIt() throws {
    let bar = try GroupingFixture(row)
    defer { bar.close() }
    let editor = ConfigurationEditor(store: bar.store)
    editor.group("a", .groupWith("b"))
    editor.renameGroup("group", to: "  Status ")
    #expect(editor.error == nil)
    #expect(bar.store.configuration?.groups["group"]?.name == "Status")
    let saved = try bar.fixture.document()["groups"]?.decoded([String: [String: ConfigurationValue]].self)
    #expect(saved?["group"]?["name"] == .string("Status"))
    editor.undo()
    #expect(bar.store.configuration?.groups["group"] != nil)
    #expect(bar.store.configuration?.groups["group"]?.name == nil)
    editor.renameGroup("group", to: "Status")
    editor.renameGroup("group", to: "   ")
    #expect(bar.store.configuration?.groups["group"]?.name == nil)
    editor.renameGroup("group", to: "")
    #expect(editor.error == nil)
    editor.renameGroup("group", to: "Status")
    editor.ungroup("group")
    #expect(try bar.fixture.document()["groups"] == nil)
}

@MainActor @Test func renamingAThemesGroupKeepsTheNameOutOfTheThemesEdits() throws {
    let bar = try GroupingFixture(#"{"widgets":[{"id":"clock","type":"clock","position":"right"}]}"#)
    defer { bar.close() }
    _ = try bar.fixture.theme(##"{"groups":{"time":{"style":{"background":"#000000"},"members":[{"type":"clock"}]}}}"##)
    try bar.fixture.write(#"{"theme":{"id":"test-theme","version":"1"},"widgets":[{"id":"clock","type":"clock","position":"right"}]}"#,
                          to: bar.fixture.url)
    bar.store.configurationStore.reloadConfiguration()
    let editor = ConfigurationEditor(store: bar.store)
    editor.renameGroup("time", to: "Time")
    #expect(editor.error == nil)
    #expect(bar.store.configuration?.groups["time"]?.name == "Time")
    #expect(bar.store.configuration?.groups["time"]?.style.background != nil)
    let document = try bar.fixture.document()
    #expect(document["groups"] == .object(["time": .object(["name": .string("Time")])]))
    #expect(document["profiles"] == nil)
    #expect(ThemeEdits(main: document, themeID: "test-theme").everyTheme.isEmpty)
}

@MainActor @Test func renamingAGroupWhileEditingAProfileKeepsTheNameInThatProfile() throws {
    let bar = try GroupingFixture(#"""
    {"profiles":[{"name":"work","when":{"app":"com.example.never"},"configuration":{}}],"widgets":[
      {"id":"a","type":"text","text":"A","position":"right"},
      {"id":"b","type":"text","text":"B","position":"right"}
    ]}
    """#)
    defer { bar.close() }
    let editor = ConfigurationEditor(store: bar.store)
    editor.editBar(for: "work")
    editor.group("a", .groupWith("b"))
    editor.renameGroup("group", to: "Work")
    #expect(editor.error == nil)
    let document = try bar.fixture.document()
    #expect(document["groups"] == nil)
    let configuration = try document["profiles"]?.decoded([[String: ConfigurationValue]].self).first?["configuration"]?
        .decoded([String: ConfigurationValue].self)
    let groups = try configuration?["groups"]?.decoded([String: [String: ConfigurationValue]].self)
    #expect(groups?["group"]?["name"] == .string("Work"))
}

@MainActor @Test func groupCommandsUseTheGroupsName() throws {
    let bar = try GroupingFixture(#"""
    {"groups":{"group-2":{"name":"Status"}},"widgets":[
      {"id":"a","type":"text","text":"A","position":"right","group":"group-2"},
      {"id":"b","type":"text","text":"B","position":"right"}
    ]}
    """#)
    defer { bar.close() }
    let groups = bar.store.configuration!.groups
    #expect(WidgetGrouping.Choice.join("group-2").title(names: [:], groups: groups) == "Add to Group “Status”")
    #expect(WidgetGrouping.Choice.groupWith("a").title(names: ["a": "Alpha"], groups: groups) == "Group With “Alpha”")
}

@MainActor @Test func renameShowsTheGroupAndAsksForItsName() throws {
    let bar = try GroupingFixture(row)
    defer { bar.close() }
    let editor = ConfigurationEditor(store: bar.store)
    editor.group("a", .groupWith("b"))
    editor.showWidget("c")
    #expect(!editor.renameGroupRequested)
    editor.startRenaming("group")
    #expect(editor.barItem == .group)
    #expect(editor.selectedGroup == "group")
    #expect(editor.renameGroupRequested)
}

@MainActor @Test func clearingANameAnIncludedFileSetsHidesItInTheMainFile() throws {
    let bar = try GroupingFixture(#"""
    {"includes":["included.json"],"widgets":[{"id":"a","type":"text","text":"A","position":"right","group":"status"}]}
    """#, includes: #"{"groups":{"status":{"name":"Status"}}}"#)
    defer { bar.close() }
    let editor = ConfigurationEditor(store: bar.store)
    #expect(bar.store.configuration?.groups["status"]?.name == "Status")
    editor.renameGroup("status", to: "")
    #expect(editor.error == nil)
    #expect(bar.store.configuration?.groups["status"]?.name == nil)
    #expect(try bar.fixture.document()["groups"] == .object(["status": .object(["name": .null])]))
}

@MainActor @Test func clearingTheBarsNameWhileEditingAProfileHidesItInThatProfile() throws {
    let bar = try GroupingFixture(#"""
    {"profiles":[{"name":"work","when":{"app":"com.example.never"},"configuration":{}}],
     "groups":{"status":{"name":"Status"}},
     "widgets":[{"id":"a","type":"text","text":"A","position":"right","group":"status"}]}
    """#)
    defer { bar.close() }
    let editor = ConfigurationEditor(store: bar.store)
    editor.editBar(for: "work")
    editor.renameGroup("status", to: " ")
    #expect(editor.error == nil)
    #expect(bar.store.configuration?.groups["status"]?.name == nil)
    let document = try bar.fixture.document()
    #expect(document["groups"] == .object(["status": .object(["name": .string("Status")])]))
    let configuration = try document["profiles"]?.decoded([[String: ConfigurationValue]].self).first?["configuration"]
    #expect(configuration == .object(["groups": .object(["status": .object(["name": .null])])]))
}

@MainActor @Test func renamingAGroupThatIsGoneChangesNothing() throws {
    let bar = try GroupingFixture(row)
    defer { bar.close() }
    let editor = ConfigurationEditor(store: bar.store)
    editor.renameGroup("group", to: "Status")
    #expect(editor.undoSteps.isEmpty)
    #expect(try bar.fixture.document()["groups"] == nil)
}

@MainActor @Test func renamingAGroupNoWidgetIsInChangesNothing() throws {
    let bar = try GroupingFixture(#"""
    {"includes":["included.json"],"groups":{"status":{}},"widgetOverrides":{"imported":{"group":"status"}},"widgets":[]}
    """#, includes: #"{"widgets":[{"id":"imported","type":"text","text":"B","position":"right","group":"status"}]}"#)
    defer { bar.close() }
    let editor = ConfigurationEditor(store: bar.store)
    editor.ungroup("status")
    #expect(bar.store.configuration?.groups["status"] != nil)
    let steps = editor.undoSteps.count
    editor.renameGroup("status", to: "Status")
    #expect(editor.undoSteps.count == steps)
    #expect(try bar.fixture.document()["groups"] == .object(["status": .object([:])]))
}

// MARK: - Breaking out, rejoining and pausing the theme's grouping

private func themeEdits(_ bar: GroupingFixture, _ name: String) throws -> ConfigurationValue? {
    try bar.fixture.document()["profiles"]?.decoded([[String: ConfigurationValue]].self).first { $0["name"] == .string(name) }?["configuration"]
}

private func order(_ bar: GroupingFixture) throws -> [String] {
    try bar.fixture.document()["widgets"]?.decoded([[String: ConfigurationValue]].self).compactMap { try $0["id"]?.decoded(String.self) } ?? []
}

private let glassClocks = #"""
{"theme":{"id":"glass"},"widgets":[
  {"id":"time","type":"clock","position":"right"},
  {"id":"note","type":"text","text":"Note","position":"right"},
  {"id":"date","type":"clock","position":"right"}
]}
"""#

@MainActor @Test func breakingOutOfAThemesRuleIsAnEditOfTheThemeAndThePillKeepsItsPlace() throws {
    let bar = try GroupingFixture(glassClocks)
    defer { bar.close() }
    #expect(bar.groups() == ["time": "time", "note": "-", "date": "time"])
    #expect(bar.grouping.canLeave("time"))
    #expect(bar.grouping.leaveBlocker("time") == nil)
    try bar.apply(try bar.grouping.leaving("time"))
    #expect(bar.groups() == ["time": "-", "note": "-", "date": "time"])
    #expect(try themeEdits(bar, "Glass edits") == .object(["widgetOverrides": .object(["time": .object(["autoGroup": .bool(false)])])]))
    // The pill was drawn where `time` was, so `date` comes up beside it.
    #expect(try order(bar) == ["time", "date", "note"])
    #expect(bar.store.customizationHistory.undoSteps.count == 1)

    // Another theme has its own groups, so the edit stays with Glass.
    try bar.apply([ConfigurationEdit(action: .theme, properties: ["id": .string("dot")])])
    #expect(bar.groups()["time"] == "clock")
    try bar.apply([ConfigurationEdit(action: .theme, properties: ["id": .string("glass")])])
    #expect(bar.groups()["time"] == "-")

    // Adding it back to the group it left lets the theme's rule take it again rather than pinning it.
    #expect(bar.grouping.choices(for: "time", among: bar.widgets, groups: bar.store.configuration!.groups) == [.join("time")])
    try bar.apply(try bar.grouping.adding("time", to: "time"))
    #expect(bar.groups() == ["time": "time", "note": "-", "date": "time"])
    #expect(try bar.fixture.document()["profiles"] == nil)
    #expect(bar.widgets.first { $0.id == "time" }?.ownGroup == nil)
}

@MainActor @Test func breakingOutOfYourOwnMembersWritesTheMainFileAndRejoiningRemovesIt() throws {
    let bar = try GroupingFixture(#"""
    {"groups":{"time":{"members":[{"type":"clock"}]}},"widgets":[
      {"id":"a","type":"clock","position":"right"},
      {"id":"b","type":"clock","position":"right"}
    ]}
    """#)
    defer { bar.close() }
    try bar.apply(try bar.grouping.breakingOut("a"))
    #expect(bar.groups() == ["a": "-", "b": "time"])
    let widgets = try bar.fixture.document()["widgets"]?.decoded([[String: ConfigurationValue]].self)
    #expect(widgets?.first?["autoGroup"] == .bool(false))
    #expect(try bar.fixture.document()["profiles"] == nil)
    #expect(try bar.grouping.breakingOut("a").isEmpty)

    try bar.apply(try bar.grouping.rejoining("a"))
    #expect(bar.groups() == ["a": "time", "b": "time"])
    #expect(try bar.fixture.document()["widgets"]?.decoded([[String: ConfigurationValue]].self).first?["autoGroup"] == nil)
    #expect(try bar.grouping.rejoining("a").isEmpty)
}

@MainActor @Test func rejoiningSetsTrueOverAnIncludedFilesFalse() throws {
    let bar = try GroupingFixture(#"""
    {"includes":["included.json"],"groups":{"time":{"members":[{"type":"clock"}]}},"widgets":[]}
    """#, includes: #"{"widgets":[{"id":"a","type":"clock","position":"right","autoGroup":false}]}"#)
    defer { bar.close() }
    #expect(bar.groups() == ["a": "-"])
    try bar.apply(try bar.grouping.rejoining("a"))
    #expect(bar.groups() == ["a": "time"])
    #expect(try bar.fixture.document()["widgetOverrides"] == .object(["a": .object(["autoGroup": .bool(true)])]))
}

@MainActor @Test func rejoiningRemovesTheMainFilesProfileValueAndTheThemesEdit() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"glass"},"widgets":[{"id":"time","type":"clock","position":"right","autoGroup":false}],
     "profiles":[
      {"name":"desk","configuration":{"widgetOverrides":{"time":{"autoGroup":false}}}},
      {"name":"Glass edits","when":{"theme":"glass"},"configuration":{"bar":{"height":30},"widgetOverrides":{"time":{"autoGroup":false}}}}
     ]}
    """#)
    defer { bar.close() }
    #expect(bar.groups() == ["time": "-"])
    try bar.apply(try bar.grouping.rejoining("time"))
    #expect(bar.groups() == ["time": "time"])
    let document = try bar.fixture.document()
    #expect(try document["widgets"]?.decoded([[String: ConfigurationValue]].self).first?["autoGroup"] == nil)
    let profiles = try document["profiles"]?.decoded([[String: ConfigurationValue]].self)
    #expect(profiles?.map { $0["configuration"] } == [.object([:]), .object(["bar": .object(["height": .number(30)])])])
    #expect(bar.store.customizationHistory.undoSteps.count == 1)
}

@MainActor @Test func aProfileOfAnotherFileThatSetsAutoGroupBlocksBreakingOutAndRejoining() throws {
    let bar = try GroupingFixture(#"""
    {"includes":["included.json"],"groups":{"time":{"members":[{"type":"clock"}]}},"widgets":[
      {"id":"a","type":"clock","position":"right"},
      {"id":"b","type":"clock","position":"right"}
    ]}
    """#, includes: #"""
    {"profiles":[{"name":"desk","configuration":{"widgetOverrides":{"a":{"autoGroup":true},"b":{"autoGroup":false}}}}]}
    """#)
    defer { bar.close() }
    #expect(bar.groups() == ["a": "time", "b": "-"])
    let message = "The profile “desk” in included.json decides whether this widget joins groups by their members. Change it there."
    #expect(bar.grouping.leaveBlocker("a") == message)
    #expect(!bar.grouping.canLeave("a"))
    #expect(throws: CommandFailure.self) { try bar.grouping.breakingOut("a") }
    #expect(throws: CommandFailure.self) { try bar.grouping.rejoining("b") }
}

@MainActor @Test func leavingYourGroupWhereAThemesRuleWouldTakeTheWidgetKeepsItOut() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"glass"},"groups":{"mine":{}},"widgets":[
      {"id":"time","type":"clock","position":"right","group":"mine"},
      {"id":"note","type":"text","text":"Note","position":"right","group":"mine"}
    ]}
    """#)
    defer { bar.close() }
    #expect(bar.grouping.canLeave("time"))
    try bar.apply(try bar.grouping.leaving("time"))
    #expect(bar.groups() == ["time": "-", "note": "mine"])
    let widgets = try bar.fixture.document()["widgets"]?.decoded([[String: ConfigurationValue]].self)
    #expect(widgets?.first == ["id": .string("time"), "type": .string("clock"), "position": .string("right")])
    #expect(try themeEdits(bar, "Glass edits") == .object(["widgetOverrides": .object(["time": .object(["autoGroup": .bool(false)])])]))
    #expect(bar.store.customizationHistory.undoSteps.count == 1)
}

@MainActor @Test func ungroupingDotsClockKeepsTheClockOutOfOthers() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"dot"},"widgets":[
      {"id":"time","type":"clock","position":"right"},
      {"id":"note","type":"text","text":"Note","position":"right"}
    ]}
    """#)
    defer { bar.close() }
    #expect(bar.groups() == ["time": "clock", "note": "others"])
    try bar.apply(try bar.grouping.dissolving("clock"))
    #expect(bar.groups() == ["time": "-", "note": "others"])
    #expect(try themeEdits(bar, "Dot edits") == .object([
        "groups": .object(["clock": .object(["members": .array([])])]),
        "widgetOverrides": .object(["time": .object(["autoGroup": .bool(false)])])
    ]))
    #expect(bar.store.customizationHistory.undoSteps.count == 1)
}

@MainActor @Test func pausingTheThemesGroupingKeepsItsOtherEditsAndResumingRemovesOnlyThePause() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"glass"},"widgets":[{"id":"time","type":"clock","position":"right"}],
     "profiles":[{"name":"Glass edits","when":{"theme":"glass"},"configuration":{"bar":{"height":30}}}]}
    """#)
    defer { bar.close() }
    #expect(bar.groups() == ["time": "time"])
    try bar.apply(try bar.grouping.settingThemeMembers(false))
    #expect(bar.groups() == ["time": "-"])
    #expect(bar.store.configuration?.themeMembers == false)
    #expect(try themeEdits(bar, "Glass edits") == .object(["bar": .object(["height": .number(30)]), "themeMembers": .bool(false)]))
    #expect(try bar.fixture.document()["themeMembers"] == nil)

    try bar.apply(try bar.grouping.settingThemeMembers(true))
    #expect(bar.groups() == ["time": "time"])
    #expect(bar.store.configuration?.themeMembers == true)
    #expect(try themeEdits(bar, "Glass edits") == .object(["bar": .object(["height": .number(30)])]))
    #expect(bar.store.customizationHistory.undoSteps.count == 2)
}

@MainActor @Test func resumingWhenYourConfigurationPausesEveryThemeSetsTrueForThisOne() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"glass"},"themeMembers":false,"widgets":[{"id":"time","type":"clock","position":"right"}]}
    """#)
    defer { bar.close() }
    #expect(bar.groups() == ["time": "-"])
    try bar.apply(try bar.grouping.settingThemeMembers(true))
    #expect(bar.groups() == ["time": "time"])
    #expect(try bar.fixture.document()["themeMembers"] == .bool(false))
    #expect(try themeEdits(bar, "Glass edits") == .object(["themeMembers": .bool(true)]))
    try bar.apply([ConfigurationEdit(action: .theme, properties: ["id": .string("dot")])])
    #expect(bar.groups() == ["time": "-"])
}

// MARK: - Making a theme's groups your own

@MainActor @Test func makingAThemesGroupYoursKeepsItsLookAsAnEditOfTheTheme() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"tonal"},"widgets":[{"id":"time","type":"clock","position":"right"},{"id":"note","type":"text","text":"Note","position":"left"}]}
    """#)
    defer { bar.close() }
    #expect(bar.groups() == ["time": "clock", "note": "others"])
    let style = bar.store.configuration?.groups["clock"]?.style
    try bar.apply(try bar.grouping.adopting(group: "clock"))
    #expect(bar.groups() == ["time": "group", "note": "others"])
    #expect(bar.store.configuration?.groups["group"]?.style == style)
    let document = try bar.fixture.document()
    #expect(document["groups"] == .object(["group": .object(["name": .string("Clock")])]))
    #expect(try document["widgets"]?.decoded([[String: ConfigurationValue]].self).first?["group"] == .string("group"))
    let edits = try #require(try themeEdits(bar, "Tonal edits")?.decoded([String: [String: ConfigurationValue]].self))
    #expect(edits["groups"]?["clock"] == .object(["members": .array([])]))
    #expect(edits["groups"]?["group"] == .object(["style": .object([
        "background": .string("@token.accentContainer"), "cornerRadius": .number(15), "paddingHorizontal": .number(4),
        "paddingVertical": .number(4)
    ])]))
    #expect(bar.store.customizationHistory.undoSteps.count == 1)

    // The group is yours now, so it stays under another theme.
    try bar.apply([ConfigurationEdit(action: .theme, properties: ["id": .string("clear")])])
    #expect(bar.groups()["time"] == "group")
}

@MainActor @Test func makingEveryThemeGroupYoursSplitsOthersByPositionAndPausesTheTheme() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"dot"},"widgets":[
      {"id":"time","type":"clock","position":"right"},
      {"id":"note","type":"text","text":"Note","position":"left"},
      {"id":"task","type":"text","text":"Task","position":"right"}
    ]}
    """#)
    defer { bar.close() }
    #expect(bar.groups() == ["time": "clock", "note": "others", "task": "others"])
    try bar.apply(try bar.grouping.adoptingAllThemeGroups())
    #expect(bar.groups() == ["time": "group", "note": "group-2", "task": "group-3"])
    #expect(bar.store.configuration?.themeMembers == false)
    #expect(try bar.fixture.document()["groups"] == .object([
        "group": .object(["name": .string("Clock")]),
        "group-2": .object(["name": .string("Others (Left)")]),
        "group-3": .object(["name": .string("Others (Right)")])
    ]))
    #expect(try themeEdits(bar, "Dot edits") == .object(["themeMembers": .bool(false)]))
    #expect(bar.store.customizationHistory.undoSteps.count == 1)
}

@MainActor @Test func onlyTheSelectedThemesGroupsCanBeMadeYoursAndNotWhileEditingAProfile() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"glass"},"groups":{"mine":{}},"profiles":[{"name":"night","configuration":{}}],
     "widgets":[{"id":"time","type":"clock","position":"right"},{"id":"note","type":"text","text":"Note","position":"right","group":"mine"}]}
    """#)
    defer { bar.close() }
    #expect(throws: CommandFailure.self) { try bar.grouping.adopting(group: "mine") }
    ConfigurationEditor(store: bar.store).editBar(for: "night")
    #expect(bar.store.customizationHistory.editingProfile == "night")
    #expect(throws: CommandFailure.self) { try bar.grouping.adopting(group: "time") }
}

// MARK: - Members, creating, fusing, merging and reordering

@MainActor @Test func editingMembersCanonicalizesTypesAndKeepsOthersAlone() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"glass"},"groups":{"mine":{}},"widgets":[{"id":"a","type":"clock","role":"time","position":"right"}]}
    """#)
    defer { bar.close() }
    try bar.apply(try bar.grouping.updatingMembers(of: "mine", to: [
        WidgetGroupMember(type: "aerospace", role: nil, id: nil), WidgetGroupMember(type: nil, role: nil, id: "  "),
        WidgetGroupMember(type: "workspaces", role: nil, id: nil), WidgetGroupMember(type: "clock", role: .time, id: " a ")
    ]))
    #expect(try bar.fixture.document()["groups"] == .object(["mine": .object(["members": .array([
        .object(["type": .string("workspaces")]), .object(["type": .string("clock"), "role": .string("time"), "id": .string("a")])
    ])])]))
    #expect(bar.groups() == ["a": "mine"])

    // A catch-all keeps the keys that narrow it, which the matcher applies.
    try bar.apply(try bar.grouping.updatingMembers(of: "mine", to: [WidgetGroupMember(type: "clock", role: nil, id: "a", others: true)]))
    #expect(bar.store.configuration?.groups["mine"]?.members == [WidgetGroupMember(type: "clock", role: nil, id: "a", others: true)])
    try bar.apply(try bar.grouping.updatingMembers(of: "mine", to: [WidgetGroupMember(type: nil, role: nil, id: nil, others: true)]))
    #expect(try bar.fixture.document()["groups"] == .object(["mine": .object(["members": .array([.object(["others": .bool(true)])])])]))

    try bar.apply(try bar.grouping.updatingMembers(of: "mine", to: []))
    #expect(try bar.fixture.document()["groups"] == .object(["mine": .object(["members": .array([])])]))

    #expect(throws: CommandFailure.self) {
        try bar.grouping.updatingMembers(of: "mine", to: [WidgetGroupMember(type: "sundial", role: nil, id: nil)])
    }
    #expect(throws: CommandFailure.self) { try bar.grouping.updatingMembers(of: "missing", to: []) }

    try bar.apply(try bar.grouping.updatingMembers(of: "time", to: [WidgetGroupMember(type: "clock", role: .time, id: nil)]))
    #expect(try themeEdits(bar, "Glass edits") == .object(["groups": .object(["time": .object(["members": .array([
        .object(["type": .string("clock"), "role": .string("time")])
    ])])])]))
}

@MainActor @Test func creatingFusingAndMergingGroupsAreOneUndoStepEach() throws {
    let bar = try GroupingFixture(row)
    defer { bar.close() }
    try bar.apply(try bar.grouping.creatingGroup(with: ["a", "d"]))
    #expect(bar.groups() == ["a": "group", "b": "-", "c": "-", "gap": "-", "d": "group", "e": "-"])
    #expect(bar.widgets.map(\.id) == ["a", "d", "b", "c", "gap", "e"])

    try bar.apply(try bar.grouping.fusing("e", with: "c"))
    #expect(bar.groups() == ["a": "group", "b": "-", "c": "group-2", "gap": "-", "d": "group", "e": "group-2"])
    #expect(bar.widgets.first { $0.id == "e" }?.position == .right)
    #expect(bar.widgets.map(\.id) == ["a", "d", "b", "c", "e", "gap"])

    try bar.apply(try bar.grouping.merging("group-2", into: "group"))
    #expect(bar.groups() == ["a": "group", "b": "-", "c": "group", "gap": "-", "d": "group", "e": "group"])
    #expect(bar.widgets.map(\.id) == ["a", "d", "c", "e", "b", "gap"])
    #expect(try bar.fixture.document()["groups"]?.decoded([String: ConfigurationValue].self).keys.sorted() == ["group"])
    #expect(bar.store.customizationHistory.undoSteps.count == 3)

    try bar.store.customizationHistory.undo()
    #expect(bar.groups()["c"] == "group-2")
    #expect(throws: CommandFailure.self) { try bar.grouping.fusing("a", with: "a") }
    #expect(throws: CommandFailure.self) { try bar.grouping.merging("group", into: "group") }
    #expect(throws: CommandFailure.self) { try bar.grouping.creatingGroup(with: ["gap"]) }
}

@MainActor @Test func joiningAThemesGroupFromAnotherPositionMovesTheWidgetInTheMainFile() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"glass"},"widgets":[
      {"id":"time","type":"clock","position":"right"},
      {"id":"note","type":"text","text":"Note","position":"left"}
    ]}
    """#)
    defer { bar.close() }
    try bar.apply(try bar.grouping.adding("note", to: "time"))
    #expect(bar.groups() == ["time": "time", "note": "time"])
    #expect(bar.widgets.first { $0.id == "note" }?.position == .right)
    #expect(try bar.fixture.document()["widgets"]?.decoded([[String: ConfigurationValue]].self).last?["position"] == .string("right"))
    #expect(try themeEdits(bar, "Glass edits") == .object(["widgetOverrides": .object(["note": .object(["group": .string("time")])])]))
}

@MainActor @Test func reorderingInsideAGroupTradesOnlyTheMembersPlaces() throws {
    let widgets = try JSONDecoder().decode(Configuration.self, from: Data(#"""
    {"groups":{"mine":{}},"widgets":[
      {"id":"a","type":"text","text":"A","position":"right","group":"mine"},
      {"id":"x","type":"text","text":"X","position":"right"},
      {"id":"b","type":"text","text":"B","position":"right","group":"mine"},
      {"id":"c","type":"text","text":"C","position":"right","group":"mine"}
    ]}
    """#.utf8))
    let groups = widgets.groups
    #expect(try WidgetPlacement.reordering("c", inGroup: "mine", before: "a", widgets: widgets.widgets, groups: groups)
            == [ConfigurationEdit(action: .reorder, ids: ["c", "x", "a", "b"])])
    #expect(try WidgetPlacement.reordering("a", inGroup: "mine", before: nil, widgets: widgets.widgets, groups: groups)
            == [ConfigurationEdit(action: .reorder, ids: ["b", "x", "c", "a"])])
    #expect(try WidgetPlacement.movingInGroup("c", by: -1, widgets: widgets.widgets, groups: groups)
            == [ConfigurationEdit(action: .reorder, ids: ["a", "x", "c", "b"])])
    #expect(try WidgetPlacement.movingInGroup("a", by: -5, widgets: widgets.widgets, groups: groups).isEmpty)
    #expect(throws: CommandFailure.self) {
        try WidgetPlacement.reordering("x", inGroup: "mine", before: nil, widgets: widgets.widgets, groups: groups)
    }
    #expect(throws: CommandFailure.self) { try WidgetPlacement.movingInGroup("x", by: 1, widgets: widgets.widgets, groups: groups) }
}

@Test func reorderingInsideAGroupWithAPillInEachPositionStaysInThatPill() throws {
    let config = try JSONDecoder().decode(Configuration.self, from: Data(#"""
    {"groups":{"more":{"members":[{"others":true}]}},"widgets":[
      {"id":"note","type":"text","text":"Note","position":"left"},
      {"id":"song","type":"text","text":"Song","position":"right"},
      {"id":"task","type":"text","text":"Task","position":"left"},
      {"id":"far","type":"text","text":"Far","position":"right"}
    ]}
    """#.utf8))
    #expect(try WidgetPlacement.reordering("task", inGroup: "more", before: "note", widgets: config.widgets, groups: config.groups)
            == [ConfigurationEdit(action: .reorder, ids: ["task", "song", "note", "far"])])
    #expect(try WidgetPlacement.movingInGroup("far", by: -1, widgets: config.widgets, groups: config.groups)
            == [ConfigurationEdit(action: .reorder, ids: ["note", "far", "task", "song"])])
}

@MainActor @Test func reorderingInsideAGroupOnAScreenWithItsOwnLayoutChangesOnlyThatLayout() throws {
    let bar = try GroupingFixture(#"""
    {"groups":{"mine":{}},"screens":{"monitor":{"layout":{"right":["a","b","c"]}}},"widgets":[
      {"id":"a","type":"text","text":"A","position":"right","group":"mine"},
      {"id":"b","type":"text","text":"B","position":"right","group":"mine"},
      {"id":"c","type":"text","text":"C","position":"right","group":"mine"}
    ]}
    """#)
    defer { bar.close() }
    let setup = WidgetSetup(store: bar.store)
    try bar.apply(try setup.editsReordering("c", inGroup: "mine", before: "a", on: .monitor))
    #expect(bar.store.configuration?.onScreen(.monitor).widgets.map(\.id) == ["c", "a", "b"])
    #expect(bar.widgets.map(\.id) == ["a", "b", "c"])
    try bar.apply(try setup.editsMovingInGroup("c", by: 1, on: .monitor))
    #expect(bar.store.configuration?.onScreen(.monitor).widgets.map(\.id) == ["a", "c", "b"])
    try bar.apply(try setup.editsReordering("a", inGroup: "mine", before: nil))
    #expect(bar.widgets.map(\.id) == ["b", "c", "a"])
}

@MainActor @Test func whenTheFirstMemberLeavesThePillKeepsItsPlace() throws {
    let bar = try GroupingFixture(#"""
    {"groups":{"mine":{}},"widgets":[
      {"id":"a","type":"text","text":"A","position":"right","group":"mine"},
      {"id":"x","type":"text","text":"X","position":"right"},
      {"id":"b","type":"text","text":"B","position":"right","group":"mine"},
      {"id":"c","type":"text","text":"C","position":"right","group":"mine"}
    ]}
    """#)
    defer { bar.close() }
    try bar.apply(try bar.grouping.leaving("a"))
    #expect(bar.widgets.map(\.id) == ["a", "b", "x", "c"])
    #expect(BarUnit.make(widgets: bar.widgets, groups: bar.store.configuration!.groups).map(\.id)
            == ["widget:a", "group:mine", "widget:x"])
    // A member that isn't the first leaves the order alone.
    try bar.apply(try bar.grouping.leaving("c"))
    #expect(bar.widgets.map(\.id) == ["a", "b", "x", "c"])
}

// MARK: - Moving a widget that's already in a group

@MainActor @Test func aWidgetPinnedToAThemesGroupLeavesItForAGroupOfYourOwn() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"glass"},"groups":{"mine":{}},"widgets":[
      {"id":"time","type":"clock","position":"right"},
      {"id":"note","type":"text","text":"Note","position":"right"},
      {"id":"x","type":"text","text":"X","position":"right"},
      {"id":"y","type":"text","text":"Y","position":"left","group":"mine"}
    ]}
    """#)
    defer { bar.close() }
    try bar.apply(try bar.grouping.adding("note", to: "time"))
    #expect(bar.groups()["note"] == "time")

    try bar.apply(try bar.grouping.adding("note", to: "mine"))
    #expect(bar.groups() == ["time": "time", "note": "mine", "x": "-", "y": "mine"])
    #expect(bar.widgets.first { $0.id == "note" }?.position == .left)
    #expect(try themeEdits(bar, "Glass edits") == nil)
    try bar.apply([ConfigurationEdit(action: .theme, properties: ["id": .string("clear")])])
    #expect(bar.groups() == ["time": "-", "note": "mine", "x": "-", "y": "mine"])
}

@MainActor @Test func fusingOrGroupingAWidgetPinnedToAThemesGroupTakesItOut() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"glass"},"widgets":[
      {"id":"time","type":"clock","position":"right"},
      {"id":"note","type":"text","text":"Note","position":"right"},
      {"id":"x","type":"text","text":"X","position":"right"}
    ]}
    """#)
    defer { bar.close() }
    try bar.apply(try bar.grouping.adding("note", to: "time"))
    try bar.apply(try bar.grouping.fusing("note", with: "x"))
    #expect(bar.groups() == ["time": "time", "note": "group", "x": "group"])
    #expect(try themeEdits(bar, "Glass edits") == nil)

    try bar.store.customizationHistory.undo()
    try bar.apply(try bar.grouping.creatingGroup(with: ["x", "note"]))
    #expect(bar.groups() == ["time": "time", "note": "group", "x": "group"])
    #expect(try themeEdits(bar, "Glass edits") == nil)
}

@MainActor @Test func aWidgetOfYourGroupThatJoinsAThemesGroupElsewhereLeavesYoursUnderEveryTheme() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"glass"},"groups":{"mine":{}},"widgets":[
      {"id":"time","type":"clock","position":"right"},
      {"id":"a","type":"text","text":"A","position":"left","group":"mine"},
      {"id":"b","type":"text","text":"B","position":"left","group":"mine"}
    ]}
    """#)
    defer { bar.close() }
    try bar.apply(try bar.grouping.adding("b", to: "time"))
    #expect(bar.groups() == ["time": "time", "a": "mine", "b": "time"])
    #expect(bar.widgets.first { $0.id == "b" }?.position == .right)

    try bar.apply([ConfigurationEdit(action: .theme, properties: ["id": .string("clear")])])
    #expect(bar.store.configurationError == nil)
    #expect(bar.groups() == ["time": "-", "a": "mine", "b": "-"])
}

@MainActor @Test func mergingMovesOnlyTheDraggedPillIntoThePillDroppedOn() throws {
    let bar = try GroupingFixture(#"""
    {"groups":{"rest":{"members":[{"others":true}]},"pair":{},"clk":{}},"widgets":[
      {"id":"n","type":"text","text":"N","position":"left"},
      {"id":"w","type":"text","text":"W","position":"left","group":"pair"},
      {"id":"v","type":"text","text":"V","position":"left","group":"pair"},
      {"id":"t","type":"text","text":"T","position":"right"},
      {"id":"c","type":"clock","position":"right","group":"clk"}
    ]}
    """#)
    defer { bar.close() }
    #expect(bar.groups() == ["n": "rest", "w": "pair", "v": "pair", "t": "rest", "c": "clk"])

    // The right pill of a group with one in each position merges alone.
    try bar.apply(try bar.grouping.merging("rest", from: .right, into: "clk", at: .right))
    #expect(bar.groups() == ["n": "rest", "w": "pair", "v": "pair", "t": "clk", "c": "clk"])
    #expect(bar.widgets.first { $0.id == "n" }?.position == .left)

    // A pill dropped on one of those pills joins that one, in its position.
    try bar.apply(try bar.grouping.merging("pair", from: .left, into: "rest", at: .right))
    #expect(bar.groups()["w"] == "rest")
    #expect(bar.widgets.filter { ["w", "v"].contains($0.id) }.map(\.position) == [.right, .right])
}

@MainActor @Test func theThemesGroupingPausedThroughATokenPausesAndResumes() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"glass"},"tokens":{"grouping":false},"themeMembers":"@token.grouping",
     "widgets":[{"id":"time","type":"clock","position":"right"}]}
    """#)
    defer { bar.close() }
    #expect(bar.store.configurationError == nil)
    #expect(bar.store.configuration?.themeMembers == false)
    #expect(bar.groups() == ["time": "-"])

    try bar.apply(try bar.grouping.settingThemeMembers(true))
    #expect(bar.store.configuration?.themeMembers == true)
    #expect(bar.groups() == ["time": "time"])
}

@MainActor @Test func aWidgetOfYourGroupDroppedInAThemesCatchAllPillElsewhereLeavesYoursUnderEveryTheme() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"dot"},"groups":{"mine":{}},"widgets":[
      {"id":"a","type":"text","text":"A","position":"left","group":"mine"},
      {"id":"b","type":"text","text":"B","position":"left","group":"mine"},
      {"id":"note","type":"text","text":"Note","position":"right"}
    ]}
    """#)
    defer { bar.close() }
    #expect(bar.groups() == ["a": "mine", "b": "mine", "note": "others"])
    let editor = ConfigurationEditor(store: bar.store)
    editor.joinAndPlace("b", group: "others", at: .right, before: nil, on: .laptop)
    #expect(editor.error == nil)
    #expect(bar.groups() == ["a": "mine", "b": "others", "note": "others"])
    #expect(bar.widgets.first { $0.id == "b" }?.position == .right)

    try bar.apply([ConfigurationEdit(action: .theme, properties: ["id": .string("clear")])])
    #expect(bar.store.configurationError == nil)
    #expect(bar.groups() == ["a": "mine", "b": "-", "note": "-"])
}

@MainActor @Test func groupingWidgetsPinnedToAThemesGroupLeavesNoEmptyThemeEdits() throws {
    let bar = try GroupingFixture(#"""
    {"theme":{"id":"glass"},"widgets":[
      {"id":"time","type":"clock","position":"right"},
      {"id":"note","type":"text","text":"Note","position":"right"},
      {"id":"x","type":"text","text":"X","position":"right"}
    ]}
    """#)
    defer { bar.close() }
    try bar.apply(try bar.grouping.adding("note", to: "time"))
    try bar.apply(try bar.grouping.adding("x", to: "time"))
    #expect(bar.groups() == ["time": "time", "note": "time", "x": "time"])

    try bar.apply(try bar.grouping.creatingGroup(with: ["note", "x"]))
    #expect(bar.groups() == ["time": "time", "note": "group", "x": "group"])
    #expect(try bar.fixture.document()["profiles"] == nil)
}

@MainActor @Test func whilePausedYourOwnMembersOfAThemesGroupAreYoursToBreakOutOf() throws {
    let bar = try GroupingFixture(#"{"widgets":[]}"#)
    defer { bar.close() }
    // The theme's profile sets the members again, after your file.
    _ = try bar.fixture.theme(#"""
    {"groups":{"pill":{"members":[{"type":"clock"}]}},
     "profiles":[{"name":"again","configuration":{"groups":{"pill":{"members":[{"type":"clock"}]}}}}]}
    """#)
    try bar.fixture.write(#"""
    {"theme":{"id":"test-theme","version":"1"},"themeMembers":false,"groups":{"pill":{"members":[{"id":"note"}]}},"widgets":[
      {"id":"time","type":"clock","position":"right"},
      {"id":"note","type":"text","text":"Note","position":"right"}
    ]}
    """#, to: bar.fixture.url)
    bar.store.configurationStore.reloadConfiguration()
    #expect(bar.store.configurationError == nil)
    #expect(bar.groups() == ["time": "-", "note": "pill"])

    try bar.apply(try bar.grouping.breakingOut("note"))
    #expect(bar.groups()["note"] == "-")
    #expect(try bar.fixture.document()["profiles"] == nil)
    #expect(try bar.fixture.document()["widgets"]?.decoded([[String: ConfigurationValue]].self).last?["autoGroup"] == .bool(false))
}
