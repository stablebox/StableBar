import Foundation
@testable import StableBar
import Testing

// MARK: DSP

@Test func theLimiterLeavesQuietSamplesAloneAndNeverGoesPastFullScale() {
    #expect(AudioDSP.softClip(0.5) == 0.5)
    #expect(AudioDSP.softClip(-0.8) == -0.8)
    var previous: Float = 0.8
    for step in 1...200 {
        let sample = 0.8 + Float(step) * 0.05
        let clipped = AudioDSP.softClip(sample)
        #expect(clipped > previous - 1e-6 && clipped <= 1, "\(sample) → \(clipped)")
        #expect(AudioDSP.softClip(-sample) == -clipped)
        previous = clipped
    }
    // No corner at the threshold: just above it, the curve still rises one for one.
    #expect(abs(AudioDSP.softClip(0.8001) - 0.8001) < 1e-5)
}

@Test func smoothingSettlesWithinItsTime() {
    #expect(AudioDSP.smoothing(seconds: 0, sampleRate: 48_000) == 1)
    let step = AudioDSP.smoothing(seconds: 0.1, sampleRate: 1_000)
    #expect(step > 0 && step < 1)
    var value: Float = 0
    for _ in 0..<400 { value += (1 - value) * step }
    #expect(value > 0.98)
}

@Test func theLevelerLiftsQuietStreamsTamesLoudOnesAndHoldsThroughSilence() {
    #expect(AudioDSP.levelerGain(envelope: 0.1 * 0.1, current: 2) == 1)
    #expect(AudioDSP.levelerGain(envelope: 0.01 * 0.01, current: 1) == AudioDSP.levelerMaximumGain)
    #expect(AudioDSP.levelerGain(envelope: 0.9 * 0.9, current: 1) == AudioDSP.levelerMinimumGain)
    #expect(AudioDSP.levelerGain(envelope: 0.05 * 0.05, current: 1) == 2)
    #expect(AudioDSP.levelerGain(envelope: 0, current: 1.7) == 1.7)
}

/// Runs `dsp` over `input`, interleaved stereo, and returns what it plays.
private func process(_ dsp: inout AudioDSP, _ input: [Float], gain: Float, duck: Float = 1, normalize: Bool = false) -> [Float] {
    var output = [Float](repeating: 0, count: input.count)
    dsp.process(frames: input.count / 2, target: gain, duckTarget: duck, normalize: normalize,
                read: { (input[$0 * 2], input[$0 * 2 + 1]) }, write: { output[$0 * 2] = $1; output[$0 * 2 + 1] = $2 })
    return output
}

private func sine(_ amplitude: Float, frames: Int, sampleRate: Float = 48_000) -> [Float] {
    (0..<frames).flatMap { frame -> [Float] in
        let sample = amplitude * sin(2 * .pi * 440 * Float(frame) / sampleRate)
        return [sample, sample]
    }
}

