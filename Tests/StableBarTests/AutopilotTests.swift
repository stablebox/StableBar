import Foundation
@testable import StableBar
import Testing

private func reflex(_ id: String, priority: Int = 0, enabled: Bool = true, when: AutopilotTriggers = AutopilotTriggers(callActive: true),
                    match: AutopilotReflex.Match = .all, actions: AutopilotActions) -> AutopilotReflex {
    AutopilotReflex(id: id, enabled: enabled, priority: priority, when: when, match: match, actions: actions)
}

private func machine(_ reflexes: [AutopilotReflex], facts: AutopilotFacts = AutopilotFacts()) -> AutopilotStateMachine {
    var machine = AutopilotStateMachine()
    _ = machine.handle(.factsChanged(facts))
    _ = machine.handle(.configure(reflexes, enabled: true))
    return machine
}

private let inCall = AutopilotFacts(microphone: true, callApp: "us.zoom.xos")
private let idle = AutopilotFacts()

private func decode(_ json: String) throws -> AutopilotConfiguration {
    try JSONDecoder().decode(Configuration.self, from: Data(#"{"widgets":[],"autopilot":\#(json)}"#.utf8)).autopilot
}

// MARK: Running and stopping

@Test func aReflexChangesTheMacWhileItsTriggersHoldAndPutsItBackAfter() {
    var autopilot = machine([reflex("call", actions: AutopilotActions(duck: true, keepAwake: true, command: "start", revertCommand: "stop"))])
    #expect(autopilot.mode == .on)
    #expect(autopilot.handle(.factsChanged(inCall)) == [
        .apply(.ducking, .on, captures: true), .apply(.keepAwake, .on, captures: true), .run("start", reflex: "call"),
        .reflexesChanged(started: ["call"], stopped: []),
    ])
    #expect(autopilot.runningIDs == ["call"])
    #expect(autopilot.handle(.captured(.keepAwake, .on)).isEmpty)
    #expect(autopilot.handle(.factsChanged(inCall)).isEmpty)
    #expect(autopilot.handle(.factsChanged(idle)) == [
        .restore(.ducking, snapshot: nil, applied: .on), .restore(.keepAwake, snapshot: .on, applied: .on), .revert("stop", reflex: "call"),
        .reflexesChanged(started: [], stopped: ["call"]),
    ])
    #expect(autopilot.runningIDs.isEmpty)
    #expect(autopilot.applied.isEmpty && autopilot.snapshots.isEmpty)
}

@Test func aSnapshotArrivingAfterTheRestoreIsDropped() {
    var autopilot = machine([reflex("call", actions: AutopilotActions(brightness: 0.4))], facts: idle)
    _ = autopilot.handle(.factsChanged(inCall))
    _ = autopilot.handle(.factsChanged(idle))
    #expect(autopilot.handle(.captured(.brightness, .number(0.9))).isEmpty)
    #expect(autopilot.snapshots.isEmpty)
}

@Test func theHigherPriorityWinsAndTheFirstSnapshotIsKept() {
    let low = reflex("low", priority: 1, when: AutopilotTriggers(onBattery: true), actions: AutopilotActions(audioOutput: "Speakers"))
    let high = reflex("high", priority: 5, actions: AutopilotActions(audioOutput: "Headset"))
    var autopilot = machine([low, high])
    var battery = idle
    battery.onBattery = true
    #expect(autopilot.handle(.factsChanged(battery)).first == .apply(.audioOutput, .text("Speakers"), captures: true))
    _ = autopilot.handle(.captured(.audioOutput, .text("42")))
    var both = inCall
    both.onBattery = true
    #expect(autopilot.handle(.factsChanged(both)).first
        == .apply(.audioOutput, .text("Headset"), captures: false, previous: .text("Speakers"), takesOver: true))
    #expect(autopilot.runningIDs == ["high", "low"])
    #expect(autopilot.handle(.factsChanged(battery)).first == .apply(.audioOutput, .text("Speakers"), captures: false, previous: .text("Headset")))
    #expect(autopilot.handle(.factsChanged(idle)).first == .restore(.audioOutput, snapshot: .text("42"), applied: .text("Speakers")))
}

@Test func amongEqualPrioritiesTheReflexListedFirstWins() {
    let first = reflex("first", actions: AutopilotActions(brightness: 0.2))
    let second = reflex("second", actions: AutopilotActions(brightness: 0.8))
    var autopilot = machine([first, second])
    #expect(autopilot.handle(.factsChanged(inCall)).first == .apply(.brightness, .number(0.2), captures: true))
}

@Test func reflexesShareAFlagUntilTheLastOneStops() {
    let call = reflex("call", actions: AutopilotActions(hideDesktopIcons: true))
    let share = reflex("share", when: AutopilotTriggers(screenSharing: true), actions: AutopilotActions(hideDesktopIcons: true, maskShelf: true))
    var autopilot = machine([call, share])
    _ = autopilot.handle(.factsChanged(inCall))
    var sharing = inCall
    sharing.screenSharing = true
    #expect(autopilot.handle(.factsChanged(sharing)) == [.apply(.shelfMask, .on, captures: true), .reflexesChanged(started: ["share"], stopped: [])])
    var sharingOnly = idle
    sharingOnly.screenSharing = true
    #expect(autopilot.handle(.factsChanged(sharingOnly)) == [.reflexesChanged(started: [], stopped: ["call"])])
    #expect(autopilot.handle(.factsChanged(idle)) == [
        .restore(.desktopIcons, snapshot: nil, applied: .on), .restore(.shelfMask, snapshot: nil, applied: .on),
        .reflexesChanged(started: [], stopped: ["share"]),
    ])
}

