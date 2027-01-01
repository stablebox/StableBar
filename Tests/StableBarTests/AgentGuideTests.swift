import Foundation
@testable import StableBar
import Testing

private let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let guide = makeGuide(executable: "/Applications/StableBar.app/Contents/MacOS/StableBar")

/// The files `scripts/build.sh` puts in the app.
private func makeGuide(executable: String) -> AgentGuide {
    AgentGuide(start: repository.appending(path: "Resources/guide.md"), pages: repository.appending(path: "docs"),
               schema: repository.appending(path: "stablebar.schema.json"), version: "1.2.3", executable: executable)
}

private func text(_ words: String..., configuration: URL = LaunchCommand.configurationURL, of guide: AgentGuide = guide,
                  barAnswers: Bool = true, environment: [String: String] = [:]) throws -> String {
    try guide.text(for: words, configuration: configuration, barAnswers: barAnswers, environment: environment)
}

@Test func guideCommandPassesItsWordsOn() throws {
    guard case let .guide(url, words) = try LaunchCommand(arguments: ["--config", "/tmp/c.json", "guide", "widgets", "Quick", "toggles"]) else {
        Issue.record("Expected guide"); return
    }
    #expect(url.path == "/tmp/c.json")
    #expect(words == ["widgets", "Quick", "toggles"])
    #expect(LaunchCommand.usage.contains("StableBar [--config PATH] guide [TOPIC [SECTION]]\n"))
}

@Test func guideStartsWithTheCommandsForThisMac() throws {
    let start = try text()
    #expect(!start.contains("{{"))
    #expect(start.contains("`/Applications/StableBar.app/Contents/MacOS/StableBar --validate`"))
    #expect(start.contains(LaunchCommand.configurationURL.path))
    #expect(start.contains("StableBar is running with it."))
    let other = try text(configuration: URL(filePath: "/tmp/My bar/config.json"), of: makeGuide(executable: "/tmp/My apps/StableBar"), barAnswers: false)
    #expect(other.contains("`'/tmp/My apps/StableBar' --config '/tmp/My bar/config.json' --validate`"))
    #expect(other.contains("No running bar answered"))
    // The commands it prints would otherwise read the configuration the variable names.
    let named = try text(environment: ["STABLEBAR_CONFIG": "/tmp/other.json"])
    #expect(named.contains("StableBar --config \(LaunchCommand.configurationURL.path) --validate`"))
}