private func rms(_ samples: ArraySlice<Float>) -> Float {
    (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
}

@Test func atUnityAStreamPlaysUnchangedEvenNearFullScale() {
    var dsp = AudioDSP(sampleRate: 48_000, gain: 1)
    let input: [Float] = [0.95, -0.95, 0.3, 0.1, -0.85, 0.85]
    #expect(process(&dsp, input, gain: 1) == input)
}

@Test func aBoostedStreamNeverClips() {
    var dsp = AudioDSP(sampleRate: 48_000, gain: 3)
    let output = process(&dsp, sine(0.9, frames: 4_800), gain: 3)
    #expect(output.allSatisfy { abs($0) <= 1 })
    #expect(output.max()! > 0.9)
}

@Test func aGainChangeRampsOverOneBuffer() {
    var dsp = AudioDSP(sampleRate: 48_000, gain: 0)
    let output = process(&dsp, [Float](repeating: 0.5, count: 8), gain: 0.5)
    #expect(output[0] > 0 && output[0] < output[6])
    #expect(abs(output[6] - 0.25) < 1e-6)
    #expect(dsp.gain == 0.5)
}

@Test func duckingFadesInsteadOfJumping() {
    var dsp = AudioDSP(sampleRate: 1_000, gain: 1)
    dsp.duckStep = AudioDSP.smoothing(seconds: 0.1, sampleRate: 1_000)
    let output = process(&dsp, [Float](repeating: 0.5, count: 2_000), gain: 1, duck: 0.2)
    #expect(output[0] > 0.45)
    #expect(abs(output[1_998] - 0.1) < 0.005)
    #expect(zip(output.dropFirst(2), output).allSatisfy { $0 <= $1 + 1e-6 })
}

@Test func levelingBringsQuietAndLoudStreamsCloser() {
    var quiet = AudioDSP(sampleRate: 48_000, gain: 1)
    let lifted = process(&quiet, sine(0.02, frames: 96_000), gain: 1, normalize: true)
    #expect(rms(lifted.suffix(9_600)) > 3 * rms(sine(0.02, frames: 4_800)[...]))
    var loud = AudioDSP(sampleRate: 48_000, gain: 1)
    let tamed = process(&loud, sine(0.9, frames: 96_000), gain: 1, normalize: true)
    #expect(rms(tamed.suffix(9_600)) < 0.5 * rms(sine(0.9, frames: 4_800)[...]))
    #expect(tamed.allSatisfy { abs($0) <= 1 })
}

// MARK: Rewind buffer

/// Frames numbered from `start`, the left sample the number and the right its negative.
private func numbered(_ start: Int, _ count: Int) -> [Float] {
    (start..<start + count).flatMap { [Float($0), -Float($0)] }
}

@Test func theRewindBufferKeepsTheNewestFramesInOrderAcrossItsEnd() {
    let buffer = AudioRewindBuffer(seconds: 1, sampleRate: 10)
    #expect(buffer.capacity == 10)
    buffer.append(stereo: numbered(0, 4))
    #expect(buffer.recent(seconds: 1) == numbered(0, 4))
    #expect(buffer.bufferedSeconds == 0.4)
    buffer.append(stereo: numbered(4, 11))
    #expect(buffer.recent(seconds: 1) == numbered(5, 10))
    #expect(buffer.recent(seconds: 0.3) == numbered(12, 3))
    #expect(buffer.recent(seconds: 5) == numbered(5, 10))
    #expect(buffer.bufferedSeconds == 1)
}

@Test func oneWriteLongerThanTheBufferKeepsItsEnd() {
    let buffer = AudioRewindBuffer(seconds: 1, sampleRate: 10)
    buffer.append(stereo: numbered(0, 3))
    buffer.append(stereo: numbered(3, 25))
    #expect(buffer.recent(seconds: 1) == numbered(18, 10))
}

@Test func monoPlaysOnBothSidesAndExtraChannelsAreLeftOut() {
    let buffer = AudioRewindBuffer(seconds: 1, sampleRate: 10)
    let mono: [Float] = [1, 2, 3]
    mono.withUnsafeBufferPointer { _ = buffer.append($0.baseAddress!, frames: 3, channels: 1) }
    #expect(buffer.recent(seconds: 1) == [1, 1, 2, 2, 3, 3])
    buffer.clear()
    let four: [Float] = [1, 2, 9, 9, 3, 4, 9, 9]
    four.withUnsafeBufferPointer { _ = buffer.append($0.baseAddress!, frames: 2, channels: 4) }
    #expect(buffer.recent(seconds: 1) == [1, 2, 3, 4])
}

@Test func clearingTheRewindBufferForgetsEverything() {
    let buffer = AudioRewindBuffer(seconds: 1, sampleRate: 10)
    buffer.append(stereo: numbered(0, 7))
    buffer.clear()
    #expect(buffer.recent(seconds: 1).isEmpty)
    #expect(buffer.bufferedSeconds == 0)
    buffer.append(stereo: numbered(100, 2))
    #expect(buffer.recent(seconds: 1) == numbered(100, 2))
}

@Test func theRewindBufferNeverKeepsMoreThanThirtySeconds() {
    #expect(AudioRewindBuffer(seconds: 120, sampleRate: 100).capacity == 3_000)
}

@Test func eachAppKeepsItsBufferUntilItsSizeChangesOrItIsCleared() {
    let buffers = AudioRewindBuffers()
    let first = buffers.buffer(for: "us.zoom.xos", sampleRate: 48_000, seconds: 10)
    first.append(stereo: numbered(0, 3))
    #expect(buffers.buffer(for: "us.zoom.xos", sampleRate: 48_000, seconds: 10) === first)
    #expect(buffers.buffer(for: "us.zoom.xos", sampleRate: 44_100, seconds: 10) !== first)
    #expect(buffers.apps == ["us.zoom.xos"])
    let kept = buffers.buffer(for: "us.zoom.xos", sampleRate: 44_100, seconds: 10)
    kept.append(stereo: numbered(0, 3))
    buffers.clear("us.zoom.xos")
    #expect(buffers.existing("us.zoom.xos") == nil)
    #expect(kept.bufferedSeconds == 0)
}

// MARK: Ducking

private func rule(enabled: Bool = true, hold: Double = 1.5) -> DuckingRule {
    var rule = DuckingRule()
    rule.enabled = enabled
    rule.hold = hold
    return rule
}

@Test func duckingFollowsItsReasonsWithAHoldAndAFadeBack() {
    var ducking = AudioDucking(rule: rule())
    #expect(ducking.handle(.triggersChanged([.microphone])) == [.duck(level: 0.15, fade: 0.4)])
    #expect(ducking.mode == .ducked)
    #expect(ducking.handle(.triggersChanged([.microphone, .app("us.zoom.xos")])).isEmpty)
    #expect(ducking.handle(.triggersChanged([])) == [.startHoldTimer(seconds: 1.5, 1)])
    #expect(ducking.mode == .holding(1))
    #expect(ducking.handle(.holdEnded(1)) == [.release(fade: 0.4), .startFadeTimer(seconds: 0.4, 2)])
    #expect(ducking.mode == .releasing(2))
    #expect(ducking.isActive)
    #expect(ducking.handle(.fadeEnded(2)) == [.finish])
    #expect(ducking.mode == .idle)
    #expect(!ducking.isActive)
}

@Test func aReasonThatReturnsDucksAgainAndTheOldTimersChangeNothing() {
    var ducking = AudioDucking(rule: rule())
    _ = ducking.handle(.triggersChanged([.microphone]))
    _ = ducking.handle(.triggersChanged([]))
    #expect(ducking.handle(.triggersChanged([.microphone])) == [.duck(level: 0.15, fade: 0.4)])
    #expect(ducking.handle(.holdEnded(1)).isEmpty)
    #expect(ducking.mode == .ducked)
    _ = ducking.handle(.triggersChanged([]))
    _ = ducking.handle(.holdEnded(2))
    #expect(ducking.mode == .releasing(3))
    #expect(ducking.handle(.triggersChanged([.app("us.zoom.xos")])) == [.duck(level: 0.15, fade: 0.4)])
    #expect(ducking.handle(.fadeEnded(3)).isEmpty)
    #expect(ducking.mode == .ducked)
}

@Test func withoutAHoldDuckingFadesBackAtOnce() {
    var ducking = AudioDucking(rule: rule(hold: 0))
    _ = ducking.handle(.triggersChanged([.microphone]))
    #expect(ducking.handle(.triggersChanged([])) == [.release(fade: 0.4), .startFadeTimer(seconds: 0.4, 1)])
}

@Test func aDisabledRuleNeverDucksButACallerCanForceIt() {
    var ducking = AudioDucking(rule: rule(enabled: false))
    #expect(ducking.handle(.triggersChanged([.microphone])).isEmpty)
    #expect(ducking.handle(.setOverride(.duck)) == [.duck(level: 0.15, fade: 0.4)])
    #expect(ducking.handle(.setOverride(nil)) == [.startHoldTimer(seconds: 1.5, 1)])
}

@Test func suppressingDuckingBringsTheAppsBackAtOnce() {
    var ducking = AudioDucking(rule: rule())
    _ = ducking.handle(.triggersChanged([.microphone]))
    #expect(ducking.handle(.setOverride(.suppress)) == [.release(fade: 0.4), .startFadeTimer(seconds: 0.4, 1)])
    #expect(ducking.handle(.triggersChanged([.microphone, .app("us.zoom.xos")])).isEmpty)
    var holding = AudioDucking(rule: rule())
    _ = holding.handle(.triggersChanged([.microphone]))
    _ = holding.handle(.triggersChanged([]))
    #expect(holding.handle(.setOverride(.suppress)) == [.release(fade: 0.4), .startFadeTimer(seconds: 0.4, 2)])
}

@Test func aNewLevelAppliesWhileDucked() {
    var ducking = AudioDucking(rule: rule())
    _ = ducking.handle(.triggersChanged([.microphone]))
    var quieter = rule()
    quieter.level = 0.05
    #expect(ducking.handle(.configure(quieter)) == [.duck(level: 0.05, fade: 0.4)])
    var off = quieter
    off.enabled = false
    #expect(ducking.handle(.configure(off)) == [.startHoldTimer(seconds: 1.5, 1)])
}

@Test func theReasonsToDuckAreTheMicrophoneAndThePriorityAppsPlaying() {
    var rule = DuckingRule()
    #expect(AudioDucking.triggers(rule: rule, microphoneInUse: true, playing: ["us.zoom.xos", "com.apple.Music"])
            == [.microphone, .app("us.zoom.xos")])
    rule.microphone = false
    #expect(AudioDucking.triggers(rule: rule, microphoneInUse: true, playing: ["com.apple.Music"]).isEmpty)
}

