import AppKit
import Observation
import os
import SwiftUI
import Testing
@testable import StableBar

@Test @MainActor func incrementalScriptUpdateRefreshesOnlyAffectedWidgetAndStillAppliesAndClearsOverrides() async throws {
    let json = #"""
    {"widgets":[{"id":"a","type":"script","command":"true","position":"left"},
                {"id":"b","type":"script","command":"true","position":"right"}]}
    """#
    let configuration = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))
    let store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    store.configuration = configuration
    let a = ScriptWidget()
    let b = ScriptWidget()
    store.widgetScripts.scripts = ["a": a, "b": b]
    store.barPresentation.preparePresentations()
    defer { store.stop() }

    let presentationA = try #require(store.barPresentation.presentations["a"])
    let presentationB = try #require(store.barPresentation.presentations["b"])

    // Updating a's own color updates only a's presentation.
    try a.accept(ScriptOutput.read(Data(##"{"text":"1","color":"#ff0000"}"##.utf8)))
    #expect(presentationA.style.base.foreground == HexColor(0xff0000ff))
    #expect(presentationB.style.base.foreground == nil)

    // Emitting a cross-widget override and barStyle triggers a full update.
    try a.accept(ScriptOutput.read(Data(##"{"text":"2","barStyle":{"opacity":0.5},"widgetStyles":{"b":{"foreground":"#00ff00"}}}"##.utf8)))
    #expect(presentationB.style.base.foreground == HexColor(0x00ff00ff))
    #expect(store.barPresentation.barStyle.opacity == 0.5)

    // Clearing the cross-widget override and barStyle restores b and barStyle.
    try a.accept(ScriptOutput.read(Data(#"{"text":"3"}"#.utf8)))
    #expect(presentationB.style.base.foreground == nil)
    #expect(store.barPresentation.barStyle.opacity == nil)
}

@Test func adaptiveHexColorReusesEqualColorInstance() {
    let first = HexColor(light: 0x112233ff, dark: 0xaabbccff)
    let second = HexColor(light: 0x112233ff, dark: 0xaabbccff)
    #expect(first.color == second.color)
}

@Test func hardShadowsWithZeroRadiusStayEnabledWhileUncoloredShadowsSkip() {
    let hardShadow = WidgetAppearance(WidgetStyle(shadowRadius: 0, shadowColor: HexColor(0x000000ff), shadowOffsetX: 2, shadowOffsetY: 2),
                                      defaults: WidgetStyle())
    let noShadow = WidgetAppearance(WidgetStyle(), defaults: WidgetStyle())
    #expect(hardShadow.hasShadow)
    #expect(!noShadow.hasShadow)
}

@Test func configurationValueFastDecodePreservesBooleansNumbersAndCollections() throws {
    let data = Data(#"""
    {"flag":true,"zero":0,"one":1,"ratio":2.5,"text":"ok","nothing":null,
     "names":["a","b"],"items":[{"id":"x","enabled":false}]}
    """#.utf8)
    let object = try JSONDecoder().decode([String: ConfigurationValue].self, from: data)
    #expect(try object["flag"]?.decoded(Bool.self) == true)
    #expect(try object["zero"]?.decoded(Double.self) == 0)
    #expect(try object["one"]?.decoded(Double.self) == 1)
    #expect(try object["ratio"]?.decoded(Double.self) == 2.5)
    #expect(try object["text"]?.decoded(String.self) == "ok")
    #expect(object["nothing"] == .null)
    #expect(try object["names"]?.decoded([String].self) == ["a", "b"])
    let items = try object["items"]?.decoded([[String: ConfigurationValue]].self)
    #expect(items?.count == 1)
    #expect(try items?[0]["id"]?.decoded(String.self) == "x")
    #expect(try items?[0]["enabled"]?.decoded(Bool.self) == false)
}

@Test func cachedClockFormattersMatchAcrossFormatsAndTimeZones() throws {
    let utc = try JSONDecoder().decode(WidgetConfiguration.self, from: Data(#"""
    {"id":"utc","type":"clock","format":"yyyy-MM-dd HH:mm:ss","timeZone":"UTC","position":"right"}
    """#.utf8))
    let tokyo = try JSONDecoder().decode(WidgetConfiguration.self, from: Data(#"""
    {"id":"tokyo","type":"clock","format":"yyyy-MM-dd HH:mm:ss","timeZone":"Asia/Tokyo","position":"right"}
    """#.utf8))
    let instant = Date(timeIntervalSince1970: 1_700_000_000)
    let firstUTC = utc.label(output: nil, activeApp: nil, date: instant)
    let secondUTC = utc.label(output: nil, activeApp: nil, date: instant)
    let firstTokyo = tokyo.label(output: nil, activeApp: nil, date: instant)
    // Formatters built like the cache's, so the user's locale and calendar don't matter.
    func formatted(_ pattern: String, in zone: String) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = pattern
        formatter.timeZone = TimeZone(identifier: zone)
        return formatter.string(from: instant)
    }
    #expect(firstUTC == secondUTC)
    #expect(firstUTC.text == formatted("yyyy-MM-dd HH:mm:ss", in: "UTC"))
    #expect(firstUTC.fields["date"] == formatted("yyyy-MM-dd", in: "UTC"))
    #expect(firstUTC.fields["time"] == formatted("HH:mm:ss", in: "UTC"))
    #expect(firstTokyo.text == formatted("yyyy-MM-dd HH:mm:ss", in: "Asia/Tokyo"))
    #expect(firstTokyo.text != firstUTC.text)
}

@Test @MainActor func temporaryTextShowsAnEmptyScriptWidgetUntilItRunsOut() async throws {
    let json = #"""
    {"widgets":[{"id":"a","type":"script","command":"true","position":"left"}]}
    """#
    let store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    store.configuration = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))
    let a = ScriptWidget()
    store.widgetScripts.scripts = ["a": a]
    store.barPresentation.preparePresentations()
    defer { store.stop() }
    let presentation = try #require(store.barPresentation.presentations["a"])
    let clock = TestClock()
    presentation.clock = clock

    try a.accept(ScriptOutput.read(Data(#"{"text":""}"#.utf8)))
    #expect(presentation.hidden)
    try a.accept(ScriptOutput.read(Data(#"{"text":"","temporary":{"fields":{"text":"Saved"},"duration":1}}"#.utf8)))
    #expect(presentation.temporaryFields == ["text": "Saved"])
    #expect(!presentation.hidden)

    try await clock.waitForSleepers()
    clock.advance(by: .seconds(1))
    try await awaitCondition { presentation.temporaryFields == nil }
    #expect(presentation.hidden)
}

@Test @MainActor func scriptOutputSlicesNotifyOnlyObserversOfChangedKeys() async throws {
    let script = ScriptWidget()
    let initial = ScriptOutput(
        text: "14%",
        icon: "cpu",
        value: 0.141,
        fields: ["cpu": "14", "memory": "64", "load": "1.20"],
        lists: ["apps": [["name": "Xcode"]]],
        values: ["cpu": 0.141, "memory": 0.641],
        series: ["cpu": [0.10, 0.141]]
    )
    try script.accept(initial)

    // Updating lists, series, values, samples, and unrelated fields keeps unchanged slices quiet.
    let quietUpdate = ScriptOutput(
        text: "14%",
        icon: "cpu",
        value: 0.144,
        fields: ["cpu": "14", "memory": "64", "load": "1.35"],
        lists: ["apps": [["name": "Safari"]]],
        values: ["cpu": 0.144, "memory": 0.642],
        series: ["cpu": [0.141, 0.144]]
    )
    try await confirmation("Unchanged chrome, text and displayed fields stay quiet", expectedCount: 0) { changed in
        withObservationTracking {
            _ = script.chrome
            _ = script.text
            _ = script.icon
            _ = script.field("cpu")
            _ = script.field("memory")
        } onChange: { changed() }
        try script.accept(quietUpdate)
    }

    // Changing only `cpu` notifies `field("cpu")` without notifying `chrome` or `field("memory")`.
    let cpuUpdate = ScriptOutput(
        text: "15%",
        icon: "cpu",
        value: 0.151,
        fields: ["cpu": "15", "memory": "64", "load": "1.35"],
        lists: ["apps": [["name": "Safari"]]],
        values: ["cpu": 0.151, "memory": 0.642],
        series: ["cpu": [0.144, 0.151]]
    )
    try await confirmation("Changed cpu field notifies its observer", expectedCount: 1) { cpuChanged in
        try await confirmation("Unchanged memory field and chrome stay quiet", expectedCount: 0) { otherChanged in
            withObservationTracking { _ = script.field("cpu") } onChange: { cpuChanged() }
            withObservationTracking { _ = script.field("memory"); _ = script.chrome } onChange: { otherChanged() }
            try script.accept(cpuUpdate)
        }
    }

    // Direct property mutation stays in sync with slices.
    await confirmation("Direct icon mutation updates icon slice", expectedCount: 1) { iconChanged in
        withObservationTracking { _ = script.icon } onChange: { iconChanged() }
        script.output.icon = "bolt"
    }
    #expect(script.icon == "bolt")
}

@Test func blockDataNeedsCollectsOnlyReferencedSlicesAndDefersLiveLeaves() throws {
    let layout = try JSONDecoder().decode(PopupBlock.self, from: Data(#"""
    {"type":"row","children":[
      {"type":"column","children":[
        {"type":"row","children":[{"type":"text","text":"CPU"},{"type":"field","field":"cpu"},{"type":"text","text":"%"}]},
        {"type":"graph","source":"cpu","height":6}]},
      {"type":"column","children":[
        {"type":"row","children":[{"type":"text","text":"MEM"},{"type":"field","field":"memory"},{"type":"text","text":"%"}]},
        {"type":"progress","source":"memory","height":4}]}]}
    """#.utf8))
    let liveNeeds = layout.dataNeeds(liveLeaves: true)
    #expect(liveNeeds.fields.isEmpty)
    #expect(liveNeeds.values.isEmpty)
    #expect(liveNeeds.targets.isEmpty)
    #expect(liveNeeds.series.isEmpty)
    #expect(liveNeeds.lists.isEmpty)
    #expect(!liveNeeds.readsSamples)
    #expect(!liveNeeds.readsStyles)
    #expect(!liveNeeds.readsMenu)
    #expect(!liveNeeds.readsAll)

    let allNeeds = layout.dataNeeds(liveLeaves: false)
    #expect(allNeeds.fields == ["cpu", "memory"])
    #expect(allNeeds.values == ["memory"])
    #expect(allNeeds.series == ["cpu"])

    let conditioned = try JSONDecoder().decode(PopupBlock.self, from: Data(#"""
    {"type":"progress","source":"memory","height":4,"showWhen":[{"value":"memory","above":0.5}]}
    """#.utf8))
    #expect(conditioned.dataNeeds(liveLeaves: true).values == ["memory"])

    let hiddenWhenEmpty = try JSONDecoder().decode(PopupBlock.self, from: Data(#"""
    {"type":"field","field":"title","hideWhenEmpty":"title"}
    """#.utf8))
    #expect(hiddenWhenEmpty.dataNeeds(liveLeaves: true).fields == ["title"])
}

@Test @MainActor func progressRuleSkipsSubPixelNoiseAndSnapsToEndpoints() {
    #expect(!ProgressRule.isVisiblyDifferent(from: 0.6412, to: 0.6418, width: 40))
    #expect(ProgressRule.isVisiblyDifferent(from: 0.64, to: 0.66, width: 40))
    #expect(ProgressRule.isVisiblyDifferent(from: 0.64, to: 0.645, width: 280))
    #expect(ProgressRule.isVisiblyDifferent(from: 0.640, to: 0.641, width: 400))
    #expect(ProgressRule.isVisiblyDifferent(from: 0.001, to: 0, width: 40))
    #expect(ProgressRule.isVisiblyDifferent(from: 0.999, to: 1, width: 40))
    #expect(!ProgressRule.isVisiblyDifferent(from: 0.5, to: 0.5, width: 40))

    #expect(quantizedProgress(0.6412) == quantizedProgress(0.6418))
    #expect(quantizedProgress(0) == 0)
    #expect(quantizedProgress(1) == 1)
    #expect(quantizedProgress(0.001) == 0)
}

@Test @MainActor func dockBadgesNotifyOnlyTheChangedApp() async {
    let badges = DockBadges()
    badges.labels = ["com.spotify.client": "1", "com.tinyspeck.slackmacgap": "2"]
    await confirmation("Slack observer hears Slack change", expectedCount: 1) { slackChanged in
        await confirmation("Spotify observer ignores Slack change", expectedCount: 0) { spotifyChanged in
            withObservationTracking { _ = badges.label(for: "com.tinyspeck.slackmacgap") } onChange: { slackChanged() }
            withObservationTracking { _ = badges.label(for: "com.spotify.client") } onChange: { spotifyChanged() }
            badges.labels = ["com.spotify.client": "1", "com.tinyspeck.slackmacgap": "3"]
        }
    }
    #expect(badges.label(for: "com.tinyspeck.slackmacgap") == "3")
    #expect(badges.label(for: "com.spotify.client") == "1")
}

private final class FakeBackgroundMonitor: ChangeMonitor {
    var readsOffMainActor: Bool { true }

    private struct State {
        var output: ScriptOutput
        var changed: (@Sendable () -> Void)?
        var readsOnMainThread: [Bool] = []
    }

    private let state: OSAllocatedUnfairLock<State>

    init(_ output: ScriptOutput) {
        state = OSAllocatedUnfairLock(initialState: State(output: output))
    }

    var readsOnMainThread: [Bool] { state.withLock { $0.readsOnMainThread } }

    func read() throws -> ScriptOutput {
        let onMain = Thread.isMainThread
        return state.withLock { state in
            state.readsOnMainThread.append(onMain)
            return state.output
        }
    }

    func start(changed: @escaping @Sendable () -> Void) throws {
        state.withLock { $0.changed = changed }
    }

    func stop() {
        state.withLock { $0.changed = nil }
    }

    func emitChange(to next: ScriptOutput) {
        let changed = state.withLock { state -> (@Sendable () -> Void)? in
            state.output = next
            return state.changed
        }
        changed?()
    }
}

@Test @MainActor func pushSourceReadsOffMainActorAndDropsEqualBackgroundUpdates() async throws {
    let monitor = FakeBackgroundMonitor(ScriptOutput(text: "80%"))
    let source = PushSource(monitor: monitor)
    // What the source sends, before the runner's own filtering of equal outputs.
    let emitted = OSAllocatedUnfairLock<[String]>(initialState: [])
    source.start { update in
        if case let .output(.success(output), _) = update { emitted.withLock { $0.append(output.text) } }
    }
    defer { source.stop() }
    source.refresh(event: ScriptEvent(sender: "startup"))

    try await awaitCondition { emitted.withLock { $0 } == ["80%"] }
    #expect(monitor.readsOnMainThread == [false])

    let readsBefore = monitor.readsOnMainThread.count
    monitor.emitChange(to: ScriptOutput(text: "80%"))
    try await awaitCondition { monitor.readsOnMainThread.count > readsBefore }

    monitor.emitChange(to: ScriptOutput(text: "79%"))
    try await awaitCondition { emitted.withLock { $0.last } == "79%" }
    #expect(emitted.withLock { $0 } == ["80%", "79%"])
    #expect(monitor.readsOnMainThread.allSatisfy { !$0 })
}

@Test @MainActor func wifiMonitorIgnoresTransmitRateJitterWhenRSSIIsUnchanged() {
    // Not started, so the Mac's own Wi-Fi events can't reach the monitor.
    let monitor = WiFiMonitor(monitorLinkQuality: true)
    #expect(monitor.linkQualityChanged(rssi: -55))
    #expect(!monitor.linkQualityChanged(rssi: -55))
    #expect(monitor.linkQualityChanged(rssi: -60))
    // A new network or link reads again even at the same RSSI.
    monitor.ssidDidChangeForWiFiInterface(withName: "en0")
    #expect(monitor.linkQualityChanged(rssi: -60))
}

/// The system provider reads through `BlockingWork`, so its reader has to work away from the main thread.
@Test func nativeMetricsReadTheSystemAwayFromTheMainThread() async throws {
    let metrics = NativeMetrics()
    let provider = try ConfigurationValue.object(["type": .string("system")]).decoded(ProviderConfiguration.self)
    let (onMain, output) = try await BlockingWork.run {
        (Thread.isMainThread, try metrics.system(provider))
    }
    #expect(!onMain)
    #expect(output.fields?["cpu"] != nil)
    #expect(output.fields?["memory"] != nil)
}

@Test @MainActor func autopilotDoesNotNotifyObserversWhenFactsLeaveMachineUnchanged() async throws {
    let autopilot = Autopilot()
    let config = AutopilotConfiguration(enabled: true, reflexes: [])
    autopilot.configure(config, audio: AudioConfiguration())
    await confirmation("Unchanged machine leaves observers quiet", expectedCount: 0) { changed in
        withObservationTracking { _ = autopilot.machine } onChange: { changed() }
        autopilot.setScreenSharing(false)
    }
}

@Test @MainActor func agentToolCallsLeaveTheSessionsQuietWhileNoApprovalWaits() async {
    let sessions = AgentSessions()
    defer { sessions.configure(AgentsConfiguration(), active: false) }
    func request(_ kind: AgentHookEvent.Kind) -> AgentHookRequest {
        AgentHookRequest(agent: "Claude Code", event: AgentHookEvent(session: "claude:s1", cwd: "/repo", kind: kind),
                         hook: getpid(), parent: getpid(), project: "repo", branch: "main")
    }
    var configuration = AgentsConfiguration()
    configuration.sounds = false
    sessions.configure(configuration, active: true)
    _ = sessions.receive(request(.prompt("Fix the clock")))
    await confirmation("A tool that ran with no approval waiting leaves observers quiet", expectedCount: 0) { changed in
        withObservationTracking { _ = sessions.sessions } onChange: { changed() }
        _ = sessions.receive(request(.toolFinished(AgentToolCall(name: "Read", input: .object(["file_path": .string("/repo/README.md")])))))
    }
}

@Test @MainActor func typingInLaterLeavesTheBarQuiet() async {
    let milk = LaterItem(id: "1", text: "Milk", reading: LaterReading(kind: .idea, title: "Milk"), at: .now)
    let later = Later(sample: LaterContents(items: [milk]), at: .now)
    await confirmation("Typing and editing change only the popup", expectedCount: 0) { changed in
        withObservationTracking { _ = later.items } onChange: { changed() }
        later.type("start a 2 hour timer")
        later.beginEdit("1")
        later.change(LaterStateMachine.Edit(id: "1", title: "Oat milk", kind: .idea))
    }
    #expect(later.draft?.reading.kind == .timer && later.edit?.title == "Oat milk")
}

@Test @MainActor func systemWidgetViewAndBlocksStayQuietWhenOnlyGraphSeriesListsAndSubPercentValuesChange() async throws {
    let json = #"""
    {"providers":{"system":{"type":"system"}},
     "widgets":[{"id":"sys","type":"system","position":"right","layout":{"type":"row","children":[
       {"type":"column","children":[
         {"type":"row","children":[{"type":"text","text":"CPU"},{"type":"field","field":"cpu"},{"type":"text","text":"%"}]},
         {"type":"graph","source":"cpu","height":6}]},
       {"type":"column","children":[
         {"type":"row","children":[{"type":"text","text":"MEM"},{"type":"field","field":"memory"},{"type":"text","text":"%"}]},
         {"type":"progress","source":"memory","height":4}]}]}}]}
    """#
    let config = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))
    let store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    store.configuration = config
    let script = ScriptWidget()
    store.widgetScripts.scripts = ["sys": script]
    store.barPresentation.preparePresentations()
    defer { store.stop() }

    try script.accept(ScriptOutput(
        text: "14%", icon: "cpu", value: 0.141,
        fields: ["cpu": "14", "memory": "64", "load": "1.20"],
        lists: ["cpu": [["name": "Xcode", "cpu": "12"]]],
        values: ["cpu": 0.141, "memory": 0.6412],
        series: ["cpu": [0.12, 0.141]]
    ))

    let widget = try #require(config.widgets.first)
    let tile = WidgetView(widget: widget, defaults: config.defaults, popupDefaults: config.popupDefaults, store: store,
                          monitor: 1, defaultAnimation: WidgetAnimation(), defaultTransition: .numeric)
    let blocks = WidgetBlocks(widget: widget, store: store, style: LayoutStyle(inherited: config.defaults, states: StyleStates(), tracksHover: false),
                              runAction: { _, _ in })

    try await confirmation("Tile and block tree stay quiet on series, value, sample and list churn", expectedCount: 0) { invalidated in
        withObservationTracking {
            _ = tile.body
            _ = blocks.body
        } onChange: { invalidated() }
        try script.accept(ScriptOutput(
            text: "14%", icon: "cpu", value: 0.144,
            fields: ["cpu": "14", "memory": "64", "load": "1.35"],
            lists: ["cpu": [["name": "Safari", "cpu": "18"]]],
            values: ["cpu": 0.144, "memory": 0.6418],
            series: ["cpu": [0.141, 0.144]]
        ))
    }

    try await confirmation("Changing a displayed leaf field leaves both WidgetBlocks and tile chrome quiet", expectedCount: 0) { invalidated in
        withObservationTracking {
            _ = blocks.body
            _ = tile.body
        } onChange: { invalidated() }
        try script.accept(ScriptOutput(
            text: "15%", icon: "cpu", value: 0.151,
            fields: ["cpu": "15", "memory": "64", "load": "1.35"],
            lists: ["cpu": [["name": "Safari", "cpu": "18"]]],
            values: ["cpu": 0.151, "memory": 0.6418],
            series: ["cpu": [0.144, 0.151]]
        ))
    }
}

@Test @MainActor func systemHaloWidgetViewAndBlocksStayQuietOnMetricChurn() async throws {
    let json = #"""
    {"providers":{"system":{"type":"system"}},
     "widgets":[{"id":"sys","type":"system","position":"right",
                 "layout":{"type":"row","children":[{"type":"systemHalo"}]}}]}
    """#
    let config = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))
    let store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    store.configuration = config
    let script = ScriptWidget()
    store.widgetScripts.scripts = ["sys": script]
    store.barPresentation.preparePresentations()
    defer { store.stop() }

    try script.accept(ScriptOutput(
        text: "42%", icon: "cpu", value: 0.42,
        fields: ["cpu": "42", "memory": "58", "disk": "62", "load": "1.20"],
        lists: ["apps": [["name": "Xcode", "cpu": "12"]]],
        values: ["cpu": 0.42, "memory": 0.58, "disk": 0.62],
        series: ["cpu": [0.40, 0.42]]
    ))

    let widget = try #require(config.widgets.first)
    let layout = try #require(widget.layout)
    #expect(layout.dataNeeds(liveLeaves: true).values.isEmpty)
    #expect(layout.dataNeeds(liveLeaves: true).fields.isEmpty)
    #expect(layout.dataNeeds(liveLeaves: false).values == ["cpu", "disk", "memory"])

    let tile = WidgetView(widget: widget, defaults: config.defaults, popupDefaults: config.popupDefaults, store: store,
                          monitor: 1, defaultAnimation: WidgetAnimation(), defaultTransition: .numeric)
    let blocks = WidgetBlocks(widget: widget, store: store, style: LayoutStyle(inherited: config.defaults, states: StyleStates(), tracksHover: false),
                              runAction: { _, _ in })

    try await confirmation("Tile and block tree stay quiet while halo metrics, series and lists update", expectedCount: 0) { invalidated in
        withObservationTracking {
            _ = tile.body
            _ = blocks.body
        } onChange: { invalidated() }
        try script.accept(ScriptOutput(
            text: "91%", icon: "cpu", value: 0.91,
            fields: ["cpu": "91", "memory": "72", "disk": "63", "load": "2.40"],
            lists: ["apps": [["name": "Safari", "cpu": "45"]]],
            values: ["cpu": 0.91, "memory": 0.72, "disk": 0.63],
            series: ["cpu": [0.42, 0.91]]
        ))
    }
}

@Test @MainActor func networkTileAndBlockTreeStayQuietOnRateListAndSeriesUpdates() async throws {
    let json = #"""
    {"widgets":[
      {"id":"stacked","type":"network","position":"right"},
      {"id":"sparkline","type":"network","position":"right",
       "layout":{"type":"row","children":[
         {"type":"graph","height":16,"source":"downloadActivity","mirrorSource":"uploadActivity","lineWidth":1.1,"style":{"width":28}},
         {"type":"networkRates"}]}}]}
    """#
    let config = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))
    let store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    store.configuration = config
    defer { store.stop() }
    let initial = ScriptOutput(
        text: "↓1.2 MiB/s ↑240 KiB/s", icon: "network",
        fields: ["interface": "en0", "downloadRate": "1.2 MiB/s", "uploadRate": "240 KiB/s",
                 "downloadValue": "1.2", "downloadUnit": "M", "uploadValue": "240", "uploadUnit": "K",
                 "connection": "wifi"],
        lists: ["interfaces": [["name": "en0", "downloadRate": "1.2 MiB/s", "uploadRate": "240 KiB/s"]]],
        values: ["download": 1_258_291, "upload": 245_760],
        series: ["downloadActivity": [0.5, 0.6], "uploadActivity": [0.4, 0.46]]
    )
    let stackedScript = ScriptWidget()
    let sparklineScript = ScriptWidget()
    store.widgetScripts.scripts = ["stacked": stackedScript, "sparkline": sparklineScript]
    store.barPresentation.preparePresentations()
    try stackedScript.accept(initial)
    try sparklineScript.accept(initial)

    let stackedWidget = config.widgets[0]
    let sparklineWidget = config.widgets[1]
    let stackedTile = WidgetView(widget: stackedWidget, defaults: config.defaults, popupDefaults: config.popupDefaults, store: store,
                                 monitor: 1, defaultAnimation: WidgetAnimation(), defaultTransition: .numeric)
    let stackedBlocks = WidgetBlocks(widget: stackedWidget, store: store,
                                     style: LayoutStyle(inherited: config.defaults, states: StyleStates(), tracksHover: false),
                                     runAction: { _, _ in })
    let sparklineTile = WidgetView(widget: sparklineWidget, defaults: config.defaults, popupDefaults: config.popupDefaults, store: store,
                                   monitor: 1, defaultAnimation: WidgetAnimation(), defaultTransition: .numeric)
    let sparklineBlocks = WidgetBlocks(widget: sparklineWidget, store: store,
                                       style: LayoutStyle(inherited: config.defaults, states: StyleStates(), tracksHover: false),
                                       runAction: { _, _ in })

    let updated = ScriptOutput(
        text: "↓2.4 MiB/s ↑310 KiB/s", icon: "network",
        fields: ["interface": "en0, en1", "downloadRate": "2.4 MiB/s", "uploadRate": "310 KiB/s",
                 "downloadValue": "2.4", "downloadUnit": "M", "uploadValue": "310", "uploadUnit": "K",
                 "connection": "wifi"],
        lists: ["interfaces": [["name": "en0", "downloadRate": "2.4 MiB/s", "uploadRate": "310 KiB/s"]]],
        values: ["download": 2_516_582, "upload": 317_440],
        series: ["downloadActivity": [0.6, 0.66], "uploadActivity": [0.46, 0.5]]
    )

    try await confirmation("Network tile and block tree stay quiet on raw values, lists, compact fields and series updates", expectedCount: 0) { invalidated in
        withObservationTracking {
            _ = stackedTile.body
            _ = stackedBlocks.body
            _ = sparklineTile.body
            _ = sparklineBlocks.body
        } onChange: { invalidated() }
        try stackedScript.accept(updated)
        try sparklineScript.accept(updated)
    }
}

private final class BarLayoutCounter<Content: View>: NSHostingView<Content> {
    var layoutCalls = 0
    override func layout() {
        layoutCalls += 1
        super.layout()
    }
}

/// A bar on screen lays nothing out again while its scripts repeat their output or change only data no widget draws
/// (#1035), and still lays out for a change it draws.
@Test @MainActor func aHostedBarLaysOutNothingWhileScriptsRepeatOrChangeUndrawnData() async throws {
    _ = NSApplication.shared
    let json = #"""
    {"widgets":[{"id":"a","type":"script","command":"true","position":"left"},
                {"id":"b","type":"script","command":"true","position":"right"},
                {"id":"c","type":"text","text":"C","position":"right"}]}
    """#
    let config = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))
    let store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    store.configuration = config
    let a = ScriptWidget()
    let b = ScriptWidget()
    store.widgetScripts.scripts = ["a": a, "b": b]
    store.barPresentation.preparePresentations()
    defer { store.stop() }
    try a.accept(ScriptOutput.read(Data(#"{"text":"A","fields":{"load":"0"}}"#.utf8)))
    try b.accept(ScriptOutput.read(Data(#"{"text":"B"}"#.utf8)))

    let host = BarLayoutCounter(rootView: BarView(store: store, display: BarDisplay(id: 1, isBuiltIn: false, isMain: true, notch: nil))
        .transformEnvironment(\.self) { $0._accessibilityReduceMotion = false })
    host.frame = NSRect(x: 0, y: 0, width: 800, height: 32)
    let window = NSWindow(contentRect: NSRect(x: -9000, y: -6000, width: 800, height: 32),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFrontRegardless()
    defer { window.orderOut(nil) }
    // Settled once a few polls in a row lay nothing out.
    var quietPolls = 0
    for _ in 0..<200 where quietPolls < 5 {
        let before = host.layoutCalls
        try await Task.sleep(for: .milliseconds(20))
        host.layoutSubtreeIfNeeded()
        quietPolls = host.layoutCalls == before ? quietPolls + 1 : 0
    }
    try #require(quietPolls >= 5 && host.layoutCalls > 0)

    let settled = host.layoutCalls
    for tick in 1...10 {
        try a.accept(ScriptOutput.read(Data(#"{"text":"A","fields":{"load":"\#(tick)"}}"#.utf8)))
        try b.accept(ScriptOutput.read(Data(#"{"text":"B"}"#.utf8)))
        try await Task.sleep(for: .milliseconds(20))
        host.layoutSubtreeIfNeeded()
    }
    #expect(host.layoutCalls == settled, "the bar laid out \(host.layoutCalls - settled) times for updates it doesn't draw")

    let quiet = host.layoutCalls
    try a.accept(ScriptOutput.read(Data(#"{"text":"A wider text","fields":{"load":"10"}}"#.utf8)))
    try await awaitCondition {
        host.layoutSubtreeIfNeeded()
        return host.layoutCalls > quiet
    }
}

/// Core Animation `ProgressRule` (including continuous 60-second target sweeps like meeting countdowns)
/// and `ProgressRing` run their animations in WindowServer with zero SwiftUI layout ticks per frame.
@Test @MainActor func progressRuleAndRingDoNotTickSwiftUILayoutDuringAnimation() async throws {
    _ = NSApplication.shared
    // The sweep must still run at the check, and on a busy runner this test takes minutes.
    let json = #"""
    {"widgets":[
      {"id":"meeting","type":"script","command":"true","position":"left",
       "layout":{"type":"text","text":"Standup"},
       "overlay":{"type":"progress","source":"remaining","height":2,"animation":{"duration":3600,"curve":"linear"}}},
      {"id":"ring","type":"script","command":"true","position":"right",
       "layout":{"type":"ring","source":"cpu","lineWidth":2,"gap":90,"children":[]}}]}
    """#
    let config = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))
    let store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    store.configuration = config
    let meeting = ScriptWidget()
    let ring = ScriptWidget()
    store.widgetScripts.scripts = ["meeting": meeting, "ring": ring]
    store.barPresentation.preparePresentations()
    defer { store.stop() }
    try meeting.accept(ScriptOutput(text: "Standup", values: ["remaining": 0.9], targets: ["remaining": 0.1]))
    try ring.accept(ScriptOutput(text: "20%", values: ["cpu": 0.2]))

    let host = BarLayoutCounter(rootView: BarView(store: store, display: BarDisplay(id: 1, isBuiltIn: false, isMain: true, notch: nil))
        .transformEnvironment(\.self) { $0._accessibilityReduceMotion = false })
    host.frame = NSRect(x: 0, y: 0, width: 800, height: 32)
    let window = NSWindow(contentRect: NSRect(x: -9000, y: -6000, width: 800, height: 32),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFrontRegardless()
    defer { window.orderOut(nil) }

    var quietPolls = 0
    for _ in 0..<200 where quietPolls < 5 {
        let before = host.layoutCalls
        try await Task.sleep(for: .milliseconds(20))
        host.layoutSubtreeIfNeeded()
        quietPolls = host.layoutCalls == before ? quietPolls + 1 : 0
    }
    try #require(quietPolls >= 5 && host.layoutCalls > 0)

    // Update the ring value, wait for that single state update to settle by poll count, and verify the
    // running Core Animation progress sweep and ring animation trigger zero further SwiftUI layout passes.
    try ring.accept(ScriptOutput(text: "75%", values: ["cpu": 0.75]))
    quietPolls = 0
    for _ in 0..<200 where quietPolls < 5 {
        let before = host.layoutCalls
        try await Task.sleep(for: .milliseconds(20))
        host.layoutSubtreeIfNeeded()
        quietPolls = host.layoutCalls == before ? quietPolls + 1 : 0
    }
    try #require(quietPolls >= 5)

    func findRuleViews(in view: NSView) -> [ProgressRuleFillNSView] {
        var found: [ProgressRuleFillNSView] = []
        if let ruleView = view as? ProgressRuleFillNSView { found.append(ruleView) }
        for sub in view.subviews { found.append(contentsOf: findRuleViews(in: sub)) }
        return found
    }
    let ruleViews = findRuleViews(in: host)
    let hasProgressWidth = ruleViews.contains { $0.fillLayer.animation(forKey: "progressWidth") != nil }
    let diag = ruleViews.map { "bounds=\($0.bounds) fill=\($0.fillLayer.bounds) keys=\($0.fillLayer.animationKeys() ?? []) super=\($0.fillLayer.superlayer != nil)" }
    #expect(hasProgressWidth, "ruleViews=\(ruleViews.count) \(diag) reduceMotion=\(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)")

    let afterTrigger = host.layoutCalls
    for _ in 0..<10 {
        try await Task.sleep(for: .milliseconds(25))
        host.layoutSubtreeIfNeeded()
    }
    #expect(host.layoutCalls == afterTrigger,
            "animated progress bars/rings triggered \(host.layoutCalls - afterTrigger) extra SwiftUI layout passes")
}

/// Core Animation `SystemHaloGlyph` transitions run in WindowServer without ticking SwiftUI layout per frame.
@Test @MainActor func systemHaloAnimatesInCoreAnimationWithoutSwiftUILayoutTicks() async throws {
    _ = NSApplication.shared
    let json = #"""
    {"providers":{"system":{"type":"system"}},
     "widgets":[{"id":"sys","type":"system","position":"right",
                 "layout":{"type":"row","children":[{"type":"systemHalo","animation":{"duration":3600,"curve":"linear"}}]}}]}
    """#
    let config = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))
    let store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    store.configuration = config
    let script = ScriptWidget()
    store.widgetScripts.scripts = ["sys": script]
    store.barPresentation.preparePresentations()
    defer { store.stop() }
    try script.accept(ScriptOutput(
        text: "22%", icon: "cpu", value: 0.22,
        fields: ["cpu": "22", "memory": "40", "disk": "55"],
        values: ["cpu": 0.22, "memory": 0.40, "disk": 0.55]
    ))

    let host = BarLayoutCounter(rootView: BarView(store: store, display: BarDisplay(id: 1, isBuiltIn: false, isMain: true, notch: nil))
        .transformEnvironment(\.self) { $0._accessibilityReduceMotion = false })
    host.frame = NSRect(x: 0, y: 0, width: 600, height: 32)
    let window = NSWindow(contentRect: NSRect(x: -9000, y: -6000, width: 600, height: 32),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFrontRegardless()
    defer { window.orderOut(nil) }

    func findHaloViews(in view: NSView) -> [SystemHaloNSView] {
        var found: [SystemHaloNSView] = []
        if let halo = view as? SystemHaloNSView { found.append(halo) }
        for sub in view.subviews { found.append(contentsOf: findHaloViews(in: sub)) }
        return found
    }

    try await awaitCondition {
        host.layoutSubtreeIfNeeded()
        return !findHaloViews(in: host).isEmpty
    }
    var quietPolls = 0
    for _ in 0..<200 where quietPolls < 5 {
        let before = host.layoutCalls
        try await Task.sleep(for: .milliseconds(20))
        host.layoutSubtreeIfNeeded()
        quietPolls = host.layoutCalls == before ? quietPolls + 1 : 0
    }
    try #require(quietPolls >= 5)

    try script.accept(ScriptOutput(
        text: "91%", icon: "cpu", value: 0.91,
        fields: ["cpu": "91", "memory": "88", "disk": "97"],
        values: ["cpu": 0.91, "memory": 0.88, "disk": 0.97]
    ))
    quietPolls = 0
    for _ in 0..<200 where quietPolls < 5 {
        let before = host.layoutCalls
        try await Task.sleep(for: .milliseconds(20))
        host.layoutSubtreeIfNeeded()
        quietPolls = host.layoutCalls == before ? quietPolls + 1 : 0
    }
    try #require(quietPolls >= 5)

    let haloViews = findHaloViews(in: host)
    #expect(haloViews.contains { $0.leftWing.smoothFillLayer.animation(forKey: "wingStroke") != nil })
    #expect(haloViews.contains { $0.numeralLayer.animation(forKey: "position.y") != nil })

    let afterTrigger = host.layoutCalls
    for _ in 0..<10 {
        try await Task.sleep(for: .milliseconds(25))
        host.layoutSubtreeIfNeeded()
    }
    #expect(host.layoutCalls == afterTrigger,
            "animated System halo triggered \(host.layoutCalls - afterTrigger) extra SwiftUI layout passes")
}

/// A default ring (`lineWidth: 2`, `gap: 0`) must apply its stroke width and Retina backing scale to its `CAShapeLayer`.
@Test @MainActor func defaultProgressRingSetsLineWidthAndBackingScaleOnShapeLayer() async throws {
    _ = NSApplication.shared
    let ring = ProgressRing(value: 0.5, animation: WidgetAnimation(), color: .accentColor,
                            track: AnyShapeStyle(Color.gray), lineWidth: 2, gap: 0)
        .frame(width: 18, height: 18)
        .transformEnvironment(\.self) { $0._accessibilityReduceMotion = false }
    let host = NSHostingView(rootView: ring)
    host.frame = NSRect(x: 0, y: 0, width: 18, height: 18)
    let window = NSWindow(contentRect: NSRect(x: -9000, y: -6000, width: 18, height: 18),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFrontRegardless()
    defer { window.orderOut(nil) }
    host.layoutSubtreeIfNeeded()

    func findRingView(in view: NSView) -> ProgressRingArcNSView? {
        if let ringView = view as? ProgressRingArcNSView { return ringView }
        for sub in view.subviews {
            if let found = findRingView(in: sub) { return found }
        }
        return nil
    }
    try await awaitCondition {
        host.layoutSubtreeIfNeeded()
        return findRingView(in: host)?.arcLayer.path != nil
    }
    let shape = try #require(findRingView(in: host)?.arcLayer)
    #expect(shape.lineWidth == 2)
    #expect(shape.contentsScale == window.backingScaleFactor)
    #expect(shape.path != nil)
}

/// An inherited theme corner radius larger than half a rule's height must clamp on `CALayer`, matching `RoundedRectangle`.
@Test @MainActor func progressRuleClampsOversizedCornerRadiusToHalfHeight() async throws {
    _ = NSApplication.shared
    let rule = ProgressRule(value: 0.85, target: nil, animation: WidgetAnimation(), color: .accentColor,
                            track: AnyShapeStyle(Color.gray), cornerRadius: 14)
        .frame(width: 20, height: 5)
        .transformEnvironment(\.self) { $0._accessibilityReduceMotion = false }
    let host = NSHostingView(rootView: rule)
    host.frame = NSRect(x: 0, y: 0, width: 20, height: 5)
    let window = NSWindow(contentRect: NSRect(x: -9000, y: -6000, width: 20, height: 5),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFrontRegardless()
    defer { window.orderOut(nil) }
    host.layoutSubtreeIfNeeded()

    func findRuleView(in view: NSView) -> ProgressRuleFillNSView? {
        if let ruleView = view as? ProgressRuleFillNSView { return ruleView }
        for sub in view.subviews {
            if let found = findRuleView(in: sub) { return found }
        }
        return nil
    }
    try await awaitCondition {
        host.layoutSubtreeIfNeeded()
        return findRuleView(in: host)?.fillLayer.bounds.width ?? 0 > 0
    }
    let ruleView = try #require(findRuleView(in: host))
    let fill = ruleView.fillLayer
    #expect(abs(fill.bounds.width - 17) < 0.01)
    #expect(fill.cornerCurve == .circular)
    #expect(fill.cornerRadius == 2.5)
}

@Test @MainActor func systemProviderSkipsProcessListsAtIdleAndEnablesThemForPopupsOrBarLists() async throws {
    let idleJSON = #"""
    {"providers":{"system":{"type":"system","interval":2,"processes":5}},
     "widgets":[{"id":"sys","type":"system","details":true,"position":"right",
                 "layout":{"type":"row","children":[
                   {"type":"field","field":"cpu"},
                   {"type":"progress","source":"cpu","height":4}]}}]}
    """#
    let idleConfig = try JSONDecoder().decode(Configuration.self, from: Data(idleJSON.utf8))
    let store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    store.configuration = idleConfig
    defer { store.stop() }

    #expect(!store.widgetScripts.wantsDetailedReads(for: "system", in: idleConfig))
    store.widgetScripts.popupWidgetID = "sys"
    #expect(store.widgetScripts.wantsDetailedReads(for: "system", in: idleConfig))
    store.widgetScripts.popupWidgetID = nil
    #expect(!store.widgetScripts.wantsDetailedReads(for: "system", in: idleConfig))
    store.popup.pins.ids.insert("sys")
    #expect(store.widgetScripts.wantsDetailedReads(for: "system", in: idleConfig))
    store.popup.pins.ids.remove("sys")
    #expect(!store.widgetScripts.wantsDetailedReads(for: "system", in: idleConfig))

    let barListJSON = #"""
    {"providers":{"system":{"type":"system","interval":2,"processes":5}},
     "widgets":[{"id":"sys","type":"system","position":"right",
                 "layout":{"type":"list","source":"cpu","row":{"type":"field","field":"name"}}}]}
    """#
    let barListConfig = try JSONDecoder().decode(Configuration.self, from: Data(barListJSON.utf8))
    #expect(store.widgetScripts.wantsDetailedReads(for: "system", in: barListConfig))
}

@Test @MainActor func wifiMonitorReusesCachedStateOnRSSIOnlyChange() throws {
    let monitor = WiFiMonitor(monitorLinkQuality: true)
    monitor.seedCacheForTesting(state: WiFiState(interface: "en0", ssid: "OfficeWiFi", power: true, rssi: -55),
                                access: .authorizedAlways)
    let initial = try monitor.read()
    #expect(initial.fields?["ssid"] == "OfficeWiFi")
    #expect(initial.fields?["rssi"] == "-55")

    // An RSSI-only update updates the cached state and reads without querying CoreWLAN XPC.
    #expect(monitor.linkQualityChanged(rssi: -62))
    let updated = try monitor.read()
    #expect(updated.fields?["ssid"] == "OfficeWiFi")
    #expect(updated.fields?["rssi"] == "-62")
    #expect(updated.fields?["power"] == "on")
    #expect(!monitor.linkQualityChanged(rssi: -62))
}

@Test func menuBarStripRawCFArrayParsingMatchesBridgedDictionaryParsing() {
    let statusLevel = Int(CGWindowLevelForKey(.statusWindow))
    let menuBarLevel = Int(CGWindowLevelForKey(.mainMenuWindow))
    let displays: [CGDirectDisplayID: CGRect] = [
        1: CGRect(x: 0, y: 0, width: 1512, height: 982),
        2: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
    ]
    let windows: [[String: Any]] = [
        [kCGWindowLayer as String: Int(CGWindowLevelForKey(.desktopWindow)),
         kCGWindowOwnerName as String: "MenuBarAgent",
         kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 1512, height: 37).dictionaryRepresentation],
        [kCGWindowLayer as String: 0,
         kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 1512, height: 982).dictionaryRepresentation],
        [kCGWindowLayer as String: statusLevel,
         kCGWindowOwnerName as String: "MenuBarAgent",
         kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 1512, height: 37).dictionaryRepresentation],
        [kCGWindowLayer as String: menuBarLevel,
         kCGWindowOwnerName as String: "Window Server",
         kCGWindowBounds as String: CGRect(x: 1512, y: -12, width: 2560, height: 24).dictionaryRepresentation],
    ]
    let pointer = CGPoint(x: 200, y: 2)
    let bridged = MenuBarStripState(windows: windows, displays: displays, pointer: pointer)
    let raw = MenuBarStripState(rawWindows: windows as CFArray, displays: displays, pointer: pointer)
    #expect(raw == bridged)
    #expect(raw.strips == [1])
    #expect(raw.shownMenuBars == [2])
    #expect(raw.slidingMenuBars == [2])
    #expect(raw.pointerAtTop == 1)
}

@Test func systemVolumesCachedReadMatchesFreshRead() throws {
    SystemVolumes.invalidateCache()
    let first = try SystemVolumes().read()
    let second = try SystemVolumes().read()
    #expect(second.startup.name == first.startup.name)
    #expect(second.startup.path == first.startup.path)
    #expect(second.startup.format == first.startup.format)
    #expect(second.startup.drive == first.startup.drive)
    #expect(second.startup.total == first.startup.total)
    #expect(second.others.map(\.path) == first.others.map(\.path))
}

// MARK: Command palette performance

@Test @MainActor func commandPaletteViewBodyStaysQuietDuringSpringTicksAndHoverLight() async {
    let clock = SpringClock(manual: true)
    let defaults = UserDefaults(suiteName: "palette-perf-\(UUID().uuidString)")!
    let palette = CommandPalette(defaults: defaults, clock: clock)
    let commands = (0..<50).map { i in
        PaletteCommand(id: "cmd:\(i)", title: "Command \(i) Export PDF", kind: i < 10 ? .app : .menu,
                       path: i >= 10 ? ["File", "Export"] : [], subtitle: "App \(i % 5)",
                       shortcut: i % 3 == 0 ? "⇧⌘K" : nil)
    }
    palette.showSample(commands, query: "exp")
    let view = CommandPaletteView(palette: palette, focusOnAppear: false, insetsForMotion: true)

    await confirmation("CommandPaletteView.body ignores spring and hover-light ticks", expectedCount: 0) { invalidated in
        withObservationTracking { _ = view.body } onChange: { invalidated() }
        palette.motion.hoverLight(normalizedX: 0.85)
        clock.advance(1.0 / 60)
        palette.motion.lift.to(1)
        palette.motion.refuse()
        clock.advance(1.0 / 60)
    }

    clock.advance(2.0)

    await confirmation("Card transform stays quiet while hover light moves across the rim", expectedCount: 0) { invalidated in
        withObservationTracking { _ = palette.motion.cardTransform } onChange: { invalidated() }
        palette.motion.hoverLight(normalizedX: 0.2)
        clock.advance(1.0 / 60)
    }

    await confirmation("Specular rim observes hover light movement", expectedCount: 1) { invalidated in
        withObservationTracking { _ = palette.motion.specularX } onChange: { invalidated() }
        palette.motion.hoverLight(normalizedX: 0.75)
        clock.advance(1.0 / 60)
    }
}

@Test @MainActor func commandPaletteMotionStopsEverySpringOnceHidden() {
    let clock = SpringClock(manual: true)
    let motion = PaletteMotion(clock: clock)
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 944)
    let frame = CGRect(x: 400, y: 400, width: PaletteCardLayout.width, height: PaletteCardLayout.maxHeight)

    motion.show(cardFrame: frame, visible: screen)
    motion.setPressed(true, rowID: "menu:export")
    motion.hoverLight(normalizedX: 0.9)
    motion.refuse()
    motion.springHome(to: CGPoint(x: 436, y: 400), visible: screen)

    motion.settleAtRest()
    #expect(!clock.isRunning, "palette left springs or timers active on SpringClock after hiding")
}

@Test @MainActor func commandPaletteHighlightedCoalescesContiguousRuns() {
    let font = Font.system(size: 13.5)
    let foreground = Color.white
    let title = "Export Document PDF"
    let matched = CommandPaletteView.highlighted(title, [0, 1, 2, 7, 8, 9], font: font, foreground: foreground,
                                                 increasedContrast: false)
    #expect(String(matched.characters) == title)
    // Contiguous match runs [0..2] and [7..9] yield 4 runs (matched, gap, matched, tail), not 19 per-character runs.
    #expect(matched.runs.count == 4)

    let unsorted = CommandPaletteView.highlighted("Réglages d’écran", [5, 0, 1, 2, 1], font: font, foreground: foreground,
                                                  increasedContrast: false)
    #expect(String(unsorted.characters) == "Réglages d’écran")
    #expect(unsorted.runs.count == 4)

    let plain = CommandPaletteView.highlighted(title, [0, 1, 2], font: font, foreground: foreground,
                                               increasedContrast: true)
    #expect(plain.runs.count == 1)
}

@Test @MainActor func commandPaletteImmediateSourcesSkipLiveSyncReadsWhenDeferred() {
    let sample = QuickToggles(sample: [.darkMode: true, .nightShift: false],
                              displays: DisplayControls(sample: [], mirrored: false, expanded: nil),
                              nightShiftStrength: nil, keepAwake: KeepAwakeState(), pickedColor: nil, ejectable: [],
                              networks: nil, scanning: false, localAddress: nil, publicAddress: nil, speedTest: nil, expanded: nil)
    let entries = PaletteSources.toggles(sample, readStates: false, skipping: [.microphone])
    #expect(entries.first { $0.command.id == "toggle:darkMode" }?.command.isOn == true)
    #expect(entries.first { $0.command.id == "toggle:nightShift" }?.command.isOn == false)

    let deferred = PaletteSources.immediate([.audio], store: nil, target: nil, installed: [],
                                            refreshLiveState: false, microphoneMuted: true)
    #expect(deferred.first { $0.command.id == "audio:mic" }?.command.isOn == true)

    let deferredOff = PaletteSources.immediate([.audio], store: nil, target: nil, installed: [],
                                               refreshLiveState: false, microphoneMuted: false)
    #expect(deferredOff.first { $0.command.id == "audio:mic" }?.command.isOn == false)

    // Constructing QuickToggles defers synchronous toggle/microphone reads until explicitly refreshed.
    let fresh = QuickToggles()
    #expect(fresh.states.isEmpty)
    let deferredToggles = PaletteSources.toggles(fresh, readStates: false)
    #expect(deferredToggles.allSatisfy { $0.command.id == "toggle:keepAwake" || $0.command.id.hasPrefix("tool:") })
}

@Test func commandPaletteEmptyQueryRankingRespectsRecentsEnabledOrderAndLimit() {
    let commands: [PaletteCommand] = [
        PaletteCommand(id: "disabled-first", title: "Disabled First", kind: .menu, isEnabled: false),
        PaletteCommand(id: "enabled-1", title: "Enabled One", kind: .menu),
        {
            var quit = PaletteCommand(id: "quit", title: "Quit", kind: .stableBar)
            quit.listedBeforeTyping = .never
            return quit
        }(),
        {
            var app = PaletteCommand(id: "installed-recent", title: "Installed Recent", kind: .app)
            app.listedBeforeTyping = .whenRecent
            return app
        }(),
        {
            var app = PaletteCommand(id: "installed-other", title: "Installed Other", kind: .app)
            app.listedBeforeTyping = .whenRecent
            return app
        }(),
        PaletteCommand(id: "disabled-recent", title: "Disabled Recent", kind: .menu, isEnabled: false),
        PaletteCommand(id: "enabled-2", title: "Enabled Two", kind: .menu),
    ]
    let ranked = PaletteRanking.rank(commands, query: "", recents: ["quit", "disabled-recent", "installed-recent"], limit: 10)
    #expect(ranked.map(\.command.id) == ["installed-recent", "enabled-1", "enabled-2", "disabled-recent", "disabled-first"])

    let capped = PaletteRanking.rank(commands, query: "", recents: ["disabled-recent", "installed-recent"], limit: 2)
    #expect(capped.map(\.command.id) == ["installed-recent", "enabled-1"])
}

@Test func commandPaletteMatcherPinsExactScoresAndIndicesAcrossFastAndFallbackPaths() {
    let cases: [(query: String, title: String, expected: FuzzyMatcher.Match?)] = [
        ("E", "Export", FuzzyMatcher.Match(score: 32, indices: [0])),
        ("e", "Export", FuzzyMatcher.Match(score: 31, indices: [0])),
        ("s", "nightShift", FuzzyMatcher.Match(score: 17, indices: [5])),
        ("p", "Save As PDF", FuzzyMatcher.Match(score: 15, indices: [8])),
        ("x", "abcdefghijklmnopqx", FuzzyMatcher.Match(score: 5, indices: [17])),
        ("sap", "Save As PDF", FuzzyMatcher.Match(score: 39, indices: [0, 5, 8])),
        ("abc", "xab yabc", FuzzyMatcher.Match(score: 26, indices: [5, 6, 7])),
        ("ns", "nightShift", FuzzyMatcher.Match(score: 31, indices: [0, 5])),
        ("lb", "Line\r\nBreak", FuzzyMatcher.Match(score: 30, indices: [0, 5])),
        ("b", "Line\r\nBreak", FuzzyMatcher.Match(score: 17, indices: [5])),
        ("cafe", "Café au lait", FuzzyMatcher.Match(score: 53, indices: [0, 1, 2, 3])),
        ("ecole", "e\u{301}cole", FuzzyMatcher.Match(score: 63, indices: [0, 1, 2, 3, 4])),
        ("k", "\u{212A}elvin", FuzzyMatcher.Match(score: 31, indices: [0])),
        ("日本", "日本語", FuzzyMatcher.Match(score: 40, indices: [0, 1])),
        ("  ", "Export", FuzzyMatcher.Match(score: 0, indices: [])),
        ("zz", "Export", nil),
    ]
    for item in cases {
        let parsed = FuzzyMatcher.Query(item.query)
        #expect(FuzzyMatcher.match(parsed, in: item.title) == item.expected, "\(item.query) in \(item.title)")
        #expect(FuzzyMatcher.mayMatch(parsed, in: item.title) == FuzzyMatcher.mayMatch(parsed, in: [item.title]))
    }
}

@Test func commandPaletteShortcutMatchesNonASCIILowercaseKeys() throws {
    let umlaut = try #require(PaletteShortcutQuery("cmd ö"))
    #expect(umlaut.matches("⌘ö"))
    #expect(umlaut.matches("⌘Ö"))
    #expect(!umlaut.matches("⇧⌘ö"))

    let eszett = try #require(PaletteShortcutQuery("⌘ß"))
    #expect(eszett.matches("⌘ß"))
    #expect(eszett.matches("⌘SS"))
}

@Test func paletteConversionSplitHandlesMultilineWhitespace() {
    #expect(PaletteConversion.split("0xff\nin\nhex") == ("0xff", "hex"))
    #expect(PaletteConversion.split("255\r\nto\r\nhex") == ("255", "hex"))
    #expect(PaletteConversion.split("10\u{0B}in\u{0C}bin") == ("10", "bin"))
    #expect(PaletteAnswers.evaluate("0xff\nin\nhex")?.value == "0xFF")
}

@Test @MainActor func clipboardHistoryPrunesFailedThumbnailsWhenEntriesEvict() throws {
    var configuration = ClipboardHistoryConfiguration(enabled: true)
    configuration.limit = 2
    configuration.hours = 1
    var machine = ClipboardHistoryStateMachine()
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    _ = machine.handle(.configure(configuration))
    let broken1 = ClipboardImage(data: Data([0x00, 0x01, 0x02]), type: "public.png", width: 10, height: 10)
    let broken2 = ClipboardImage(data: Data([0x03, 0x04, 0x05]), type: "public.png", width: 10, height: 10)
    for (image, date) in [(broken1, t0), (broken2, t0.addingTimeInterval(600))] {
        _ = machine.handle(.changed(.init(types: ["public.png"])))
        _ = machine.handle(.read(nil, at: date))
        _ = machine.handle(.readImage(image, at: date))
    }
    try #require(machine.entries.count == 2)
    let newerID = machine.entries[0].id
    let olderID = machine.entries[1].id
    let history = ClipboardHistory(machine: machine)

    #expect(history.thumbnail(999_999) == nil)
    #expect(history.failedThumbnails.isEmpty)

    #expect(history.thumbnail(olderID) == nil)
    #expect(history.thumbnail(newerID) == nil)
    #expect(history.failedThumbnails == [olderID, newerID])

    // Shrinking limit evicts the older failed image and prunes its ID immediately.
    var smaller = configuration
    smaller.limit = 1
    history.configure(smaller, folder: ClipboardHistoryFolder(url: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)))
    #expect(history.failedThumbnails == [newerID])

    // Expiring the remaining failed image clears failedThumbnails completely.
    #expect(history.expire(at: t0.addingTimeInterval(7200)))
    #expect(history.failedThumbnails.isEmpty)
}

@Test @MainActor func commandPaletteSearchFieldRefocusesAndAcceptsTextAcrossReopens() async throws {
    _ = NSApplication.shared
    let clock = SpringClock(manual: true)
    let defaults = UserDefaults(suiteName: "palette-focus-\(UUID().uuidString)")!
    let palette = CommandPalette(defaults: defaults, clock: clock)
    var config = CommandPaletteConfiguration(enabled: true)
    config.sources = []
    palette.configure(config)

    let beforeWindows = Set(NSApp.windows.map(ObjectIdentifier.init))
    palette.open()
    let panel = try #require(NSApp.windows.compactMap { $0 as? CommandPalettePanel }
        .first { !beforeWindows.contains(ObjectIdentifier($0)) })
    // Each open sets the palette to close when it resigns key, and another test can make its own window key at any time.
    panel.onResignKey = nil
    defer {
        palette.close()
        clock.advance(1.0)
        panel.orderOut(nil)
    }

    func findTextField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField { return field }
        for sub in view.subviews {
            if let found = findTextField(in: sub) { return found }
        }
        return nil
    }

    try await awaitCondition {
        panel.contentView?.layoutSubtreeIfNeeded()
        return panel.firstResponder is NSTextView
    }
    clock.advance(1.0)
    try await awaitCondition {
        panel.contentView?.layoutSubtreeIfNeeded()
        guard let field = panel.contentView.flatMap(findTextField(in:)),
              let content = panel.contentView, let superview = content.superview else { return false }
        let point = superview.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), from: field)
        let hit = content.hitTest(point)
        return hit is NSText || hit is NSTextField || hit?.superview is NSTextField
    }

    // Close fully so the card unmounts, then reopen and verify focus + typing still work.
    palette.close()
    clock.advance(1.0)
    try await awaitCondition {
        panel.contentView?.layoutSubtreeIfNeeded()
        return !panel.isVisible
    }

    palette.open()
    panel.onResignKey = nil
    try await awaitCondition {
        panel.contentView?.layoutSubtreeIfNeeded()
        return panel.firstResponder is NSTextView
    }
    clock.advance(1.0)
    let editor = try #require(panel.firstResponder as? NSTextView)
    editor.insertText("safari", replacementRange: NSRange(location: NSNotFound, length: 0))
    try await awaitCondition { palette.machine.query == "safari" }

    // Reopen right after closing.
    palette.close()
    clock.advance(0.02)
    palette.open()
    panel.onResignKey = nil
    try await awaitCondition {
        panel.contentView?.layoutSubtreeIfNeeded()
        return panel.firstResponder is NSTextView
    }
}

@Test @MainActor func movingTheSelectionPastTheLastVisibleRowScrollsTheList() async throws {
    _ = NSApplication.shared
    let defaults = UserDefaults(suiteName: "palette-scroll-\(UUID().uuidString)")!
    let palette = CommandPalette(defaults: defaults, clock: SpringClock(manual: true))
    palette.showSample((0..<40).map { PaletteCommand(id: "row\($0)", title: "Row \($0)", kind: .stableBar) }, query: "")

    // A borderless window never becomes key, so it can't close a palette that another test opened.
    let host = NSHostingView(rootView: CommandPaletteView(palette: palette, focusOnAppear: false, insetsForMotion: false))
    let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -9000, y: -6000), size: CommandPalettePanel.size),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFrontRegardless()
    defer { window.orderOut(nil) }
    func scrollViews(in view: NSView) -> [NSScrollView] {
        ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
    }
    try await awaitCondition {
        host.layoutSubtreeIfNeeded()
        return !scrollViews(in: host).isEmpty
    }
    let list = try #require(scrollViews(in: host).first)
    let top = list.contentView.bounds.origin.y

    for _ in 0..<20 { palette.move(1) }
    try await awaitCondition {
        host.layoutSubtreeIfNeeded()
        return list.contentView.bounds.origin.y != top
    }
}

@Test @MainActor func batteryBarWidgetStaysQuietWhenOnlyWattsAndHistoryChange() async throws {
    let json = #"""
    {"providers":{"battery":{"type":"battery"}},
     "widgets":[{"id":"battery","type":"battery","position":"right","details":true}]}
    """#
    let config = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))
    let store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    store.configuration = config
    let script = ScriptWidget()
    store.widgetScripts.scripts = ["battery": script]
    store.barPresentation.preparePresentations()
    defer { store.stop() }

    try script.accept(ScriptOutput(
        text: "64%", icon: "battery.100percent.bolt", tooltip: "64%, charging, full in 0:38", value: 0.64,
        fields: ["percent": "64", "state": "charging", "present": "true", "health": "normal", "timeRemaining": "38",
                 "batteryWatts": "+58.4 W", "powerIn": "76.2 W", "adapterWatts": "96 W", "systemWatts": "17.8 W"],
        lists: ["history": [["time": "1792661000", "percent": "62", "state": "charging", "watts": "54.0"]]],
        values: ["percent": 0.64, "batteryWatts": 58.4, "powerIn": 76.2, "adapterWatts": 96, "systemWatts": 17.8]
    ))

    let widget = try #require(config.widgets.first)
    let tile = WidgetView(widget: widget, defaults: config.defaults, popupDefaults: config.popupDefaults, store: store,
                          monitor: 1, defaultAnimation: WidgetAnimation(), defaultTransition: .numeric)
    let blocks = WidgetBlocks(widget: widget, store: store, style: LayoutStyle(inherited: config.defaults, states: StyleStates(), tracksHover: false),
                              runAction: { _, _ in })

    try await confirmation("Battery bar tile and default glyph stay quiet on live watts and history churn", expectedCount: 0) { invalidated in
        withObservationTracking {
            _ = tile.body
            _ = blocks.body
        } onChange: { invalidated() }
        try script.accept(ScriptOutput(
            text: "64%", icon: "battery.100percent.bolt", tooltip: "64%, charging, full in 0:38", value: 0.64,
            fields: ["percent": "64", "state": "charging", "present": "true", "health": "normal", "timeRemaining": "38",
                     "batteryWatts": "+52.1 W", "powerIn": "71.0 W", "adapterWatts": "96 W", "systemWatts": "18.9 W"],
            lists: ["history": [
                ["time": "1792661000", "percent": "62", "state": "charging", "watts": "54.0"],
                ["time": "1792662060", "percent": "64", "state": "charging", "watts": "52.1"],
            ]],
            values: ["percent": 0.64, "batteryWatts": 52.1, "powerIn": 71.0, "adapterWatts": 96, "systemWatts": 18.9]
        ))
    }
}
