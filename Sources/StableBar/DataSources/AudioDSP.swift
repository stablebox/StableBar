import Foundation

/// The sound processing an app's tap applies, one stereo frame at a time: its volume and boost, ramped so a change
/// doesn't click, the ducking fade, loudness leveling and a soft limiter. It runs on CoreAudio's I/O thread, so it
/// neither allocates nor locks; the tap keeps one in memory allocated once.
struct AudioDSP: Equatable, Sendable {
    /// The highest boost, 300%.
    static let maximumBoost = 3.0
    /// Below this level, a sample passes unchanged; above it the limiter bends it smoothly towards full scale.
    static let limiterThreshold: Float = 0.8
    /// The leveler aims at about −20 dBFS, the loudness of speech in most streams.
    static let levelerTarget: Float = 0.1
    /// Quieter than about −60 dBFS is silence or noise, which the leveler doesn't lift.
    static let levelerGate: Float = 0.001
    static let levelerMinimumGain: Float = 0.25
    static let levelerMaximumGain: Float = 4

    var sampleRate: Float
    /// The gain the last frame played at, which ramps to the target over one buffer.
    var gain: Float
    var duck: Float = 1
    /// How much of the way to the duck target each frame moves.
    var duckStep: Float = 1
    var levelerEnvelope: Float = 0
    var levelerGain: Float = 1
    let envelopeAttack: Float
    let envelopeRelease: Float
    let levelerSmoothing: Float

    init(sampleRate: Double, gain: Double) {
        let rate = Float(sampleRate > 0 ? sampleRate : 48_000)
        self.sampleRate = rate
        self.gain = Float(gain)
        envelopeAttack = Self.smoothing(seconds: 0.01, sampleRate: rate)
        envelopeRelease = Self.smoothing(seconds: 0.4, sampleRate: rate)
        levelerSmoothing = Self.smoothing(seconds: 0.25, sampleRate: rate)
    }

    /// The share of the remaining distance a one-pole filter covers each frame to settle within about `seconds`.
    static func smoothing(seconds: Double, sampleRate: Float) -> Float {
        guard seconds > 0, sampleRate > 0 else { return 1 }
        return 1 - Float(exp(-1 / (seconds * Double(sampleRate))))
    }

    /// Leaves a sample at or below the threshold alone and bends louder ones towards full scale, never past it, so a
    /// boosted stream never clips. The curve's slope is 1 at the threshold, so the bend has no corner.
    static func softClip(_ sample: Float, threshold: Float = limiterThreshold) -> Float {
        let magnitude = abs(sample)
        guard magnitude > threshold else { return sample }
        let headroom = 1 - threshold
        let bent = threshold + headroom * tanh((magnitude - threshold) / headroom)
        return sample < 0 ? -bent : bent
    }

    /// The leveler's gain for an envelope, the mean square of recent frames: louder streams come down and quieter
    /// ones up, within the leveler's range; silence keeps the current gain.
    static func levelerGain(envelope: Float, current: Float) -> Float {
        let level = envelope.squareRoot()
        guard level > levelerGate else { return current }
        return min(max(levelerTarget / level, levelerMinimumGain), levelerMaximumGain)
    }

    /// Processes one buffer's frames from `parameters`: `target` gain, `duckTarget`, whether to level the loudness,
    /// and calls `write` with each processed frame.
    mutating func process(frames: Int, target: Float, duckTarget: Float, normalize: Bool,
                          read: (Int) -> (Float, Float), write: (Int, Float, Float) -> Void) {
        let step = frames > 0 ? (target - gain) / Float(frames) : 0
        // The limiter is needed only once anything adds gain; at or below unity a stream plays unchanged.
        let limits = normalize || max(target, gain) > 1
        for frame in 0..<frames {
            gain += step
            duck += (duckTarget - duck) * duckStep
            var (left, right) = read(frame)
            var applied = gain * duck
            if normalize {
                let power = (left * left + right * right) / 2
                levelerEnvelope += (power - levelerEnvelope) * (power > levelerEnvelope ? envelopeAttack : envelopeRelease)
                levelerGain += (Self.levelerGain(envelope: levelerEnvelope, current: levelerGain) - levelerGain) * levelerSmoothing
                applied *= levelerGain
            } else {
                // Leveling turned on again starts from unity, not from the gain it last had.
                levelerEnvelope = 0
                levelerGain = 1
            }
            left *= applied
            right *= applied
            if limits {
                left = Self.softClip(left)
                right = Self.softClip(right)
            }
            write(frame, left, right)
        }
        gain = target
    }
}

/// What the main actor changes for a tap's processing and the I/O thread reads, a Float at a time.
final class AudioDSPParameters: @unchecked Sendable {
    private let values = UnsafeMutablePointer<Float>.allocate(capacity: 4)

    init(gain: Double, duck: Double, normalize: Bool) {
        values.initialize(repeating: 0, count: 4)
        values[0] = Float(gain)
        values[1] = Float(duck)
        values[2] = normalize ? 1 : 0
        values[3] = 1
    }

    deinit {
        values.deallocate()
    }

    var gain: Float {
        get { values[0] }
        set { values[0] = newValue }
    }

    var duck: Float {
        get { values[1] }
        set { values[1] = newValue }
    }

    var normalize: Bool {
        get { values[2] != 0 }
        set { values[2] = newValue ? 1 : 0 }
    }

    /// The duck fade's per-frame step, from its length in seconds.
    var duckStep: Float {
        get { values[3] }
        set { values[3] = newValue }
    }
}
