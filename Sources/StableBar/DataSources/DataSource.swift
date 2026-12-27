import Foundation
import Observation
import os

/// Where a widget's output comes from: a command, a stream, a native reading or a native listener.
/// The runner (`ScriptWidget`) drives each run: it calls `start(emit:)`, then `refresh(event:)` with
/// the event that began the run, and `stop()` when the run ends, the widget suspends or it stops.
/// One source serves several runs: the runner may stop a source that never started, stop it twice
/// in one run, and start it again after it stopped.
@MainActor
protocol DataSource: AnyObject {
    /// Connects the source for one run. `emit` hands updates to the runner's single-slot queue and
    /// may be called from any thread: while the runner applies one update, only the newest waits.
    /// A failure ends the run: the runner applies the output sent before it, reports the failure
    /// and ignores later updates.
    func start(emit: @escaping @Sendable (SourceUpdate) -> Void)
    /// Produces output for `event`: runs a command, reads native data, or launches a stream.
    func refresh(event: ScriptEvent)
    /// Ends the run: cancels work, ends processes and removes listeners. Later updates are ignored,
    /// and stopping a source that has already stopped, or never started, does nothing.
    func stop()
    /// Tells sources with optional detail reads (such as `system` process lists) whether any visible bar widget,
    /// open popup, pinned popup or inspector currently reads them. Returns true when the source needs an immediate
    /// refresh to populate newly requested details.
    @discardableResult
    func setDetailedReads(_ needed: Bool) -> Bool
}

extension DataSource {
    @discardableResult
    func setDetailedReads(_ needed: Bool) -> Bool { false }
}

/// What a data source reports to its runner.
enum SourceUpdate: Sendable {
    /// New output, or the reason there is none, with the process output behind it for diagnostics.
    case output(Result<ScriptOutput, any Error>, process: CommandResult? = nil)
    /// The run's work is done, such as a finished command. Sources that stay open never send it.
    case finished
}

/// How the runner paces a source.
struct SourceSchedule: Equatable, Sendable {
    /// Seconds between runs, or for a continuous source the first retry delay after a failure.
    /// `nil` runs only on events.
    var interval: Double?
    /// Runs stay open and the source sends updates as they happen, like a stream or a native
    /// listener. A refresh restarts the run.
    var continuous = false
    /// Native push sources only add a graph sample when `value` changes so updates to auxiliary fields
    /// (such as live battery watts) don't flood the 60-sample bar sparkline.
    var distinctSamplesOnly = false
    /// Notifications that refresh the source while it runs, such as calendar's
    /// `EKEventStoreChanged`.
    var change: SourceChange? = nil
}

/// Notifications that refresh a source, the centre they're posted on, and the event that refresh sends.
struct SourceChange: Equatable, Sendable {
    enum Center: Sendable {
        /// `NotificationCenter.default`.
        case standard
        /// `NSWorkspace.shared.notificationCenter`, where volume mounts are posted.
        case workspace
    }

    var notifications: [Notification.Name]
    var center: Center = .standard
    var event: String
}

/// Adapts a one-shot reading, such as a command or CPU usage, to a source: each refresh reads once
/// and finishes. The runner refreshes it every `interval`.
@MainActor
final class PollingSource: DataSource {
    private let read: @MainActor (ScriptEvent) async -> SourceUpdate
    private let onDetailedReads: (@MainActor (Bool) -> Bool)?
    private var emit: (@Sendable (SourceUpdate) -> Void)?
    private var task: Task<Void, Never>?

    init(onDetailedReads: (@MainActor (Bool) -> Bool)? = nil, read: @escaping @MainActor (ScriptEvent) async -> SourceUpdate) {
        self.onDetailedReads = onDetailedReads
        self.read = read
    }

    @discardableResult
    func setDetailedReads(_ needed: Bool) -> Bool {
        onDetailedReads?(needed) ?? false
    }

    func start(emit: @escaping @Sendable (SourceUpdate) -> Void) {
        self.emit = emit
    }

