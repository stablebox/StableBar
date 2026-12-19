import Foundation
import Testing
@testable import StableBar

@MainActor
@Suite struct SpacemanTests {
    @Test func listsNamedAndNumberedWorkspacesOnTheirDisplays() async throws {
        let fixture = SpacemanFixture()
        let snapshot = try await fixture.reader().read("spaceman")
        #expect(snapshot.map(\.name) == ["1", "2", "3", "Z"])
        #expect(snapshot.map(\.monitor) == [1, 2, 1, 2])
        #expect(snapshot.filter(\.isVisible).map(\.name) == ["1", "Z"])
        #expect(snapshot.filter(\.isFocused).map(\.name) == ["Z"])
    }

    @Test func separatesDuplicateNumbersAndLocatesTheFocusedTileByDisplay() async throws {
        let fixture = SpacemanFixture()
        fixture.perDisplay = true
        fixture.debug = fixture.debug.replacingOccurrences(of: #""workspace":"Z""#, with: #""workspace":1"#)
        let snapshot = try await fixture.reader().read("spaceman")
        let visible = snapshot.filter(\.isVisible)
        #expect(visible.map(\.label) == ["1", "1"])
        #expect(visible.map(\.monitor) == [1, 2])
        #expect(Set(snapshot.map(\.id)).count == snapshot.count)
        #expect(snapshot.filter(\.isFocused).map(\.monitor) == [2])
        #expect(snapshot.filter { $0.label == "Z" }.map(\.monitor) == [2])
    }

    @Test func numbersMatchOrderAndHiddenNamesOnEachDisplay() async throws {
        let fixture = SpacemanFixture()
        fixture.perDisplay = true
        let store = fixture.store()
        defer { store.stop() }
        try await awaitCondition { !store.workspaces.isEmpty }

        for monitor in [1, 2] {
            let workspaces = store.workspaces(on: monitor, showEmpty: true, hideWorkspaces: ["3"], order: ["2", "1"])
            #expect(Array(workspaces.prefix(2).map(\.name)) == ["2", "1"])
            #expect(!workspaces.contains { $0.name == "3" })
        }
        let ids = store.workspaces.filter { $0.name == "1" }.map(\.id)
        #expect(Set(ids).count == 2)
    }

    @Test func aFailedSelectionSurvivesAnUnchangedPollAndClearsOnSwitchOrReconnect() async throws {
        let fixture = SpacemanFixture()
        fixture.onSwitch = { _ in throw CommandFailure(message: "automatic tiling is paused") }
        let store = fixture.store()
        defer { store.stop() }
        try await awaitCondition { !store.workspaces.isEmpty }
        let target = try #require(store.workspaces.first { $0.name == "3" })

        store.select(target)
        try await awaitCondition { store.error == "automatic tiling is paused" }
        await store.refreshForDisplayChange()?.value
        #expect(store.error == "automatic tiling is paused")

        fixture.debug = fixture.debug.replacingOccurrences(of: #""workspace":1"#, with: #""workspace":3"#)
        await store.refreshForDisplayChange()?.value
        #expect(store.workspaces.contains { $0.name == "3" && $0.isVisible })
        #expect(store.error == nil)

        store.select(target)
        try await awaitCondition { store.error == "automatic tiling is paused" }
        store.reconnect()
        #expect(store.error == nil)
    }

    @Test func latestPendingSelectionRunsAfterTheInFlightCommand() async throws {
        let fixture = SpacemanFixture()
        var first: CheckedContinuation<Void, Never>?
        fixture.onSwitch = { arguments in
            if arguments.last == "1" { await withCheckedContinuation { first = $0 } }
        }
        let store = fixture.store()
        defer { store.stop(); first?.resume() }
        try await awaitCondition { !store.workspaces.isEmpty }

        store.select(try #require(store.workspaces.first { $0.name == "1" }))
        try await awaitCondition { first != nil }
        store.select(try #require(store.workspaces.first { $0.name == "2" }))
        store.select(try #require(store.workspaces.first { $0.name == "Z" }))
        #expect(fixture.switches.map { $0[2] } == ["1"])
        first?.resume()
        first = nil
        try await awaitCondition { fixture.switches.count >= 2 }
        #expect(fixture.switches.map { $0[2] } == ["1", "Z"])
    }

    @Test func suspendsReadsWhilePausedAndRefreshesOnResume() async throws {
        let fixture = SpacemanFixture()
        let store = fixture.store()
        defer { store.stop() }
        try await awaitCondition { !store.workspaces.isEmpty }
        let beforePause = fixture.debugReads

        store.setSpacemanPaused(true)
        fixture.debug = fixture.debug.replacingOccurrences(of: #""workspace":1"#, with: #""workspace":3"#)
        #expect(store.refreshForDisplayChange() == nil)
        #expect(fixture.debugReads == beforePause)

        store.setSpacemanPaused(false)
        try await awaitCondition { store.workspaces.contains { $0.name == "3" && $0.isVisible } }
        #expect(fixture.debugReads > beforePause)
    }

    @Test func usesTheFocusedFloatsLiveFrameEvenWhenItsHomeIsOnAnotherDisplay() async throws {
        let fixture = SpacemanFixture()
        let float = #""floating": [{"window":{"window_id":501},"workspace":1,"parked_original_frame":null}],"tiles": ["#
        fixture.debug = fixture.debug.replacingOccurrences(of: #""tiles": ["#, with: float)
                                      .replacingOccurrences(of: #""window_id":501,"app":{"pid":100}},"#, with: #""window_id":502,"app":{"pid":100}},"#)
        let reader = fixture.reader {
            #expect($0 == 501)
            return CGRect(x: -1_400, y: 100, width: 600, height: 400)
        }
        let visible = try await reader.read("spaceman")
        #expect(visible.filter(\.isFocused).map(\.name) == ["Z"])

        fixture.debug = fixture.debug.replacingOccurrences(of: #""parked_original_frame":null"#,
                                                           with: #""parked_original_frame":{"x":0,"y":0,"width":100,"height":100}"#)
        let parked = try await fixture.reader { _ in
            Issue.record("A parked float should not need a live frame")
            return nil
        }.read("spaceman")
        #expect(parked.filter(\.isFocused).isEmpty)
    }

    @Test func hoverPreviewConfigurationNeedsNoScreenRecording() throws {
        let widget = try JSONDecoder().decode(WidgetConfiguration.self, from: Data(
            #"{"id":"workspaces","type":"workspaces","position":"left","workspace":{"previews":true}}"#.utf8))
        #expect(widget.permissions(source: .spaceman).isEmpty)
        #expect(widget.permissions(source: .aerospace).contains(.screenRecording))
    }

    @Test func refreshesTheCatalogLessOftenThanLiveState() async throws {
        let fixture = SpacemanFixture()
        let reader = fixture.reader()
        let start = ContinuousClock.now
        _ = try await reader.read("spaceman", now: start)
        fixture.debug = fixture.debug.replacingOccurrences(of: #""workspace":1"#, with: #""workspace":3"#)
        let updated = try await reader.read("spaceman", now: start + .seconds(2))
        #expect(updated.filter(\.isVisible).map(\.name) == ["3", "Z"])
        #expect(fixture.catalogReads == 1)
        _ = try await reader.read("spaceman", now: start + .seconds(30))
        #expect(fixture.catalogReads == 2)
        #expect(fixture.debugReads == 3)
    }

    @Test func switchesWithoutCyclingAndRejectsAmbiguousNumberedTargets() async throws {
        let fixture = SpacemanFixture()
        let reader = fixture.reader()
        let snapshot = try await reader.read("spaceman")
        let numbered = try #require(snapshot.first)
        let named = try #require(snapshot.last)

        try await reader.select(numbered, executable: "spaceman")
        fixture.perDisplay = true
        await #expect(throws: CommandFailure.self) { try await reader.select(numbered, executable: "spaceman") }
        try await reader.select(named, executable: "spaceman")
        try await reader.select(named, executable: "spaceman")
        try await fixture.reader(screens: [SpacemanFixture.screens[0]]).select(numbered, executable: "spaceman")
        #expect(fixture.switches == [
            ["ctl", "switch-target", "1"],
            ["ctl", "switch-target", "Z"],
            ["ctl", "switch-target", "Z"],
            ["ctl", "switch-target", "1"]
        ])
    }

    @Test func rejectsUnknownWorkspaceIDs() async {
        let fixture = SpacemanFixture()
        fixture.debug = fixture.debug.replacingOccurrences(of: #""workspace":1"#, with: #""workspace":42"#)
        await #expect(throws: DecodingError.self) { _ = try await fixture.reader().read("spaceman") }
    }
}

@MainActor
final class SpacemanFixture {
    static let screens = [
        SpacemanScreen(id: "MAIN", name: "Laptop", monitor: 1),
        SpacemanScreen(id: "EXTERNAL", name: "External", monitor: 2)
    ]

    var debug = #"""
    {
      "active_workspaces": [1, "Z"],
      "displays": [
        {"id":"main","workspace":1,"frame":{"x":0,"y":24,"width":1500,"height":900}},
        {"id":"external","workspace":"Z","frame":{"x":-1920,"y":0,"width":1920,"height":1080}}
      ],
      "tiles": [{"workspace":"Z","window":{"window_id":501,"app":{"pid":100}},
                 "frame":{"x":-1500,"y":25,"width":1100,"height":850}}],
      "focused": {"window_id":501,"app":{"pid":100}}
    }
    """#
    var perDisplay = false
    var catalogReads = 0
    var debugReads = 0
    var switches: [[String]] = []
    var onSwitch: ([String]) async throws -> Void = { _ in }

    func store() -> WorkspaceStore {
        let store = WorkspaceStore(spaceman: reader())
        store.executablePath = { "spaceman" }
        store.watchLaunches = { _, _ in NSObject() }
        store.reconnectDelay = 60
        store.configure(source: .spaceman, workspaces: true, mode: false)
        return store
    }

    func reader(screens: [SpacemanScreen] = screens, windowFrame: @escaping @MainActor (UInt32) async -> CGRect? = { _ in nil }) -> SpacemanWorkspaces {
        SpacemanWorkspaces(screens: { screens }, windowFrame: windowFrame) { _, arguments in
            switch arguments {
            case ["ctl", "debug"]:
                self.debugReads += 1
                return Data(self.debug.utf8)
            case ["workspaces", "list", "--json"]:
                self.catalogReads += 1
                return Data(#"""
                {"workspaces":[{"workspace":1,"monitor":"main"},
                               {"workspace":2,"monitor":"secondary"},
                               {"workspace":3,"monitor":"Disconnected display"},
                               {"workspace":"Z","monitor":"EXTERNAL"}]}
                """#.utf8)
            case ["config", "get", "per_display_workspaces", "--json"]:
                return Data(#"{"value":\#(self.perDisplay)}"#.utf8)
            default:
                self.switches.append(arguments)
                try await self.onSwitch(arguments)
                return Data()
            }
        }
    }
}
