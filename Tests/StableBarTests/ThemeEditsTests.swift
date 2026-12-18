import Foundation
import Testing
@testable import StableBar

@MainActor
struct ThemeEditsTests {
    private func editor(_ json: String, theme: String = #"{"defaults":{"fontSize":12,"cornerRadius":10}}"#)
        async throws -> (ThemeGalleryFixture, BarStore, ConfigurationEditor) {
        let fixture = try ThemeGalleryFixture(json)
        _ = try fixture.theme(theme)
        let store = try fixture.store()
        store.configurationStore.reloadConfiguration()
        let editor = ConfigurationEditor(store: store)
        await editor.gallery.refresh()
        return (fixture, store, editor)
    }

    private func profiles(_ fixture: ThemeGalleryFixture) throws -> [[String: ConfigurationValue]] {
        try fixture.document()["profiles"]?.decoded([[String: ConfigurationValue]].self) ?? []
    }

    @Test func settingsSavesTheLookAsAnEditOfTheSelectedThemeAndTheRestInTheMainFile() async throws {
        let (fixture, store, editor) = try await editor(#"""
        {"theme":{"id":"test-theme","version":"1"},"widgets":[{"id":"clock","type":"clock","position":"right"}]}
        """#)
        defer { fixture.close(); store.stop() }

        editor.changeLook(ConfigurationEdit(action: .defaults, properties: ["fontSize": .number(14)]))
        editor.changeLook(ConfigurationEdit(action: .bar, properties: ["height": .number(30), "position": .string("bottom")]))
        editor.changeLook(ConfigurationEdit(action: .tokens, properties: ["accent": .string("#ff0000"), "header": .string("x")]))
        editor.set(["style": .object(["foreground": .string("#00ff00")]), "format": .string("HH:mm")], for: "clock")
        try editor.history.flush()

        let document = try fixture.document()
        #expect(try profiles(fixture) == [[
            "name": .string("Test theme edits"), "when": .object(["theme": .string("test-theme")]),
            "configuration": .object([
                "defaults": .object(["fontSize": .number(14)]), "bar": .object(["height": .number(30)]),
                "tokens": .object(["accent": .string("#ff0000")]),
                "widgetOverrides": .object(["clock": .object(["style": .object(["foreground": .string("#00ff00")])])])
            ])
        ]])
        #expect(document["bar"] == .object(["position": .string("bottom")]))
        #expect(document["tokens"] == .object(["header": .string("x")]))
        #expect(try document["widgets"]?.decoded([[String: ConfigurationValue]].self).first?["format"] == .string("HH:mm"))
        #expect(store.configuration?.defaults.fontSize == 14)
        #expect(store.configuration?.widgets.first?.style.foreground == HexColor(0x00ff00ff))
        editor.gallery.configurationChanged()
        #expect(editor.gallery.edits.changes.map(\.title) == ["Height", "Text size", "Accent", "Text color"])
        #expect(editor.gallery.edits.changes.last?.section == "clock")
        #expect(editor.error == nil)
    }

    @Test func editsOfOneScreenOrOfAProfileStayWhereTheyWere() async throws {
        let (fixture, store, editor) = try await editor(#"""
        {"theme":{"id":"test-theme","version":"1"},"widgets":[],"profiles":[{"name":"work","configuration":{}}]}
        """#)
        defer { fixture.close(); store.stop() }

        editor.changeLook(ConfigurationEdit(action: .screens, properties: ["laptop": .object(["defaults": .object(["fontSize": .number(9)])])]))
        editor.editBar(for: "work")
        editor.changeLook(ConfigurationEdit(action: .defaults, properties: ["fontSize": .number(16)]))
        try editor.history.flush()

        let document = try fixture.document()
        #expect(document["screens"] == .object(["laptop": .object(["defaults": .object(["fontSize": .number(9)])])]))
        #expect(try profiles(fixture).map { $0["name"] } == [.string("work")])
        #expect(try profiles(fixture).first?["configuration"] == .object(["defaults": .object(["fontSize": .number(16)])]))
    }

    @Test func aThemesEditsStayWithItWhenAnotherThemeIsChosenAndWhileAProfileIsPinned() async throws {
        let (fixture, store, editor) = try await editor(#"""
        {"theme":{"id":"test-theme","version":"1"},"widgets":[],"profiles":[{"name":"work","configuration":{"bar":{"spacing":3}}}],
         "profile":"work"}
        """#)
        defer { fixture.close(); store.stop() }
        editor.changeLook(ConfigurationEdit(action: .defaults, properties: ["fontSize": .number(14)]))
        try editor.history.flush()
        #expect(store.activeProfiles == ["work", "Test theme edits"])
        #expect(store.configuration?.defaults.fontSize == 14)

        let glass = try #require(editor.gallery.choices.first { $0.key == "glass" })
        try store.configurationStore.applyTheme(glass)
        #expect(store.configuration?.defaults.fontSize == 13)
        let theme = try #require(editor.gallery.choices.first { $0.manifest.id == "test-theme" })
        try store.configurationStore.applyTheme(theme)
        #expect(store.configuration?.defaults.fontSize == 14)
    }

    @Test func aPairIsOneChangeAndOnlyTheLookOfTheMainFileAppliesToEveryTheme() throws {
        let main = try JSONDecoder().decode([String: ConfigurationValue].self, from: Data(#"""
        {"tokens":{"accent":{"light":"#111111","dark":"#222222"},"header":"Bearer x","brand":"#333333"},
         "defaults":{"foreground":{"light":"@token.text","dark":"#00ff00"},"background":{"gradient":{"colors":["#000000","#ffffff"]}}},
         "bar":{"height":30,"position":"bottom","appearance":"dark","style":{"cornerRadius":4}},
         "groups":{"pill":{},"chip":{"style":{"background":"@token.accent"}},"pair":{"members":[{"type":"clock"}]}},
         "widgets":[{"id":"clock","type":"clock","style":{"foreground":"#ff0000"}}],
         "widgetOverrides":{"battery":{"style":{"fontSize":9}}},
         "profiles":[{"name":"Mine","when":{"theme":"leman"},"configuration":{
           "defaults":{"cornerRadius":12},"widgetOverrides":{"clock":{"background":"#000000","format":"HH"}}}}]}
        """#.utf8))
        let theme = try JSONDecoder().decode([String: ConfigurationValue].self, from: Data(#"""
        {"tokens":{"brand":"#444444"},"defaults":{"cornerRadius":10}}
        """#.utf8))

        let edits = ThemeEdits(main: main, themeID: "leman", theme: theme, names: ["clock": "Clock"])

        #expect(edits.profile == "Mine")
        #expect(edits.changes.map(\.path) == [["defaults", "cornerRadius"], ["widgetOverrides", "clock", "background"]])
        #expect(edits.changes.first?.themeValue == .number(10))
        #expect(edits.everyTheme.map(\.title) == [
            "Height", "Corner radius", "Background", "Text color", "Chip group: background", "Pair group: members", "Accent", "Brand"
        ])
        #expect(ThemeEdits(main: main, themeID: "nord").changes.isEmpty)
        #expect(ThemeEdits.editedThemes(in: main) == ["leman"])
    }

    @Test func revertRemovesTheThemesEditsAndItsProfileOnceNothingElseIsLeft() async throws {
        let (fixture, store, editor) = try await editor(#"""
        {"theme":{"id":"test-theme","version":"1"},"widgets":[],"bar":{"margin":8},
         "profiles":[{"name":"Test theme edits","when":{"theme":"test-theme"},
                      "configuration":{"defaults":{"fontSize":14},"bar":{"height":30}}}]}
        """#)
        defer { fixture.close(); store.stop() }
        let edits = editor.gallery.edits
        #expect(edits.changes.count == 2)
        #expect(edits.everyTheme.map(\.path) == [["bar", "margin"]])

        editor.change(try #require(edits.removal(of: [edits.changes[0]])))
        #expect(try profiles(fixture).count == 1)
        let property = store.propertySources(path: "defaults", key: "fontSize", values: [:])
        try store.removePropertySource(try #require(property.saved))
        #expect(try profiles(fixture).isEmpty)
        #expect(try fixture.document()["bar"] == .object(["margin": .number(8)]))
        #expect(store.configuration?.defaults.fontSize == 12)

        editor.undo()
        editor.undo()
        editor.gallery.configurationChanged()
        editor.change(try #require(editor.gallery.edits.revertEdit))
        #expect(try profiles(fixture).isEmpty)
        #expect(editor.error == nil)
    }

    @Test func aValueMovesBetweenTheThemeAndEveryTheme() async throws {
        let (fixture, store, editor) = try await editor(#"""
        {"theme":{"id":"test-theme","version":"1"},"widgets":[],"defaults":{"fontSize":15}}
        """#)
        defer { fixture.close(); store.stop() }
        var edits = editor.gallery.edits
        editor.change(edits.keepingWithTheme(edits.everyTheme, theme: "Test theme"))
        #expect(try fixture.document()["defaults"] == nil)
        #expect(try profiles(fixture).first?["configuration"] == .object(["defaults": .object(["fontSize": .number(15)])]))
        #expect(store.configuration?.defaults.fontSize == 15)

        editor.gallery.configurationChanged()
        edits = editor.gallery.edits
        editor.change(try edits.applyingToEveryTheme(try #require(edits.changes.first), themes: editor.gallery.choices, store: store.configurationStore))
        #expect(try fixture.document()["defaults"] == .object(["fontSize": .number(15)]))
        #expect(try profiles(fixture).isEmpty)
        #expect(store.customizationHistory.undoSteps.count == 2)
    }

    @Test func resettingAWidgetClearsItsEditsOfEveryTheme() async throws {
        let (fixture, store, editor) = try await editor(#"""
        {"theme":{"id":"test-theme","version":"1"},"widgets":[{"id":"clock","type":"clock","position":"right","style":{"fontSize":20}}],
         "profiles":[{"name":"A","when":{"theme":"test-theme"},"configuration":{"widgetOverrides":{"clock":{"style":{"fontSize":9}}}}},
                     {"name":"B","when":{"theme":"nord"},
                      "configuration":{"defaults":{"cornerRadius":3},"widgetOverrides":{"clock":{"background":"#000000"}}}}]}
        """#)
        defer { fixture.close(); store.stop() }
        let clock = try #require(store.configuration?.widgets.first)
        #expect(editor.ownStyle(of: clock) == (everyTheme: 1, onTheme: 1))

        editor.reset(clock)

        #expect(try profiles(fixture).map { $0["name"] } == [.string("B")])
        #expect(try profiles(fixture).first?["configuration"] == .object(["defaults": .object(["cornerRadius": .number(3)])]))
        #expect(try fixture.document()["widgets"]?.decoded([[String: ConfigurationValue]].self).first?["style"] == nil)
        #expect(store.customizationHistory.undoSteps.count == 1)
    }

    @Test func colorsInAWidgetsOwnLayoutAreItsOwnStyleAndResetStyleRemovesOnlyThem() async throws {
        let (fixture, store, editor) = try await editor(#"""
        {"theme":{"id":"test-theme","version":"1"},"widgets":[{"id":"date","type":"clock","position":"right","style":{"fontSize":13},
          "layout":{"type":"row","style":{"spacing":2,"background":{"light":"#ffffff","dark":"#000000"}},"children":[
            {"type":"field","field":"date","style":{"foreground":"@token.track","fontWeight":"bold"}},
            {"type":"field","field":"time","style":{"states":{"hover":{"foreground":"#ff0000"}}}}]}}]}
        """#)
        defer { fixture.close(); store.stop() }
        let date = try #require(store.configuration?.widgets.first)
        #expect(editor.ownStyle(of: date) == (everyTheme: 4, onTheme: 0))

        editor.resetStyle(of: date)

        let widget = try #require(try fixture.document()["widgets"]?.decoded([[String: ConfigurationValue]].self).first)
        #expect(widget["style"] == nil)
        #expect(widget["layout"] == .object(["type": .string("row"), "style": .object(["spacing": .number(2)]), "children": .array([
            .object(["type": .string("field"), "field": .string("date"), "style": .object(["fontWeight": .string("bold")])]),
            .object(["type": .string("field"), "field": .string("time")])
        ])]))
        #expect(store.customizationHistory.undoSteps.count == 1)
    }

    @Test func resetStyleTakesTheColorsOutOfALayoutThatAnOverrideChanges() async throws {
        let (fixture, store, editor) = try await editor(#"""
        {"theme":{"id":"test-theme","version":"1"},
         "widgets":[{"id":"date","type":"clock","position":"right","layout":{"type":"field","field":"text","style":{"fontWeight":"bold"}}}],
         "widgetOverrides":{"date":{"layout":{"style":{"foreground":"#ff0000"}}}}}
        """#)
        defer { fixture.close(); store.stop() }
        let date = try #require(store.configuration?.widgets.first)
        #expect(editor.ownStyle(of: date) == (everyTheme: 1, onTheme: 0))

        editor.resetStyle(of: date)

        let document = try fixture.document()
        #expect(document["widgetOverrides"] == nil)
        #expect(try document["widgets"]?.decoded([[String: ConfigurationValue]].self).first?["layout"]
                == .object(["type": .string("field"), "field": .string("text"), "style": .object(["fontWeight": .string("bold")])]))
        #expect(store.customizationHistory.undoSteps.count == 1)
    }

    @Test func resetStyleLeavesTheLayoutOfAWidgetProfilesDefine() async throws {
        let layout = #"{"type":"field","field":"text","style":{"fontWeight":"bold"}}"#
        let (fixture, store, editor) = try await editor(#"""
        {"theme":{"id":"test-theme","version":"1"},"widgets":[],
         "profiles":[{"name":"Light","when":{"appearance":"light"},"configuration":{"widgets":[
                        {"id":"date","type":"clock","position":"right","layout":\#(layout)}]}},
                     {"name":"Dark","when":{"appearance":"dark"},"configuration":{"widgets":[
                        {"id":"date","type":"clock","position":"left","layout":\#(layout)}]}}],
         "widgetOverrides":{"date":{"layout":{"style":{"foreground":"#ff0000","spacing":2}}}}}
        """#)
        defer { fixture.close(); store.stop() }
        let before = try fixture.document()
        let date = try #require(store.configuration?.widgets.first)
        #expect(editor.ownStyle(of: date) == (everyTheme: 0, onTheme: 0))

        editor.resetStyle(of: date)

        #expect(try fixture.document()["widgetOverrides"] == before["widgetOverrides"])
        #expect(try fixture.document()["profiles"] == before["profiles"])
    }

    @Test func aLayoutSettingsOffersKeepsItsColorsAndIsNoOwnStyle() async throws {
        let layout = String(decoding: try JSONEncoder().encode(WidgetLayoutChoice.countdownAndJoin.layout), as: UTF8.self)
        let (fixture, store, editor) = try await editor(#"""
        {"theme":{"id":"test-theme","version":"1"},"widgets":[{"id":"meeting","type":"clock","position":"right","layout":\#(layout)}]}
        """#)
        defer { fixture.close(); store.stop() }
        let meeting = try #require(store.configuration?.widgets.first)
        #expect(editor.ownStyle(of: meeting) == (everyTheme: 0, onTheme: 0))

        editor.resetStyle(of: meeting)
        #expect(try fixture.document()["widgets"]?.decoded([[String: ConfigurationValue]].self).first?["layout"]
                == WidgetLayoutChoice.countdownAndJoin.layout)
    }

    @Test func aWidgetJoiningTheThemesGroupIsAnEditButNotAStyleAndEveryThemeGetsTheGroup() async throws {
        let (fixture, store, editor) = try await editor(#"""
        {"theme":{"id":"test-theme","version":"1"},"widgets":[{"id":"clock","type":"clock","position":"right"}],
         "profiles":[{"name":"Test theme edits","when":{"theme":"test-theme"},
                      "configuration":{"widgetOverrides":{"clock":{"group":"pill"}}}}]}
        """#, theme: #"{"groups":{"pill":{}}}"#)
        defer { fixture.close(); store.stop() }
        let edits = editor.gallery.edits
        #expect(edits.changes.map(\.title) == ["Group"])
        #expect(editor.ownStyle(of: try #require(store.configuration?.widgets.first)) == (everyTheme: 0, onTheme: 0))

        editor.change(try edits.applyingToEveryTheme(try #require(edits.changes.first), themes: editor.gallery.choices, store: store.configurationStore))
        #expect(try profiles(fixture).isEmpty)
        #expect(try fixture.document()["groups"] == .object(["pill": .object([:])]))
        try store.configurationStore.applyTheme(try #require(editor.gallery.choices.first { $0.key == "glass" }))
        #expect(store.configurationError == nil)
        #expect(store.configuration?.widgets.first?.group == "pill")
    }

    /// The clock stays on the right, or a profile for this theme only puts it beside the note.
    @Test(arguments: [#"{}"#, #"{"widgetOverrides":{"clock":{"position":"left"}}}"#])
    func aWidgetJoinsTheThemesGroupUnderEveryThemeOnlyBesideItsOtherMembers(themeOnly: String) async throws {
        let (fixture, store, editor) = try await editor(#"""
        {"theme":{"id":"test-theme","version":"1"},"groups":{"pill":{}},
         "widgets":[{"id":"note","type":"text","text":"Hi","position":"left","group":"pill"},
                    {"id":"clock","type":"clock","position":"right"}],
         "profiles":[{"name":"Test theme edits","when":{"theme":"test-theme"},
                      "configuration":{"widgetOverrides":{"clock":{"group":"pill"}}}},
                     {"name":"Left clock","when":{"theme":"test-theme"},"configuration":\#(themeOnly)}]}
        """#, theme: #"{"groups":{"pill":{"members":[{"others":true}]}}}"#)
        defer { fixture.close(); store.stop() }
        let edits = editor.gallery.edits

        #expect(throws: CommandFailure.self) {
            try edits.applyingToEveryTheme(try #require(edits.changes.first), themes: editor.gallery.choices, store: store.configurationStore)
        }
    }

    @Test func aWidgetJoinsUnderEveryThemeAGroupTheMainFileLetsHoldWidgetsInSeveralPositions() async throws {
        let (fixture, store, editor) = try await editor(#"""
        {"theme":{"id":"test-theme","version":"1"},"groups":{"pill":{"members":[{"others":true}]}},
         "widgets":[{"id":"note","type":"text","text":"Hi","position":"left","group":"pill"},
                    {"id":"clock","type":"clock","position":"right"}],
         "profiles":[{"name":"Test theme edits","when":{"theme":"test-theme"},
                      "configuration":{"widgetOverrides":{"clock":{"group":"pill"}}}}]}
        """#)
        defer { fixture.close(); store.stop() }
        let edits = editor.gallery.edits

        editor.change(try edits.applyingToEveryTheme(try #require(edits.changes.first), themes: editor.gallery.choices, store: store.configurationStore))
        #expect(editor.error == nil)
        #expect(try profiles(fixture).isEmpty)
        #expect(store.configuration?.widgets.map(\.group) == ["pill", "pill"])
    }

    @Test func savingAThemeUnderItsOwnNameKeepsItsWidgetEdits() async throws {
        let (fixture, store, editor) = try await editor(#"""
        {"theme":{"id":"test-theme","version":"1"},"widgets":[{"id":"clock","type":"clock","position":"right"}],
         "profiles":[{"name":"Test theme edits","when":{"theme":"test-theme"},
                      "configuration":{"defaults":{"fontSize":14},"widgetOverrides":{"clock":{"background":"#000000"}}}}]}
        """#)
        defer { fixture.close(); store.stop() }

        await editor.gallery.save(try #require(editor.gallery.selectedChoice), as: "Test theme")

        #expect(editor.gallery.selectedKey == "test-theme/1.0.0")
        #expect(try profiles(fixture) == [[
            "name": .string("Test theme edits"), "when": .object(["theme": .string("test-theme")]),
            "configuration": .object(["widgetOverrides": .object(["clock": .object(["background": .string("#000000")])])])
        ]])
    }

    @Test func savingAThemeLeavesAnotherProfileWithItsEditsName() async throws {
        let (fixture, store, editor) = try await editor(#"""
        {"theme":{"id":"test-theme","version":"1"},"widgets":[{"id":"clock","type":"clock","position":"right"}],
         "profiles":[{"name":"Mine edits","when":{"appearance":"dark"},"configuration":{}},
                     {"name":"Test theme edits","when":{"theme":"test-theme"},
                      "configuration":{"widgetOverrides":{"clock":{"background":"#000000"}}}}]}
        """#)
        defer { fixture.close(); store.stop() }

        await editor.gallery.save(try #require(editor.gallery.selectedChoice), as: "Mine")

        #expect(try profiles(fixture) == [
            ["name": .string("Mine edits"), "when": .object(["appearance": .string("dark")]), "configuration": .object([:])],
            ["name": .string("Mine edits 2"), "when": .object(["theme": .string("mine")]),
             "configuration": .object(["widgetOverrides": .object(["clock": .object(["background": .string("#000000")])])])]
        ])
    }

    @Test func groupingValuesAreEditsOfTheThemeWithTheirOwnTitles() throws {
        let main = try JSONDecoder().decode([String: ConfigurationValue].self, from: Data(#"""
        {"themeMembers":false,"profiles":[{"name":"Glass edits","when":{"theme":"glass"},"configuration":{
          "themeMembers":true,"bar":{"height":30},
          "groups":{"time":{"members":[{"type":"clock","role":"time"}]}},
          "widgetOverrides":{"clock":{"autoGroup":false,"group":"time"}}}}]}
        """#.utf8))
        let edits = ThemeEdits(main: main, themeID: "glass", names: ["clock": "Clock"])
        let byPath = Dictionary(uniqueKeysWithValues: edits.changes.map { ($0.path, $0) })
        let pause = try #require(byPath[["themeMembers"]])
        let autoGroup = try #require(byPath[["widgetOverrides", "clock", "autoGroup"]])
        #expect((pause.section, pause.title) == ("Groups", "Theme auto-grouping"))
        #expect((autoGroup.section, autoGroup.title) == ("Clock", "Theme grouping"))
        #expect(byPath[["widgetOverrides", "clock", "group"]] != nil)
        #expect(byPath[["groups", "time", "members"]] != nil)
        #expect(edits.everyTheme.map(\.path) == [["themeMembers"]])
        #expect(ThemeEdits.editedThemes(in: main) == ["glass"])
        // A theme's profile that pauses its grouping and nothing else still counts as edits of it.
        let onlyPause = try JSONDecoder().decode([String: ConfigurationValue].self, from: Data(#"""
        {"profiles":[{"name":"Dot edits","when":{"theme":"dot"},"configuration":{"themeMembers":false}},
                     {"name":"Nord edits","when":{"theme":"nord"},"configuration":{"widgetOverrides":{"clock":{"autoGroup":false}}}}]}
        """#.utf8))
        #expect(ThemeEdits.editedThemes(in: onlyPause) == ["dot", "nord"])

        let setting = pause.setting(profile: "Glass edits", themeID: "glass")
        #expect(setting.action == .themeMembers)
        #expect(setting.properties == ["themeMembers": .bool(true)])
        var ids: [String] = []
        let everyTheme = try edits.everyTheme[0].setting().applying(to: [:], widgetIDs: &ids)
        #expect(everyTheme == ["themeMembers": .bool(false)])
        #expect(try edits.everyTheme[0].removal.applying(to: everyTheme, widgetIDs: &ids) == [:])

        let removal = try #require(edits.removal(of: [pause, autoGroup]))
        let removed = try removal.applying(to: main, widgetIDs: &ids)
        #expect(try removed["profiles"]?.decoded([[String: ConfigurationValue]].self).first?["configuration"] == .object([
            "bar": .object(["height": .number(30)]),
            "groups": .object(["time": .object(["members": .array([.object(["type": .string("clock"), "role": .string("time")])])])]),
            "widgetOverrides": .object(["clock": .object(["group": .string("time")])])
        ]))
        #expect(removed["themeMembers"] == .bool(false))
    }

    @Test func pausingTheThemesGroupingInSettingsIsAnEditOfTheTheme() async throws {
        let (fixture, store, editor) = try await editor(#"""
        {"theme":{"id":"test-theme","version":"1"},"widgets":[{"id":"clock","type":"clock","position":"right"}]}
        """#, theme: #"{"groups":{"pill":{"members":[{"type":"clock"}]}}}"#)
        defer { fixture.close(); store.stop() }
        #expect(store.configuration?.widgets.first?.group == "pill")

        editor.changeLook(ConfigurationEdit(action: .themeMembers, properties: ["themeMembers": .bool(false)]))
        try editor.history.flush()
        #expect(store.configuration?.widgets.first?.group == nil)
        #expect(try fixture.document()["themeMembers"] == nil)
        #expect(try profiles(fixture) == [[
            "name": .string("Test theme edits"), "when": .object(["theme": .string("test-theme")]),
            "configuration": .object(["themeMembers": .bool(false)])
        ]])
        editor.gallery.configurationChanged()
        #expect(editor.gallery.edits.changes.map(\.title) == ["Theme auto-grouping"])

        editor.changeLook(ConfigurationEdit(action: .unset, properties: ["themeMembers": .null]))
        try editor.history.flush()
        #expect(store.configuration?.widgets.first?.group == "pill")
        #expect(try fixture.document()["themeMembers"] == nil)
        #expect(try profiles(fixture).first?["configuration"] ?? .object([:]) == .object([:]))
    }

    @Test func thePauseMovesBetweenTheThemeAndEveryTheme() async throws {
        let (fixture, store, editor) = try await editor(#"""
        {"theme":{"id":"test-theme","version":"1"},"themeMembers":false,"widgets":[{"id":"clock","type":"clock","position":"right"}]}
        """#, theme: #"{"groups":{"pill":{"members":[{"type":"clock"}]}}}"#)
        defer { fixture.close(); store.stop() }
        let everyTheme = editor.gallery.edits.everyTheme
        #expect(everyTheme.map(\.path) == [["themeMembers"]])

        editor.change(editor.gallery.edits.keepingWithTheme(everyTheme, theme: "Test theme"))
        #expect(try fixture.document()["themeMembers"] == nil)
        #expect(try profiles(fixture).first?["configuration"] == .object(["themeMembers": .bool(false)]))
        #expect(store.configuration?.themeMembers == false)

        editor.gallery.configurationChanged()
        let edits = editor.gallery.edits
        editor.change(try edits.applyingToEveryTheme(try #require(edits.changes.first), themes: editor.gallery.choices,
                                                     store: store.configurationStore))
        #expect(try fixture.document()["themeMembers"] == .bool(false))
        #expect(try profiles(fixture).isEmpty)
        #expect(store.configuration?.themeMembers == false)
    }

    @Test func groupingValuesReadAsWords() {
        #expect(groupingValueText(path: ["widgetOverrides", "clock", "autoGroup"], value: .bool(false)) == "Stays out of theme groups")
        #expect(groupingValueText(path: ["widgetOverrides", "clock", "autoGroup"], value: .bool(true)) == "Joins theme groups")
        #expect(groupingValueText(path: ["themeMembers"], value: .bool(false)) == "Paused")
        #expect(groupingValueText(path: ["themeMembers"], value: .bool(true)) == "On")
        #expect(groupingValueText(path: ["groups", "pill", "members"], value: .array([])) == "No widgets")
        #expect(groupingValueText(path: ["groups", "pill", "members"], value: .null) == "No widgets")
        #expect(groupingValueText(path: ["groups", "pill", "members"], value: .array([
            .object(["type": .string("aerospace")]), .object(["type": .string("clock"), "role": .string("time")]),
            .object(["id": .string("now-playing")]), .object(["others": .bool(true)])
        ])) == "Workspaces widgets, Clock & date widgets with role Time, “now-playing”, Every other widget")
        #expect(groupingValueText(path: ["bar", "height"], value: .number(30)) == nil)
        #expect(groupingValueText(path: ["widgetOverrides", "clock", "members"], value: .array([])) == nil)
    }

    @Test func resetKeepsWhetherAWidgetJoinsTheThemesGroups() async throws {
        let fixture = try ThemeGalleryFixture(#"""
        {"theme":{"id":"test-theme","version":"1"},"includes":["included.json"],
         "widgets":[{"id":"own","type":"clock","position":"right","autoGroup":false,"style":{"fontSize":20}}],
         "widgetOverrides":{"imported":{"autoGroup":false,"text":"Changed"}},
         "profiles":[{"name":"Test theme edits","when":{"theme":"test-theme"},
                      "configuration":{"widgetOverrides":{"own":{"autoGroup":true,"background":"#000000"}}}}]}
        """#)
        _ = try fixture.theme(#"{"groups":{"pill":{"members":[{"type":"clock"}]}}}"#)
        try fixture.write(#"{"widgets":[{"id":"imported","type":"text","position":"left","text":"Original"}]}"#,
                          to: fixture.directory.appending(path: "included.json"))
        let store = try fixture.store()
        defer { fixture.close(); store.stop() }
        store.configurationStore.reloadConfiguration()
        #expect(store.configurationError == nil)
        let editor = ConfigurationEditor(store: store)
        for widget in try #require(store.configuration?.widgets) { editor.reset(widget) }
        #expect(try fixture.document()["widgets"]?.decoded([[String: ConfigurationValue]].self) == [[
            "id": .string("own"), "type": .string("clock"), "position": .string("right"), "autoGroup": .bool(false)
        ]])
        // The theme's edit still decides it under this theme.
        #expect(editor.properties(for: "own")["autoGroup"] == .bool(true))
        #expect(try fixture.document()["widgetOverrides"] == .object(["imported": .object(["autoGroup": .bool(false)])]))
        #expect(try profiles(fixture).first?["configuration"] == .object(["widgetOverrides": .object(["own": .object(["autoGroup": .bool(true)])])]))
    }

    @Test func savingAThemeWhoseGroupingIsPausedLeavesItsMembersOutAndKeepsYours() async throws {
        let (fixture, store, editor) = try await editor(#"""
        {"theme":{"id":"test-theme","version":"1"},"themeMembers":false,"widgets":[
           {"id":"time","type":"clock","role":"time","position":"right"},{"id":"date","type":"clock","position":"right"},
           {"id":"note","type":"text","text":"Note","position":"right"}],
         "profiles":[{"name":"Test theme edits","when":{"theme":"test-theme"},
                      "configuration":{"groups":{"pill":{"members":[{"type":"clock","role":"time"}]}}}}]}
        """#, theme: #"{"groups":{"pill":{"style":{"cornerRadius":12},"members":[{"type":"clock"}]},"texts":{"members":[{"type":"text"}]}}}"#)
        defer { fixture.close(); store.stop() }
        let before = store.configuration?.widgets.map { $0.group ?? "-" }
        #expect(before == ["pill", "-", "-"])

        await editor.gallery.save(try #require(editor.gallery.selectedChoice), as: "Paused")
        #expect(editor.gallery.error(for: "test-theme/1") == nil)
        #expect(editor.gallery.selectedKey == "paused/1.0.0")
        let saved = try JSONDecoder().decode([String: ConfigurationValue].self, from: Data(contentsOf:
            fixture.packages.directory.appending(path: "paused/1.0.0/config.json")))
        #expect(saved["groups"] == .object(["pill": .object(["style": .object(["cornerRadius": .number(12)])]), "texts": .object([:])]))
        #expect(try profiles(fixture) == [[
            "name": .string("Paused edits"), "when": .object(["theme": .string("paused")]),
            "configuration": .object(["groups": .object(["pill": .object(["members": .array([
                .object(["type": .string("clock"), "role": .string("time")])
            ])])])])
        ]])
        #expect(store.configuration?.widgets.map { $0.group ?? "-" } == before)
    }

    @Test func savingAThemeWhoseEditsResumeYourPauseKeepsItsGrouping() async throws {
        let (fixture, store, editor) = try await editor(#"""
        {"theme":{"id":"test-theme","version":"1"},"themeMembers":false,"widgets":[
           {"id":"time","type":"clock","position":"right"},{"id":"note","type":"text","text":"Note","position":"right"}],
         "profiles":[{"name":"Test theme edits","when":{"theme":"test-theme"},"configuration":{"themeMembers":true}}]}
        """#, theme: #"{"groups":{"pill":{"members":[{"type":"clock"}]}}}"#)
        defer { fixture.close(); store.stop() }
        #expect(store.configuration?.widgets.map { $0.group ?? "-" } == ["pill", "-"])

        await editor.gallery.save(try #require(editor.gallery.selectedChoice), as: "Resumed")
        #expect(editor.gallery.error(for: "test-theme/1") == nil)
        #expect(editor.gallery.selectedKey == "resumed/1.0.0")
        #expect(try profiles(fixture) == [[
            "name": .string("Resumed edits"), "when": .object(["theme": .string("resumed")]),
            "configuration": .object(["themeMembers": .bool(true)])
        ]])
        #expect(store.configuration?.widgets.map { $0.group ?? "-" } == ["pill", "-"])
    }

    @Test func savingAThemeRefusesAGroupThatOnlyPausingLetsHoldWidgetsInSeveralPositions() async throws {
        let (fixture, store, editor) = try await editor(#"""
        {"theme":{"id":"test-theme","version":"1"},"themeMembers":false,"widgets":[
           {"id":"note","type":"text","text":"Note","position":"left","group":"more"},
           {"id":"task","type":"text","text":"Task","position":"right","group":"more"}]}
        """#, theme: #"{"groups":{"more":{"members":[{"others":true}]}}}"#)
        defer { fixture.close(); store.stop() }
        #expect(store.configurationError == nil)
        let before = try Data(contentsOf: fixture.url)
        await editor.gallery.save(try #require(editor.gallery.selectedChoice), as: "Paused")
        #expect(editor.gallery.error(for: "test-theme/1") == "The group “More” holds widgets in more than one position, which works only "
                + "while the theme’s grouping is paused. Move them into one position, then try again.")
        #expect(try Data(contentsOf: fixture.url) == before)
        #expect(!FileManager.default.fileExists(atPath: fixture.packages.directory.appending(path: "paused").path))
    }
}