// MARK: Replay

@Test func aReplayPlaysWhatTheBufferHoldsOneAtATime() {
    var replay = AudioRewindReplay()
    #expect(replay.handle(.replay(app: "us.zoom.xos", seconds: 15, available: 0)).isEmpty)
    #expect(replay.handle(.replay(app: "us.zoom.xos", seconds: 15, available: 9)) == [.play(app: "us.zoom.xos", seconds: 9, number: 1)])
    #expect(replay.playingApp == "us.zoom.xos")
    #expect(replay.handle(.replay(app: "com.apple.Music", seconds: 30, available: 40))
            == [.stopPlayback, .play(app: "com.apple.Music", seconds: 30, number: 2)])
    #expect(replay.handle(.finished(1)).isEmpty)
    #expect(replay.playingApp == "com.apple.Music")
    #expect(replay.handle(.finished(2)).isEmpty)
    #expect(replay.mode == .idle)
    #expect(replay.handle(.stop).isEmpty)
}

@Test func clearingABufferStopsItsReplay() {
    var replay = AudioRewindReplay()
    _ = replay.handle(.replay(app: "us.zoom.xos", seconds: 15, available: 30))
    #expect(replay.handle(.cleared(app: "com.apple.Music")).isEmpty)
    #expect(replay.handle(.cleared(app: "us.zoom.xos")) == [.stopPlayback])
    _ = replay.handle(.replay(app: "us.zoom.xos", seconds: 15, available: 30))
    #expect(replay.handle(.cleared(app: nil)) == [.stopPlayback])
    _ = replay.handle(.replay(app: "us.zoom.xos", seconds: 15, available: 30))
    #expect(replay.handle(.stop) == [.stopPlayback])
}