    func refresh(event: ScriptEvent) {
        task?.cancel()
        task = Task { [read, emit] in
            let update = await read(event)
            if Task.isCancelled { return }
            emit?(update)
            emit?(.finished)
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        emit = nil
    }
}

extension PollingSource {
    /// A shell command run once per refresh, for script widgets and `command` providers.
    /// Decodes off the main actor and reuses the previous output when stdout bytes are unchanged.
    static func command(_ command: String, timeout: Double, environment: [String: String]) -> PollingSource {
        let cache = OSAllocatedUnfairLock<(stdout: Data, output: ScriptOutput)?>(initialState: nil)
        return PollingSource { event in
            do {
                let variables = await event.commandEnvironment(environment)
                let result = try await runCommandResult("/bin/zsh", arguments: ["-c", command], timeout: timeout,
                                                        environment: variables)
                let output = await Task.detached(priority: .utility) {
                    if let cached = cache.withLock({ $0 }), cached.stdout == result.stdout {
                        return Result<ScriptOutput, any Error>.success(cached.output)
                    }
                    let decoded = Result { try ScriptOutput.read(result.stdout) }
                    if case let .success(value) = decoded {
                        cache.withLock { $0 = (result.stdout, value) }
                    }
                    return decoded
                }.value
                return .output(output, process: result)
            } catch {
                return .output(.failure(error))
            }
        }
    }
}

/// A command that prints one JSON object per line for as long as it runs. Malformed output and
/// exits end the run, and the runner restarts it with backoff.
@MainActor
final class StreamSource: DataSource {
    private let command: String
    private let environment: [String: String]
    private var emit: (@Sendable (SourceUpdate) -> Void)?
    private var task: Task<Void, Never>?

    init(command: String, environment: [String: String]) {
        self.command = command
        self.environment = environment
    }

    func start(emit: @escaping @Sendable (SourceUpdate) -> Void) {
        self.emit = emit
    }

