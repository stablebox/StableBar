import Foundation
import os

/// The last seconds of an app's sound, kept in memory only, as interleaved stereo frames in a ring: the tap writes on
/// CoreAudio's I/O thread and a replay reads a copy. Nothing is ever written to disk, and clearing it or letting it go
/// overwrites the samples before the memory is freed.
final class AudioRewindBuffer: @unchecked Sendable {
    /// The longest a buffer keeps.
    static let maximumSeconds = 30.0

    let sampleRate: Double
    /// How many frames it holds at most.
    let capacity: Int
    private let samples: UnsafeMutablePointer<Float>
    /// Where the next frame goes, and how many frames it holds. Behind `lock`.
    private var next = 0
    private var count = 0
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    /// How many writes were skipped because a reader held the buffer, for diagnostics.
    private(set) var skippedWrites = 0

    init(seconds: Double = maximumSeconds, sampleRate: Double) {
        self.sampleRate = sampleRate > 0 ? sampleRate : 48_000
        capacity = max(Int((min(max(seconds, 0), Self.maximumSeconds) * self.sampleRate).rounded()), 1)
        samples = .allocate(capacity: capacity * 2)
        samples.initialize(repeating: 0, count: capacity * 2)
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
    }

    deinit {
        samples.update(repeating: 0, count: capacity * 2)
        samples.deallocate()
        lock.deallocate()
    }

    /// Appends `frames` frames of `channels` interleaved samples: the first two channels, or the one channel on both
    /// sides. On the I/O thread it never waits: while a replay copies the buffer, these frames are skipped.
    @discardableResult
    func append(_ source: UnsafePointer<Float>, frames: Int, channels: Int) -> Bool {
        guard frames > 0, channels > 0 else { return true }
        guard os_unfair_lock_trylock(lock) else {
            skippedWrites += 1
            return false
        }
        defer { os_unfair_lock_unlock(lock) }
        // Only the newest `capacity` frames can stay.
        let skipped = max(frames - capacity, 0)
        for frame in skipped..<frames {
            let left = source[frame * channels]
            let right = channels > 1 ? source[frame * channels + 1] : left
            samples[next * 2] = left
            samples[next * 2 + 1] = right
            next = next + 1 == capacity ? 0 : next + 1
        }
        count = min(count + frames - skipped, capacity)
        return true
    }

    /// Appends interleaved stereo frames from an array, for tests and samples.
    @discardableResult
    func append(stereo frames: [Float]) -> Bool {
        frames.withUnsafeBufferPointer { samples in
            guard let base = samples.baseAddress else { return true }
            return append(base, frames: frames.count / 2, channels: 2)
        }
    }

    /// How many seconds it holds now.
    var bufferedSeconds: Double {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return Double(count) / sampleRate
    }

    /// A copy of the last `seconds`, or of all it holds when that's less, oldest frame first, as interleaved stereo.
    func recent(seconds: Double) -> [Float] {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        let wanted = min(max(Int((seconds * sampleRate).rounded()), 0), count)
        guard wanted > 0 else { return [] }
        let start = (next - wanted + capacity) % capacity
        let first = min(wanted, capacity - start)
        return [Float](unsafeUninitializedCapacity: wanted * 2) { destination, initializedCount in
            guard let base = destination.baseAddress else { return }
            base.initialize(from: samples + start * 2, count: first * 2)
            if first < wanted {
                (base + first * 2).initialize(from: samples, count: (wanted - first) * 2)
            }
            initializedCount = wanted * 2
        }
    }

    /// Forgets and overwrites everything it holds.
    func clear() {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        samples.update(repeating: 0, count: capacity * 2)
        next = 0
        count = 0
    }
}

/// The rewind buffers by app, which outlive a tap that's replaced, such as for another output. The mixer's work and
/// the main actor both reach them, never the I/O thread, which only writes the buffer its tap was given.
final class AudioRewindBuffers: @unchecked Sendable {
    private let buffers = OSAllocatedUnfairLock(initialState: [String: AudioRewindBuffer]())

    /// The app's buffer keeping `seconds` at `sampleRate`, made for it if it has none or one of another size.
    func buffer(for app: String, sampleRate: Double, seconds: Double = AudioRewindBuffer.maximumSeconds) -> AudioRewindBuffer {
        let rate = sampleRate > 0 ? sampleRate : 48_000
        let capacity = max(Int((min(max(seconds, 0), AudioRewindBuffer.maximumSeconds) * rate).rounded()), 1)
        return buffers.withLock { buffers in
            if let kept = buffers[app], kept.sampleRate == rate, kept.capacity == capacity { return kept }
            let buffer = AudioRewindBuffer(seconds: seconds, sampleRate: rate)
            buffers[app] = buffer
            return buffer
        }
    }

    func existing(_ app: String) -> AudioRewindBuffer? {
        buffers.withLock { $0[app] }
    }

    /// The apps with a buffer.
    var apps: [String] {
        buffers.withLock { Array($0.keys) }
    }

    /// Clears the app's buffer, or every buffer. Entries listed in `keeping` stay registered so a running tap that
    /// still writes into the same buffer remains reachable for future replays and clears.
    func clear(_ app: String? = nil, keeping: Set<String> = []) {
        let cleared = buffers.withLock { buffers -> [AudioRewindBuffer] in
            guard let app else {
                let all = Array(buffers.values)
                buffers = buffers.filter { keeping.contains($0.key) }
                return all
            }
            if keeping.contains(app) {
                return buffers[app].map { [$0] } ?? []
            }
            return buffers.removeValue(forKey: app).map { [$0] } ?? []
        }
        for buffer in cleared { buffer.clear() }
    }
}