// MARK: Mixer

private let speakers = MixerState.Output(uid: "speakers", name: "MacBook Pro Speakers")
private let music = MixerState.Client(object: 10, bundleID: "com.apple.Music", name: "Music", playing: true)
private let zoom = MixerState.Client(object: 20, bundleID: "us.zoom.xos", name: "zoom.us", playing: true)

private func allowedMixer(settings: [String: MixerState.Setting] = [:]) -> MixerState {
    var mixer = MixerState(settings: settings)
    _ = mixer.handle(.outputsChanged([speakers], defaultOutput: "speakers"))
    _ = mixer.handle(.processesChanged([music, zoom], apps: ["com.apple.Music": "Music", "us.zoom.xos": "zoom.us"]))
    _ = mixer.handle(.permissionChecked(.allowed))
    return mixer
}

@Test func settingsSavedBeforeBoostCameStillLoad() throws {
    let setting = try JSONDecoder().decode(MixerState.Setting.self, from: Data(#"{"volume":0.5,"muted":true}"#.utf8))
    #expect(setting == MixerState.Setting(volume: 0.5, muted: true))
    #expect(setting.boost == 1 && !setting.normalize && !setting.rewind)
    let saved = try JSONEncoder().encode(MixerState.Setting(volume: 0.5, boost: 2, normalize: true))
    #expect(try JSONDecoder().decode(MixerState.Setting.self, from: saved) == MixerState.Setting(volume: 0.5, boost: 2, normalize: true))
}

@Test func aBoostMultipliesTheGainUpToThreeTimes() {
    var state = allowedMixer()
    #expect(state.handle(.setBoost("com.apple.Music", 2)).last
            == .startTap("com.apple.Music", .init(processes: [10], output: "speakers", gain: 2, playing: true)))
    #expect(state.handle(.setBoost("com.apple.Music", 7)).last == .setGain("com.apple.Music", 3))
    #expect(state.handle(.setVolume("com.apple.Music", 0.5)).last == .setGain("com.apple.Music", 0.75))
    #expect(state.handle(.setNormalize("com.apple.Music", true)).last == .setNormalize("com.apple.Music", true))
    #expect(state.handle(.setBoost("com.apple.Music", 0)).last == .setGain("com.apple.Music", 0.25))
}

@Test func duckedAppsPlayThroughATapUntilDuckingEnds() {
    var state = allowedMixer()
    #expect(state.handle(.setDucking(["com.apple.Music": 0.15, "com.spotify.client": 0.15]))
            == [.startTap("com.apple.Music", .init(processes: [10], output: "speakers", gain: 1, playing: true, duck: 0.15))])
    #expect(state.handle(.setDucking(["com.apple.Music": 1, "com.spotify.client": 1])) == [.setDuck("com.apple.Music", 1)])
    #expect(state.handle(.setDucking([:])) == [.stopTap("com.apple.Music")])
}

