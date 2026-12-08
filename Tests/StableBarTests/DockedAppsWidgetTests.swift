import CoreGraphics
import Foundation
@testable import StableBar
import Testing

private let slack = WindowDockStateMachine.Window(id: 42, pid: 900, frame: CGRect(x: 300, y: 200, width: 800, height: 600))

private func docked(_ apps: String) throws -> Configuration {
    try JSONDecoder().decode(Configuration.self, from: Data(#"{"widgets":[{"id":"dock","type":"dockedApp","position":"notchLeft"\#(apps)}]}"#.utf8))
}

@Test func aDockedAppsWidgetDecodesItsAppsInOrderAndStartsEmpty() throws {
    let apps = try #require(try docked(#","apps":[{"app":"com.apple.Notes"},{"app":"com.apple.Terminal","tuckOnEscape":true}]"#)
        .widgets[0].dockedApps)
    #expect(apps.map(\.app) == ["com.apple.Notes", "com.apple.Terminal"])
    #expect(!apps[0].tuckOnEscape && apps[1].tuckOnEscape)
    #expect(try docked("").widgets[0].dockedApps == [])
    #expect(try docked(#","apps":[]"#).widgets[0].dockedApps == [])
    // `dock`, the earlier form, docks one app.
    #expect(try docked(#","dock":{"app":"com.apple.Notes","width":800}"#).widgets[0].dockedApps == [DockedAppSettings(app: "com.apple.Notes", width: 800)])
}

@Test func aDockedAppsWidgetDocksEachAppOnce() {
    for apps in [#","dock":{"app":"com.apple.Notes"},"apps":[{"app":"com.apple.Terminal"}]"#, #","apps":[{"app":"com.apple.Notes"},{"app":"com.apple.Notes","width":800}]"#, #","apps":[{}]"#, #","apps":["com.apple.Notes"]"#] {
        #expect(throws: (any Error).self, "\(apps)") { try docked(apps) }
    }
}

@MainActor @Test func eachDockedAppRunsOnItsOwnUnderTheWidgetsID() throws {
    let widgets = try docked(#","apps":[{"app":"com.apple.Notes"},{"app":"com.apple.Terminal"}]"#).widgets
    let docked = DockedApps(sample: widgets, open: ["com.apple.Notes"], revealed: ["com.apple.Terminal"])
    #expect(docked.listDockedApps().map(\.id).sorted() == ["dock/com.apple.Notes", "dock/com.apple.Terminal"])
    #expect(docked.isRevealed("dock/com.apple.Terminal") && !docked.isRevealed("dock/com.apple.Notes"))
    #expect(docked.isOpen(DockedAppSettings(app: "com.apple.Notes")) && docked.isOpen(DockedAppSettings(app: "com.apple.Terminal")))
    #expect(!docked.isOpen(DockedAppSettings(app: "com.apple.iCal")))
}

@MainActor @Test func aSceneCanShowADockedAppStillComingOut() throws {
    let widgets = try docked(#","apps":[{"app":"com.apple.Notes"},{"app":"com.apple.Terminal"}]"#).widgets
    let docked = DockedApps(sample: widgets, open: [], revealed: ["com.apple.Notes"], revealing: ["com.apple.Terminal"])
    #expect(docked.isRevealing("dock/com.apple.Terminal") && !docked.isRevealing("dock/com.apple.Notes"))
    #expect(docked.isRevealed("dock/com.apple.Notes"))
    let scene = try JSONDecoder().decode(SceneFile.self, from: Data(#"{"configuration":{"widgets":[]},"draw":"bar","dock":{"revealing":["com.apple.Terminal"]}}"#.utf8))
    #expect(scene.dock?.revealing == ["com.apple.Terminal"])
}

/// A configuration that leaves the docked apps as they were, such as a profile that follows the front app, leaves the
/// views that show them alone, since redrawing them holds up the switch.
@MainActor @Test func reconfiguringTheSameDockedAppsLeavesTheirViewsAlone() async throws {
    let widgets = try docked(#","apps":[{"app":"com.example.notes"},{"app":"com.example.terminal"}]"#).widgets
    let apps = DockedApps(sample: widgets, open: [], revealed: ["com.example.terminal"])
    await confirmation("The docked apps stay as they were", expectedCount: 0) { changed in
        withObservationTracking { _ = apps.machines } onChange: { changed() }
        apps.configure(widgets)
    }
    let wider = try docked(#","apps":[{"app":"com.example.notes"},{"app":"com.example.terminal","width":800}]"#).widgets
    await confirmation("A changed app redraws", expectedCount: 1) { changed in
        withObservationTracking { _ = apps.machines } onChange: { changed() }
        apps.configure(wider)
    }
    #expect(apps.machines["dock/com.example.terminal"]?.settings.width == 800)
    #expect(apps.isRevealed("dock/com.example.terminal"))
}

@Test func aWindowDraggedOntoTheDockedAppsDocksItsApp() {
    var machine = WindowDockStateMachine()
    #expect(machine.handle(.pressed).isEmpty)
    #expect(machine.handle(.dragStarted(slack)).isEmpty)
    #expect(machine.watchesWindow)
    #expect(machine.handle(.windowFrame(slack.frame)).isEmpty)
    #expect(machine.handle(.windowFrame(slack.frame.offsetBy(dx: 12, dy: -30))) == [.show(over: nil)])
    #expect(!machine.watchesWindow)
    #expect(machine.handle(.pointer(over: nil)).isEmpty)
    #expect(machine.handle(.pointer(over: "dock")) == [.show(over: "dock")])
    #expect(machine.handle(.pointer(over: "dock")).isEmpty)
    #expect(machine.handle(.released) == [.hide, .dock(slack, into: "dock")])
    #expect(machine.mode == .idle)
}

@Test func aWindowReleasedAwayFromTheDockedAppsStaysWhereItIs() {
    var machine = WindowDockStateMachine()
    _ = machine.handle(.pressed)
    _ = machine.handle(.dragStarted(slack))
    _ = machine.handle(.windowFrame(slack.frame.offsetBy(dx: 0, dy: -40)))
    _ = machine.handle(.pointer(over: "dock"))
    #expect(machine.handle(.pointer(over: nil)) == [.show(over: nil)])
    #expect(machine.handle(.released) == [.hide])
}

@Test func aResizeADragInsideAWindowOrOneOverNoWindowNeverDocksAnything() {
    var resizing = WindowDockStateMachine()
    _ = resizing.handle(.pressed)
    _ = resizing.handle(.dragStarted(slack))
    let wider = CGRect(x: 280, y: 200, width: 820, height: 600)
    #expect(resizing.handle(.windowFrame(wider)).isEmpty)
    #expect(resizing.mode == .ignoring)
    #expect(resizing.handle(.windowFrame(slack.frame.offsetBy(dx: 0, dy: -40))).isEmpty)
    #expect(resizing.handle(.pointer(over: "dock")).isEmpty)
    #expect(resizing.handle(.released).isEmpty)

    var selecting = WindowDockStateMachine()
    _ = selecting.handle(.pressed)
    _ = selecting.handle(.dragStarted(slack))
    _ = selecting.handle(.windowFrame(slack.frame))
    _ = selecting.handle(.pointer(over: "dock"))
    #expect(selecting.handle(.released).isEmpty)

    var desktop = WindowDockStateMachine()
    _ = desktop.handle(.pressed)
    #expect(desktop.handle(.dragStarted(nil)).isEmpty)
    #expect(desktop.mode == .ignoring)
    #expect(desktop.handle(.released).isEmpty)

    var closed = WindowDockStateMachine()
    _ = closed.handle(.pressed)
    _ = closed.handle(.dragStarted(slack))
    #expect(closed.handle(.windowFrame(nil)).isEmpty)
    #expect(closed.mode == .ignoring)
}

@Test func aNewPressHidesADragThatNeverSawTheMouseComeUp() {
    var machine = WindowDockStateMachine()
    _ = machine.handle(.pressed)
    _ = machine.handle(.dragStarted(slack))
    _ = machine.handle(.windowFrame(slack.frame.offsetBy(dx: 0, dy: -40)))
    #expect(machine.handle(.pressed) == [.hide])
    #expect(machine.handle(.dragStarted(slack)).isEmpty)
    #expect(machine.handle(.dragStarted(nil)).isEmpty)
    #expect(machine.mode == .watching(slack))
}

@Test func theWindowUnderThePointerIsTheFrontmostOrdinaryOneOfAnotherApp() {
    func window(_ id: Int, pid: Int32, layer: Int = 0, alpha: Double = 1, frame: CGRect) -> [String: Any] {
        [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer,
         kCGWindowAlpha as String: alpha, kCGWindowBounds as String: frame.dictionaryRepresentation]
    }
    let list = [
        window(1, pid: 10, layer: 25, frame: CGRect(x: 0, y: 0, width: 1512, height: 34)),
        window(2, pid: 11, alpha: 0, frame: CGRect(x: 0, y: 0, width: 1512, height: 982)),
        window(3, pid: 12, frame: CGRect(x: 100, y: 100, width: 400, height: 300)),
        window(4, pid: 13, frame: CGRect(x: 0, y: 0, width: 1000, height: 900)),
    ]
    #expect(DockStation.window(at: CGPoint(x: 200, y: 150), in: list, excluding: 99)
        == WindowDockStateMachine.Window(id: 3, pid: 12, frame: CGRect(x: 100, y: 100, width: 400, height: 300)))
    #expect(DockStation.window(at: CGPoint(x: 800, y: 600), in: list, excluding: 99)?.id == 4)
    #expect(DockStation.window(at: CGPoint(x: 200, y: 150), in: list, excluding: 12) == nil)
    #expect(DockStation.window(at: CGPoint(x: 1200, y: 950), in: list, excluding: 99) == nil)
}

@Test func dockingAddsAnAppAtTheEndOnceAndUndockingRemovesIt() throws {
    let apps = [DockedAppSettings(app: "com.apple.Notes", width: 800, tuckOnEscape: true, placement: .center)]
    let added = try #require(DockStationEdits.adding("com.tinyspeck.slackmacgap", to: apps))
    #expect(added.map(\.app) == ["com.apple.Notes", "com.tinyspeck.slackmacgap"])
    #expect(DockStationEdits.adding("com.apple.Notes", to: apps) == nil)
    #expect(DockStationEdits.removing("com.apple.Notes", from: added).map(\.app) == ["com.tinyspeck.slackmacgap"])
    let edit = DockStationEdits.edit(station: "dock", apps: added, in: [:])
    #expect(edit.action == .set && edit.id == "dock")
    #expect(edit.properties == ["apps": .array([
        .object(["app": .string("com.apple.Notes"), "width": .number(800), "tuckOnEscape": .bool(true), "placement": .string("center")]),
        .object(["app": .string("com.tinyspeck.slackmacgap")]),
    ])])
    // What the edit writes reads back as the same apps.
    let written = try JSONEncoder().encode(edit.properties!["apps"]!)
    let readBack = try docked(#","apps":"# + String(decoding: written, as: UTF8.self)).widgets[0].dockedApps
    #expect(readBack == added)
}

@Test func anAppDockedByItsPathCountsAsDockedByItsBundleID() throws {
    let notes = "/System/Applications/Notes.app"
    #expect(DockStationEdits.adding("com.apple.Notes", to: [DockedAppSettings(app: notes)]) == nil)
    #expect(DockStationEdits.adding(notes, to: [DockedAppSettings(app: "com.apple.Notes")]) == nil)
    #expect(DockStationEdits.adding("/Applications/Missing.app", to: [DockedAppSettings(app: "/Applications/Other.app")])?.count == 2)
}

/// A window dropped on a station that has its app already, such as another copy of it, leaves that app out.
@MainActor @Test func dockingAnAppTheStationHasAlreadyChangesNothing() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appending(path: "config.json")
    try Data(#"{"widgets":[{"id":"dock","type":"dockedApp","position":"right","apps":[{"app":"com.apple.Notes"}]}]}"#.utf8).write(to: url)
    let store = BarStore(configurationURL: url, themesDirectory: nil, customizationSaveDelay: .zero)
    defer {
        store.stop()
        try? FileManager.default.removeItem(at: directory)
    }
    store.configurationStore.reloadConfiguration()
    let station = DockStation()
    station.store = store
    #expect(try !station.dock("/System/Applications/Notes.app", into: "dock"))
    #expect(try station.dock("com.apple.Terminal", into: "dock"))
    #expect(store.configuration?.widgets.first?.dockedApps?.map(\.app) == ["com.apple.Notes", "com.apple.Terminal"])
}

@MainActor @Test func dockingAndUndockingSaveTheStationBeforeTheyReturn() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appending(path: "config.json")
    try Data(#"{"widgets":[{"id":"dock","type":"dockedApp","position":"right","apps":[{"app":"com.apple.Notes"}]}]}"#.utf8).write(to: url)
    let store = BarStore(configurationURL: url, themesDirectory: nil, customizationSaveDelay: .seconds(60))
    defer {
        store.stop()
        try? FileManager.default.removeItem(at: directory)
    }
    store.configurationStore.reloadConfiguration()
    let station = DockStation()
    station.store = store
    #expect(try station.dock("com.apple.Terminal", into: "dock"))
    #expect(try String(contentsOf: url, encoding: .utf8).contains("com.apple.Terminal"), "Docking hides the app, so it's saved first.")
    #expect(station.undock("com.apple.Notes", from: "dock"))
    #expect(try !String(contentsOf: url, encoding: .utf8).contains("com.apple.Notes"))
}

@MainActor @Test func dockingSavesTheAppsInTheProfileThatSetsThem() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appending(path: "config.json")
    try Data(#"""
    {"widgets":[{"id":"dock","type":"dockedApp","position":"right","apps":[{"app":"com.apple.Notes"}]}],
     "profiles":[{"name":"work","configuration":{"widgetOverrides":{"dock":{"apps":[{"app":"com.apple.Terminal"}]}}}}]}
    """#.utf8).write(to: url)
    let store = BarStore(configurationURL: url, themesDirectory: nil, customizationSaveDelay: .zero)
    defer {
        store.stop()
        try? FileManager.default.removeItem(at: directory)
    }
    store.configurationStore.reloadConfiguration()
    let station = DockStation()
    station.store = store
    #expect(try station.dock("com.apple.Maps", into: "dock"))
    #expect(store.configuration?.widgets.first?.dockedApps?.map(\.app) == ["com.apple.Terminal", "com.apple.Maps"])
    let saved = try JSONDecoder().decode(ConfigurationValue.self, from: Data(contentsOf: url))
    let base = try saved.decoded(DockedFile.self)
    #expect(base.widgets.first?.apps.map(\.app) == ["com.apple.Notes"], "The station itself keeps its apps.")
    #expect(base.profiles.first?.configuration.widgetOverrides["dock"]?.apps.map(\.app) == ["com.apple.Terminal", "com.apple.Maps"])
}

/// Arrows and dragging in a docked window's size field step between the default, 0, and 200.
@Test func aSizeStepInSettingsCrossesTheGapBetweenTheDefaultAnd200() {
    let range = 0.0...10_000
    #expect(range.stepped(50, from: 0, smallest: 200) == 200)
    #expect(range.stepped(150, from: 200, smallest: 200) == 0)
    #expect(range.stepped(100, from: 300, smallest: 200) == 0)
    #expect(range.stepped(250, from: 200, smallest: 200) == 250)
    #expect(range.stepped(50, from: 0, smallest: nil) == 50)
    #expect(range.stepped(150, from: 150, smallest: 200) == 150, "A drag that doesn't move leaves a typed number.")
}

/// A size typed into Settings is saved at once without taking the keyboard from its field; other edits still end editing.
@MainActor @Test func aSizeTypedInSettingsIsSavedAtOnceAndKeepsTheField() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appending(path: "config.json")
    try Data(#"{"widgets":[{"id":"dock","type":"dockedApp","position":"right","apps":[{"app":"com.apple.Notes"}]}]}"#.utf8)
        .write(to: url)
    let store = BarStore(configurationURL: url, themesDirectory: nil)
    defer {
        store.stop()
        try? FileManager.default.removeItem(at: directory)
    }
    store.configurationStore.reloadConfiguration()
    var endedEditing = 0
    let editor = ConfigurationEditor(store: store, endEditing: { endedEditing += 1 })
    var apps = try #require(store.configuration?.widgets.first?.dockedApps)
    apps[0].width = 1200
    editor.change([try DockStationEdits.edit(apps, of: "dock", in: store)], endingEditing: false)
    #expect(endedEditing == 0)
    #expect(!editor.history.hasPendingChanges)
    struct Saved: Decodable {
        struct Station: Decodable { let apps: [DockedAppSettings] }
        let widgets: [Station]
    }
    #expect(try JSONDecoder().decode(Saved.self, from: Data(contentsOf: url)).widgets.first?.apps.first?.width == 1200)
    apps[0].autoTuck = false
    editor.change([try DockStationEdits.edit(apps, of: "dock", in: store)])
    #expect(endedEditing == 1)
}

/// A resize made while one layer set the station's apps isn't saved once another sets them, and says so, even when
/// the new layer has that size already or no longer docks the app.
@MainActor @Test func aResizeIsKeptOnlyWhereTheAppsCameFromWhenItWasMade() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    func resize(profileApps: String, to size: CGSize) throws -> (notice: String?, file: String) {
        let url = directory.appending(path: "\(UUID().uuidString).json")
        try Data(#"""
        {"widgets":[{"id":"dock","type":"dockedApp","position":"right","apps":[{"app":"com.apple.Notes","width":800,"height":500}]}],
         "profiles":[{"name":"work","configuration":{"widgetOverrides":{"dock":{"apps":\#(profileApps)}}}}]}
        """#.utf8).write(to: url)
        let store = BarStore(configurationURL: url, themesDirectory: nil, customizationSaveDelay: .zero)
        defer { store.stop() }
        store.configurationStore.reloadConfiguration()
        let docked = DockedApps()
        docked.store = store
        let before = DockStationEdits.Layer(file: url.standardizedFileURL.path, profile: nil)
        docked.save(size, of: "dock/com.apple.Notes", layer: before)
        return (docked.lastNotice, try String(contentsOf: url, encoding: .utf8))
    }
    let sameSize = try resize(profileApps: #"[{"app":"com.apple.Notes","width":1000,"height":600}]"#, to: CGSize(width: 1000, height: 600))
    #expect(sameSize.notice != nil)
    #expect(sameSize.file.contains(#""width":800"#), "The station itself keeps its size.")
    let gone = try resize(profileApps: #"[{"app":"com.apple.Terminal"}]"#, to: CGSize(width: 1000, height: 600))
    #expect(gone.notice != nil)
    #expect(gone.file.contains(#""width":800"#))
}

private struct DockedFile: Decodable {
    struct Station: Decodable {
        struct App: Decodable { let app: String }
        let apps: [App]
    }
    struct Profile: Decodable {
        struct Configuration: Decodable { let widgetOverrides: [String: Station] }
        let configuration: Configuration
    }
    let widgets: [Station]
    let profiles: [Profile]
}

@Test func dockingIntoAStationThatUsesDockClearsIt() throws {
    func document(_ dock: ConfigurationValue) -> [String: ConfigurationValue] {
        ["widgets": .array([.object(["id": .string("dock"), "type": .string("dockedApp"), "dock": dock])])]
    }
    let apps = [DockedAppSettings(app: "com.apple.Notes"), DockedAppSettings(app: "com.apple.Terminal")]
    let edit = DockStationEdits.edit(station: "dock", apps: apps, in: document(.object(["app": .string("com.apple.Notes")])))
    #expect(edit.properties?["dock"] == .null)
    #expect(DockStationEdits.edit(station: "dock", apps: apps, in: document(.null)).properties?["dock"] == nil)
    #expect(DockStationEdits.edit(station: "other", apps: apps, in: document(.object([:]))).properties?["dock"] == nil)
    // The station as the edit leaves it, `dock` cleared beside `apps`, still decodes.
    #expect(try docked(#","dock":null,"apps":[{"app":"com.apple.Notes"}]"#).widgets[0].dockedApps == [apps[0]])
    #expect(try docked(#","apps":null,"dock":{"app":"com.apple.Notes"}"#).widgets[0].dockedApps == [apps[0]])
}

@MainActor @Test func aSceneCanRevealAnAppDockedByItsPathByItsBundleID() throws {
    let widgets = try docked(#","apps":[{"app":"/System/Applications/Notes.app"}]"#).widgets
    let docked = DockedApps(sample: widgets, open: [], revealed: ["com.apple.Notes"])
    let id = try #require(docked.listDockedApps().first?.id)
    #expect(docked.isRevealed(id))
}

@Test func aDockedIconPulledPastTheBarTearsLooseAndUndocksItsAppWhenLetGo() {
    var machine = DockedAppDragStateMachine()
    #expect(machine.handle(.began("dock/com.apple.Notes")).isEmpty)
    #expect(machine.handle(.moved(distance: 12, overStation: false)).isEmpty)
    #expect(machine.mode == .pulling("dock/com.apple.Notes"))
    #expect(machine.handle(.moved(distance: DockedAppDragStateMachine.tearDistance, overStation: false)) == [.tore("dock/com.apple.Notes")])
    #expect(machine.handle(.moved(distance: 80, overStation: false)).isEmpty)
    #expect(machine.handle(.ended) == [.undock("dock/com.apple.Notes")])
    #expect(machine.mode == .idle)
}

@Test func aDockedIconHeldOverAStationOrLetGoBeforeTearingSpringsBack() {
    var machine = DockedAppDragStateMachine()
    _ = machine.handle(.began("dock/com.apple.Notes"))
    // Dragged far along the station, it stays docked.
    #expect(machine.handle(.moved(distance: 90, overStation: true)).isEmpty)
    #expect(machine.handle(.ended) == [.settle("dock/com.apple.Notes")])

    _ = machine.handle(.began("dock/com.apple.Notes"))
    _ = machine.handle(.moved(distance: 60, overStation: false))
    #expect(machine.handle(.moved(distance: 20, overStation: true)) == [.reattached("dock/com.apple.Notes")])
    #expect(machine.handle(.ended) == [.settle("dock/com.apple.Notes")])

    _ = machine.handle(.began("dock/com.apple.Notes"))
    _ = machine.handle(.moved(distance: 60, overStation: false))
    #expect(machine.handle(.cancelled) == [.settle("dock/com.apple.Notes")])
    #expect(machine.handle(.ended).isEmpty)
    #expect(machine.handle(.moved(distance: 60, overStation: false)).isEmpty)
}

@Test func aHeldIconGivesTowardThePointerUpToItsMaximum() {
    #expect(DockedAppDragStateMachine.stretch(.zero) == .zero)
    let near = DockedAppDragStateMachine.stretch(CGSize(width: 0, height: 6))
    let far = DockedAppDragStateMachine.stretch(CGSize(width: 0, height: 500))
    #expect(near.width == 0 && near.height > 0 && near.height < far.height)
    #expect(abs(far.height - 6) < 1e-9)
    let sideways = DockedAppDragStateMachine.stretch(CGSize(width: -300, height: 0))
    #expect(abs(sideways.width + 6) < 1e-9 && sideways.height == 0)
}

@Test func aResizedDockedWindowKeepsItsSizeInWholePointsWithinTheAllowedRange() throws {
    let apps = [DockedAppSettings(app: "com.apple.Notes"), DockedAppSettings(app: "com.apple.Terminal", width: 900, height: 600)]
    let resized = try #require(DockStationEdits.resizing("com.apple.Terminal", to: CGSize(width: 1023.6, height: 480.2), in: apps))
    #expect(resized == [apps[0], DockedAppSettings(app: "com.apple.Terminal", width: 1024, height: 480)])
    #expect(DockStationEdits.resizing("com.apple.Terminal", to: CGSize(width: 900.3, height: 599.8), in: apps) == nil)
    #expect(DockStationEdits.resizing("com.apple.Calendar", to: CGSize(width: 900, height: 600), in: apps) == nil)
    let tiny = try #require(DockStationEdits.resizing("com.apple.Notes", to: CGSize(width: 120, height: 90), in: apps))
    #expect(tiny[0].width == 200 && tiny[0].height == 200)
    // The size is written as the configuration keeps it, and decodes back.
    #expect(resized[1].configurationValue == .object(["app": .string("com.apple.Terminal"), "width": .number(1024), "height": .number(480)]))
}

@Test func dockedAppsShowBadgesAsTheWorkspaceWidgetDoes() throws {
    func configuration(_ workspace: String, apps: String = #"[{"app":"com.apple.Notes"}]"#) throws -> Configuration {
        try JSONDecoder().decode(Configuration.self, from: Data(#"""
            {"widgets":[{"id":"spaces","type":"workspaces","position":"left"\#(workspace)},
                        {"id":"dock","type":"dockedApp","position":"center","apps":\#(apps)}]}
            """#.utf8))
    }
    let dots = try configuration(#","workspace":{"badges":"dot","showApps":false}"#)
    #expect(dots.dockedAppBadges == .dot)
    // A workspace widget without app icons still says how badges look, and the docked apps need them read.
    #expect(dots.showsDockBadges)
    #expect(try configuration("").dockedAppBadges == nil)
    #expect(try !configuration("").showsDockBadges)
    #expect(try !configuration(#","workspace":{"badges":"count","showApps":false}"#, apps: "[]").showsDockBadges)
    // A workspace widget drawn by its own layout shows no badges.
    #expect(try configuration(#","workspace":{"badges":"dot"},"layout":{"type":"text","text":"1"}"#).dockedAppBadges == nil)
    // A screen with a look of its own shows badges as its own workspace widget does.
    var screens = dots
    screens.screenLooks[ScreenKind.monitor.rawValue] = try configuration(#","workspace":{"badges":"count"}"#)
    #expect(screens.dockedAppBadges(on: .monitor) == .count)
    #expect(screens.dockedAppBadges(on: .laptop) == .dot)
}

@MainActor @Test func theDockedAppsListTheBundleIDsTheWorkspaceWidgetsLeaveOut() throws {
    let widgets = try docked(#","apps":[{"app":"com.apple.Terminal"},{"app":"com.apple.Notes"},{"app":"/Applications/Missing.app"}]"#).widgets
    // An app docked by a path that isn't there has no bundle ID to leave out.
    #expect(DockedApps(sample: widgets, open: [], revealed: []).bundleIDs == ["com.apple.Notes", "com.apple.Terminal"])
}
