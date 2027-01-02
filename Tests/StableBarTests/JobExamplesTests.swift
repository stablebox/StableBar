import Foundation
import Testing
@testable import StableBar

private let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let toolFolders = "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin"

/// A bar of `examples/jobs`, and what comes to it and leaves it during the work, as the guide and the website say.
private struct Job: Sendable, CustomTestStringConvertible {
    let file: String
    let work: ConfigurationContext
    let comes: Set<String>
    let goes: Set<String>
    var testDescription: String { file }
}

@Test(arguments: [
    Job(file: "streamer.json", work: ConfigurationContext(camera: true),
        comes: ["live", "upload", "privacy", "microphone"], goes: ["workspaces", "calendar", "sound"]),
    Job(file: "video-editor.json", work: ConfigurationContext(app: "com.apple.FinalCut"),
        comes: ["disk", "system-monitor"], goes: ["workspaces", "now-playing", "calendar"]),
    Job(file: "developer.json", work: ConfigurationContext(app: "com.apple.Terminal"),
        comes: ["agents", "system-monitor"], goes: ["now-playing", "calendar"]),
    Job(file: "manager.json", work: ConfigurationContext(microphone: true),
        comes: ["privacy", "microphone"], goes: ["workspaces", "now-playing", "sound"]),
])
private func aJobsBarChangesDuringTheWork(_ job: Job) throws {
    var loader = ConfigurationLoader()
    loader.themesDirectory = repository.appending(path: "Resources/themes")
    func shown(_ context: ConfigurationContext) throws -> Set<String> {
        let configuration = try loader.load(repository.appending(path: "examples/jobs/\(job.file)"), context: context)
        return Set(configuration.widgets.filter(\.enabled).map(\.id))
    }
    let before = try shown(ConfigurationContext())
    #expect(loader.activeProfiles.isEmpty)
    let during = try shown(job.work)
    #expect(loader.activeProfiles.count == 1)
    #expect(during.subtracting(before) == job.comes)
    #expect(before.subtracting(during) == job.goes)
}

private let themes = try! FileManager.default.contentsOfDirectory(at: repository.appending(path: "Resources/themes"),
                                                                  includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
    .map(\.lastPathComponent)

/// A theme can draw the strip, as a gradient, a melting sheet, glass or a picture, divide the widgets or group them in its
/// own colors, and color those that are pointed at, open or warning.
@Test(arguments: themes)
func theVideoEditorsBarIsGrayInEveryTheme(_ theme: String) throws {
    var loader = ConfigurationLoader()
    loader.themesDirectory = repository.appending(path: "Resources/themes")
    let file = repository.appending(path: "examples/jobs/video-editor.json")
    var bar = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    bar["theme"] = ["id": theme]
    // (no included theme has a picture; some in the Store do)
    bar["bar"] = ["picture": ["middle": repository.appending(path: "site/images/apps/codex.png").path]]
    let data = try JSONSerialization.data(withJSONObject: bar)
    let gray = BackgroundFill.color(HexColor(0x3a3a3cff))
    let usual = try loader.load(file, data: data).bar
    #expect(usual.style.background != gray && usual.picture != nil)
    let cutting = try loader.load(file, data: data, context: ConfigurationContext(app: "com.apple.FinalCut"))
    #expect(cutting.bar.style.background == gray && cutting.bar.style.states == nil)
    #expect(!cutting.bar.flows && !cutting.bar.glass.enabled && cutting.bar.picture == nil && cutting.bar.divider == nil)
    #expect(cutting.defaults.states == ["hover": WidgetStyle(background: .color(HexColor(0x5a5a5cff)))])
    #expect(cutting.widgets.allSatisfy { $0.group == nil })
}

/// Runs `market.sh` with a `curl` that prints `answer` in place of the one that asks Yahoo Finance.
private func share(_ answer: String) async throws -> ScriptOutput {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    let curl = directory.appending(path: "curl")
    try Data("#!/bin/sh\nprintf '%s' \"$ANSWER\"\n".utf8).write(to: curl)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: curl.path)
    return try ScriptOutput.read(await runCommand("/bin/sh", arguments: [repository.appending(path: "examples/jobs/market.sh").path], timeout: 60,
                                                  environment: ["PATH": "\(directory.path):\(toolFolders)", "SYMBOL": "WOOL", "ANSWER": answer]))
}

/// Yahoo Finance's answer for an invented share that closed at 100 the day before.
private func quote(price: Double, prices: String) -> String {
    #"""
    {"chart":{"result":[{"meta":{"symbol":"WOOL","currency":"USD","regularMarketPrice":\#(price),"chartPreviousClose":100},
                         "indicators":{"quote":[{\#(prices)}]}}]}}
    """#
}

@Test(.enabled(if: executableFile(named: "jq", path: toolFolders) != nil, "jq comes with macOS since Sequoia"))
func theShareWidgetDrawsItsDay() async throws {
    // (null is a stretch without a trade)
    let up = try await share(quote(price: 102.4, prices: #""close":[100.4,null,100,101.5,102.4]"#))
    #expect(up.text == "WOOL")
    #expect(up.fields == ["change": "+2.4%"])
    #expect(up.state == .string("up"))
    let day = try #require(up.series?["day"])
    #expect(day.count == 60)
    #expect(day.min() == 0)
    #expect(day.last == 1)
    let down = try await share(quote(price: 99, prices: #""close":[100,99]"#))
    #expect(down.fields == ["change": "−1.0%"])
    #expect(down.state == .string("down"))
    let beforeTheFirstTrade = try await share(quote(price: 100, prices: ""))
    #expect(beforeTheFirstTrade.fields == ["change": "+0.0%"])
    #expect(beforeTheFirstTrade.series == ["day": []])
}

/// A failed run keeps the widget's last line, where an empty or a wrong one would replace it.
@Test(.enabled(if: executableFile(named: "jq", path: toolFolders) != nil, "jq comes with macOS since Sequoia"),
      arguments: ["", "<html>Busy</html>", #"{"chart":{"result":null}}"#, quote(price: 0, prices: #""close":[100]"#)])
func anAnswerWithoutAPriceIsAFailure(_ answer: String) async {
    await #expect(throws: CommandFailure.self) { try await share(answer) }
}