@Test func guideListsEveryPage() throws {
    let files = try FileManager.default.contentsOfDirectory(atPath: guide.pages.path).filter { $0.hasSuffix(".md") && $0 != "README.md" }
    #expect(try Set(guide.topics().map { "\($0.name).md" }) == Set(files))
    let start = try text()
    for topic in try guide.topics() { #expect(start.contains("- `\(topic.name)`: \(topic.covers).")) }
    #expect(start.contains("Quick toggles; App menus;"))
}

@Test func guideFollowsEveryLinkBetweenItsPages() throws {
    for topic in try guide.topics() {
        for link in try text(topic.name).matches(of: /\]\(([a-z-]+\.md(?:#[^)]+)?)\)/).map({ String($0.1) }) where !link.hasPrefix("README") {
            #expect(throws: Never.self, "\(topic.name): \(link)") { try text(link) }
        }
    }
}

@Test func guidePrintsOneSectionByItsTitleOrItsLink() throws {
    let section = try text("styling", "States")
    #expect(section.hasPrefix("## States\n"))
    #expect(!section.contains("\n## "))
    #expect(try text("styling.md#states") == section)
    #expect(try text("widgets", "Quick", "toggles").hasPrefix("## Quick toggles\n"))
    // A section keeps the smaller ones under it.
    #expect(try text("widgets", "Later").contains("\n### Repeating reminders\n"))
}

@Test func guideNamesWhatItHasWhenAskedForSomethingElse() throws {
    func message(_ words: String...) -> String? {
        do { _ = try guide.text(for: words, configuration: LaunchCommand.configurationURL, barAnswers: true); return nil }
        catch { return errorMessage(error) }
    }
    #expect(message("colors")?.contains("styling, themes") == true)
    #expect(message("styling", "Shadows")?.contains("Widget styles; Pixel app icons; States") == true)
    #expect(message("schema", "widgit")?.contains("widget, ") == true)
}

@Test func guideSplitsTheSchemaByName() throws {
    let names = try JSONDecoder().decode([String: ConfigurationValue].self, from: Data(text("schema").utf8))
    #expect(try names["definitions"]?.decoded([String].self).contains("widget") == true)
    let rule = try JSONDecoder().decode([String: ConfigurationValue].self, from: Data(text("schema", "rule").utf8))
    #expect(try rule["properties"]?.decoded([String: ConfigurationValue].self).keys.sorted() == ["state", "when"])
    // A property of the top level without a definition of its own.
    let order = try JSONDecoder().decode(ConfigurationValue.self, from: Data(text("schema", "widgetOrder").utf8))
    #expect(try names["properties"]?.decoded([String: ConfigurationValue].self)["widgetOrder"] == order)
}

@Test @MainActor func briefQueryNamesTheFileThatDefinesEachWidget() throws {
    guard case let .control(_, request) = try LaunchCommand(arguments: ["--query", "--brief"]) else { Issue.record("Expected a query"); return }
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "config.json"), include = directory.appending(path: "more.json")
    try Data(#"{"widgets":[{"id":"note","type":"text","position":"left","text":"Included"}]}"#.utf8).write(to: include)
    try Data(#"""
    {"includes":["more.json"],"widgets":[{"id":"time","type":"clock","position":"right","format":"HH:mm"}],
     "widgetOverrides":{"note":{"enabled":false}}}
    """#.utf8).write(to: url)
    var loader = ConfigurationLoader()
    let store = BarStore(configurationURL: url)
    store.configuration = try loader.load(url)
    store.effectiveDocument = loader.document
    store.origins = loader.origins
    defer { store.stop() }
    let brief = try store.handle(request).decoded([String: ConfigurationValue].self)
    let widgets = try #require(brief["widgets"]).decoded([[String: ConfigurationValue]].self)
    let note = try #require(widgets.first { $0["id"] == .string("note") }), time = try #require(widgets.first { $0["id"] == .string("time") })
    #expect(widgets.count == 2)
    #expect(time.keys.sorted() == ["file", "id", "position", "type"])
    #expect(try time["file"]?.decoded(String.self).hasSuffix("/config.json") == true)
    #expect(try note["file"]?.decoded(String.self).hasSuffix("/more.json") == true)
    #expect(note["enabled"] == .bool(false))
    #expect(brief["configuration"] == .string(url.path))
    #expect(brief["error"] == .null)
    #expect(brief["origins"] == nil)

    try store.configurationStore.applyEdits([ConfigurationEdit(action: .add, properties: [
        "id": .string("unsaved"), "type": .string("text"), "position": .string("left"), "text": .string("Later")
    ])], persist: false)
    let edited = try store.briefSnapshot().decoded([String: ConfigurationValue].self)
    let unsaved = try #require(edited["widgets"]?.decoded([[String: ConfigurationValue]].self).first { $0["id"] == .string("unsaved") })
    #expect(unsaved["file"] == time["file"])
    #expect(edited["sessionEdits"] == .number(1))
}

@Test @MainActor func briefQueryNamesAScreenSetupsOwnFile() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let shared = directory.appending(path: "config.json")
    try Data(#"{"widgets":[]}"#.utf8).write(to: shared)
    let laptop = ScreenSetup([BarDisplay(id: 1, isBuiltIn: true, isMain: true, notch: nil)])
    let store = BarStore(configurationURL: shared)
    defer { store.stop() }
    try Data(#"{"widgets":[{"id":"note","type":"text","position":"left","text":"Laptop"}]}"#.utf8)
        .write(to: store.configurationStore.ownBarURL(for: laptop))
    store.start(on: laptop)
    let brief = try store.briefSnapshot().decoded([String: ConfigurationValue].self)
    #expect(brief["configuration"] == .string(store.configurationStore.ownBarURL(for: laptop).path))
    #expect(brief["configuration"] != .string(shared.path))
}