@Test func theCallAppGetsRewindAndIsForgottenAfterWhenAsked() {
    var autopilot = machine([reflex("call", actions: AutopilotActions(muteApps: ["com.spotify.client"], rewind: [AutopilotActions.callApp],
                                                                      clearRewind: true))])
    #expect(autopilot.handle(.factsChanged(inCall)).prefix(2) == [
        .apply(.mute("com.spotify.client"), .on, captures: true), .apply(.rewind("us.zoom.xos"), .rewind(clears: true), captures: true),
    ])
    #expect(autopilot.handle(.factsChanged(idle)).prefix(2) == [
        .restore(.mute("com.spotify.client"), snapshot: nil, applied: .on),
        .restore(.rewind("us.zoom.xos"), snapshot: nil, applied: .rewind(clears: true)),
    ])
}

@Test func profilesHiddenWidgetsAndTheHUDFollowTheRunningReflexes() {
    let share = reflex("share", priority: 2, when: AutopilotTriggers(screenSharing: true),
                       actions: AutopilotActions(profile: "presentation", hideWidgets: ["mail", "slack"]))
    let call = reflex("call", actions: AutopilotActions(hud: [.builtIn(.onAir)], profile: "call", hideWidgets: ["mail"]))
    var autopilot = machine([call, share])
    var both = inCall
    both.screenSharing = true
    let strip = ContextualHUDStrip(id: "autopilot.call", title: "call", items: [.builtIn(.onAir)])
    #expect(autopilot.handle(.factsChanged(both)) == [
        .apply(.hud, .hud(strip), captures: true), .setProfiles(["presentation", "call"]), .setHiddenWidgets(["mail", "slack"]),
        .reflexesChanged(started: ["share", "call"], stopped: []),
    ])
    #expect(autopilot.profiles == ["presentation", "call"])
    var sharing = idle
    sharing.screenSharing = true
    #expect(autopilot.handle(.factsChanged(sharing)) == [
        .restore(.hud, snapshot: nil, applied: .hud(strip)), .setProfiles(["presentation"]), .reflexesChanged(started: [], stopped: ["call"]),
    ])
}

// MARK: The person's choices

@Test func aReflexTurnedOffDuringACallRunsAgainForTheNextOne() {
    var autopilot = machine([reflex("call", actions: AutopilotActions(keepAwake: true))])
    _ = autopilot.handle(.factsChanged(inCall))
    #expect(autopilot.handle(.setOverride("call", .off)).first == .restore(.keepAwake, snapshot: nil, applied: .on))
    #expect(autopilot.runningIDs.isEmpty)
    var louder = inCall
    louder.camera = true
    #expect(autopilot.handle(.factsChanged(louder)).isEmpty)
    #expect(autopilot.overrides["call"] == .off)
    #expect(autopilot.handle(.factsChanged(idle)).isEmpty)
    #expect(autopilot.overrides.isEmpty)
    _ = autopilot.handle(.factsChanged(inCall))
    #expect(autopilot.runningIDs == ["call"])
}

@Test func aReflexTurnedOffBeforeACallSkipsThatCall() {
    var autopilot = machine([reflex("call", actions: AutopilotActions(keepAwake: true))])
    _ = autopilot.handle(.setOverride("call", .off))
    #expect(autopilot.handle(.factsChanged(inCall)).isEmpty)
    _ = autopilot.handle(.factsChanged(idle))
    _ = autopilot.handle(.factsChanged(inCall))
    #expect(autopilot.runningIDs == ["call"])
}

@Test func aReflexTurnedOnByHandRunsUntilItsTriggersTakeOver() {
    var autopilot = machine([reflex("call", actions: AutopilotActions(keepAwake: true))])
    #expect(autopilot.handle(.setOverride("call", .on)).first == .apply(.keepAwake, .on, captures: true))
    _ = autopilot.handle(.factsChanged(inCall))
    #expect(autopilot.overrides.isEmpty)
    _ = autopilot.handle(.factsChanged(idle))
    #expect(autopilot.runningIDs.isEmpty)
}

@Test func aManualReflexRunsOnlyByHand() {
    let focus = reflex("focus", when: AutopilotTriggers(manual: true), actions: AutopilotActions(muteApps: ["com.tinyspeck.slackmacgap"]))
    var autopilot = machine([focus])
    #expect(autopilot.handle(.factsChanged(inCall)).isEmpty)
    #expect(autopilot.handle(.toggle("focus")).first == .apply(.mute("com.tinyspeck.slackmacgap"), .on, captures: true))
    #expect(autopilot.overrides["focus"] == .on)
    _ = autopilot.handle(.factsChanged(idle))
    #expect(autopilot.runningIDs == ["focus"])
    #expect(autopilot.handle(.toggle("focus")).first == .restore(.mute("com.tinyspeck.slackmacgap"), snapshot: nil, applied: .on))
    #expect(autopilot.overrides.isEmpty)
}

