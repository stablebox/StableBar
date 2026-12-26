import Foundation
import Testing
@testable import StableBar

@Test @MainActor func eventOnlyScriptsRunAtStartupAndOnExplicitRefresh() async throws {
    let log = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let script = ScriptWidget()
    defer {
        script.stop()
        try? FileManager.default.removeItem(at: log)
    }
    script.start(command: """
        printf '%s\n' "$SENDER" >> "$LOG"
        printf '{"text":"%s","interval":0.01}' "$SENDER"
        """, interval: nil, environment: ["LOG": log.path])
    for _ in 0..<100 {
        if script.output.text == "startup" { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(script.output.text == "startup")
    try await Task.sleep(for: .milliseconds(120))
    #expect(try String(contentsOf: log, encoding: .utf8) == "startup\n")
    script.refresh(ScriptEvent(sender: "manual"))
    for _ in 0..<100 {
        if script.output.text == "manual" { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(script.output.text == "manual")
    try await Task.sleep(for: .milliseconds(120))
    #expect(try String(contentsOf: log, encoding: .utf8) == "startup\nmanual\n")
}

@Test @MainActor func eventBurstsFinishCurrentCommandThenRunLatestPayloadWithoutOverlap() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let log = directory.appending(path: "commands")
    let started = directory.appending(path: "started")
    let release = directory.appending(path: "release")
    let script = ScriptWidget()
    defer {
        script.stop()
        try? FileManager.default.removeItem(at: directory)
    }
    // The startup command runs until the test releases it, which other tests can delay for seconds.
    script.start(command: """
        printf 'begin:%s:%s\n' "$SENDER" "$INFO" >> "$LOG"
        if [ "$SENDER" = startup ]; then
            touch "$STARTED"
            while [ ! -f "$RELEASE" ]; do sleep 0.01; done
        fi
        printf 'end:%s:%s\n' "$SENDER" "$INFO" >> "$LOG"
        printf '%s:%s' "$SENDER" "$INFO"
        """, interval: nil, timeout: 120,
        environment: ["LOG": log.path, "STARTED": started.path, "RELEASE": release.path, "INFO": "initial"])
    for _ in 0..<100 {
        if FileManager.default.fileExists(atPath: started.path) { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    try #require(FileManager.default.fileExists(atPath: started.path))
    script.refresh(ScriptEvent(sender: "first", environment: ["INFO": "discarded"]))
    script.refresh(ScriptEvent(sender: "second", environment: ["INFO": "discarded too"]))
    script.refresh(ScriptEvent(sender: "latest", environment: ["INFO": "final 'quoted' = value"]))
    try Data().write(to: release)
    for _ in 0..<100 {
        if script.output.text == "latest:final 'quoted' = value" { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(script.output.text == "latest:final 'quoted' = value")
    #expect(script.error == nil)
    #expect(try String(contentsOf: log, encoding: .utf8) == """
        begin:startup:initial
        end:startup:initial
        begin:latest:final 'quoted' = value
        end:latest:final 'quoted' = value

        """)
}

@Test @MainActor func startingAScriptAgainStopsItsPreviousCommand() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let started = directory.appending(path: "started")
    let release = directory.appending(path: "release")
    let completed = directory.appending(path: "completed")
    let script = ScriptWidget()
    defer {
        script.stop()
        try? FileManager.default.removeItem(at: directory)
    }
    script.start(command: """
        touch "$STARTED"
        while [ ! -f "$RELEASE" ]; do sleep 0.01; done
        touch "$COMPLETED"
        printf Old
        """, interval: nil, timeout: 4,
        environment: ["STARTED": started.path, "RELEASE": release.path, "COMPLETED": completed.path])
    for _ in 0..<100 {
        if FileManager.default.fileExists(atPath: started.path) { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    try #require(FileManager.default.fileExists(atPath: started.path))
    script.start(command: "printf New", interval: nil)
    for _ in 0..<100 {
        if script.output.text == "New" { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(script.output.text == "New")
    try Data().write(to: release)
    try await Task.sleep(for: .milliseconds(120))
    #expect(script.output.text == "New")
    #expect(!FileManager.default.fileExists(atPath: completed.path))
}

@Test @MainActor func completedActionCannotRestartAReplacedWidget() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let configurationDirectory = directory.appending(path: "config")
    try FileManager.default.createDirectory(at: configurationDirectory, withIntermediateDirectories: true)
    let url = configurationDirectory.appending(path: "config.json")
    let log = directory.appending(path: "commands")
    let started = directory.appending(path: "started")
    let release = directory.appending(path: "release")
    var widget: [String: Any] = [
        "id": "replace", "type": "script", "position": "right", "interval": NSNull(), "timeout": 120,
        "command": "printf 'old\\n' >> \"$LOG\"; printf Old"
    ]
    var configuration: [String: Any] = [
        "widgets": [widget],
        "environment": ["LOG": log.path, "STARTED": started.path, "RELEASE": release.path]
    ]
    try JSONSerialization.data(withJSONObject: configuration).write(to: url, options: .atomic)
    let store = BarStore(configurationURL: url)
    defer {
        store.stop()
        try? FileManager.default.removeItem(at: directory)
    }
    store.configurationStore.reloadConfiguration()
    let original = try #require(store.widgetScripts.scripts["replace"])
    for _ in 0..<100 {
        if original.output.text == "Old" { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    try #require(original.output.text == "Old")
    let originalWidget = try #require(store.configuration?.widgets.first)
    let action = store.widgetScripts.runAction("touch \"$STARTED\"; while [ ! -f \"$RELEASE\" ]; do sleep 0.01; done", widget: originalWidget)
    for _ in 0..<100 {
        if FileManager.default.fileExists(atPath: started.path) { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    try #require(FileManager.default.fileExists(atPath: started.path))
    widget["command"] = "printf 'new\\n' >> \"$LOG\"; printf New"
    configuration["widgets"] = [widget]
    try JSONSerialization.data(withJSONObject: configuration).write(to: url, options: .atomic)
    store.configurationStore.reloadConfiguration()
    let replacement = try #require(store.widgetScripts.scripts["replace"])
    #expect(replacement !== original)
    for _ in 0..<100 {
        if replacement.output.text == "New" { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    try #require(replacement.output.text == "New")
    try Data().write(to: release)
    await action.value
    try await Task.sleep(for: .milliseconds(120))
    #expect(replacement.output.text == "New")
    #expect(store.widgetScripts.actionErrors.isEmpty)
    #expect(try String(contentsOf: log, encoding: .utf8) == "old\nnew\n")
}

@Test @MainActor func styleReloadPreservesErroredScriptOutputAndHistory() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let configurationDirectory = directory.appending(path: "config")
    try FileManager.default.createDirectory(at: configurationDirectory, withIntermediateDirectories: true)
    let url = configurationDirectory.appending(path: "config.json")
    let failure = directory.appending(path: "failure")
    var widget: [String: Any] = [
        "id": "history", "type": "script", "position": "right", "interval": NSNull(),
        "command": """
            if [ -f "$FAILURE" ]; then printf Offline >&2; exit 1; fi
            printf '{"text":"Ready","value":0.3}'
            """,
        "environment": ["FAILURE": failure.path]
    ]
    try JSONSerialization.data(withJSONObject: ["widgets": [widget]]).write(to: url, options: .atomic)
    let store = BarStore(configurationURL: url)
    defer {
        store.stop()
        try? FileManager.default.removeItem(at: directory)
    }
    store.configurationStore.reloadConfiguration()
    let script = try #require(store.widgetScripts.scripts["history"])
    for _ in 0..<100 {
        if script.output.text == "Ready" { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    try #require(script.output.text == "Ready")
    try Data().write(to: failure)
    script.refresh(ScriptEvent(sender: "check"))
    for _ in 0..<100 {
        if script.error == "Offline" { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    try #require(script.error == "Offline")
    widget["style"] = ["background": "#112233"]
    try JSONSerialization.data(withJSONObject: ["widgets": [widget]]).write(to: url, options: .atomic)
    store.configurationStore.reloadConfiguration()
    #expect(store.configurationError == nil)
    #expect(store.widgetScripts.scripts["history"] === script)
    #expect(script.output.text == "Ready")
    #expect(script.samples == [0.3])
    #expect(script.error == "Offline")
}

@Test @MainActor func scriptEnvironmentCombinesConfigurationWidgetAndEventContext() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appending(path: "config.json")
    let configuration: [String: Any] = [
        "environment": ["ROOT_ONLY": "root", "SHARED": "root", "NAME": "incorrect", "CONFIG_DIR": "incorrect", "STABLEBAR": "incorrect",
                        "STABLEBAR_STATE_DIR": "incorrect"],
        "widgets": [[
            "id": "environment", "type": "script", "position": "right", "interval": NSNull(),
            "events": ["custom"],
            "environment": ["SHARED": "widget", "NAME": "also incorrect", "CONFIG_DIR": "also incorrect",
                            "STABLEBAR_CONFIG": "also incorrect", "STABLEBAR_STATE_DIR": "also incorrect", "INFO": "initial"],
            "command": """
                printf '%s|%s|%s|%s|%s|%s|%s|%s|%s|%s' "$ROOT_ONLY" "$SHARED" "$NAME" "$CONFIG_DIR" "$STABLEBAR" "$STABLEBAR_CONFIG" \
                  "$STABLEBAR_STATE_DIR" "$([ -d "$STABLEBAR_STATE_DIR" ] && echo created)" "$SENDER" "$INFO"
                """
        ]]
    ]
    try JSONSerialization.data(withJSONObject: configuration).write(to: url, options: .atomic)
    let store = BarStore(configurationURL: url)
    defer {
        store.stop()
        try? FileManager.default.removeItem(at: directory)
    }
    let state = ScriptStateFolder(configuration: url, root: directory.appending(path: "State", directoryHint: .isDirectory))
    store.widgetScripts.stateFolder = state
    store.configurationStore.reloadConfiguration()
    let script = try #require(store.widgetScripts.scripts["environment"])
    let bar = "\(try #require(Bundle.main.executablePath))|\(url.path)|\(state.url.path)|created"
    let startup = "root|widget|environment|\(directory.path)|\(bar)|startup|initial"
    try await awaitCondition { script.output.text == startup }
    store.widgetScripts.refreshScripts(for: "custom", environment: [
        "SHARED": "event", "NAME": "incorrect", "CONFIG_DIR": "incorrect", "STABLEBAR": "incorrect", "STABLEBAR_CONFIG": "incorrect",
        "STABLEBAR_STATE_DIR": "incorrect", "SENDER": "incorrect", "INFO": "quoted ' = value"
    ])
    let refreshed = "root|event|environment|\(directory.path)|\(bar)|custom|quoted ' = value"
    try await awaitCondition { script.output.text == refreshed }
    #expect(script.error == nil)
}

@Test @MainActor func providersGetTheBarsStateFolderThatTheirEnvironmentCantReplace() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appending(path: "config.json")
    let configuration: [String: Any] = [
        "environment": ["STABLEBAR_STATE_DIR": "incorrect"],
        "providers": ["usage": [
            "type": "command", "interval": 60, "environment": ["STABLEBAR_STATE_DIR": "also incorrect"],
            "command": #"[ -d "$STABLEBAR_STATE_DIR" ] && printf '%s' "$STABLEBAR_STATE_DIR""#
        ]],
        "widgets": [["id": "reader", "type": "provider", "provider": "usage", "position": "right"]]
    ]
    try JSONSerialization.data(withJSONObject: configuration).write(to: url, options: .atomic)
    let store = BarStore(configurationURL: url)
    defer {
        store.stop()
        try? FileManager.default.removeItem(at: directory)
    }
    let state = ScriptStateFolder(configuration: url, root: directory.appending(path: "State", directoryHint: .isDirectory))
    store.widgetScripts.stateFolder = state
    store.configurationStore.reloadConfiguration()
    let provider = try #require(store.widgetScripts.providers["usage"])
    try await awaitCondition { provider.output.text == state.url.path }
    #expect(provider.error == nil)
}

@Test @MainActor func aScriptThatKeepsRunningGetsItsStateFolderOnceItCanBeCreated() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appending(path: "config.json")
    let configuration: [String: Any] = ["widgets": [[
        "id": "saver", "type": "script", "position": "right", "interval": NSNull(), "events": ["custom"],
        "command": #"[ -d "$STABLEBAR_STATE_DIR" ] && echo "$SENDER found" || echo "$SENDER missing""#
    ]]]
    try JSONSerialization.data(withJSONObject: configuration).write(to: url, options: .atomic)
    // A file where the folder's parent belongs keeps it from being created.
    let root = directory.appending(path: "State")
    try Data().write(to: root)
    let store = BarStore(configurationURL: url)
    defer {
        store.stop()
        try? FileManager.default.removeItem(at: directory)
    }
    store.widgetScripts.stateFolder = ScriptStateFolder(configuration: url, root: root)
    store.configurationStore.reloadConfiguration()
    let script = try #require(store.widgetScripts.scripts["saver"])
    try await awaitCondition { script.output.text == "startup missing" }
    try FileManager.default.removeItem(at: root)
    store.widgetScripts.refreshScripts(for: "custom")
    try await awaitCondition { script.output.text == "custom found" }
}

@Test @MainActor func aBarWhoseWidgetsRunNoCommandMakesNoStateFolder() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appending(path: "config.json")
    let configuration: [String: Any] = ["widgets": [
        ["id": "cpu", "type": "system", "position": "right"],
        ["id": "label", "type": "text", "position": "left", "text": "Hello"]
    ]]
    try JSONSerialization.data(withJSONObject: configuration).write(to: url, options: .atomic)
    let store = BarStore(configurationURL: url)
    defer {
        store.stop()
        try? FileManager.default.removeItem(at: directory)
    }
    let state = ScriptStateFolder(configuration: url, root: directory.appending(path: "State", directoryHint: .isDirectory))
    store.widgetScripts.stateFolder = state
    store.configurationStore.reloadConfiguration()
    try #require(store.widgetScripts.providers["system"] != nil)
    #expect(!FileManager.default.fileExists(atPath: state.url.path))
}

@Test(arguments: [false, true]) @MainActor
func widgetActionsRunInOrderAndStoppingCancelsQueuedWork(stop: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let log = directory.appending(path: "actions")
    let started = directory.appending(path: "started")
    let release = directory.appending(path: "release")
    let configuration: [String: Any] = [
        "environment": ["LOG": log.path, "STARTED": started.path, "RELEASE": release.path],
        "widgets": [
            // The first action runs until the test releases it, which other tests can delay for seconds.
            ["id": "volume", "type": "text", "position": "right", "text": "Volume", "timeout": 120],
            ["id": "other", "type": "text", "position": "left", "text": "Other", "timeout": 4]
        ]
    ]
    let store = BarStore()
    store.configuration = try JSONDecoder().decode(Configuration.self, from: JSONSerialization.data(withJSONObject: configuration))
    defer {
        store.stop()
        try? FileManager.default.removeItem(at: directory)
    }
    let widgets = try #require(store.configuration?.widgets)
    let first = store.widgetScripts.runAction("""
        printf 'begin:first\n' >> "$LOG"
        touch "$STARTED"
        while [ ! -f "$RELEASE" ]; do sleep 0.01; done
        printf 'end:first\n' >> "$LOG"
        """, widget: widgets[0])
    for _ in 0..<100 {
        if FileManager.default.fileExists(atPath: started.path) { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    try #require(FileManager.default.fileExists(atPath: started.path))
    let second = store.widgetScripts.runAction("printf 'second\\n' >> \"$LOG\"", widget: widgets[0])
    let third = store.widgetScripts.runAction("printf 'third\\n' >> \"$LOG\"", widget: widgets[0])
    let other = store.widgetScripts.runAction("printf 'other\\n' >> \"$LOG\"", widget: widgets[1])
    await other.value
    #expect(try String(contentsOf: log, encoding: .utf8) == "begin:first\nother\n")
    if stop {
        store.stop()
    } else {
        try Data().write(to: release)
    }
    await first.value
    await second.value
    await third.value
    let expected = stop ? "begin:first\nother\n" : "begin:first\nother\nend:first\nsecond\nthird\n"
    #expect(try String(contentsOf: log, encoding: .utf8) == expected)
    #expect(store.widgetScripts.actionErrors.isEmpty)
}

@Test @MainActor func triggerDataCannotReplaceLoginShellVariables() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appending(path: "config.json")
    try Data(#"""
    {"widgets":[{"id":"external","type":"script","position":"right","interval":null,"events":["external"],
      "command":"printf '%s|%s' \"$HOME\" \"$INFO\""}]}
    """#.utf8).write(to: url)
    let store = BarStore(configurationURL: url)
    defer {
        store.stop()
        try? FileManager.default.removeItem(at: directory)
    }
    store.configurationStore.reloadConfiguration()
    let script = try #require(store.widgetScripts.scripts["external"])
    let home = try #require(shellEnvironment.withLock { $0["HOME"] })
    for _ in 0..<100 {
        if script.output.text == "\(home)|" { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    _ = try store.handle(RuntimeRequest(action: .trigger, id: "external", environment: ["HOME": "/nowhere", "INFO": "payload"]))
    for _ in 0..<100 {
        if script.output.text == "\(home)|payload" { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(script.output.text == "\(home)|payload")
}

@Test func builtInEventsMatchTheGuideTable() throws {
    let guide = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "docs/create-a-widget.md")
    let lines = try String(contentsOf: guide, encoding: .utf8).components(separatedBy: "\n")
    let header = try #require(lines.firstIndex(of: "| Event | Sent when | `INFO` |"))
    let rows = lines[(header + 2)...].prefix { $0.hasPrefix("| ") }.map { row in
        row.dropFirst(2).dropLast(2).components(separatedBy: " | ")
    }
    try #require(rows.allSatisfy { $0.count == 3 })
    #expect(rows.map { $0[0] } == BuiltInEvent.allCases.map { "`\($0.rawValue)`" })
    #expect(rows.map { $0[1] } == BuiltInEvent.allCases.map(\.trigger))
    #expect(rows.map { $0[2] } == BuiltInEvent.allCases.map(\.info))
}

@Test @MainActor func sendingABuiltInEventPassesItsVariablesToTheScript() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appending(path: "config.json")
    try Data(#"""
    {"widgets":[{"id":"front","type":"script","position":"right","interval":null,"events":["frontApp"],
      "command":"printf '%s:%s' \"$SENDER\" \"${INFO:-none}\""}]}
    """#.utf8).write(to: url)
    let store = BarStore(configurationURL: url)
    defer {
        store.stop()
        try? FileManager.default.removeItem(at: directory)
    }
    store.configurationStore.reloadConfiguration()
    let script = try #require(store.widgetScripts.scripts["front"])
    for _ in 0..<100 {
        if script.output.text == "startup:none" { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(script.output.text == "startup:none")
    store.widgetScripts.send(.frontApp, ["INFO": "Safari"])
    for _ in 0..<100 {
        if script.output.text == "frontApp:Safari" { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(script.output.text == "frontApp:Safari")
}

@Test func notificationInfoKeepsDatesAndLeavesOutData() {
    let payload: [String: Any] = [
        "Name": "Song", "Play Date": Date(timeIntervalSince1970: 0), "Artwork": Data([1, 2, 3]),
        "Album": ["Year": 1999, "Added": Date(timeIntervalSince1970: 60), "Tracks": [1, Data(), Date(timeIntervalSince1970: 120)]]
    ]
    #expect(notificationInfo(payload) == """
        {"Album":{"Added":"1970-01-01T00:01:00Z","Tracks":[1,"1970-01-01T00:02:00Z"],"Year":1999},\
        "Name":"Song","Play Date":"1970-01-01T00:00:00Z"}
        """)
}

@Test @MainActor func aSliderThatMovesFasterThanItsCommandRunsItWithTheNewestValueInItsTurn() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let log = directory.appending(path: "actions")
    let release = directory.appending(path: "release")
    let configuration: [String: Any] = [
        "environment": ["LOG": log.path, "RELEASE": release.path],
        "widgets": [["id": "time", "type": "text", "position": "right", "text": "Time", "timeout": 120]]
    ]
    let store = BarStore()
    store.configuration = try JSONDecoder().decode(Configuration.self, from: JSONSerialization.data(withJSONObject: configuration))
    defer {
        store.stop()
        try? FileManager.default.removeItem(at: directory)
    }
    let widget = try #require(store.configuration?.widgets.first)
    let slider = BlockAction.latest(.command(#"while [ ! -f "$RELEASE" ]; do sleep 0.01; done; printf "slider:$VALUE\n" >> "$LOG""#))
    func move(to value: Int) -> Task<Void, Never> {
        store.widgetScripts.runAction(slider, widget: widget, event: ScriptEvent(sender: "control.changed", environment: ["VALUE": String(value)]))
    }
    var tasks = [store.widgetScripts.runAction(#"while [ ! -f "$RELEASE" ]; do sleep 0.01; done; printf 'first\n' >> "$LOG""#, widget: widget)]
    tasks += (1...3).map(move)
    tasks.append(store.widgetScripts.runAction(#"printf 'button\n' >> "$LOG""#, widget: widget))
    tasks += (4...6).map(move)
    try Data().write(to: release)
    for task in tasks { await task.value }
    #expect(try String(contentsOf: log, encoding: .utf8) == "first\nslider:3\nbutton\nslider:6\n")
    #expect(store.widgetScripts.actionErrors.isEmpty)
}

@Test @MainActor func aSliderThatMovesWhileItsCommandRunsRunsItAgainWithTheNewestValue() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let log = directory.appending(path: "actions")
    let started = directory.appending(path: "started")
    let release = directory.appending(path: "release")
    let configuration: [String: Any] = [
        "environment": ["LOG": log.path, "STARTED": started.path, "RELEASE": release.path],
        "widgets": [["id": "time", "type": "text", "position": "right", "text": "Time", "timeout": 120]]
    ]
    let store = BarStore()
    store.configuration = try JSONDecoder().decode(Configuration.self, from: JSONSerialization.data(withJSONObject: configuration))
    defer {
        store.stop()
        try? FileManager.default.removeItem(at: directory)
    }
    let widget = try #require(store.configuration?.widgets.first)
    let slider = BlockAction.latest(.command(#"touch "$STARTED"; while [ ! -f "$RELEASE" ]; do sleep 0.01; done; echo "$VALUE" >> "$LOG""#))
    func move(to value: Int) -> Task<Void, Never> {
        store.widgetScripts.runAction(slider, widget: widget, event: ScriptEvent(sender: "control.changed", environment: ["VALUE": String(value)]))
    }
    var tasks = [move(to: 1)]
    try await awaitCondition { FileManager.default.fileExists(atPath: started.path) }
    tasks += (2...4).map(move)
    try Data().write(to: release)
    for task in tasks { await task.value }
    #expect(try String(contentsOf: log, encoding: .utf8) == "1\n4\n")
}

@Test @MainActor func aMovingSliderLetsAStreamSendItsOutputBeforeItRestarts() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appending(path: "config.json")
    let log = directory.appending(path: "runs")
    let release = directory.appending(path: "release")
    let configuration: [String: Any] = [
        "widgets": [["id": "time", "type": "provider", "provider": "zones", "position": "right", "timeout": 120]],
        "providers": ["zones": [
            "type": "stream", "environment": ["LOG": log.path, "RELEASE": release.path],
            "command": #"echo run >> "$LOG"; while [ ! -f "$RELEASE" ]; do sleep 0.01; done; printf '{"text":"%s"}\n' "$VALUE"; exec sleep 120"#
        ]]
    ]
    try JSONSerialization.data(withJSONObject: configuration).write(to: url)
    let store = BarStore(configurationURL: url)
    defer {
        store.stop()
        try? FileManager.default.removeItem(at: directory)
    }
    store.configurationStore.reloadConfiguration()
    let widget = try #require(store.configuration?.widgets.first)
    let script = try #require(store.widgetScripts.scripts["time"])
    func runs() -> Int { (try? String(contentsOf: log, encoding: .utf8))?.split(separator: "\n").count ?? 0 }
    try await awaitCondition { runs() == 1 }
    for value in 1...3 {
        await store.widgetScripts.runAction(.latest(.command("true")), widget: widget,
                                            event: ScriptEvent(sender: "control.changed", environment: ["VALUE": String(value)])).value
    }
    #expect(script.diagnostics.restartCount == 0)
    try Data().write(to: release)
    try await awaitCondition { script.output.text == "3" }
    #expect(script.diagnostics.restartCount == 1)
    #expect(runs() == 2)
}

@Test @MainActor func aStreamThatEndsWithoutOutputStillRunsTheRefreshThatWaitedForIt() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appending(path: "config.json")
    let started = directory.appending(path: "started")
    let release = directory.appending(path: "release")
    let configuration: [String: Any] = [
        "widgets": [["id": "time", "type": "provider", "provider": "zones", "position": "right", "timeout": 120]],
        "providers": ["zones": [
            "type": "stream", "environment": ["STARTED": started.path, "RELEASE": release.path],
            "command": #"""
                if [ ! -f "$STARTED" ]; then touch "$STARTED"; while [ ! -f "$RELEASE" ]; do sleep 0.01; done; exit 1; fi
                printf '{"text":"%s"}\n' "$VALUE"; exec sleep 120
                """#
        ]]
    ]
    try JSONSerialization.data(withJSONObject: configuration).write(to: url)
    let store = BarStore(configurationURL: url)
    defer {
        store.stop()
        try? FileManager.default.removeItem(at: directory)
    }
    store.configurationStore.reloadConfiguration()
    let widget = try #require(store.configuration?.widgets.first)
    let script = try #require(store.widgetScripts.scripts["time"])
    try await awaitCondition { FileManager.default.fileExists(atPath: started.path) }
    await store.widgetScripts.runAction(.latest(.command("true")), widget: widget,
                                        event: ScriptEvent(sender: "control.changed", environment: ["VALUE": "5"])).value
    #expect(script.output.text != "5")
    try Data().write(to: release)
    try await awaitCondition { script.output.text == "5" }
}
