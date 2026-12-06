import AVFoundation
import CoreAudio

/// Plays a copy of a rewind buffer's frames from memory, on the output the app plays on: nothing is written to disk.
@MainActor
final class AudioRewindPlayer {
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?

    /// Plays interleaved stereo `frames` at `sampleRate` on the output device of UID `output`, or the default output when
    /// it's nil, and calls `finished` on the main actor once they've played.
    func play(_ frames: [Float], sampleRate: Double, output: String? = nil, finished: @escaping @MainActor () -> Void) throws {
        stop()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames.count / 2)),
              let channels = buffer.floatChannelData else {
            throw CommandFailure(message: "Could not prepare the replay.")
        }
        let count = frames.count / 2
        buffer.frameLength = AVAudioFrameCount(count)
        for frame in 0..<count {
            channels[0][frame] = frames[frame * 2]
            channels[1][frame] = frames[frame * 2 + 1]
        }
        let engine = AVAudioEngine()
        // The device must be set before the engine connects its nodes, which fixes the output's format.
        // A call replayed on another output, such as the speakers instead of a headset, could be overheard.
        if let output {
            guard var device = Self.device(uid: output), let unit = engine.outputNode.audioUnit,
                  AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device,
                                       UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr else {
                throw CommandFailure(message: "Could not play the replay on the app’s output.")
            }
        }
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        try engine.start()
        let played = ObjectIdentifier(player)
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                // A running engine keeps the output awake, playing silence. A later replay has its own engine.
                if let self, self.player.map(ObjectIdentifier.init) == played { self.stop() }
                finished()
            }
        }
        player.play()
        self.engine = engine
        self.player = player
    }

    /// Seconds played so far, or nil when nothing plays.
    var elapsed: Double? {
        guard let player, let time = player.lastRenderTime, let played = player.playerTime(forNodeTime: time) else { return nil }
        return Double(played.sampleTime) / played.sampleRate
    }

    private static func device(uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var uid = uid as CFString
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafePointer(to: &uid) {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<CFString>.size), $0, &size, &device)
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    func stop() {
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
    }
}