@Test func togglingBackToWhatTheTriggersSayLeavesItToThem() {
    var autopilot = machine([reflex("call", actions: AutopilotActions(keepAwake: true))], facts: inCall)
    _ = autopilot.handle(.toggle("call"))
    #expect(autopilot.overrides["call"] == .off)
    _ = autopilot.handle(.toggle("call"))
    #expect(autopilot.overrides.isEmpty)
    #expect(autopilot.runningIDs == ["call"])
    #expect(autopilot.handle(.toggle("missing")).isEmpty)
    #expect(autopilot.handle(.setOverride("missing", .on)).isEmpty)
}

@Test func aReflexTurnedOffInTheConfigurationRunsOnlyByHand() {
    var autopilot = machine([reflex("call", enabled: false, actions: AutopilotActions(keepAwake: true))])
    #expect(autopilot.handle(.factsChanged(inCall)).isEmpty)
    _ = autopilot.handle(.setOverride("call", .on))
    #expect(autopilot.runningIDs == ["call"])
}

@Test func aDisabledReflexTurnedOnByHandRunsThroughItsTriggers() {
    var autopilot = machine([reflex("call", enabled: false, actions: AutopilotActions(keepAwake: true))])
    _ = autopilot.handle(.setOverride("call", .on))
    _ = autopilot.handle(.factsChanged(inCall))
    _ = autopilot.handle(.factsChanged(idle))
    #expect(autopilot.runningIDs == ["call"])
    #expect(autopilot.overrides["call"] == .on)
}

@Test func nothingRunsByHandWhileAutopilotIsOff() {
    let call = reflex("call", actions: AutopilotActions(keepAwake: true))
    var autopilot = machine([call])
    _ = autopilot.handle(.setOverride("call", .on))
    _ = autopilot.handle(.configure([call], enabled: false))
    #expect(autopilot.overrides.isEmpty)
    #expect(autopilot.handle(.setOverride("call", .on)).isEmpty)
    #expect(autopilot.handle(.toggle("call")).isEmpty)
    #expect(autopilot.overrides.isEmpty)
    #expect(autopilot.handle(.configure([call], enabled: true)).isEmpty)
    #expect(autopilot.runningIDs.isEmpty)
}

@Test func stoppingAsStableBarQuitsPutsEverythingBackAndRunsNothingAgain() {
    let call = reflex("call", actions: AutopilotActions(keepAwake: true, profile: "call", revertCommand: "stop"))
    var autopilot = machine([call], facts: inCall)
    #expect(autopilot.handle(.stop) == [
        .restore(.keepAwake, snapshot: nil, applied: .on), .revert("stop", reflex: "call"), .setProfiles([]),
        .reflexesChanged(started: [], stopped: ["call"]),
    ])
    #expect(autopilot.mode == .stopped)
    #expect(autopilot.handle(.configure([call], enabled: true)).isEmpty)
    #expect(autopilot.handle(.factsChanged(idle)).isEmpty)
    #expect(autopilot.handle(.factsChanged(inCall)).isEmpty)
    #expect(autopilot.handle(.setOverride("call", .on)).isEmpty)
    #expect(autopilot.mode == .stopped && autopilot.runningIDs.isEmpty)
}

@Test func turningAutopilotOffOrRemovingAReflexPutsEverythingBack() {
    let call = reflex("call", actions: AutopilotActions(keepAwake: true, revertCommand: "stop"))
    var autopilot = machine([call], facts: inCall)
    #expect(autopilot.runningIDs == ["call"])
    #expect(autopilot.handle(.configure([call], enabled: false)) == [
        .restore(.keepAwake, snapshot: nil, applied: .on), .revert("stop", reflex: "call"), .reflexesChanged(started: [], stopped: ["call"]),
    ])
    #expect(autopilot.mode == .off)
    _ = autopilot.handle(.configure([call], enabled: true))
    #expect(autopilot.runningIDs == ["call"])
    #expect(autopilot.handle(.configure([], enabled: true)).contains(.revert("stop", reflex: "call")))
    #expect(autopilot.mode == .off)
}

@Test func aReloadWithTheSameReflexesChangesNothing() {
    let call = reflex("call", actions: AutopilotActions(keepAwake: true, command: "start"))
    var autopilot = machine([call], facts: inCall)
    #expect(autopilot.handle(.configure([call], enabled: true)).isEmpty)
    _ = autopilot.handle(.setOverride("call", .off))
    #expect(autopilot.handle(.configure([call], enabled: true)).isEmpty)
    #expect(autopilot.overrides["call"] == .off)
}

// MARK: Triggers

@Test func triggersMatchAllOrAny() {
    let both = AutopilotTriggers(onBattery: true, externalDisplayConnected: true)
    var facts = AutopilotFacts(onBattery: true)
    #expect(!both.matches(facts, match: .all))
    #expect(both.matches(facts, match: .any))
    facts.externalDisplay = true
    #expect(both.matches(facts, match: .all))
    #expect(AutopilotTriggers(onBattery: false).matches(AutopilotFacts(), match: .all))
    #expect(!AutopilotTriggers(manual: true).matches(facts, match: .any))
    #expect(!AutopilotTriggers().matches(facts, match: .all))
}