@Test func anAppWithItsOwnSettingKeepsItsTapAfterDucking() {
    var state = allowedMixer(settings: ["com.apple.Music": .init(volume: 0.5)])
    _ = state.handle(.setDucking(["com.apple.Music": 0.2]))
    #expect(state.taps["com.apple.Music"]?.duck == 0.2)
    #expect(state.handle(.setDucking([:])) == [.setDuck("com.apple.Music", 1)])
}

@Test func turningRewindOnOrOffStartsAnotherTap() {
    var state = allowedMixer()
    #expect(state.handle(.setRewindApps(["us.zoom.xos"]))
            == [.startTap("us.zoom.xos", .init(processes: [20], output: "speakers", gain: 1, playing: true, rewind: true))])
    #expect(state.rewinds("us.zoom.xos"))
    #expect(state.handle(.setVolume("us.zoom.xos", 0.5)).last == .setGain("us.zoom.xos", 0.25))
    #expect(state.handle(.setRewindApps([]))
            == [.startTap("us.zoom.xos", .init(processes: [20], output: "speakers", gain: 0.25, playing: true))])
    #expect(state.handle(.setRewind("us.zoom.xos", true)).last
            == .startTap("us.zoom.xos", .init(processes: [20], output: "speakers", gain: 0.25, playing: true, rewind: true)))
}

@Test func askingForThePermissionWithoutAChangeAsksOnce() {
    var state = MixerState()
    #expect(state.handle(.requestPermission) == [.askPermission])
    #expect(state.permission == .asking)
    #expect(state.handle(.requestPermission).isEmpty)
    var allowed = allowedMixer()
    #expect(allowed.handle(.requestPermission).isEmpty)
}

// MARK: Configuration

