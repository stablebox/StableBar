import Foundation
import os

/// One timestamped battery reading stored for the 24-hour charge history chart.
struct BatterySample: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Equatable, Sendable {
        case charging, charged, battery, weak
    }

    var timestamp: TimeInterval
    /// Charge fraction in 0…1.
    var percent: Double
    var state: Kind
    /// Signed battery power flow in watts (+ charging, - discharging), nil when withheld or unavailable.
    var watts: Double?
    /// True on the first sample recorded after a pause or relaunch, so long unrecorded gaps draw dashed.
    var gap: Bool

    init(timestamp: TimeInterval, percent: Double, state: Kind, watts: Double? = nil, gap: Bool = false) {
        self.timestamp = timestamp
        self.percent = min(max(percent, 0), 1)
        self.state = state
        self.watts = watts
        self.gap = gap
    }

    var row: [String: String] {
        var result = [
            // Floor to whole seconds so a sample serialized right before redraw never lands ahead of `now`.
            "time": String(Int(timestamp.rounded(.down))),
            "percent": String(Int((percent * 100).rounded())),
            "state": state.rawValue,
        ]
        if let watts, watts.isFinite {
            result["watts"] = String(format: "%.1f", abs(watts) < 0.05 ? 0 : watts)
        }
        if gap { result["gap"] = "true" }
        return result
    }

    static func parse(rows: [[String: String]]) -> [BatterySample] {
        rows.compactMap { row in
            guard let time = row["time"].flatMap(Double.init), time.isFinite,
                  let percentValue = row["percent"].flatMap(Double.init), percentValue.isFinite else { return nil }
            let state = row["state"].flatMap(Kind.init(rawValue:)) ?? .battery
            let watts = row["watts"].flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil }
            return BatterySample(timestamp: time, percent: percentValue / 100, state: state, watts: watts, gap: row["gap"] == "true")
        }
        .sorted { $0.timestamp < $1.timestamp }
    }
}

/// The per-configuration file that stores the Mac's recent 24-hour battery history, readable only by its user.
struct BatteryHistoryFile: Sendable {
    static let root = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Application Support/StableBar/Battery", directoryHint: .isDirectory)

    static let logger = Logger(subsystem: "org.stablebar.app", category: "battery")

    let url: URL

    init(url: URL) { self.url = url }

    /// The file of the bar started with `configuration`. A screen setup's own bar shares its main bar's, as
    /// `ScriptStateFolder` does: it's the same battery, so changing screens keeps the chart.
    init(configuration: URL, root: URL = Self.root) {
        url = root.appending(path: "\(configurationKey(configuration)).json")
    }

