import AppKit
import AVFoundation

/// What plays a sound where a control ticks the trackpad.
@MainActor
protocol ControlSoundPlaying: AnyObject {
    func play(_ pattern: NSHapticFeedbackManager.FeedbackPattern)
}

/// The sounds popup controls make with `bar.sounds`: a soft click where a step catches and a low thunk where a control
/// hits an end, synthesized once and played on the default output.
@MainActor
final class ControlSounds: ControlSoundPlaying {
    static let shared = ControlSounds()

    enum Kind: CaseIterable {
        case detent, thunk
        /// Cues for a coding agent's session that needs the user, finished, or failed.
        case attention, success, failure
    }

    nonisolated static let sampleRate = 48_000.0
    /// A running engine keeps the output awake, playing silence, so it stops once the sounds have been quiet this long.
    private static let idleTime = 2.0
    /// Steps crossed faster than this, as in a fast drag, would buzz rather than click.
    private static let detentSpacing = 0.026

    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var buffers: [Kind: AVAudioPCMBuffer] = [:]
    private var lastDetent = -Double.infinity
    private var idle: DispatchWorkItem?

    func play(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        play(Self.kind(for: pattern))
    }

    nonisolated static func kind(for pattern: NSHapticFeedbackManager.FeedbackPattern) -> Kind {
        pattern == .levelChange ? .thunk : .detent
    }

    func play(_ kind: Kind) {
        guard admits(kind, at: CACurrentMediaTime()), let player = runningPlayer(), let buffer = buffer(kind) else { return }
        player.scheduleBuffer(buffer, completionHandler: nil)
        if !player.isPlaying { player.play() }
        idle?.cancel()
        let stop = DispatchWorkItem { [weak self] in self?.stop() }
        idle = stop
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleTime, execute: stop)
    }

    /// Whether `kind` plays at `now`: a click too soon after the last one doesn't.
    func admits(_ kind: Kind, at now: Double) -> Bool {
        guard kind == .detent else { return true }
        guard now - lastDetent >= Self.detentSpacing else { return false }
        lastDetent = now
        return true
    }

    /// The player, on an engine that runs: one that stopped, as when the output device changed, is built again.
    private func runningPlayer() -> AVAudioPlayerNode? {
        if let engine, let player, engine.isRunning { return player }
        stop()
        guard let format = Self.format else { return nil }
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        do {
            try engine.start()
        } catch {
            return nil
        }
        self.engine = engine
        self.player = player
        return player
    }

    private func stop() {
        idle?.cancel()
        idle = nil
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
    }

    private static let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)

    private func buffer(_ kind: Kind) -> AVAudioPCMBuffer? {
        if let buffer = buffers[kind] { return buffer }
        let samples = Self.samples(kind)
        guard let format = Self.format,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for (i, sample) in samples.enumerated() { channel[i] = sample }
        buffers[kind] = buffer
        return buffer
    }

    // MARK: Synthesis

    /// The sound of `kind` as mono samples at `sampleRate`: band-passed noise for a click, a falling sine for a thunk, two
    /// taps for attention, two notes rising for success and a low falling tone for failure.
    nonisolated static func samples(_ kind: Kind, sampleRate: Double = sampleRate) -> [Float] {
        switch kind {
        case .detent:
            return click(frequency: 3200, peak: 0.05, duration: 0.012, q: 3, sampleRate: sampleRate)
        case .thunk:
            let tone = tone(from: 150, to: 52, peak: 0.22, duration: 0.09, sampleRate: sampleRate)
            let click = click(frequency: 800, peak: 0.05, duration: 0.02, q: 2, sampleRate: sampleRate)
            return tone.indices.map { tone[$0] + ($0 < click.count ? click[$0] : 0) }
        case .attention:
            let tap = click(frequency: 2600, peak: 0.07, duration: 0.018, q: 4, sampleRate: sampleRate)
            return mix(tap, (tap, at: 0.075), sampleRate: sampleRate)
        case .success:
            let low = tone(from: 784, to: 784, peak: 0.07, duration: 0.14, sampleRate: sampleRate)
            let high = tone(from: 1175, to: 1175, peak: 0.07, duration: 0.2, sampleRate: sampleRate)
            return mix(low, (high, at: 0.08), sampleRate: sampleRate)
        case .failure:
            let tone = tone(from: 196, to: 98, peak: 0.18, duration: 0.18, sampleRate: sampleRate)
            let click = click(frequency: 600, peak: 0.05, duration: 0.02, q: 2, sampleRate: sampleRate)
            return mix(tone, (click, at: 0), sampleRate: sampleRate)
        }
    }

    /// `base` with `overlay` added from `at` seconds in, as long as the longer of the two.
    private nonisolated static func mix(_ base: [Float], _ overlay: (samples: [Float], at: Double), sampleRate: Double) -> [Float] {
        let offset = Int(overlay.at * sampleRate)
        var mixed = base + [Float](repeating: 0, count: max(offset + overlay.samples.count - base.count, 0))
        for (i, sample) in overlay.samples.enumerated() { mixed[offset + i] += sample }
        return mixed
    }

    /// Rises to `peak` in 2 ms, then falls away over the rest of `duration`, both exponentially.
    private nonisolated static func envelope(at t: Double, peak: Double, duration: Double) -> Double {
        let floor = 0.0001, attack = 0.002
        if t < attack { return floor * pow(peak / floor, t / attack) }
        return peak * pow(floor / peak, min((t - attack) / (duration - attack), 1))
    }

    private nonisolated static func click(frequency: Double, peak: Double, duration: Double, q: Double, sampleRate: Double) -> [Float] {
        let count = Int(duration * sampleRate)
        // A fixed seed, so every click is the same click.
        var seed: UInt32 = 0x2545_F491
        let w = 2 * Double.pi * frequency / sampleRate, alpha = sin(w) / (2 * q)
        let a0 = 1 + alpha, a1 = -2 * cos(w) / a0, a2 = (1 - alpha) / a0, b0 = alpha / a0, b2 = -alpha / a0
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        return (0..<count).map { i in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let x = Double(seed) / Double(UInt32.max) * 2 - 1
            let y = b0 * x + b2 * x2 - a1 * y1 - a2 * y2
            x2 = x1; x1 = x; y2 = y1; y1 = y
            return Float(y * envelope(at: Double(i) / sampleRate, peak: peak, duration: duration))
        }
    }

    private nonisolated static func tone(from start: Double, to end: Double, peak: Double, duration: Double, sampleRate: Double) -> [Float] {
        let count = Int(duration * sampleRate)
        var phase = 0.0
        return (0..<count).map { i in
            let t = Double(i) / sampleRate
            phase += 2 * Double.pi * start * pow(end / start, t / duration) / sampleRate
            return Float(sin(phase) * envelope(at: t, peak: peak, duration: duration))
        }
    }
}