@Test func theAudioSectionDecodesWithDefaultsAndBounds() throws {
    let configuration = try JSONDecoder().decode(Configuration.self, from: Data(#"""
    {"widgets":[],"audio":{"ducking":{"enabled":true,"level":4,"apps":["com.spotify.client"]},"rewind":{"apps":["us.zoom.xos"],"seconds":90}}}
    """#.utf8))
    #expect(configuration.audio.ducking.enabled)
    #expect(configuration.audio.ducking.level == 1)
    #expect(configuration.audio.ducking.apps == ["com.spotify.client"])
    #expect(configuration.audio.ducking.priorityApps == DuckingRule.callApps)
    #expect(configuration.audio.rewind.apps == ["us.zoom.xos"])
    #expect(configuration.audio.rewind.seconds == 30)
    let plain = try JSONDecoder().decode(Configuration.self, from: Data(#"{"widgets":[]}"#.utf8))
    #expect(plain.audio == AudioConfiguration())
    #expect(!plain.audio.ducking.enabled)
    #expect(throws: (any Error).self) {
        try JSONDecoder().decode(Configuration.self, from: Data(#"{"widgets":[],"audio":{"ducking":{"volume":1}}}"#.utf8))
    }
}

@Test func anAudioEditMergesIntoTheSection() throws {
    var ids: [String] = []
    let document: [String: ConfigurationValue] = ["audio": .object(["rewind": .object(["apps": .array([.string("us.zoom.xos")])])])]
    let edited = try ConfigurationEdit(action: .audio, properties: ["ducking": .object(["enabled": .bool(true)])])
        .applying(to: document, widgetIDs: &ids)
    #expect(edited["audio"] == .object(["rewind": .object(["apps": .array([.string("us.zoom.xos")])]),
                                        "ducking": .object(["enabled": .bool(true)])]))
}

@Test func clearingAnActiveRewindBufferWipesInPlaceAndKeepsItReachable() {
    let registry = AudioRewindBuffers()
    let buffer = registry.buffer(for: "us.zoom.xos", sampleRate: 100, seconds: 5)
    let same = registry.buffer(for: "us.zoom.xos", sampleRate: 100, seconds: 5)
    #expect(buffer === same)
    buffer.append(stereo: [0.5, 0.5, 0.25, 0.25])
    #expect(buffer.bufferedSeconds > 0)
    // Keeping the active app clears its samples in place so the running tap's ring stays registered.
    registry.clear("us.zoom.xos", keeping: ["us.zoom.xos"])
    #expect(registry.existing("us.zoom.xos") === buffer)
    #expect(buffer.bufferedSeconds == 0)
    buffer.append(stereo: [0.4, 0.4])
    #expect(registry.existing("us.zoom.xos")?.bufferedSeconds ?? 0 > 0)
    // Clearing without keeping removes the buffer from the registry.
    registry.clear("us.zoom.xos", keeping: [])
    #expect(registry.existing("us.zoom.xos") == nil)
}

@Test func changingRewindDurationRestartsLiveTapAndTemporaryMuteNeverSaves() {
    var state = allowedMixer()
    _ = state.handle(.setRewindApps(["us.zoom.xos"]))
    #expect(state.taps["us.zoom.xos"]?.rewindSeconds == AudioRewindBuffer.maximumSeconds)
    let resized = state.handle(.setRewindSeconds(10))
    #expect(resized == [.startTap("us.zoom.xos", .init(processes: [20], output: "speakers", gain: 1, playing: true,
                                                       rewind: true, rewindSeconds: 10))])
    let muted = state.handle(.setTemporaryMuted(["com.apple.Music"]))
    #expect(state.settings["com.apple.Music"] == nil)
    #expect(state.isMuted("com.apple.Music"))
    #expect(!muted.contains(where: { if case .save = $0 { true } else { false } }))
    #expect(muted == [.startTap("com.apple.Music", .init(processes: [10], output: "speakers", gain: 0, playing: true,
                                                         rewindSeconds: 10))])
    let unmuted = state.handle(.setTemporaryMuted([]))
    #expect(unmuted == [.stopTap("com.apple.Music")])
}

@Test func anAppsSliderSetsTheVolumeUpToTheNotchAndTheBoostPastIt() {
    #expect(MixerSliderScale.setting(at: 0) == (0, 1))
    #expect(MixerSliderScale.setting(at: MixerSliderScale.unity / 2) == (0.5, 1))
    #expect(MixerSliderScale.setting(at: MixerSliderScale.unity + MixerSliderScale.snap / 2) == (1, 1))
    #expect(MixerSliderScale.setting(at: 1) == (1, AudioDSP.maximumBoost))
    #expect(MixerSliderScale.setting(at: 2) == (1, AudioDSP.maximumBoost))
    for (volume, boost) in [(0.0, 1.0), (0.4, 1), (1, 1), (1, 1.5), (1, 2), (1, AudioDSP.maximumBoost)] {
        let back = MixerSliderScale.setting(at: MixerSliderScale.position(volume: volume, boost: boost))
        #expect(abs(back.volume - volume) < 1e-9 && abs(back.boost - boost) < 1e-9)
    }
}

@Test func aReplayLowersItsAppsLiveSoundUnlessDuckingHoldsItLower() {
    var replay = AudioRewindReplay()
    #expect(replay.lowering(["com.apple.Music": 0.15]) == ["com.apple.Music": 0.15])
    _ = replay.handle(.replay(app: "com.apple.FaceTime", seconds: 15, available: 24))
    #expect(replay.lowering([:]) == ["com.apple.FaceTime": AudioRewindReplay.liveLevel])
    #expect(replay.lowering(["com.apple.FaceTime": 0.1, "com.apple.Music": 0.15]) == ["com.apple.FaceTime": 0.1, "com.apple.Music": 0.15])
    _ = replay.handle(.stop)
    #expect(replay.lowering([:]).isEmpty)
}

@Test func levelingTurnedOnAgainStartsFromUnity() {
    var dsp = AudioDSP(sampleRate: 48_000, gain: 1)
    _ = process(&dsp, sine(0.02, frames: 96_000), gain: 1, normalize: true)
    #expect(dsp.levelerGain > 2)
    _ = process(&dsp, sine(0.02, frames: 10), gain: 1)
    #expect(dsp.levelerGain == 1)
    #expect(dsp.levelerEnvelope == 0)
}

@Test func appendingNoFramesKeepsTheBufferAsItWas() {
    let buffer = AudioRewindBuffer(seconds: 1, sampleRate: 10)
    buffer.append(stereo: numbered(0, 3))
    #expect(buffer.append(stereo: []))
    #expect(buffer.recent(seconds: 1) == numbered(0, 3))
}

@MainActor @Test func changingTheDuckedAppsWhileDuckingAppliesThemAtOnce() {
    let mixer = AudioMixer(sample: MixerState())
    var audio = AudioConfiguration()
    audio.ducking.apps = ["com.spotify.client"]
    mixer.configure(audio)
    mixer.setDuckingOverride(.duck)
    #expect(mixer.state.ducked == ["com.spotify.client": 0.15])
    audio.ducking.apps = ["com.apple.Music"]
    mixer.configure(audio)
    #expect(mixer.state.ducked == ["com.apple.Music": 0.15])
}

@MainActor @Test func aReplayWhoseBufferIsGoneEndsAtOnce() {
    let mixer = AudioMixer(sample: MixerState(), rewind: ["us.zoom.xos": 20])
    mixer.replayRecentAudio(of: "us.zoom.xos", seconds: 15)
    #expect(mixer.replay.mode == .idle)
    #expect(mixer.state.ducked.isEmpty)
}

@MainActor @Test func aReplayNeverFallsBackToAnotherOutput() {
    #expect(throws: CommandFailure.self) {
        try AudioRewindPlayer().play([0, 0], sampleRate: 48_000, output: "org.stablebar.missing-output") {}
    }
}

@MainActor @Test func aBurstOfSoundEditsSavesOnceAsOneUndoStep() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appending(path: "config.json")
    try Data(#"{"widgets":[{"id":"a","type":"text","position":"left","text":"A"}]}"#.utf8).write(to: url)
    let store = BarStore(configurationURL: url, themesDirectory: nil, customizationSaveDelay: .zero)
    defer {
        store.stop()
        try? FileManager.default.removeItem(at: directory)
    }
    store.configurationStore.reloadConfiguration()
    let history = store.customizationHistory
    for level in [0.2, 0.3, 0.4] {
        try history.change(ConfigurationEdit(action: .audio, properties: ["ducking": .object(["level": .number(level)])]))
        #expect(history.undoSteps.isEmpty)
    }
    await history.writeTask?.value
    #expect(history.undoSteps.count == 1)
    let saved = try JSONDecoder().decode([String: ConfigurationValue].self, from: Data(contentsOf: url))
    #expect(saved["audio"] == .object(["ducking": .object(["level": .number(0.4)])]))
}

@Test func aReplayInASceneNeedsABufferThatKeepsSomething() {
    for rewind in ["", #","rewind":0"#] {
        let json = #"{"apps":[{"id":"a","name":"A"\#(rewind)}],"outputs":[],"replay":{"app":"a","seconds":15,"elapsed":2}}"#
        #expect(throws: DecodingError.self, "\(rewind)") { try JSONDecoder().decode(SceneFile.Mixer.self, from: Data(json.utf8)) }
    }
}

@MainActor @Test func labsShowsTheDuckingValuesTheMixerApplies() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appending(path: "config.json")
    try Data(#"{"audio":{"ducking":{"level":4,"fade":-1,"hold":90}},"widgets":[{"id":"a","type":"text","position":"left","text":"A"}]}"#.utf8)
        .write(to: url)
    let store = BarStore(configurationURL: url, themesDirectory: nil, customizationSaveDelay: .zero)
    defer {
        store.stop()
        try? FileManager.default.removeItem(at: directory)
    }
    store.configurationStore.reloadConfiguration()
    let ducking = StyleFields(store: store, path: "audio.ducking", values: ["level": .number(4), "fade": .number(-1), "hold": .number(90)],
                              set: { _ in }, unset: { _ in })
    // Labs' controls clamp to the ranges the mixer reads the file with, so they show the rule it applies.
    let rule = try #require(store.configuration?.audio.ducking)
    #expect(ducking.numberBinding("level", default: 0.15, clampedTo: DuckingRule.levels).wrappedValue == rule.level)
    #expect(ducking.numberBinding("fade", default: 0.4, clampedTo: DuckingRule.fades).wrappedValue == rule.fade)
    #expect(ducking.numberBinding("hold", default: 1.5, clampedTo: DuckingRule.holds).wrappedValue == rule.hold)
    #expect(rule.level == 1 && rule.fade == 0 && rule.hold == 60)
    // A control that doesn't clamp still shows what the file says.
    #expect(ducking.numberBinding("hold", default: 1.5).wrappedValue == 90)
}

@Test func theVolumeSliderSpeaksThePercentItShows() {
    #expect(MixerSliderScale.percent(at: 0) == 0)
    #expect(MixerSliderScale.percent(at: MixerSliderScale.unity / 2) == 50)
    #expect(MixerSliderScale.percent(at: MixerSliderScale.unity) == 100)
    #expect(MixerSliderScale.percent(at: 1) == 300)
}

/// A boost between the slider's steps, such as 150%, is spoken as the label shows it, not as the nearest step.
@MainActor @Test func aBoostedVolumeIsSpokenAsItShows() {
    let position = MixerSliderScale.position(volume: 1, boost: 1.5)
    let slider = FilledSlider(title: "Music volume", value: position, minimum: 0, maximum: 1, step: 0.01, endStop: nil, icon: nil,
                              height: 20, drawsTrack: false, appearance: WidgetAppearance(WidgetStyle(), defaults: WidgetStyle()),
                              spokenValue: { "\(MixerSliderScale.percent(at: $0))%" }) { _ in }
    #expect(slider.spoken(.value(position)) == "150%")
}

@Test func anAppPlaysOnItsChosenOutputWhileConnectedOtherwiseTheDefault() {
    var state = MixerState(settings: ["a": MixerState.Setting(output: "headphones")])
    _ = state.handle(.outputsChanged([.init(uid: "speakers", name: "Speakers"), .init(uid: "headphones", name: "Headphones")],
                                     defaultOutput: "speakers"))
    #expect(state.output(of: "a") == "headphones")
    #expect(state.output(of: "b") == "speakers")
    _ = state.handle(.outputsChanged([.init(uid: "speakers", name: "Speakers")], defaultOutput: "speakers"))
    #expect(state.output(of: "a") == "speakers")
}

@Test func aSceneMixerAppCanLevelItsLoudness() throws {
    let app = try JSONDecoder().decode(SceneFile.Mixer.App.self, from: Data(#"{"id":"a","name":"A","normalize":true}"#.utf8))
    let mixer = SceneFile.Mixer(apps: [app], outputs: [.init(uid: "speakers", name: "Speakers")], replay: nil)
    #expect(mixer.state.setting("a").normalize)
}