    func load() throws -> [BatterySample] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([BatterySample].self, from: Data(contentsOf: url))
    }

    func save(_ samples: [BatterySample]) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(samples).write(to: url, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// Thread-safe 24-hour rolling battery history owned by the battery data source, outside `PowerMonitor` so
/// restarts, screen locks and auxiliary monitors (`KeepAwake`, `Autopilot`) neither wipe nor pollute it.
final class BatteryHistory: Sendable {
    static let window: TimeInterval = 24 * 60 * 60
    static let maxSamples = 600
    static let periodicSampleInterval: TimeInterval = 5 * 60
    static let minStateChangeSpacing: TimeInterval = 5
    static let diskSaveInterval: TimeInterval = 5 * 60
    /// Tolerance for small clock skew when dropping future timestamps loaded from disk.
    static let futureSkewTolerance: TimeInterval = 60

    private struct State {
        var samples: [BatterySample] = []
        var loaded = false
        /// How many monitors record into this history: a bar can have several battery providers.
        var activeMonitors = 0
        var nextStartsRun = false
        var lastWasStateChange = false
        var dirty = false
        var lastSavedAt: TimeInterval?
        var writeScheduled = false
        var pendingWrite: [BatterySample]?
        var rateTracker = PowerRateTracker()
    }

    private let file: BatteryHistoryFile?
    private let clock: @Sendable () -> Date
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let writer = DispatchQueue(label: "StableBar.BatteryHistory.writer", qos: .utility)

    init(file: BatteryHistoryFile? = nil, clock: @escaping @Sendable () -> Date = Date.init) {
        self.file = file
        self.clock = clock
    }

    /// Filters raw smart-battery telemetry using state shared across `PowerMonitor` restarts (screen lock, sleep, refresh).
    func filter(_ telemetry: SmartBatteryTelemetry, onAC: Bool) -> PowerRateTracker.Filtered {
        state.withLock { $0.rateTracker.process(telemetry, onAC: onAC) }
    }

    /// Adds a monitor. The first one starts a new run (after launch, wake or screen unlock), which its first sample marks.
    func beginRun() {
        state.withLock {
            if $0.activeMonitors == 0 { $0.nextStartsRun = true }
            $0.activeMonitors += 1
        }
    }

    /// Removes a monitor. The last one stamps a closing sample at the pause boundary so only the actual unrecorded
    /// interval draws dashed. Flushes any unsaved samples off the main thread.
    func endRun(at date: Date? = nil) {
        removeMonitors(1, at: date)
    }

    private func removeMonitors(_ count: Int, at date: Date? = nil) {
        let now = (date ?? clock()).timeIntervalSince1970
        state.withLock { s in
            guard s.activeMonitors > 0 else { return }
            s.activeMonitors = max(s.activeMonitors - count, 0)
            guard s.activeMonitors == 0 else { return }
            s.nextStartsRun = false
            if let last = s.samples.last, now - last.timestamp >= 1 {
                s.samples.append(BatterySample(timestamp: now, percent: last.percent, state: last.state, watts: last.watts, gap: false))
                s.samples = Self.pruned(s.samples, at: now)
                s.lastWasStateChange = false
                s.dirty = true
            }
        }
        scheduleSaveIfNeeded(force: true, now: now)
    }

    /// Closes the active run and waits for any queued write to finish before the app quits.
    /// Returns true when `done` will be called asynchronously once the write lands on disk.
    @MainActor
    func finishSaving(done: @escaping @MainActor () -> Void) -> Bool {
        removeMonitors(.max)
        let inFlight = state.withLock { $0.writeScheduled }
        guard inFlight else { return false }
        writer.async { [self] in
            // A save marked as scheduled may not be queued yet, so write what's pending before replying.
            writePending()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { done() }
            }
        }
        return true
    }

    /// Records a reading if it starts a run, changes state or whole percentage, or spans the periodic interval.
    /// A background read can finish after its monitor stopped: without a run it's ignored, so it can't bridge a pause.
    func record(percent: Double, state kind: BatterySample.Kind, watts: Double?, at date: Date? = nil) {
        let now = (date ?? clock()).timeIntervalSince1970
        ensureLoaded(now: now)
        let changedState: Bool = state.withLock { s in
            guard s.activeMonitors > 0 else { return false }
            s.samples = Self.pruned(s.samples, at: now)
            let isRunStart = s.nextStartsRun
            s.nextStartsRun = false

            let clamped = min(max(percent, 0), 1)
            let whole = Int((clamped * 100).rounded())
            guard let last = s.samples.last else {
                s.samples.append(BatterySample(timestamp: now, percent: clamped, state: kind, watts: watts, gap: false))
                s.lastWasStateChange = false
                s.dirty = true
                return true
            }

            let elapsed = now - last.timestamp
            let lastWhole = Int((last.percent * 100).rounded())
            let stateChanged = last.state != kind
            let percentChanged = lastWhole != whole

            if isRunStart {
                // Only add a fresh sample if time advanced or anything changed; avoid duplicate points on quick restarts.
                if elapsed >= 1 || stateChanged || percentChanged {
                    s.samples.append(BatterySample(timestamp: now, percent: clamped, state: kind, watts: watts, gap: true))
                    s.samples = Self.pruned(s.samples, at: now)
                    s.lastWasStateChange = false
                    s.dirty = true
                }
                return stateChanged
            }

            guard elapsed >= 0 else { return false }

            if stateChanged {
                if s.lastWasStateChange, !percentChanged, elapsed < Self.minStateChangeSpacing {
                    // Replace only a rapid back-to-back state flip, never a genuine percentage or run-start sample.
                    s.samples[s.samples.count - 1] = BatterySample(timestamp: now, percent: clamped, state: kind, watts: watts, gap: last.gap)
                } else {
                    s.samples.append(BatterySample(timestamp: now, percent: clamped, state: kind, watts: watts, gap: false))
                    s.lastWasStateChange = !percentChanged
                }
                s.samples = Self.pruned(s.samples, at: now)
                s.dirty = true
                return true
            }

            if percentChanged || elapsed >= Self.periodicSampleInterval {
                s.samples.append(BatterySample(timestamp: now, percent: clamped, state: kind, watts: watts, gap: false))
                s.samples = Self.pruned(s.samples, at: now)
                s.lastWasStateChange = false
                s.dirty = true
                return false
            }

            // Fill in watts once a stale-withheld sample refreshes on the same percentage without appending a duplicate point.
            if last.watts == nil, let watts {
                s.samples[s.samples.count - 1].watts = watts
                s.dirty = true
            }
            return false
        }
        scheduleSaveIfNeeded(force: changedState, now: now)
    }

    func samples(at date: Date? = nil) -> [BatterySample] {
        let now = (date ?? clock()).timeIntervalSince1970
        ensureLoaded(now: now)
        return state.withLock { Self.pruned($0.samples, at: now) }
    }

    func rows(at date: Date? = nil) -> [[String: String]] {
        samples(at: date).map(\.row)
    }

    /// Waits for any queued background write to finish, for tests.
    func flushForTesting() {
        writer.sync {}
    }

    private func ensureLoaded(now: TimeInterval) {
        let needsLoad = state.withLock { !$0.loaded }
        guard needsLoad else { return }
        let loaded: [BatterySample]
        if let file {
            loaded = (try? file.load()) ?? []
        } else {
            loaded = []
        }
        let cleaned = Self.pruned(loaded.filter { $0.timestamp.isFinite && $0.timestamp <= now + Self.futureSkewTolerance }, at: now)
        state.withLock { s in
            guard !s.loaded else { return }
            s.loaded = true
            if s.samples.isEmpty {
                s.samples = cleaned
            } else {
                s.samples = Self.pruned((cleaned + s.samples).sorted { $0.timestamp < $1.timestamp }, at: now)
            }
            if !cleaned.isEmpty { s.lastSavedAt = now }
        }
    }

    private func scheduleSaveIfNeeded(force: Bool, now: TimeInterval? = nil) {
        guard file != nil else { return }
        let timestamp = now ?? clock().timeIntervalSince1970
        let shouldStart: Bool = state.withLock { s in
            guard s.dirty else { return false }
            if !force, let lastSavedAt = s.lastSavedAt, timestamp - lastSavedAt < Self.diskSaveInterval {
                return false
            }
            s.dirty = false
            s.lastSavedAt = timestamp
            s.pendingWrite = s.samples
            guard !s.writeScheduled else { return false }
            s.writeScheduled = true
            return true
        }
        guard shouldStart else { return }
        writer.async { [self] in writePending() }
    }

    /// Writes snapshots until none is pending. Runs on `writer`.
    private func writePending() {
        guard let file else { return }
        while true {
            let snapshot: [BatterySample]? = state.withLock { s in
                guard let next = s.pendingWrite else {
                    s.writeScheduled = false
                    return nil
                }
                s.pendingWrite = nil
                return next
            }
            guard let snapshot else { return }
            do {
                try file.save(snapshot)
            } catch {
                BatteryHistoryFile.logger.error("The battery history couldn't be saved: \(error.localizedDescription, privacy: .public)")
                // Still unsaved, so the next reading or quitting tries again without waiting out the save interval.
                state.withLock {
                    $0.dirty = true
                    $0.lastSavedAt = nil
                }
            }
        }
    }

    /// Keeps samples within the 24-hour window plus one immediate anchor older than 24 hours so flat plateaus
    /// reach the chart's left edge, capped at `maxSamples`.
    static func pruned(_ samples: [BatterySample], at now: TimeInterval) -> [BatterySample] {
        guard !samples.isEmpty else { return [] }
        let cutoff = now - window
        let anchorLimit = cutoff - window
        let sorted = samples.sorted { $0.timestamp < $1.timestamp }
        var anchor: BatterySample?
        var inWindow: [BatterySample] = []
        inWindow.reserveCapacity(sorted.count)
        for sample in sorted where sample.timestamp <= now + futureSkewTolerance {
            if sample.timestamp < cutoff {
                if sample.timestamp >= anchorLimit { anchor = sample }
            } else {
                inWindow.append(sample)
            }
        }
        var kept = (anchor.map { [$0] } ?? []) + inWindow
        if kept.count > maxSamples {
            kept = Array(kept.suffix(maxSamples))
        }
        return kept
    }
}
