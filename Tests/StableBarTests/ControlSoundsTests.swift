import AppKit
import Foundation
import Testing
@testable import StableBar

@Test func soundsAreOffUnlessTheBarTurnsThemOn() throws {
    let plain = try JSONDecoder().decode(Configuration.self, from: Data(#"{"widgets":[]}"#.utf8))
    let sounding = try JSONDecoder().decode(Configuration.self, from: Data(#"{"widgets":[],"bar":{"sounds":true}}"#.utf8))
    #expect(!plain.bar.sounds)
    #expect(sounding.bar.sounds)
}

@Test func settingsSearchFindsTheSoundsSetting() {
    #expect(SettingsSearchResult.animation.matches("sounds"))
}

@MainActor
private final class RecordingSounds: ControlSoundPlaying {
    var played: [NSHapticFeedbackManager.FeedbackPattern] = []
    func play(_ pattern: NSHapticFeedbackManager.FeedbackPattern) { played.append(pattern) }
}

@MainActor @Test func eachHapticAlsoPlaysASoundOnlyWithSounds() {
    let clock = SpringClock(manual: true)
    Haptic.detent(clock)
    let sounds = RecordingSounds()
    clock.sounds = sounds
    Haptic.detent(clock)
    Haptic.thunk(clock)
    #expect(sounds.played == [.alignment, .levelChange])
    #expect(clock.played == [.alignment, .alignment, .levelChange])
}

@Test func aStepClicksAndAnEndThunks() {
    #expect(ControlSounds.kind(for: .alignment) == .detent)
    #expect(ControlSounds.kind(for: .levelChange) == .thunk)
}

@MainActor @Test func clicksTooCloseTogetherPlayOnce() {
    let sounds = ControlSounds()
    #expect(sounds.admits(.detent, at: 10))
    #expect(!sounds.admits(.detent, at: 10.01))
    #expect(sounds.admits(.thunk, at: 10.02))
    #expect(sounds.admits(.detent, at: 10.03))
}

@Test(arguments: ControlSounds.Kind.allCases)
func eachSoundIsShortQuietAndDiesAway(kind: ControlSounds.Kind) {
    let samples = ControlSounds.samples(kind)
    let duration = Double(samples.count) / ControlSounds.sampleRate
    // A control's sound keeps up with a drag; an agent's cue may ring a little longer.
    #expect(duration > 0.01 && duration < ([.detent, .thunk].contains(kind) ? 0.1 : 0.3))
    #expect(samples.allSatisfy { $0.isFinite })
    let loudest = samples.map(abs).max() ?? 0
    #expect(loudest > 0.01 && loudest < 0.3)
    let tail = samples.suffix(samples.count / 10).map(abs).max() ?? 1
    #expect(tail < loudest / 10)
    #expect(samples == ControlSounds.samples(kind))
}
