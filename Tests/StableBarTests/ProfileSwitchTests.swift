import Foundation
import Testing
@testable import StableBar

private let profiles = #"""
{"widgets":[],"profiles":[
  {"name":"home","when":{"display":"LG HDR 4K"},"configuration":{"bar":{"height":30}}},
  {"name":"editor","when":{"app":"com.test.Editor"},"configuration":{"bar":{"margin":3}}},
  {"name":"mail","when":{"apps":["com.test.Mail","com.test.Calendar"]},"configuration":{"bar":{"inset":4}}},
  {"name":"music","enabled":false,"when":{"app":"com.test.Music"},"configuration":{"bar":{"spacing":12}}}]}
"""#

private func loaded(_ json: String = profiles) throws -> ConfigurationLoader {
    var loader = ConfigurationLoader()
    _ = try loader.load(FileManager.default.temporaryDirectory.appending(path: "profiles.json"), data: Data(json.utf8))
    return loader
}

private func app(_ id: String, displays: [String] = []) -> ConfigurationContext {
    ConfigurationContext(displays: displays, app: id)
}

@Test func onlyAnAppOrScreenThatAProfileNamesChangesWhichProfilesMatch() throws {
    let loader = try loaded()
    #expect(!loader.profilesMayChange(from: app("com.test.Notes"), to: app("com.test.Finder")))
    #expect(loader.profilesMayChange(from: app("com.test.Notes"), to: app("com.test.Editor")))
    #expect(loader.profilesMayChange(from: app("com.test.Editor"), to: app("com.test.Notes")))
    #expect(!loader.profilesMayChange(from: app("com.test.Mail"), to: app("com.test.Calendar")))
    #expect(loader.profilesMayChange(from: app("com.test.Mail"), to: app("com.test.Editor")))
    // A turned-off profile matches no app.
    #expect(!loader.profilesMayChange(from: app("com.test.Notes"), to: app("com.test.Music")))
    #expect(!loader.profilesMayChange(from: app("", displays: ["Built-in Retina Display"]),
                                      to: app("", displays: ["Built-in Retina Display", "DELL U2722D"])))
    #expect(loader.profilesMayChange(from: app("", displays: ["Built-in Retina Display"]),
                                     to: app("", displays: ["Built-in Retina Display", "LG HDR 4K"])))
    // Anything else can change them, whether or not a profile checks it.
    #expect(loader.profilesMayChange(from: app("com.test.Notes"), to: ConfigurationContext(onBattery: true, app: "com.test.Notes")))
}

@Test func aPinnedProfileLeavesTheAppInFrontOutOfIt() throws {
    let pinned = try loaded(profiles.replacingOccurrences(of: #"{"widgets":[],"#, with: #"{"widgets":[],"profile":"mail","#))
    #expect(!pinned.profilesMayChange(from: app("com.test.Notes"), to: app("com.test.Editor")))
    #expect(!pinned.profilesMayChange(from: app("", displays: []), to: app("", displays: ["LG HDR 4K"])))
}

/// Switching between apps that no profile names leaves the bar as it was, without reading the configuration again.
@Test @MainActor func switchingBetweenAppsNoProfileNamesKeepsTheBarAsItIs() throws {
    let fixture = try ThemeGalleryFixture(#"""
    {"bar":{"height":30},"widgets":[],"profiles":[{"name":"Code","when":{"app":"com.example.code"},"configuration":{}}]}
    """#)
    defer { fixture.close() }
    let store = BarStore(configurationURL: fixture.url, themesDirectory: fixture.themes)
    defer { store.stop() }
    store.configurationStore.refreshContext(ConfigurationContext(app: "com.example.mail"))
    store.configurationStore.reloadConfiguration()
    #expect(store.configuration?.bar.height == 30)
    // The file changes without its watcher's reload, which waits for the main actor, so only a switch reads it.
    try fixture.write(#"""
    {"bar":{"height":40},"widgets":[],"profiles":[{"name":"Code","when":{"app":"com.example.code"},"configuration":{}}]}
    """#, to: fixture.url)
    store.configurationStore.refreshContext(ConfigurationContext(app: "com.example.notes"))
    #expect(store.configuration?.bar.height == 30)
    store.configurationStore.refreshContext(ConfigurationContext(app: "com.example.code"))
    #expect(store.activeProfiles == ["Code"])
    #expect(store.configuration?.bar.height == 40)
}

private func composed() throws -> (Configuration, ConfigurationLoader) {
    var loader = ConfigurationLoader()
    let configuration = try loader.load(FileManager.default.temporaryDirectory.appending(path: "profiles.json"), data: Data(profiles.utf8))
    return (configuration, loader)
}

@Test func theBarKeepsWhatItReadForTheProfilesThatMatched() throws {
    var compositions = ProfileCompositions()
    let (configuration, loader) = try composed()
    compositions.remember(configuration, loader: loader, for: app("com.test.Mail"))
    #expect(compositions.composition(for: app("com.test.Calendar"))?.configuration.bar.height == configuration.bar.height)
    #expect(compositions.composition(for: app("com.test.Editor")) == nil)
    #expect(compositions.composition(for: ConfigurationContext(onBattery: true, app: "com.test.Mail")) == nil)
    compositions.forget()
    #expect(compositions.composition(for: app("com.test.Mail")) == nil)
}

@Test func theBarKeepsOnlyTheLatestCompositions() throws {
    var compositions = ProfileCompositions()
    let (configuration, loader) = try composed()
    for count in 0...ProfileCompositions.limit {
        compositions.remember(configuration, loader: loader, for: ConfigurationContext(displayCount: count))
    }
    #expect(compositions.composition(for: ConfigurationContext(displayCount: 0)) == nil)
    #expect(compositions.composition(for: ConfigurationContext(displayCount: 1)) != nil)
    #expect(compositions.composition(for: ConfigurationContext(displayCount: ProfileCompositions.limit)) != nil)
}

/// Coming back to an app whose profiles were read before shows them without reading the files again, until the files
/// change.
@Test @MainActor func switchingBackToAnAppReusesWhatWasReadForItsProfiles() throws {
    let config = { (height: Int) in
        #"{"bar":{"height":\#(height)},"widgets":[],"profiles":[{"name":"Code","when":{"app":"com.example.code"},"configuration":{"bar":{"margin":3}}}]}"#
    }
    let fixture = try ThemeGalleryFixture(config(30))
    defer { fixture.close() }
    let store = BarStore(configurationURL: fixture.url, themesDirectory: fixture.themes)
    defer { store.stop() }
    store.configurationStore.refreshContext(ConfigurationContext(app: "com.example.mail"))
    store.configurationStore.reloadConfiguration()
    store.configurationStore.refreshContext(ConfigurationContext(app: "com.example.code"))
    #expect(store.activeProfiles == ["Code"])
    // The file changes without its watcher's reload, which waits for the main actor.
    try fixture.write(config(40), to: fixture.url)
    store.configurationStore.refreshContext(ConfigurationContext(app: "com.example.notes"))
    #expect(store.activeProfiles.isEmpty)
    #expect(store.configuration?.bar.height == 30)
    // The watcher's reload drops what was read before.
    store.configurationStore.reloadConfiguration()
    #expect(store.configuration?.bar.height == 40)
    store.configurationStore.refreshContext(ConfigurationContext(app: "com.example.code"))
    #expect(store.activeProfiles == ["Code"])
    #expect(store.configuration?.bar.height == 40)
}

private func codeProfile(height: Int) -> String {
    #"{"bar":{"height":\#(height)},"widgets":[],"profiles":[{"name":"Code","when":{"app":"com.example.code"},"configuration":{"bar":{"margin":3}}}]}"#
}

/// A file change the watcher reports just before a switch back to an app reaches the bar.
@Test @MainActor func aFileChangeReachesTheBarWhenTheAppSwitchesBeforeItsReload() async throws {
    let fixture = try ThemeGalleryFixture(codeProfile(height: 30))
    defer { fixture.close() }
    let store = BarStore(configurationURL: fixture.url, themesDirectory: fixture.themes)
    defer { store.stop() }
    store.configurationStore.refreshContext(ConfigurationContext(app: "com.example.mail"))
    store.configurationStore.reloadConfiguration()
    store.configurationStore.refreshContext(ConfigurationContext(app: "com.example.code"))
    try fixture.write(codeProfile(height: 40), to: fixture.url)
    store.configurationStore.scheduleReload()
    let reload = try #require(store.configurationStore.reloadTask)
    store.configurationStore.refreshContext(ConfigurationContext(app: "com.example.notes"))
    await reload.value
    #expect(store.activeProfiles.isEmpty)
    #expect(store.configuration?.bar.height == 40)
}

/// Switching back to profiles read before reads no file, so a change the watcher hasn't reported yet still reaches it.
@Test @MainActor func switchingBackToProfilesReadBeforeKeepsWatchingTheFiles() throws {
    let fixture = try ThemeGalleryFixture(codeProfile(height: 30))
    defer { fixture.close() }
    let store = BarStore(configurationURL: fixture.url, themesDirectory: fixture.themes)
    defer { store.stop() }
    store.configurationStore.refreshContext(ConfigurationContext(app: "com.example.mail"))
    store.configurationStore.reloadConfiguration()
    store.configurationStore.refreshContext(ConfigurationContext(app: "com.example.code"))
    let generation = store.configurationStore.configurationWatcher.generation
    store.configurationStore.refreshContext(ConfigurationContext(app: "com.example.notes"))
    #expect(store.activeProfiles.isEmpty)
    #expect(store.configurationStore.configurationWatcher.generation == generation)
}

/// A switch that reads the files keeps watching them, so a change on its way also reaches what was read for another app.
@Test @MainActor func aFileChangeOnItsWayReachesWhatWasReadBeforeASwitchReadTheFiles() async throws {
    let fixture = try ThemeGalleryFixture(codeProfile(height: 30))
    defer { fixture.close() }
    let store = BarStore(configurationURL: fixture.url, themesDirectory: fixture.themes)
    defer { store.stop() }
    store.configurationStore.refreshContext(ConfigurationContext(app: "com.example.mail"))
    store.configurationStore.reloadConfiguration()
    let generation = store.configurationStore.configurationWatcher.generation
    try fixture.write(codeProfile(height: 40), to: fixture.url)
    store.configurationStore.refreshContext(ConfigurationContext(app: "com.example.code"))
    #expect(store.configuration?.bar.height == 40)
    #expect(store.configurationStore.configurationWatcher.generation == generation)
    // Notes matches the profiles read for mail, so it shows the change only if the watcher's report dropped that read.
    try await awaitCondition { store.configurationStore.reloadTask != nil }
    store.configurationStore.refreshContext(ConfigurationContext(app: "com.example.notes"))
    #expect(store.activeProfiles.isEmpty)
    #expect(store.configuration?.bar.height == 40)
}

/// A widget move finishes only for the profiles it was prepared for, even when the switch read the same files.
@Test @MainActor func aWidgetMovePreparedForOtherProfilesDoesNotWrite() async throws {
    let fixture = try ThemeGalleryFixture(#"""
    {"widgets":[{"id":"a","type":"text","position":"left","text":"A"}],
     "profiles":[{"name":"Code","when":{"app":"com.example.code"},"configuration":{"bar":{"margin":3}}}]}
    """#)
    defer { fixture.close() }
    let store = BarStore(configurationURL: fixture.url, themesDirectory: fixture.themes, customizationSaveDelay: .zero)
    defer { store.stop() }
    store.configurationStore.refreshContext(ConfigurationContext(app: "com.example.mail"))
    store.configurationStore.reloadConfiguration()
    let setup = WidgetSetup(store: store)
    let right = try #require(try await store.configurationStore.prepareWidgetMove("a", edits: setup.editsMoving("a", to: .right)))
    store.configurationStore.refreshContext(ConfigurationContext(app: "com.example.notes"))
    try store.configurationStore.writeWidgetMove(right)
    #expect(store.configuration?.widgets.first?.position == .right)

    let left = try #require(try await store.configurationStore.prepareWidgetMove("a", edits: setup.editsMoving("a", to: .left)))
    store.configurationStore.refreshContext(ConfigurationContext(app: "com.example.code"))
    let saved = try Data(contentsOf: fixture.url)
    #expect(throws: CommandFailure.self) { try store.configurationStore.writeWidgetMove(left) }
    #expect(try Data(contentsOf: fixture.url) == saved)
    #expect(store.activeProfiles == ["Code"])
    #expect(store.configuration?.widgets.first?.position == .right)
}

private let mailProfile = #"{"profiles":[{"name":"Mail","when":{"app":"com.example.mail"},"configuration":{"bar":{"height":32}}}]}"#

/// A screen's own theme can bring a profile for an app that no shared profile names.
@Test @MainActor func aScreensOwnThemeFollowsTheAppInFront() throws {
    let fixture = try ThemeGalleryFixture(#"""
    {"screens":{"laptop":{"theme":{"id":"test-theme","version":"1"}}},"bar":{"height":40},"widgets":[]}
    """#)
    defer { fixture.close() }
    _ = try fixture.theme(mailProfile)
    let store = BarStore(configurationURL: fixture.url, themesDirectory: fixture.themes)
    defer { store.stop() }
    store.configurationStore.refreshContext(ConfigurationContext(app: "com.example.notes"))
    store.configurationStore.reloadConfiguration()
    #expect(store.configurationError == nil)
    #expect(store.configuration?.screenLooks["laptop"]?.bar.height == 40)
    store.configurationStore.refreshContext(ConfigurationContext(app: "com.example.mail"))
    #expect(store.configuration?.screenLooks["laptop"]?.bar.height == 32)
    #expect(store.configuration?.bar.height == 40)
}

/// A theme on trial can bring a profile for an app that the saved configuration doesn't name.
@Test @MainActor func aThemeOnTrialFollowsTheAppInFront() throws {
    let fixture = try ThemeGalleryFixture(#"{"bar":{"height":40},"widgets":[]}"#)
    defer { fixture.close() }
    let choice = try fixture.theme(mailProfile)
    let store = BarStore(configurationURL: fixture.url, themesDirectory: fixture.themes, customizationSaveDelay: .zero)
    defer { store.stop() }
    store.configurationStore.refreshContext(ConfigurationContext(app: "com.example.notes"))
    store.configurationStore.reloadConfiguration()
    try store.configurationStore.tryTheme(choice)
    #expect(store.configuration?.bar.height == 40)
    store.configurationStore.refreshContext(ConfigurationContext(app: "com.example.mail"))
    #expect(store.activeProfiles == ["Mail"])
    #expect(store.configuration?.bar.height == 32)
    store.configurationStore.refreshContext(ConfigurationContext(app: "com.example.notes"))
    #expect(store.configuration?.bar.height == 40)
    store.configurationStore.endThemeTrial()
    #expect(store.activeProfiles.isEmpty)
}
