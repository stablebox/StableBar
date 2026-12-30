import AppKit
import Foundation
import Testing
@testable import StableBar

@Test func theBarStaysOffFullScreenSpacesUnlessItsSetToShowThere() throws {
    let standard = try JSONDecoder().decode(BarSettings.self, from: Data("{}".utf8))
    #expect(!standard.showOnFullScreen)
    let hidden = NSWindow.CollectionBehavior.bar(showOnFullScreen: standard.showOnFullScreen)
    #expect(hidden.contains(.fullScreenNone))
    #expect(!hidden.contains(.fullScreenAuxiliary))

    let shown = try JSONDecoder().decode(BarSettings.self, from: Data(#"{"showOnFullScreen": true}"#.utf8))
    #expect(shown.showOnFullScreen)
    let behavior = NSWindow.CollectionBehavior.bar(showOnFullScreen: shown.showOnFullScreen)
    #expect(behavior.contains(.fullScreenAuxiliary))
    #expect(!behavior.contains(.fullScreenNone))
    for flags in [hidden, behavior] {
        #expect(flags.isSuperset(of: [.canJoinAllSpaces, .transient, .ignoresCycle]))
        #expect(!flags.contains(.stationary))
    }
}

@Test func showOnFullScreenTakesOnlyTrueOrFalse() {
    #expect(throws: DecodingError.self) {
        try JSONDecoder().decode(BarSettings.self, from: Data(#"{"showOnFullScreen": "yes"}"#.utf8))
    }
}

@MainActor @Test func aKindOfScreenCanShowItsBarOnFullScreenSpaces() throws {
    let fixture = try ThemeGalleryFixture(#"{"screens":{"laptop":{"bar":{"showOnFullScreen":true}}},"widgets":[]}"#)
    defer { fixture.close() }
    let store = try fixture.store()
    defer { store.stop() }
    #expect(store.configuration?.onScreen(.laptop).bar.showOnFullScreen == true)
    #expect(store.configuration?.onScreen(.monitor).bar.showOnFullScreen == false)
}

@MainActor @Test func aProfileCanShowTheBarOnFullScreenSpaces() throws {
    let fixture = try ThemeGalleryFixture(#"""
        {"profile": "focus", "profiles": [{"name": "focus", "configuration": {"bar": {"showOnFullScreen": true}}}], "widgets": []}
        """#)
    defer { fixture.close() }
    let store = try fixture.store()
    defer { store.stop() }
    #expect(store.configuration?.bar.showOnFullScreen == true)
}

@MainActor @Test func aBarEditTurnsShowOnFullScreenOnAndOff() throws {
    let fixture = try ThemeGalleryFixture()
    defer { fixture.close() }
    let store = try fixture.store()
    defer { store.stop() }
    try store.configurationStore.applyEdits([ConfigurationEdit(action: .bar, properties: ["showOnFullScreen": .bool(true)])], persist: true)
    #expect(store.configuration?.bar.showOnFullScreen == true)
    #expect(try String(contentsOf: fixture.url, encoding: .utf8).contains(#""showOnFullScreen""#))
    try store.configurationStore.applyEdits([ConfigurationEdit(action: .unset, properties: ["bar": .object(["showOnFullScreen": .null])])],
                                            persist: true)
    #expect(store.configuration?.bar.showOnFullScreen == false)
}

@Test func showOnFullScreenStaysTheSameWithEveryTheme() {
    #expect(!savedThemeBarProperties.contains("showOnFullScreen"))
    #expect(ScreenConfiguration.barKeys.contains("showOnFullScreen"))
}

@Test func settingsSearchFindsTheFullScreenSetting() {
    #expect(SettingsSearchResult.barVisibility.matches("full screen"))
    #expect(SettingsSearchResult.barVisibility.matches("fullscreen"))
}

/// Popups with an earlier Space behavior close, pinned ones too, even once their widget has left the bar.
@MainActor @Test func popupsWithAnEarlierSpaceBehaviorClose() async throws {
    let configuration = try JSONDecoder().decode(Configuration.self, from: Data(#"""
    {"widgets":[{"id":"left","type":"text","text":"Left","position":"left","popup":{"style":{},"layout":{"type":"text","text":"L"}}},
      {"id":"middle","type":"text","text":"Middle","position":"center","popup":{"style":{},"layout":{"type":"text","text":"M"}}},
      {"id":"right","type":"text","text":"Right","position":"right","popup":{"style":{},"layout":{"type":"text","text":"R"}}}]}
    """#.utf8))
    let popup = WidgetPopup(present: { _, _ in })
    let store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), popup: popup)
    store.configuration = configuration
    store.barPresentation.preparePresentations()
    defer { store.stop() }
    let bar = OffscreenBar(configuration: configuration, display: BarDisplay(id: 1, isBuiltIn: true, isMain: true, notch: nil),
                           width: 600, sharedStore: store)
    defer { bar.close() }
    await bar.settle()
    func open(_ id: String) throws {
        let widget = try #require(configuration.widgets.first { $0.id == id })
        popup.open(try #require(widget.popup), widget: widget, defaults: configuration.defaults, store: store,
                   anchor: try #require(bar.anchors(id).first), onHover: false)
    }
    let full = NSWindow.CollectionBehavior.bar(showOnFullScreen: true)
    try open("left")
    popup.pin()
    try open("right")
    popup.pin()
    try open("middle")
    var panels: [String: PopupPanel] = [:]
    popup.close { panels[$0.title] = $0; return false }
    #expect(Set(panels.keys) == ["left popup", "middle popup", "right popup"])
    #expect(panels.values.allSatisfy { $0.collectionBehavior == .bar(showOnFullScreen: false) })
    // As if the right popup had opened after the setting changed, and the left one's widget then left the bar.
    panels["right popup"]?.collectionBehavior = full
    bar.close()

    popup.close { $0.collectionBehavior != full }
    #expect(!popup.isOpen)
    #expect(popup.pins.ids == ["right"])
    popup.closeAll()
}

/// An open Try Themes panel follows its bar to the replacement, with the replacement's Space behavior.
@MainActor @Test func tryThemesMovesToTheBarThatReplacesItsBar() throws {
    let fixture = try ThemeGalleryFixture()
    defer { fixture.close() }
    _ = NSApplication.shared
    let screen = try #require(NSScreen.screens.first)
    let store = BarStore(configurationURL: fixture.url, themesDirectory: fixture.themes)
    store.configurationStore.reloadConfiguration()
    defer { store.stop() }
    func bar(showOnFullScreen: Bool) -> BarPanel {
        let bar = BarPanel(contentRect: CGRect(x: screen.frame.minX, y: screen.frame.maxY - 60, width: screen.frame.width, height: 40),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        bar.collectionBehavior = .bar(showOnFullScreen: showOnFullScreen)
        return bar
    }
    let old = bar(showOnFullScreen: false)
    defer { old.close() }
    let new = bar(showOnFullScreen: true)
    defer { new.close() }
    var presented: [PopupPanel] = []
    let controller = ThemeTrialPanel(present: { presented.append($0) })
    defer { controller.cancel() }
    controller.show(store: store, bar: old, screen: screen)
    let first = try #require(presented.last)
    let content = first.contentView

    controller.barReplaced(new, by: old)
    #expect(controller.panel === first)
    controller.barReplaced(old, by: new)
    let second = try #require(controller.panel)
    #expect(second !== first)
    #expect(second.collectionBehavior == new.collectionBehavior)
    #expect(second.contentView === content)
    #expect(first.contentView == nil)
    // The trial didn't have the keyboard, so its new panel shows without taking it.
    #expect(presented.count == 1)
    #expect(second.isVisible)
}

/// A popup is judged by the kind of screen it opened on, so moving it to another screen and an unrelated change keep it.
@MainActor @Test func aPopupKeepsTheSpaceBehaviorOfTheScreenItOpenedOn() throws {
    func configuration(_ json: String) throws -> Configuration {
        let fixture = try ThemeGalleryFixture(json)
        defer { fixture.close() }
        var loader = ConfigurationLoader()
        loader.themesDirectory = fixture.themes
        return try loader.load(fixture.url)
    }
    let laptopOnly = try configuration(#"{"screens":{"laptop":{"bar":{"showOnFullScreen":true}}},"widgets":[]}"#)
    let recolored = try configuration(#"{"bar":{"height":30},"screens":{"laptop":{"bar":{"showOnFullScreen":true}}},"widgets":[]}"#)
    let off = try configuration(#"{"widgets":[]}"#)
    let panel = PopupPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    defer { panel.close() }
    panel.collectionBehavior = .bar(showOnFullScreen: true)
    #expect(!panel.hasEarlierSpaceBehavior(in: off))

    panel.screenKind = .laptop
    #expect(!panel.hasEarlierSpaceBehavior(in: laptopOnly))
    #expect(!panel.hasEarlierSpaceBehavior(in: recolored))
    #expect(panel.hasEarlierSpaceBehavior(in: off))
    panel.screenKind = .monitor
    #expect(panel.hasEarlierSpaceBehavior(in: laptopOnly))
}
