import Foundation
import Testing
@testable import StableBar

private let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let performanceFolder = repository.appending(path: "performance")

private func workload(_ json: String) throws -> Workload {
    try JSONDecoder().decode(Workload.self, from: Data(json.utf8))
}

private let bar = #"""
{"configuration": {"widgets": [{"id": "mail", "type": "script", "command": "true", "position": "left"}]},
 "outputs": {"mail": "3"}, "draw": "bar"}
"""#

@Test func measureCommandParsesAndStaysOutOfTheUsage() throws {
    guard case let .measure(url) = try LaunchCommand(arguments: ["--measure", "/tmp/popup.json"]) else {
        Issue.record("Expected measure")
        return
    }
    #expect(url.path == "/tmp/popup.json")
    #expect(throws: CommandFailure.self) { try LaunchCommand(arguments: ["--measure"]) }
    #expect(!LaunchCommand.usage.contains("--measure"))
}

@Test func aWorkloadUpdatesABarOrOpensAPopup() throws {
    #expect(try workload(#"{"scene": \#(bar), "updates": [{"mail": "4"}], "count": 2}"#).updates.count == 1)
    #expect(throws: DecodingError.self) { try workload(#"{"scene": \#(bar), "count": 2}"#) }
    #expect(throws: DecodingError.self) { try workload(#"{"scene": \#(bar), "updates": [{"mail": "4"}], "count": 0}"#) }
    #expect(throws: DecodingError.self) { try workload(#"{"scene": \#(bar), "updates": [{"mail": "4"}], "count": 2, "times": 3}"#) }
    let popup = #""configuration": {"widgets": [{"id": "mail", "type": "text", "text": "3"}]}, "draw": "popup", "widget": "mail""#
    #expect(try workload(#"{"scene": {\#(popup)}, "count": 2}"#).updates.isEmpty)
    #expect(throws: DecodingError.self) { try workload(#"{"scene": {\#(popup), "view": "details"}, "count": 2}"#) }
}

/// Drawn updates lay the bar out and undrawn ones don't, so the layouts a workload reports tell the two apart.
@Test @MainActor func aWorkloadCountsTheLayoutsOfWhatTheBarDraws() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "workload.json")
    let drawn = try await WorkloadRunner.run(workload(#"{"scene": \#(bar), "updates": [{"mail": "a longer text"}, {"mail": "3"}], "count": 6, "interval": 0.05}"#), at: url)
    #expect(drawn.launch.layouts > 0)
    #expect(drawn.work.layouts > 0)
    #expect(drawn.peakMemory > 0)
    let undrawn = try await WorkloadRunner.run(workload(#"""
    {"scene": \#(bar), "updates": [{"mail": {"text": "3", "fields": {"unread": "1"}}}, {"mail": {"text": "3", "fields": {"unread": "2"}}}], "count": 6}
    """#), at: url)
    #expect(undrawn.work.layouts == 0)
}

@Test @MainActor func aWorkloadNamesTheScriptItsSceneLacks() async throws {
    let error = await #expect(throws: CommandFailure.self) {
        _ = try await WorkloadRunner.run(workload(#"{"scene": \#(bar), "updates": [{"post": "4"}], "count": 1}"#),
                                         at: FileManager.default.temporaryDirectory.appending(path: "workload.json"))
    }
    #expect(error?.message.contains("post") == true)
}

/// Each file in `performance` still reads, with its scene set up and an output for each script it updates.
@Test(arguments: ["changing-values", "popup", "quiet-updates"]) @MainActor func theWorkloadsInTheRepositoryRun(name: String) async throws {
    let url = performanceFolder.appending(path: "\(name).json")
    var workload = try Workload.read(url)
    workload.count = min(workload.count, 2)
    workload.interval = 0
    let report = try await WorkloadRunner.run(workload, at: url, themes: repository.appending(path: "Resources/themes"))
    #expect(report.launch.layouts > 0)
}

@Test func everyWorkloadInTheRepositoryIsTested() throws {
    let files = try FileManager.default.contentsOfDirectory(atPath: performanceFolder.path).filter { $0.hasSuffix(".json") }.sorted()
    #expect(files == ["changing-values.json", "popup.json", "quiet-updates.json"])
}
