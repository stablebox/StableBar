import Foundation
@testable import StableBar
import Testing

/// Snapshots in the shape `spaceman ctl subscribe` prints, one per line.
@Suite struct SpacemanTests {
    private let names = ["com.apple.Safari": "Safari", "com.apple.Notes": "Notes", "com.mitchellh.ghostty": "Ghostty"]

    private func window(_ id: Int, _ bundleID: String? = "com.apple.Safari") -> String {
        #"{"id":\#(id),"bundle_id":\#(bundleID.map { "\"\($0)\"" } ?? "null"),"floating":false,"pinned":false}"#
    }

    private func workspace(_ id: String, on display: String = "MAIN", visible: Bool = false, _ windows: String...) -> String {
        #"{"id":"\#(id)","display":"\#(display)","visible":\#(visible),"fullscreen_layout":false,"windows":[\#(windows.joined(separator: ","))]}"#
    }

    private func focus(_ window: Int, _ workspace: String, on display: String = "MAIN") -> String {
        #"{"window_id":\#(window),"bundle_id":"com.apple.Safari","workspace":"\#(workspace)","display":"\#(display)"}"#
    }

    /// A snapshot with focus on `workspace`, or on none that Spaceman manages when nil.
    private func line(focused: String = "null", workspace: (id: String, display: String)? = ("1", "MAIN"), _ workspaces: String...) -> Data {
        let workspace = workspace.map { #"{"workspace":"\#($0.id)","display":"\#($0.display)"}"# } ?? "null"
        return Data(#"""
        {"version":1,"mode":"automatic","focused":\#(focused),"focused_workspace":\#(workspace),"displays":[],"workspaces":[\#(workspaces.joined(separator: ","))]}
        """#.utf8)
    }

    /// The workspaces in `line`, on a Mac whose screens are `screens`.
    private func read(_ line: Data, screens: [String] = ["MAIN"]) throws -> [Workspace] {
        var spaceman = SpacemanWorkspaces()
        try spaceman.receive(line)
        return try #require(spaceman.workspaces(screens: screens) { names[$0] })
    }

    @Test func workspacesKeepSpacemansOrderWithTheirAppsAndWindows() throws {
        let snapshot = try read(line(focused: focus(12, "1"),
                                     workspace("1", visible: true, window(11), window(12, "com.mitchellh.ghostty"), window(13)),
                                     workspace("2", window(21, "com.apple.Notes")), workspace("3"), workspace("D")))
        #expect(snapshot.map(\.name) == ["1", "2", "3", "D"])
        #expect(snapshot.map(\.label) == ["1", "2", "3", "D"])
        #expect(snapshot.map(\.isVisible) == [true, false, false, false])
        #expect(snapshot.map(\.isFocused) == [true, false, false, false])
        #expect(snapshot.map(\.monitor) == [1, 1, 1, 1])
        #expect(snapshot[0].windows.map(\.id) == [11, 12, 13])
        #expect(snapshot[0].windows.map(\.isFocused) == [false, true, false])
        #expect(snapshot[0].apps.map(\.name) == ["Ghostty", "Safari"])
        #expect(snapshot[1].apps == [WorkspaceApp(workspace: "2", name: "Notes", bundleID: "com.apple.Notes")])
    }

    @Test func nothingShowsBeforeTheFirstSnapshot() {
        var spaceman = SpacemanWorkspaces()
        #expect(spaceman.workspaces(screens: ["MAIN"]) { _ in nil } == nil)
    }

    @Test func workspacesGoOnTheScreenOfTheirDisplay() throws {
        let snapshot = try read(line(focused: focus(61, "6", on: "SIDE"), workspace: ("6", "SIDE"),
                                     workspace("1", visible: true), workspace("6", on: "SIDE", visible: true, window(61)), workspace("7", on: "SIDE")),
                                screens: ["MAIN", "SIDE"])
        #expect(snapshot.map(\.monitor) == [1, 2, 2])
        #expect(snapshot.map(\.isVisible) == [true, true, false])
        #expect(snapshot.map(\.isFocused) == [false, true, false])
    }

    @Test func aWorkspaceOnADisplayStableBarDoesntSeeIsLeftOut() throws {
        let snapshot = try read(line(workspace("1", visible: true), workspace("6", on: "GONE", visible: true)))
        #expect(snapshot.map(\.name) == ["1"])
    }

    @Test func aDisplayWithoutAUUIDGoesByItsNumber() throws {
        let uuid = try #require(UUID(uuidString: "37D8832A-2D66-02CA-B9F7-8F30A301B230"))
        #expect(spacemanDisplayID(uuid: uuid, number: 69733248) == "37D8832A-2D66-02CA-B9F7-8F30A301B230")
        #expect(spacemanDisplayID(uuid: nil, number: 69733248) == "69733248")
    }

    /// Both displays can show an empty workspace, and no window has focus then.
    @Test(arguments: [("1", "MAIN"), ("6", "SIDE")]) func anEmptyWorkspaceCanHaveFocus(id: String, display: String) throws {
        let snapshot = try read(line(workspace: (id, display), workspace("1", visible: true), workspace("6", on: "SIDE", visible: true)),
                                screens: ["MAIN", "SIDE"])
        #expect(snapshot.filter(\.isFocused).map(\.name) == [id])
    }

    @Test func noWorkspaceHasFocusOnADisplaySpacemanLeavesAlone() throws {
        let snapshot = try read(line(workspace: nil, workspace("1", visible: true, window(11))))
        #expect(snapshot.map(\.isFocused) == [false])
        #expect(snapshot.map(\.isVisible) == [true])
    }

    /// A window Spaceman ignores, such as one of StableBar's own, has focus but no workspace.
    @Test func aWindowOutsideEveryWorkspaceLeavesTheFocusedWorkspace() throws {
        let snapshot = try read(line(focused: #"{"window_id":99,"bundle_id":null,"workspace":null,"display":null}"#, workspace("1", visible: true, window(11))))
        #expect(snapshot.map(\.isFocused) == [true])
        #expect(!snapshot[0].windows[0].isFocused)
    }

    /// A pinned window shows on every workspace and keeps the one it was pinned on.
    @Test func aFocusedPinnedWindowLeavesFocusOnTheWorkspaceOnScreen() throws {
        let snapshot = try read(line(focused: focus(11, "1"), workspace: ("2", "MAIN"),
                                     workspace("1", window(11)), workspace("2", visible: true)))
        #expect(snapshot.map(\.isFocused) == [false, true])
    }

    @Test func aWindowWithoutABundleIDAndAnAppWithoutANameStillShow() throws {
        let snapshot = try read(line(workspace("1", visible: true, window(11, nil), window(12, "com.example.new"))))
        #expect(snapshot[0].windows.map(\.app.name) == ["Unknown app", "com.example.new"])
        #expect(snapshot[0].windows.map(\.app.bundleID) == ["Unknown app", "com.example.new"])
    }

    /// An app may not have its name yet in the snapshot its first window comes in.
    @Test func anAppsNameIsReadOnceItHasOne() throws {
        var spaceman = SpacemanWorkspaces()
        try spaceman.receive(line(workspace("1", visible: true, window(11))))
        var reads = 0
        #expect(spaceman.workspaces(screens: ["MAIN"]) { _ in nil }?[0].apps.map(\.name) == ["com.apple.Safari"])
        for _ in 0..<2 {
            #expect(spaceman.workspaces(screens: ["MAIN"]) { _ in reads += 1; return "Safari" }?[0].apps.map(\.name) == ["Safari"])
        }
        #expect(reads == 1)
    }

    // MARK: Separate workspaces on each display

    @Test func aNumberBothDisplaysHaveIsNamedAfterTheSecondOnesDisplay() throws {
        let snapshot = try read(line(workspace: ("1", "SIDE"), workspace("1", visible: true, window(11)), workspace("2"), workspace("D", window(14)),
                                     workspace("1", on: "SIDE", visible: true, window(21)), workspace("2", on: "SIDE")),
                                screens: ["MAIN", "SIDE"])
        #expect(snapshot.map(\.name) == ["1", "2", "D", "2:1", "2:2"])
        #expect(snapshot.map(\.label) == ["1", "2", "D", "1", "2"])
        #expect(snapshot.map(\.isFocused) == [false, false, false, true, false])
        #expect(snapshot[3].windows[0].app.workspace == "2:1")
    }
}

/// The store with a scratch command in place of `spaceman`, which logs its arguments and runs `body`.
@Suite @MainActor struct SpacemanStoreTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let store = WorkspaceStore()

    private func start(_ body: String) throws {
        let executable = directory.appending(path: "spaceman")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho \"$*\" >> '\(directory.path)/calls'\n\(body)\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        store.reconnectDelay = 30
        store.executablePath = { executable.path }
        store.log = { _ in }
        store.displayIDs = { ["MAIN", "SIDE"] }
        store.configure(source: .spaceman, workspaces: true, mode: false)
    }

    private func stop() {
        store.stop()
        try? FileManager.default.removeItem(at: directory)
    }

    private var calls: [Substring] {
        ((try? String(contentsOf: directory.appending(path: "calls"), encoding: .utf8)) ?? "").split(separator: "\n")
    }

    /// Both displays with their own workspaces 1 and 2, with focus on `focused` of the main one, and `windows` where they are.
    private static func snapshot(focused: String = "1", windows: [(id: Int, workspace: String, display: String)] = [(11, "1", "MAIN"), (12, "1", "MAIN")]) -> String {
        let workspaces = ["MAIN", "SIDE"].flatMap { display in
            ["1", "2"].map { id in
                let windows = windows.filter { $0.workspace == id && $0.display == display }
                    .map { #"{"id":\#($0.id),"bundle_id":"com.apple.Safari"}"# }.joined(separator: ",")
                return #"{"id":"\#(id)","display":"\#(display)","visible":\#(id == (display == "MAIN" ? focused : "1")),"windows":[\#(windows)]}"#
            }
        }.joined(separator: ",")
        return #"{"version":1,"focused":null,"focused_workspace":{"workspace":"\#(focused)","display":"MAIN"},"workspaces":[\#(workspaces)]}"#
    }

    /// Sends a snapshot on connect and `next` once a file named `event` appears.
    private static func stream(next: String = snapshot(focused: "2")) -> String {
        """
        [ "$2" = subscribe ] || exit 0
        printf '%s\\n' '\(snapshot())'
        while [ ! -f "${0%/*}/event" ]; do /bin/sleep 0.01; done
        printf '%s\\n' '\(next)'
        exec /usr/bin/tail -f /dev/null
        """
    }

    private func sendNext() throws { try Data().write(to: directory.appending(path: "event")) }

    private func focusedWorkspace() -> String? { store.workspaces.first(where: \.isFocused)?.name }

    private func windows(in workspace: String) -> [Int]? { store.workspaces.first { $0.name == workspace }?.windows.map(\.id) }

    /// Drops the main display's first `count` windows on `workspace`.
    private func drop(_ count: Int = 1, on workspace: String) throws -> Task<Void, Never> {
        let payload = try #require(store.windowDrag.begin(source: .spaceman, windows: Array(store.workspaces[0].windows.prefix(count))))
        return try #require(store.moveWindows(payload, to: workspace))
    }

    @Test func theStreamAloneKeepsTheWorkspacesUpToDate() async throws {
        defer { stop() }
        try start(Self.stream())
        try await awaitCondition { focusedWorkspace() == "1" }
        #expect(store.connectionStatus == .connected)
        try sendNext()
        try await awaitCondition { focusedWorkspace() == "2" }
        #expect(store.workspaces.map(\.isVisible) == [false, true, true, false])
        #expect(calls == ["ctl subscribe"])
    }

    /// The display goes with the workspace, since each display can have its own workspace 1, even an empty one.
    @Test func clicksSwitchWorkspacesAndFocusWindows() async throws {
        defer { stop() }
        try start(Self.stream())
        try await awaitCondition { store.workspaces.count == 4 }
        store.select(store.workspaces[1])
        try await awaitCondition { calls.count == 2 }
        store.select(store.workspaces[2])
        try await awaitCondition { calls.count == 3 }
        await store.focus(store.workspaces[0].windows[0])?.value
        #expect(calls == ["ctl subscribe", "ctl switch-target 2 --display MAIN", "ctl switch-target 1 --display SIDE",
                          "ctl switch-target 1 --window 11"])
        #expect(store.error == nil)
    }

    /// The command palette keeps the windows it opened with, and one can move before it's picked.
    @Test func aWindowThatMovedSinceIsFocusedWhereItIsNow() async throws {
        defer { stop() }
        try start(Self.stream(next: Self.snapshot(windows: [(11, "2", "SIDE"), (12, "1", "MAIN")])))
        try await awaitCondition { store.workspaces.count == 4 }
        let window = store.workspaces[0].windows[0]
        try sendNext()
        try await awaitCondition { windows(in: "2:2") == [11] }
        await store.focus(window)?.value
        #expect(calls == ["ctl subscribe", "ctl switch-target 2 --window 11"])
    }

    // MARK: Dragging

    /// Spaceman answers before it moves a window, so the drop isn't over until the stream shows the window there.
    @Test func aDropLastsUntilTheStreamShowsTheWindowMoved() async throws {
        defer { stop() }
        try start(Self.stream(next: Self.snapshot(windows: [(12, "1", "MAIN"), (11, "1", "SIDE")])))
        try await awaitCondition { store.workspaces.count == 4 }
        let move = try drop(on: "2:1")
        try await awaitCondition { calls.contains("ctl move-window --window 11 1 --display SIDE") }
        #expect(store.moveTask != nil)
        #expect(windows(in: "1") == [11, 12])
        try sendNext()
        await move.value
        #expect(windows(in: "1") == [12])
        #expect(windows(in: "2:1") == [11])
        #expect(focusedWorkspace() == "1")
        #expect(store.error == nil)
    }

    /// The main display's workspaces keep their number, so another main display renames the ones both displays have.
    @Test func aWindowLandsWhenTheMainDisplayChangesDuringItsMove() async throws {
        defer { stop() }
        try start(Self.stream(next: Self.snapshot(windows: [(12, "1", "MAIN"), (11, "1", "SIDE")])))
        try await awaitCondition { store.workspaces.count == 4 }
        let move = try drop(on: "2:1")
        try await awaitCondition { calls.count == 2 }
        store.displayIDs = { ["SIDE", "MAIN"] }
        try sendNext()
        await move.value
        #expect(windows(in: "1") == [11])
        #expect(windows(in: "2:1") == [12])
        #expect(store.error == nil)
    }

    @Test func anAppsWindowsMoveOneAfterTheOther() async throws {
        defer { stop() }
        try start("""
        [ "$2" = move-window ] && { : > "${0%/*}/moved$4"; exit 0; }
        [ "$2" = subscribe ] || exit 1
        printf '%s\\n' '\(Self.snapshot())'
        while [ ! -f "${0%/*}/moved11" ]; do /bin/sleep 0.01; done
        printf '%s\\n' '\(Self.snapshot(windows: [(11, "2", "MAIN"), (12, "1", "MAIN")]))'
        while [ ! -f "${0%/*}/moved12" ]; do /bin/sleep 0.01; done
        printf '%s\\n' '\(Self.snapshot(windows: [(11, "2", "MAIN"), (12, "2", "MAIN")]))'
        exec /usr/bin/tail -f /dev/null
        """)
        try await awaitCondition { store.workspaces.count == 4 }
        await (try drop(2, on: "2")).value
        #expect(windows(in: "2") == [11, 12])
        #expect(calls == ["ctl subscribe", "ctl move-window --window 11 2 --display MAIN", "ctl move-window --window 12 2 --display MAIN"])
        #expect(store.error == nil)
    }

    /// Spaceman's command succeeds even when it then refuses the move.
    @Test func aMoveTheStreamNeverShowsIsAFailure() async throws {
        defer { stop() }
        try start(Self.stream())
        try await awaitCondition { store.workspaces.count == 4 }
        await (try drop(on: "2")).value
        #expect(store.error == "Spaceman didn’t move the window.")
        #expect(windows(in: "1") == [11, 12])
        #expect(store.moveTask == nil)
        #expect(calls == ["ctl subscribe", "ctl move-window --window 11 2 --display MAIN"])
    }

    @Test func aWindowThatClosesDuringItsMoveIsNoFailure() async throws {
        defer { stop() }
        try start("""
        [ "$2" = move-window ] && : > "${0%/*}/event"
        \(Self.stream(next: Self.snapshot(windows: [(12, "1", "MAIN")])))
        """)
        try await awaitCondition { store.workspaces.count == 4 }
        await (try drop(on: "2")).value
        #expect(store.error == nil)
        #expect(windows(in: "1") == [12])
    }

    /// Without the stream, nothing says whether the window moved.
    @Test func aDisconnectDuringAMoveStaysTheError() async throws {
        defer { stop() }
        try start("""
        [ "$2" = move-window ] && { : > "${0%/*}/event"; exit 0; }
        printf '%s\\n' '\(Self.snapshot())'
        while [ ! -f "${0%/*}/event" ]; do /bin/sleep 0.01; done
        """)
        try await awaitCondition { store.workspaces.count == 4 }
        await (try drop(on: "2")).value
        try await awaitCondition { store.error == "Spaceman disconnected. Reconnecting…" }
        #expect(store.moveTask == nil)
    }

    @Test func aPausedSpacemanRefusesADropAtOnce() async throws {
        defer { stop() }
        try start("""
        [ "$2" = move-window ] && { echo 'automatic tiling is paused' >&2; exit 1; }
        \(Self.stream())
        """)
        try await awaitCondition { store.workspaces.count == 4 }
        await (try drop(on: "2")).value
        #expect(store.error == "automatic tiling is paused")
    }

    @Test func aPausedSpacemanSaysSoAfterAClick() async throws {
        defer { stop() }
        try start("""
        [ "$2" = switch-target ] && { echo 'automatic tiling is paused' >&2; exit 1; }
        \(Self.stream())
        """)
        try await awaitCondition { store.workspaces.count == 4 }
        store.select(store.workspaces[1])
        try await awaitCondition { store.error != nil }
        #expect(store.error == "automatic tiling is paused")
        // The next snapshot shows the workspaces again.
        try sendNext()
        try await awaitCondition { store.error == nil }
    }

    @Test(arguments: ["spaceman 0.3.11", "spaceman 0.2.0"])
    func anOlderSpacemanAsksForAnUpdate(version: String) async throws {
        defer { stop() }
        try start("""
        [ "$1" = --version ] && { echo '\(version)'; exit 0; }
        echo 'expected status|debug|settings' >&2; exit 1
        """)
        try await awaitCondition { store.connectionError != nil }
        #expect(store.connectionError == "StableBar needs Spaceman 0.4 or later. Update Spaceman to show its workspaces.")
        #expect(store.error == store.connectionError)
    }

    @Test(arguments: ["spaceman 0.4.0-beta.6", "spaceman 1.0.0", ""])
    func aSpacemanThatIsntRunningReadsAsDisconnected(version: String) async throws {
        defer { stop() }
        try start("""
        [ "$1" = --version ] && { echo '\(version)'; exit 0; }
        exit 1
        """)
        try await awaitCondition { store.connectionError != nil }
        #expect(store.connectionError == "Spaceman disconnected. Reconnecting…")
    }

    @Test func windowsMoveButDontClose() {
        #expect(WorkspaceSource.spaceman.supportsWindowMoves)
        #expect(!WorkspaceSource.spaceman.closesWindows)
        #expect(WorkspaceSource.spaceman.capturesWindows)
    }
}