    func refresh(event: ScriptEvent) {
        task?.cancel()
        task = Task.detached(priority: .utility) { [command, environment, emit] in
            var lastBytes: Data?
            var lastOutput: ScriptOutput?
            let decoder = JSONDecoder()
            do {
                let variables = await event.commandEnvironment(environment)
                for try await line in commandLines("/bin/zsh", arguments: ["-c", command], environment: variables) {
                    if Task.isCancelled { return }
                    let output: Result<ScriptOutput, any Error>
                    if let lastBytes, let lastOutput, line.stdout == lastBytes {
                        output = .success(lastOutput)
                    } else {
                        output = Result { try decoder.decode(ScriptOutput.self, from: line.stdout) }
                        if case let .success(decoded) = output {
                            lastBytes = line.stdout
                            lastOutput = decoded
                        }
                    }
                    emit?(.output(output, process: line))
                    if case .failure = output { return }
                }
                if Task.isCancelled { return }
                emit?(.output(.failure(CommandFailure(message: "Streaming provider exited."))))
            } catch {
                if Task.isCancelled { return }
                emit?(.output(.failure(error)))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        emit = nil
    }
}

/// Native data that macOS reports changes to, such as the battery or the default audio device.
/// A push source reads it once per change. Tests replace it with a fake.
protocol ChangeMonitor: AnyObject, Sendable {
    /// Whether `read()` is safe to run on PushSource's serial background queue so blocking IPC
    /// (CoreWLAN, CoreAudio, CoreMediaIO, IOKit) stays off the main thread.
    var readsOffMainActor: Bool { get }
    /// Reads the current state. Called on the main actor unless `readsOffMainActor` is true.
    func read() throws -> ScriptOutput
    /// Calls `changed` on the main actor whenever the state may have changed, until `stop()`. A
    /// monitor that hears of changes on another thread hops to the main actor first, so that a
    /// change never runs between a refresh's read and its send. `start` and `stop` are called on
    /// the main actor. Like a data source, a monitor may be stopped before it starts or twice, and
    /// started again after it stops.
    func start(changed: @escaping @Sendable () -> Void) throws
    func stop()
    /// Drops any cached state before an explicit refresh so wake or user-triggered refreshes read fresh values.
    func invalidateCache()
    /// Tells monitors with optional detail data (such as battery history) whether a popup or inspector needs it.
    /// Returns true when the source should perform an immediate read without restarting the monitor.
    @discardableResult
    func setDetailedReads(_ needed: Bool) -> Bool
}

extension ChangeMonitor {
    var readsOffMainActor: Bool { false }
    func invalidateCache() {}
    @discardableResult
    func setDetailedReads(_ needed: Bool) -> Bool { false }
}

/// Hands a monitor's changes from the thread that hears of them to the main queue. At most one hop
/// waits per run, so a burst of changes reads once, and a hop that arrives after its run stopped
/// is dropped, so `changed` never runs after `stop`.
final class MainQueueRelay: Sendable {
    private struct State {
        var run = 0
        var changed: (@Sendable () -> Void)?
        var waiting = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Starts a run that calls `changed` on the main queue, ending the one before it.
    func start(_ changed: @escaping @Sendable () -> Void) {
        state.withLock { $0 = State(run: $0.run + 1, changed: changed) }
    }

    func stop() {
        state.withLock { $0 = State(run: $0.run + 1) }
    }

    /// Reports a change from any thread. While a hop of this run waits for the main queue, it
    /// carries this change too.
    func notify() {
        let run: Int? = state.withLock { state in
            guard state.changed != nil, !state.waiting else { return nil }
            state.waiting = true
            return state.run
        }
        guard let run else { return }
        DispatchQueue.main.async { [state] in
            let changed = state.withLock { state -> (@Sendable () -> Void)? in
                guard state.run == run else { return nil }
                state.waiting = false
                return state.changed
            }
            changed?()
        }
    }
}

/// Reads on a queue of its own after each change and hands the main queue each read that differs from the last, for
/// reads that wait on another process, such as CoreAudio's `coreaudiod`, and would hold up the main thread's animations.
/// At most one read waits on the queue, so a burst of changes reads once.
final class QueueReader<Value: Equatable & Sendable>: @unchecked Sendable {
    let queue: DispatchQueue
    private let read: () -> Value?
    private let changed: @Sendable (Value) -> Void
    // Only touched on `queue`.
    private var waiting = false
    private var last: Value?

    /// `read` runs on `queue`, where nil sends nothing; `changed` runs on the main queue.
    init(label: String, read: @escaping () -> Value?, changed: @escaping @Sendable (Value) -> Void) {
        queue = DispatchQueue(label: label)
        self.read = read
        self.changed = changed
    }

    /// Reports a change from any thread. A read already waiting on the queue covers it.
    func notify() {
        queue.async { [self] in
            guard !waiting else { return }
            waiting = true
            queue.async { [self] in
                waiting = false
                guard let value = read(), value != last else { return }
                last = value
                DispatchQueue.main.async { [changed] in changed(value) }
            }
        }
    }
}

/// A source that updates when macOS reports a change, without a timer: its run stays open, reading
/// once when it starts and again after each change, and sends only reads that differ.
@MainActor
final class PushSource: DataSource {
    private struct BackgroundState {
        var run = 0
        var emit: (@Sendable (SourceUpdate) -> Void)?
        var last: ScriptOutput?
        var waiting = false
        var force = false
    }

    private let monitor: any ChangeMonitor
    /// The last output read on the synchronous main-actor path, so a notification that changes nothing sends nothing.
    private let last = OSAllocatedUnfairLock<ScriptOutput?>(initialState: nil)
    private let background = OSAllocatedUnfairLock(initialState: BackgroundState())
    private let queue: DispatchQueue?
    private var emit: (@Sendable (SourceUpdate) -> Void)?

    init(monitor: any ChangeMonitor) {
        self.monitor = monitor
        queue = monitor.readsOffMainActor ? DispatchQueue(label: "StableBar.PushSource.\(type(of: monitor))") : nil
    }

    @discardableResult
    func setDetailedReads(_ needed: Bool) -> Bool {
        guard monitor.setDetailedReads(needed) else { return false }
        if let queue {
            scheduleBackgroundRead(force: true, queue: queue, background: background, monitor: monitor)
        } else if let emit {
            let output = Result { try monitor.read() }
            if case let .success(next) = output { last.withLock { $0 = next } }
            emit(.output(output))
        }
        // Handled in place so `ScriptWidget` keeps the existing continuous listener alive.
        return false
    }

    func start(emit: @escaping @Sendable (SourceUpdate) -> Void) {
        self.emit = emit
        let monitor = monitor
        if let queue {
            let background = background
            background.withLock { state in
                state.run += 1
                state.emit = emit
                state.last = nil
                state.waiting = false
                state.force = false
            }
            do {
                try monitor.start { [weak self] in
                    self?.scheduleBackgroundRead(force: false, queue: queue, background: background, monitor: monitor)
                }
            } catch {
                emit(.output(.failure(error)))
            }
            return
        }
        let last = last
        do {
            try monitor.start {
                let output = Result { try monitor.read() }
                if case let .success(next) = output {
                    let changed = last.withLock { previous in
                        defer { previous = next }
                        return previous != next
                    }
                    guard changed else { return }
                }
                emit(.output(output))
            }
        } catch {
            emit(.output(.failure(error)))
        }
    }

    func refresh(event: ScriptEvent) {
        monitor.invalidateCache()
        if let queue {
            scheduleBackgroundRead(force: true, queue: queue, background: background, monitor: monitor)
            return
        }
        let output = Result { try monitor.read() }
        if case let .success(next) = output { last.withLock { $0 = next } }
        emit?(.output(output))
    }

    func stop() {
        background.withLock { state in
            state.run += 1
            state.emit = nil
            state.waiting = false
            state.force = false
        }
        monitor.stop()
        emit = nil
    }

    private nonisolated func scheduleBackgroundRead(force: Bool, queue: DispatchQueue,
                                                    background: OSAllocatedUnfairLock<BackgroundState>,
                                                    monitor: any ChangeMonitor) {
        let run: Int? = background.withLock { state in
            guard state.emit != nil else { return nil }
            if force { state.force = true }
            guard !state.waiting else { return nil }
            state.waiting = true
            return state.run
        }
        guard let run else { return }
        queue.async {
            let active: (emit: @Sendable (SourceUpdate) -> Void, force: Bool)? = background.withLock { state in
                guard state.run == run, let emit = state.emit else { return nil }
                state.waiting = false
                let force = state.force
                state.force = false
                return (emit, force)
            }
            guard let active else { return }
            let output = Result { try monitor.read() }
            let shouldSend: (@Sendable (SourceUpdate) -> Void)? = background.withLock { state in
                guard state.run == run, let emit = state.emit else { return nil }
                if case let .success(next) = output {
                    let changed = active.force || state.last != next
                    state.last = next
                    return changed ? emit : nil
                }
                return emit
            }
            shouldSend?(.output(output))
        }
    }
}

/// Combines other providers: their `values`, `fields`, `lists` and `series` under each one's name, such as
/// `power.percent`, their `text`, `icon` and `tooltip` as fields, such as `power.icon`, and their
/// `temporary` fields, such as `sound.changedVolume`, without text of its own. Its run stays open and sends
/// again whenever one of them changes.
@MainActor
final class MergeSource: DataSource {
    private let inputs: [String]
    /// The runner of a provider while it runs.
    private let runner: @MainActor (String) -> ScriptWidget?
    private var emit: (@Sendable (SourceUpdate) -> Void)?
    /// The number of each input's `lastTemporary` that the merge last saw, so it passes each one on once.
    private var temporaryNumbers: [String: Int] = [:]

    init(inputs: [String], runner: @escaping @MainActor (String) -> ScriptWidget?) {
        self.inputs = inputs
        self.runner = runner
    }

    func start(emit: @escaping @Sendable (SourceUpdate) -> Void) {
        self.emit = emit
        temporaryNumbers = Dictionary(inputs.compactMap { name in runner(name).map { (name, $0.lastTemporary?.number ?? 0) } },
                                      uniquingKeysWith: { $1 })
    }

    func refresh(event: ScriptEvent) {
        send()
    }

    func stop() {
        emit = nil
    }

    private func send() {
        guard let emit else { return }
        let outputs = withObservationTracking {
            inputs.compactMap { name in runner(name).map { (name, $0.output, $0.lastTemporary) } }
        } onChange: { [weak self] in
            // Observation reports a change before it's made.
            Task { @MainActor in self?.send() }
        }
        var combined = Self.combined(outputs.map { (name: $0.0, output: $0.1) })
        var temporary: TemporaryOutput?
        for (name, _, last) in outputs {
            if let last, last.number != temporaryNumbers[name] {
                let fields = Dictionary(uniqueKeysWithValues: last.output.fields.map { ("\(name).\($0.key)", $0.value) })
                temporary = TemporaryOutput(fields: fields.merging(temporary?.fields ?? [:]) { new, _ in new },
                                            duration: max(last.output.duration, temporary?.duration ?? 0))
                temporaryNumbers[name] = last.number
            }
        }
        combined.temporary = temporary
        emit(.output(.success(combined)))
    }

    /// `outputs` as a merge of them sends them, without their temporary fields.
    static func combined(_ outputs: [(name: String, output: ScriptOutput)]) -> ScriptOutput {
        func prefixed<Value>(_ entries: KeyPath<ScriptOutput, [String: Value]?>) -> [String: Value] {
            Dictionary(outputs.flatMap { name, output in
                (output[keyPath: entries] ?? [:]).map { ("\(name).\($0.key)", $0.value) }
            }, uniquingKeysWith: { $1 })
        }
        var fields = prefixed(\.fields)
        for (name, output) in outputs {
            // An input's own field of the same name keeps its value, as layouts read it before these were passed on.
            let passed = ["text": output.text, "icon": output.icon, "tooltip": output.tooltip].compactMapValues { $0 }
            fields.merge(passed.map { ("\(name).\($0.key)", $0.value) }) { own, _ in own }
        }
        return ScriptOutput(text: "", fields: fields, lists: prefixed(\.lists), values: prefixed(\.values), series: prefixed(\.series))
    }
}
