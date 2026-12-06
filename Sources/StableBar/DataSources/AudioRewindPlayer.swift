import AVFoundation

/// Plays a copy of a rewind buffer's frames on the default output, from memory: nothing is written to disk.
@MainActor
final class AudioRewindPlayer {
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?

    /// Plays interleaved stereo `frames` at `sampleRate` and calls `finished` on the main actor once they've played.
    func play(_ frames: [Float], sampleRate: Double, finished: @escaping @MainActor () -> Void) throws {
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
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        try engine.start()
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in
            Task { @MainActor in finished() }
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

    func stop() {
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
    }
}