@Test func appsMatchByPrefixAndNetworksByName() {
    let editors = AutopilotTriggers(frontApp: ["com.jetbrains.*", "com.apple.dt.Xcode"])
    #expect(editors.matches(AutopilotFacts(frontApp: "com.jetbrains.intellij"), match: .all))
    #expect(editors.matches(AutopilotFacts(frontApp: "COM.apple.dt.xcode"), match: .all))
    #expect(!editors.matches(AutopilotFacts(frontApp: "com.apple.dt.XcodeBeta"), match: .all))
    #expect(!editors.matches(AutopilotFacts(), match: .all))
    let office = AutopilotTriggers(wifiSSID: ["Office", "Office 5G"])
    #expect(office.matches(AutopilotFacts(wifi: "Office 5G"), match: .all))
    #expect(!office.matches(AutopilotFacts(wifi: "Home"), match: .all))
    #expect(!office.matches(AutopilotFacts(), match: .all))
    #expect(AutopilotTriggers(meetingInProgress: true).matches(AutopilotFacts(meeting: true), match: .all))
}

// MARK: Configuration

@Test func autopilotDecodesPresetsAndReflexes() throws {
    let autopilot = try decode(#"""
    {"presets":["inCall","portable"],"reflexes":[
      {"id":"portable","name":"Battery","when":{"onBattery":true},"actions":{"brightness":0.5}},
      {"id":"focus","priority":3,"match":"any","when":{"frontApp":["com.apple.dt.Xcode"],"wifiSSID":["Office"]},
       "actions":{"muteApps":["com.tinyspeck.slackmacgap"],"hud":["onAir",{"title":"Stand","command":"open -a Stand"}],
                  "command":"echo on","revertCommand":"echo off"}}]}
    """#)
    #expect(autopilot.enabled)
    #expect(autopilot.allReflexes.map(\.id) == ["portable", "focus", "inCall"])
    #expect(autopilot.allReflexes[0].actions.brightness == 0.5)
    #expect(autopilot.allReflexes[0].title == "Battery")
    let focus = autopilot.allReflexes[1]
    #expect(focus.priority == 3 && focus.match == .any)
    #expect(focus.actions.hud?.count == 2)
    #expect(focus.actions.revertCommand == "echo off")
    #expect(try decode("{}") == AutopilotConfiguration())
    #expect(try JSONDecoder().decode(Configuration.self, from: Data(#"{"widgets":[]}"#.utf8)).autopilot.allReflexes.isEmpty)
}

@Test func everyPresetIsAValidReflex() {
    for preset in AutopilotConfiguration.Preset.allCases {
        let reflex = preset.reflex
        #expect(reflex.id == preset.rawValue)
        #expect(reflex.when.isAutomatic)
        #expect(!reflex.actions.isEmpty)
    }
    let call = AutopilotConfiguration.Preset.inCall.reflex
    #expect(call.actions.pauseMedia && call.actions.duck && call.actions.keepAwake && call.actions.clearRewind)
    #expect(call.actions.rewind == [AutopilotActions.callApp])
}

@Test func aReflexNeedsAnIdATriggerAndAnAction() throws {
    for json in [#"{"reflexes":[{"id":" ","when":{"callActive":true},"actions":{"duck":true}}]}"#,
                 #"{"reflexes":[{"id":"a","when":{},"actions":{"duck":true}}]}"#,
                 #"{"reflexes":[{"id":"a","when":{"callActive":true},"actions":{}}]}"#,
                 #"{"reflexes":[{"id":"a","when":{"callActive":true},"actions":{"clearRewind":true}}]}"#,
                 #"{"reflexes":[{"id":"a","when":{"callActive":true},"actions":{"brightness":2}}]}"#,
                 #"{"reflexes":[{"id":"a","when":{"onCall":true},"actions":{"duck":true}}]}"#,
                 #"{"reflexes":[{"id":"a","when":{"callActive":true},"actions":{"duck":true}},{"id":"a","when":{"manual":true},"actions":{"duck":true}}]}"#,
                 #"{"reflexes":[{"id":"--focus","when":{"manual":true},"actions":{"duck":true}}]}"#,
                 #"{"presets":["meeting"]}"#, #"{"presets":["inCall","inCall"]}"#, #"{"rules":[]}"#] {
        #expect(throws: (any Error).self, "\(json)") { try decode(json) }
    }
    #expect(try decode(#"{"reflexes":[{"id":"a","when":{"manual":true},"actions":{"duck":true}}]}"#).reflexes[0].when.isManual)
}

@Test func anAutopilotEditMergesIntoTheSection() throws {
    var ids: [String] = []
    let document: [String: ConfigurationValue] = ["autopilot": .object(["presets": .array([.string("inCall")])])]
    let edited = try ConfigurationEdit(action: .autopilot, properties: ["enabled": .bool(false)]).applying(to: document, widgetIDs: &ids)
    #expect(edited["autopilot"] == .object(["presets": .array([.string("inCall")]), "enabled": .bool(false)]))
}

@Test func aReflexProfileAppliesWhileItRunsUnlessAnotherIsPinned() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appending(path: "config.json")
    let json = #"""
    {"widgets":[],"bar":{"height":30},"profiles":[
      {"name":"presentation","enabled":false,"configuration":{"bar":{"height":40}}},
      {"name":"dark","when":{"appearance":"dark"},"configuration":{"bar":{"height":50}}}]}
    """#
    var loader = ConfigurationLoader()
    #expect(try loader.load(root, data: Data(json.utf8)).bar.height == 30)
    let running = try loader.load(root, data: Data(json.utf8), context: ConfigurationContext(autopilotProfiles: ["presentation"]))
    #expect(running.bar.height == 40)
    #expect(loader.activeProfiles == ["presentation"])
    let pinned = #"{"widgets":[],"bar":{"height":30},"profile":"dark","profiles":[{"name":"presentation","enabled":false,"configuration":{"bar":{"height":40}}},{"name":"dark","configuration":{"bar":{"height":50}}}]}"#
    #expect(try loader.load(root, data: Data(pinned.utf8), context: ConfigurationContext(autopilotProfiles: ["presentation"])).bar.height == 50)
    #expect(try loader.load(root, data: Data(json.utf8), context: ConfigurationContext(autopilotProfiles: ["missing"])).bar.height == 30)
    #expect(throws: ThemeConfigurationError.self) {
        try loader.load(root, data: Data(#"{"widgets":[],"profiles":[{"name":"p","configuration":{"autopilot":{"enabled":false}}}]}"#.utf8))
    }
}

@Test func reflexProfilesApplyOnTopByPriorityAndMustExist() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appending(path: "config.json")
    let json = #"""
    {"widgets":[],"bar":{"height":30},"profiles":[
      {"name":"high","enabled":false,"configuration":{"bar":{"height":50}}},
      {"name":"low","enabled":false,"configuration":{"bar":{"height":40}}},
      {"name":"always","configuration":{"bar":{"height":60}}}]}
    """#
    var loader = ConfigurationLoader()
    // Autopilot lists the running reflexes' profiles from the highest priority.
    let running = try loader.load(root, data: Data(json.utf8), context: ConfigurationContext(autopilotProfiles: ["high", "low"]))
    #expect(running.bar.height == 50)
    #expect(loader.activeProfiles == ["always", "low", "high"])
    #expect(try loader.load(root, data: Data(json.utf8), context: ConfigurationContext(autopilotProfiles: ["low"])).bar.height == 40)
    let missing = #"""
    {"widgets":[],"profiles":[{"name":"desk","configuration":{}}],
     "autopilot":{"presets":["screenShield"],"reflexes":[{"id":"focus","when":{"manual":true},"actions":{"profile":"focus"}}]}}
    """#
    #expect(throws: ThemeConfigurationError.self) { try loader.load(root, data: Data(missing.utf8)) }
    let presets = #"{"widgets":[],"autopilot":{"presets":["screenShield","desk"]}}"#
    #expect(try loader.load(root, data: Data(presets.utf8)).autopilot.presets == [.screenShield, .desk])
}

@Test func aPackageListsTheCommandsItsReflexesRunBeforeItInstalls() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = directory.appending(path: "source")
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    try Data(#"{"id":"calls","name":"Calls","version":"1.0.0","entry":"config.json"}"#.utf8).write(to: source.appending(path: "package.json"))
    try Data(#"""
    {"widgets":[],"autopilot":{"reflexes":[{"id":"call","when":{"callActive":true},"actions":{"command":"say on","revertCommand":"say off"}}]}}
    """#.utf8).write(to: source.appending(path: "config.json"))
    let store = WidgetPackageStore(directory: directory.appending(path: "packages"))
    #expect(try Set(store.inspect(source).commands) == ["say on", "say off"])
}

// MARK: Command line

@Test func theCommandLineRunsStopsAndListsReflexes() throws {
    func request(_ arguments: [String]) throws -> RuntimeRequest? {
        guard case let .control(_, request) = try LaunchCommand(arguments: arguments) else { return nil }
        return request
    }
    let list = try #require(try request(["--reflex"]))
    #expect(list.action == .reflex && list.id == nil && list.mode == nil)
    #expect(try request(["--reflex", "--status"]).map { $0.id == nil && $0.mode == nil } == true)
    #expect(try request(["--reflex", "inCall"]).map { $0.id == "inCall" && $0.mode == nil } == true)
    #expect(try request(["--reflex", "inCall", "--on"])?.mode == "on")
    #expect(try request(["--reflex", "inCall", "--off"])?.mode == "off")
    #expect(try request(["--reflex", "inCall", "--auto"])?.mode == "auto")
    #expect(try request(["--reflex", "inCall", "--toggle"])?.mode == "toggle")
    #expect(try request(["--sharing"]).map { $0.action == .sharing && $0.mode == nil } == true)
    #expect(try request(["--sharing", "on"])?.mode == "on")
    #expect(try request(["--sharing", "off"])?.mode == "off")
    for arguments in [["--reflex", "--on"], ["--reflex", "a", "b"], ["--reflex", "a", "--status"], ["--reflex", "--open"],
                      ["--sharing", "yes"], ["--sharing", "on", "off"]] {
        #expect(throws: CommandFailure.self, "\(arguments)") { try LaunchCommand(arguments: arguments) }
    }
}

@Test func pausedMusicPlaysAgainOnceNoReflexPausesIt() {
    var autopilot = machine([reflex("call", actions: AutopilotActions(pauseMedia: true))])
    #expect(autopilot.handle(.factsChanged(inCall)).first == .apply(.pauseMedia, .on, captures: true))
    _ = autopilot.handle(.captured(.pauseMedia, .on))
    // The pause went out during the call, which plays the app again once it ends.
    #expect(autopilot.handle(.paused("com.spotify.client")).isEmpty)
    #expect(autopilot.handle(.factsChanged(idle)).first == .restore(.pauseMedia, snapshot: .text("com.spotify.client"), applied: .on))
    // Another call starts before that turn comes, so the music stays paused until it ends.
    _ = autopilot.handle(.factsChanged(inCall))
    _ = autopilot.handle(.captured(.pauseMedia, .on))
    #expect(autopilot.handle(.playDue("com.spotify.client")).isEmpty)
    #expect(autopilot.handle(.factsChanged(idle)).first == .restore(.pauseMedia, snapshot: .text("com.spotify.client"), applied: .on))
    #expect(autopilot.handle(.playDue("com.spotify.client")) == [.play("com.spotify.client")])
}

@Test func theMusicANewReflexPausesPlaysAgainRatherThanTheOneBefore() {
    var autopilot = machine([reflex("call", actions: AutopilotActions(pauseMedia: true))])
    _ = autopilot.handle(.factsChanged(inCall))
    _ = autopilot.handle(.captured(.pauseMedia, .on))
    _ = autopilot.handle(.paused("com.spotify.client"))
    _ = autopilot.handle(.factsChanged(idle))
    // Music started before the next call, whose pause goes out after the first call's turn to play Spotify.
    _ = autopilot.handle(.factsChanged(inCall))
    _ = autopilot.handle(.captured(.pauseMedia, .on))
    #expect(autopilot.handle(.playDue("com.spotify.client")).isEmpty)
    #expect(autopilot.handle(.paused("com.apple.Music")).isEmpty)
    #expect(autopilot.handle(.factsChanged(idle)).first == .restore(.pauseMedia, snapshot: .text("com.apple.Music"), applied: .on))
}

@Test func anOlderTurnToPlayKeepsTheMusicANewerPausePaused() {
    var autopilot = machine([reflex("call", actions: AutopilotActions(pauseMedia: true))])
    _ = autopilot.handle(.factsChanged(inCall))
    _ = autopilot.handle(.captured(.pauseMedia, .on))
    // The pause of Music goes out before an earlier reflex's turn to play Spotify, which waits for this one.
    #expect(autopilot.handle(.paused("com.apple.Music")).isEmpty)
    #expect(autopilot.handle(.playDue("com.spotify.client")).isEmpty)
    #expect(autopilot.handle(.factsChanged(idle)).first == .restore(.pauseMedia, snapshot: .text("com.apple.Music"), applied: .on))
}

@Test func aReflexThatStartsTakesAValueThePersonChangedAndPutsTheirsBack() {
    let low = reflex("low", priority: 10, when: AutopilotTriggers(onBattery: true), actions: AutopilotActions(brightness: 0.3))
    let high = reflex("high", priority: 20, when: AutopilotTriggers(screenSharing: true), actions: AutopilotActions(brightness: 0.9))
    var autopilot = machine([low, high])
    _ = autopilot.handle(.factsChanged(AutopilotFacts(onBattery: true)))
    _ = autopilot.handle(.captured(.brightness, .number(1)))
    // The person sets 0.6 while low runs, then high starts: it takes the value instead of yielding.
    #expect(autopilot.handle(.factsChanged(AutopilotFacts(screenSharing: true, onBattery: true))).first
        == .apply(.brightness, .number(0.9), captures: false, previous: .number(0.3), takesOver: true))
    _ = autopilot.handle(.captured(.brightness, .number(0.6)))
    // Low takes over again once high stops, as a handoff that yields to a change the person makes meanwhile.
    #expect(autopilot.handle(.factsChanged(AutopilotFacts(onBattery: true))).first
        == .apply(.brightness, .number(0.3), captures: false, previous: .number(0.9)))
    #expect(autopilot.handle(.factsChanged(idle)).first == .restore(.brightness, snapshot: .number(0.6), applied: .number(0.3)))
}

@Test func aReflexThatStartsAskingForTheSameValueStillTakesItOver() {
    let low = reflex("low", priority: 10, when: AutopilotTriggers(onBattery: true), actions: AutopilotActions(brightness: 0.3))
    let high = reflex("high", priority: 20, when: AutopilotTriggers(screenSharing: true), actions: AutopilotActions(brightness: 0.3))
    var autopilot = machine([low, high])
    _ = autopilot.handle(.factsChanged(AutopilotFacts(onBattery: true)))
    _ = autopilot.handle(.captured(.brightness, .number(1)))
    #expect(autopilot.handle(.factsChanged(AutopilotFacts(screenSharing: true, onBattery: true))).contains(
        .apply(.brightness, .number(0.3), captures: false, previous: .number(0.3), takesOver: true)))
    // Low runs on, so the brightness is left alone when high stops.
    #expect(!autopilot.handle(.factsChanged(AutopilotFacts(onBattery: true))).contains { effect in
        if case .apply(.brightness, _, _, _, _) = effect { true } else { false }
    })
}

@Test func aValueThePersonChangedStaysTheirsUntilNoReflexAsksForIt() {
    let low = reflex("low", priority: 10, when: AutopilotTriggers(onBattery: true), actions: AutopilotActions(brightness: 0.4))
    let high = reflex("high", priority: 20, when: AutopilotTriggers(screenSharing: true), actions: AutopilotActions(brightness: 0.8))
    var autopilot = machine([low, high])
    let touchesBrightness = { (effect: AutopilotStateMachine.Effect) in
        switch effect {
        case .apply(.brightness, _, _, _, _), .restore(.brightness, _, _): true
        default: false
        }
    }
    _ = autopilot.handle(.factsChanged(AutopilotFacts(screenSharing: true, onBattery: true)))
    _ = autopilot.handle(.factsChanged(AutopilotFacts(onBattery: true)))
    _ = autopilot.handle(.yielded(.brightness))
    #expect(!autopilot.handle(.factsChanged(AutopilotFacts(onBattery: true, wifi: "Office"))).contains(where: touchesBrightness))
    #expect(autopilot.yielded == [.brightness])
    // A reflex that starts and wins asks for it again.
    #expect(autopilot.handle(.factsChanged(AutopilotFacts(screenSharing: true, onBattery: true))).first
        == .apply(.brightness, .number(0.8), captures: true))
    #expect(autopilot.yielded.isEmpty)
    _ = autopilot.handle(.factsChanged(AutopilotFacts(onBattery: true)))
    _ = autopilot.handle(.yielded(.brightness))
    // Once no reflex asks for it, the next to start sets it, noting the person's value first.
    #expect(!autopilot.handle(.factsChanged(idle)).contains(where: touchesBrightness))
    #expect(autopilot.yielded.isEmpty)
    #expect(autopilot.handle(.factsChanged(AutopilotFacts(onBattery: true))).first == .apply(.brightness, .number(0.4), captures: true))
}

@Test func reflexHandoffCarriesPreviousValueAndYieldDropsSnapshot() {
    let low = AutopilotReflex(id: "low", name: "Low", priority: 10, when: AutopilotTriggers(onBattery: true),
                              actions: AutopilotActions(brightness: 0.4))
    let high = AutopilotReflex(id: "high", name: "High", priority: 20, when: AutopilotTriggers(screenSharing: true),
                               actions: AutopilotActions(brightness: 0.8))
    var machine = AutopilotStateMachine()
    _ = machine.handle(.configure([low, high], enabled: true))
    let start = machine.handle(.factsChanged(AutopilotFacts(screenSharing: true, onBattery: true)))
    #expect(start.contains(.apply(.brightness, .number(0.8), captures: true, previous: nil)))
    _ = machine.handle(.captured(.brightness, .number(0.6)))
    // When high stops, handoff to low carries previous (.number(0.8)) so Autopilot can detect manual edits.
    let handoff = machine.handle(.factsChanged(AutopilotFacts(screenSharing: false, onBattery: true)))
    #expect(handoff.contains(.apply(.brightness, .number(0.4), captures: false, previous: .number(0.8))))
    // Yielding after a manual adjustment drops tracking and prevents a later restore.
    #expect(machine.handle(.yielded(.brightness)).isEmpty)
    #expect(machine.snapshots[.brightness] == nil && machine.applied[.brightness] == nil)
    let end = machine.handle(.factsChanged(AutopilotFacts(screenSharing: false, onBattery: false)))
    #expect(!end.contains(where: { if case .restore(.brightness, _, _) = $0 { true } else { false } }))
}

// MARK: Following the Mac

@MainActor @Test func theFrontAppIsFollowedWhenAnActionTakesTheCallApp() {
    let rewinding = reflex("call", actions: AutopilotActions(rewind: [AutopilotActions.callApp]))
    #expect(AutopilotSensors.Needs([rewinding]).frontApp)
    #expect(AutopilotSensors.Needs([rewinding]).privacy)
    #expect(!AutopilotSensors.Needs([reflex("call", actions: AutopilotActions(duck: true))]).frontApp)
}

// MARK: Quitting

/// What the work under test did, in order.
@MainActor
private final class Log {
    var entries: [String] = []
}

@MainActor @Test func workRunsInOrderAndFinishingWaitsForWorkQueuedMeanwhile() async throws {
    let work = AutopilotWork()
    let log = Log()
    let release = AsyncStream.makeStream(of: Void.self)
    work.enqueue {
        for await _ in release.stream {}
        log.entries.append("first")
    }
    work.enqueue { log.entries.append("second") }
    #expect(!work.isIdle)
    Task {
        await work.finish()
        log.entries.append("finished")
    }
    for _ in 0..<20 { await Task.yield() }
    #expect(log.entries.isEmpty)
    work.enqueue { log.entries.append("third") }
    release.continuation.finish()
    try await awaitCondition { log.entries.count == 4 }
    #expect(log.entries == ["first", "second", "third", "finished"])
    #expect(work.isIdle)
}

@MainActor @Test func quittingWaitsForTheRestoresUnderWay() async throws {
    let autopilot = Autopilot()
    let log = Log()
    #expect(!autopilot.stopBeforeQuitting { log.entries.append("quit") })
    let release = AsyncStream.makeStream(of: Void.self)
    autopilot.commands.enqueue {
        for await _ in release.stream {}
        log.entries.append("revert")
    }
    #expect(autopilot.hasWork)
    #expect(autopilot.stopBeforeQuitting(timeout: .seconds(3600)) { log.entries.append("quit") })
    for _ in 0..<20 { await Task.yield() }
    #expect(log.entries.isEmpty)
    release.continuation.finish()
    try await awaitCondition { log.entries == ["revert", "quit"] }
}

@MainActor @Test func aRestoreThatHangsDoesNotKeepStableBarOpen() async throws {
    let autopilot = Autopilot()
    let log = Log()
    let release = AsyncStream.makeStream(of: Void.self)
    defer { release.continuation.finish() }
    autopilot.commands.enqueue { for await _ in release.stream {} }
    #expect(autopilot.stopBeforeQuitting(timeout: .zero) { log.entries.append("quit") })
    try await awaitCondition { log.entries == ["quit"] }
}

@MainActor @Test func cancellingStopsTheStartWorkButRunsEveryRestore() async throws {
    let work = AutopilotWork()
    let log = Log()
    let starting = AsyncStream.makeStream(of: Void.self)
    let restoring = AsyncStream.makeStream(of: Void.self)
    defer {
        starting.continuation.finish()
        restoring.continuation.finish()
    }
    work.enqueue(cancellable: true) {
        log.entries.append("start")
        for await _ in starting.stream {}
        log.entries.append(Task.isCancelled ? "start stopped" : "start ended")
    }
    work.enqueue {
        for await _ in restoring.stream {}
        log.entries.append(Task.isCancelled ? "restore stopped" : "restore")
    }
    work.enqueue(cancellable: true) { log.entries.append("queued start") }
    work.enqueue { log.entries.append("last restore") }
    try await awaitCondition { log.entries == ["start"] }
    work.cancel()
    try await awaitCondition { log.entries == ["start", "start stopped"] }
    for _ in 0..<20 { await Task.yield() }
    #expect(log.entries == ["start", "start stopped"])
    restoring.continuation.finish()
    try await awaitCondition { work.isIdle }
    #expect(log.entries == ["start", "start stopped", "restore", "last restore"])
}

@MainActor @Test func quittingStopsAReflexsCommandSoItsRevertRunsInTime() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let reverted = folder.appendingPathComponent("reverted")
    let sharing = reflex("sharing", when: AutopilotTriggers(screenSharing: true),
                         actions: AutopilotActions(command: "sleep 3600", revertCommand: "touch '\(reverted.path)'"))
    let autopilot = Autopilot()
    defer { CommandPalette.shared.unregister(source: "reflexes") }
    autopilot.configure(AutopilotConfiguration(reflexes: [sharing]), audio: AudioConfiguration())
    autopilot.setOverride("sharing", .on)
    #expect(autopilot.isRunning("sharing"))
    let log = Log()
    Task {
        await autopilot.stop()
        log.entries.append("stopped")
    }
    try await awaitCondition { log.entries == ["stopped"] }
    #expect(FileManager.default.fileExists(atPath: reverted.path))
}

@MainActor @Test func aSceneShowsTheReflexesWithoutRunningThem() {
    // Its triggers hold for the facts a scene starts from, which it never reads.
    let plugged = reflex("plugged", when: AutopilotTriggers(onBattery: false), actions: AutopilotActions(hideWidgets: ["clock"]))
    let autopilot = Autopilot(sample: AutopilotConfiguration(presets: [.inCall, .portable], reflexes: [plugged]))
    #expect(autopilot.machine.reflexes.map(\.id) == ["plugged", "inCall", "portable"])
    #expect(autopilot.machine.runningIDs.isEmpty && !autopilot.hides("clock"))
    #expect(autopilot.isOn && !autopilot.hasWork)
    #expect(!Autopilot(sample: AutopilotConfiguration(enabled: false, presets: [.inCall])).isOn)
}

// MARK: The mixer

@MainActor @Test func unmutingAnAppEndsAutopilotsMuteWithoutSavingOne() {
    let mixer = AudioMixer(sample: MixerState())
    mixer.setTemporaryMuted(true, for: "com.apple.Music")
    #expect(mixer.state.isMuted("com.apple.Music"))
    mixer.setMuted(false, of: "com.apple.Music")
    #expect(!mixer.state.isMuted("com.apple.Music"))
    #expect(mixer.state.temporaryMuted.isEmpty && mixer.state.settings["com.apple.Music"] == nil)
}
