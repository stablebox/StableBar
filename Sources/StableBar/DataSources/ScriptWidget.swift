import AppKit
import Foundation
import Observation
import os

/// The variables StableBar sets for each command, which neither `environment` nor event data can replace.
let barVariables = ["NAME", "CONFIG_DIR", "STABLEBAR", "STABLEBAR_CONFIG", "STABLEBAR_STATE_DIR"]

struct ScriptEvent: Sendable {
    var sender: String
    var environment: [String: String] = [:]
    /// Whether nobody waits for what it changes, as someone does after a click, so a limited script rests first.
    var canWait = false

    /// The variables for one run of a command, whose state folder it creates: a script that keeps running gets it back
    /// after it was deleted or couldn't be created, and a bar that runs no command makes none.
    func commandEnvironment(_ configured: [String: String], secret: @Sendable (String) -> String = packageSecret) async -> [String: String] {
        var variables = configured.mapValues { secretValue($0, secret: secret) }.merging(environment) { _, event in event }
        for name in barVariables { variables[name] = configured[name] }
        variables["SENDER"] = sender
        if let state = variables["STABLEBAR_STATE_DIR"] {
            do {
                try ScriptStateFolder(url: URL(filePath: state, directoryHint: .isDirectory)).create()
            } catch {
                // The command still gets the path: without it, a script would fall back to the synced folder.
                ScriptStateFolder.logger.error("The state folder couldn't be created: \(error.localizedDescription, privacy: .public)")
            }
        }
        return variables
    }
}

/// `value`, or the saved token that a `@secret.` reference such as `@secret.github/token` names.
func secretValue(_ value: String, secret: (String) -> String = packageSecret) -> String {
    guard let account = secretAccount(value) else { return value }
    // A source's token belongs to its requests only; configuration can't read it.
    return account.hasPrefix("source:") ? "" : secret(account)
}

/// The account in the Keychain that `value` names, when it's a `@secret.` reference.
func secretAccount(_ value: String) -> String? {
    value.hasPrefix("@secret.") ? String(value.dropFirst("@secret.".count)) : nil
}

/// When a graph sample was measured, in ISO 8601, to match it with other data.
func pointTimestamp(_ date: Date) -> String {
    date.formatted(Date.ISO8601FormatStyle(timeZoneSeparator: .colon, timeZone: .current))
}

/// A graph sample's fields with the `time` to show, made from its `timestamp` unless the sample has one of its own.
func withPointTime(_ point: [String: String]) -> [String: String] {
    guard point["time"] == nil, let timestamp = point["timestamp"], let date = try? Date(timestamp, strategy: .iso8601) else { return point }
    return point.merging(["time": date.formatted(date: .omitted, time: .standard)]) { $1 }
}

struct WidgetMenuItem: Decodable, Equatable, Sendable {
    let title: String
    var detail: String?
    var onClick: String?

    enum CodingKeys: String, CodingKey, CaseIterable { case title, detail, onClick }

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        title = try values.decode(String.self, forKey: .title)
        detail = try values.decodeIfPresent(String.self, forKey: .detail)
        onClick = try values.decodeIfPresent(String.self, forKey: .onClick)
    }
}

struct ScriptOutput: Decodable, Equatable, Sendable {
    var text: String
    var icon: String?
    var color: HexColor?
    var tooltip: String?
    var hidden: Bool?
    var menu: [WidgetMenuItem]?
    var value: Double?
    var fields: [String: String]?
    var lists: [String: [[String: String]]]?
    var values: [String: Double]?
    var targets: [String: Double]?
    var style: WidgetStyle?
    var styles: [String: WidgetStyle]?
    var barStyle: WidgetStyle?
    var animation: WidgetAnimation?
    var display: DisplaySelection?
    var series: [String: [Double]]?
    /// What belongs to each sample of the series of the same name, such as its `time`, the newest last.
    var points: [String: [[String: String]]]?
    var onClick: String?
    var widgetStyles: [String: WidgetStyle]?
    var interval: Double?
    /// The widget's data state. Earlier versions ignored this field, so any JSON value decodes;
    /// `dataState(_:rules:)` uses only a string.
    var state: ConfigurationValue?
    /// Fields shown over this output's own for a while, such as the volume after a change.
    var temporary: TemporaryOutput?

    static func read(_ data: Data) throws -> ScriptOutput {
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("{") {
            var output = try JSONDecoder().decode(ScriptOutput.self, from: data)
            output.series = output.series?.mapValues { Array($0.suffix(60)) }
            return output
        }
        return ScriptOutput(text: text)
    }
}

/// Fields an output shows over its own for `duration` seconds before the widget returns to it.
struct TemporaryOutput: Decodable, Equatable, Sendable {
    let fields: [String: String]
    let duration: Double

    static let longestDuration = 86_400.0

    enum CodingKeys: String, CodingKey, CaseIterable { case fields, duration }

    init(fields: [String: String], duration: Double) {
        self.fields = fields
        self.duration = duration
    }

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        fields = try values.decode([String: String].self, forKey: .fields)
        duration = try values.decode(Double.self, forKey: .duration)
        guard duration > 0, duration <= Self.longestDuration else {
            throw DecodingError.dataCorruptedError(forKey: .duration, in: values,
                                                   debugDescription: "A temporary duration must be greater than zero and at most one day (86400 seconds).")
        }
    }
}

/// One observable value that notifies observers only when its value changes.
@MainActor @Observable
final class ObservableCell<Value: Equatable> {
    private(set) var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func set(_ next: Value) {
        if value != next { value = next }
    }
}

/// Output properties that affect a widget's tile chrome and clicks, observed separately from its data.
struct WidgetChrome: Equatable, Sendable {
    var tooltip: String?
    var animation: WidgetAnimation?
    var onClick: String?
    var menu: [WidgetMenuItem]?

    init(_ output: ScriptOutput? = nil) {
        tooltip = output?.tooltip
        animation = output?.animation
        onClick = output?.onClick
        menu = output?.menu
    }
}

/// Per-key observable projections of a `ScriptWidget`'s output so a bar widget only re-renders when
/// a field, value, series or list it actually draws changes.
@MainActor
final class ScriptOutputSlices {
    private var current: ScriptOutput
    let text: ObservableCell<String>
    let icon: ObservableCell<String?>
    let hasValue: ObservableCell<Bool>
    let valuePercent: ObservableCell<String>
    let chrome: ObservableCell<WidgetChrome>
    let styles: ObservableCell<[String: WidgetStyle]>
    private var fields: [String: ObservableCell<String?>] = [:]
    private var values: [String: ObservableCell<Double?>] = [:]
    private var targets: [String: ObservableCell<Double?>] = [:]
    private var series: [String: ObservableCell<[Double]?>] = [:]
    private var lists: [String: ObservableCell<[[String: String]]?>] = [:]

    init(_ initial: ScriptOutput) {
        current = initial
        text = ObservableCell(initial.text)
        icon = ObservableCell(initial.icon)
        hasValue = ObservableCell(initial.value != nil)
        valuePercent = ObservableCell(Self.percentString(initial.value))
        chrome = ObservableCell(WidgetChrome(initial))
        styles = ObservableCell(initial.styles ?? [:])
    }

    func update(_ next: ScriptOutput) {
        current = next
        text.set(next.text)
        icon.set(next.icon)
        hasValue.set(next.value != nil)
        valuePercent.set(Self.percentString(next.value))
        chrome.set(WidgetChrome(next))
        styles.set(next.styles ?? [:])
        for (key, cell) in fields { cell.set(next.fields?[key]) }
        for (key, cell) in values { cell.set(next.values?[key]) }
        for (key, cell) in targets { cell.set(next.targets?[key]) }
        for (key, cell) in series { cell.set(next.series?[key]) }
        for (key, cell) in lists { cell.set(next.lists?[key]) }
    }

    func field(_ name: String) -> String? {
        if let cell = fields[name] { return cell.value }
        let cell = ObservableCell(current.fields?[name])
        fields[name] = cell
        return cell.value
    }

    func value(_ name: String) -> Double? {
        if let cell = values[name] { return cell.value }
        let cell = ObservableCell(current.values?[name])
        values[name] = cell
        return cell.value
    }

    func target(_ name: String) -> Double? {
        if let cell = targets[name] { return cell.value }
        let cell = ObservableCell(current.targets?[name])
        targets[name] = cell
        return cell.value
    }

    func series(_ name: String) -> [Double]? {
        if let cell = series[name] { return cell.value }
        let cell = ObservableCell(current.series?[name])
        series[name] = cell
        return cell.value
    }

    func list(_ name: String) -> [[String: String]]? {
        if let cell = lists[name] { return cell.value }
        let cell = ObservableCell(current.lists?[name])
        lists[name] = cell
        return cell.value
    }

    private static func percentString(_ value: Double?) -> String {
        value?.formatted(.percent.precision(.fractionLength(0))) ?? ""
    }
}

@MainActor @Observable
final class ScriptWidget {
    var output = ScriptOutput(text: "…") {
        didSet { slices.update(output) }
    }
    var error: String?
    /// What the last run printed, when that's what couldn't be read.
    private(set) var unreadOutput: String?
    var samples: [Double] = []
    /// What the newest output said of each sample of its `series`. Read only as the pointer moves over a graph, so it updates no views.
    @ObservationIgnored private var points: [String: [[String: String]]] = [:]
    /// Finds the points of a series that a `merge` provider passes on, in the provider they come from.
    @ObservationIgnored var mergedPoints: ((String) -> [[String: String]]?)?
    /// When each of `samples` arrived, read like `points`.
    @ObservationIgnored private(set) var sampleTimes: [Date] = []
    var diagnostics = ScriptDiagnostics()
    @ObservationIgnored private let slices = ScriptOutputSlices(ScriptOutput(text: "…"))

    var chrome: WidgetChrome { slices.chrome.value }
    var text: String { slices.text.value }
    var icon: String? { slices.icon.value }
    var hasValue: Bool { slices.hasValue.value }
    var valuePercent: String { slices.valuePercent.value }
    var outputStyles: [String: WidgetStyle] { slices.styles.value }
    func field(_ name: String) -> String? { slices.field(name) }
    /// A field as the widget's label has it, where `text` and `icon` are the output's own.
    func labelField(_ name: String) -> String? {
        switch name {
        case "text": text
        case "icon": icon
        default: field(name)
        }
    }
    func value(_ name: String) -> Double? { slices.value(name) }
    func target(_ name: String) -> Double? { slices.target(name) }
    func series(_ name: String) -> [Double]? { slices.series(name) }

    /// What belongs to each sample of a series, such as its `time`, the newest last.
    func points(_ name: String) -> [[String: String]] { mergedPoints?(name) ?? points[name] ?? [] }
    func list(_ name: String) -> [[String: String]]? { slices.list(name) }
    /// Called when the output or the error changes, so the store can re-resolve the styles it affects,
    /// and for each output with a `temporary`, which the store shows again after it ran out.
    @ObservationIgnored var onUpdate: (() -> Void)?
    /// Called when an output replaces an earlier one, so the store can send the events that a data
    /// source's changes stand for, such as `powerSourceChange`.
    @ObservationIgnored var onOutputChange: ((_ previous: ScriptOutput, _ output: ScriptOutput) -> Void)?
    /// Numbers each accepted output, unique across scripts, so the store can tell a new output from
    /// one it applies again. 0 before the first.
    @ObservationIgnored private(set) var outputNumber = 0
    /// The last `temporary` accepted, with its output's `outputNumber`. A merge observes it, since an output
    /// that repeats the current one isn't assigned, and a later output without one clears `output.temporary`.
    private(set) var lastTemporary: (number: Int, output: TemporaryOutput)?
    private static var acceptedOutputs = 0
    private var task: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    /// Ends when a limited script may run again for an event that can wait.
    private var rest: Task<Void, Never>?
    private var events: AsyncStream<ScriptEvent>.Continuation?
    private var makeSource: (@MainActor () -> any DataSource)?
    private var source: (any DataSource)?
    private var schedule = SourceSchedule()
    private var changeObservers: [any NSObjectProtocol] = []
    /// Whether the current run has yet to send its first output.
    @ObservationIgnored private var awaitsOutput = false
    /// The refresh that restarts a continuous source once the current run has sent an output.
    @ObservationIgnored private var waitingRefresh: ScriptEvent?
    /// Whether sources with optional detail reads (such as `system` process lists) should include them.
    @ObservationIgnored private var detailedReads = true
    /// A continuous run open this long is steady: an update it sends, or the failure that ends it,
    /// starts a new failure streak. Tests shorten it.
    @ObservationIgnored var steadyRun: Duration = .seconds(10)
    /// For described widgets, whose code nobody may have read: the least number of seconds from one run to the next, unless
    /// someone waits for it. Runs are also far enough apart to use at most 5% of one processor core on average.
    @ObservationIgnored var leastInterval: Double?
    /// What runs are timed with and the next run waits on; tests set a clock they advance themselves.
    @ObservationIgnored var clock: any Clock<Duration> = ContinuousClock()

    func start(command: String, interval: Double?, timeout: Double = 10, environment: [String: String] = [:]) {
        start(schedule: SourceSchedule(interval: interval)) {
            PollingSource.command(command, timeout: timeout, environment: environment)
        }
    }

    func start(provider: ProviderConfiguration, registry: DataSourceRegistry = .builtIn, environment: [String: String] = [:]) {
        var variables = environment.merging(provider.environment) { _, value in value }
        for name in barVariables { variables[name] = environment[name] }
        guard let type = registry[provider.type] else {
            stop()
            error = "Unknown data source type: \(provider.type)."
            return
        }
        // The checks of a described package can't see a type that a setting or a profile chooses later.
        if leastInterval != nil, type.name == DataSourceType.stream.name {
            stop()
            error = "A described widget can’t use a stream provider."
            return
        }
        let change = type.changeNotifications.isEmpty ? nil
            : SourceChange(notifications: type.changeNotifications, center: type.changeCenter, event: type.name)
        start(schedule: SourceSchedule(interval: provider.interval, continuous: type.continuous,
                                       distinctSamplesOnly: type.isNative && type.continuous, change: change)) {
            type.makeSource(provider, variables)
        }
    }

    /// Runs the source that `makeSource` creates. A fresh instance runs at startup, on resume and
    /// when a refresh restarts a continuous source. While it runs, the schedule's `change`
    /// notifications refresh it.
    func start(schedule: SourceSchedule, source makeSource: @escaping @MainActor () -> any DataSource) {
        stop()
        self.schedule = schedule
        self.makeSource = makeSource
        begin(ScriptEvent(sender: "startup"))
    }

    func setDetailedReads(_ needed: Bool) {
        detailedReads = needed
        if source?.setDetailedReads(needed) == true {
            refresh(ScriptEvent(sender: "details"))
        }
    }

    private func begin(_ firstEvent: ScriptEvent) {
        guard let makeSource else { return }
        let source = makeSource()
        source.setDetailedReads(detailedReads)
        let schedule = schedule
        self.source = source
        diagnostics.suspended = false
        awaitsOutput = true
        if let change = schedule.change, changeObservers.isEmpty {
            changeObservers = change.notifications.map { name in
                change.center.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refresh(ScriptEvent(sender: change.event, canWait: true)) }
                }
            }
        }
        let (stream, events) = AsyncStream<ScriptEvent>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.events = events
        events.yield(firstEvent)
        task = Task {
            for await event in stream {
                if Task.isCancelled { return }
                timer?.cancel()
                awaitsOutput = true
                if event.canWait, let rest {
                    await rest.value
                    if Task.isCancelled { return }
                }
                diagnostics.running = true
                diagnostics.nextDelay = nil
                diagnostics.lastEvent = event.sender
                diagnostics.lastStarted = Date()
                diagnostics.executionCount += 1
                let elapsed = clock.stopwatch(), cpuTime = diagnostics.cpuTime
                var delay = schedule.interval
                // The single-slot queue: while an update is being applied, only the newest waits. A
                // failure ends the run, so it waits outside the slot until the output sent before it is applied.
                let (updates, queue) = AsyncStream<SourceUpdate>.makeStream(bufferingPolicy: .bufferingNewest(1))
                let failure = OSAllocatedUnfairLock<(any Error, CommandResult?)?>(initialState: nil)
                var unread: String?
                source.start { update in
                    if case let .output(.failure(error), process) = update {
                        failure.withLock { $0 = $0 ?? (error, process) }
                        queue.finish()
                    } else if case .finished = update { queue.finish() } else { queue.yield(update) }
                }
                source.refresh(event: event)
                do {
                    for await update in updates {
                        try Task.checkCancellation()
                        guard case let .output(result, process) = update else { continue }
                        if let process { record(process) }
                        try accept(result.get())
                        if schedule.continuous, elapsed() >= steadyRun { diagnostics.consecutiveFailures = 0 }
                        awaitsOutput = false
                        if let event = waitingRefresh { refresh(event) }
                    }
                    try Task.checkCancellation()
                    if case let (error, process)? = failure.withLock({ $0 }) {
                        if let process {
                            record(process)
                            unread = diagnostics.lastStdout
                        }
                        throw error
                    }
                    diagnostics.consecutiveFailures = 0
                    if delay != nil { delay = output.interval ?? delay }
                } catch {
                    if Task.isCancelled { return }
                    if unreadOutput != unread { unreadOutput = unread }
                    let message = error.localizedDescription
                    if self.error != message {
                        self.error = message
                        onUpdate?()
                    }
                    diagnostics.failureCount += 1
                    if schedule.continuous, elapsed() >= steadyRun { diagnostics.consecutiveFailures = 0 }
                    diagnostics.consecutiveFailures += 1
                    if let failure = error as? CommandFailure {
                        diagnostics.cpuTime += failure.cpuTime
                        if !failure.stdout.isEmpty { diagnostics.lastStdout = String(decoding: failure.stdout.suffix(16_384), as: UTF8.self) }
                        if !failure.stderr.isEmpty { diagnostics.lastStderr = String(decoding: failure.stderr.suffix(16_384), as: UTF8.self) }
                    }
                    if let interval = delay {
                        delay = providerRetryDelay(interval: interval, failures: diagnostics.consecutiveFailures)
                    }
                }
                source.stop()
                awaitsOutput = false
                let duration = elapsed().components
                diagnostics.lastDuration = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
                diagnostics.running = false
                if let leastInterval {
                    let busy = (diagnostics.cpuTime - cpuTime) * 20, pause = max(leastInterval, busy)
                    rest?.cancel()
                    rest = Task { try? await clock.sleep(for: .seconds(pause)) }
                    if let interval = delay {
                        delay = max(interval, pause)
                        diagnostics.slowedDown = busy > max(interval, leastInterval)
                    }
                }
                // The run ended without the output this refresh waited for.
                if let event = waitingRefresh {
                    refresh(event)
                    return
                }
                diagnostics.nextDelay = delay
                if let delay {
                    timer = Task {
                        do {
                            try await clock.sleep(for: .seconds(delay))
                            try Task.checkCancellation()
                            if schedule.continuous { diagnostics.restartCount += 1 }
                            events.yield(ScriptEvent(sender: "routine"))
                        } catch {}
                    }
                }
            }
        }
    }

    private func record(_ result: CommandResult) {
        diagnostics.lastStdout = String(decoding: result.stdout.suffix(16_384), as: UTF8.self)
        diagnostics.lastStderr = String(decoding: result.stderr.suffix(16_384), as: UTF8.self)
        diagnostics.cpuTime += result.cpuTime
    }

    /// Applies a source's new output. Only what changed is assigned, so an update that repeats the
    /// current output invalidates no views; its `value` still adds a graph sample, and its `temporary`
    /// still reaches the store, so it can show again after it ran out.
    func accept(_ next: ScriptOutput) throws {
        if let interval = next.interval, !interval.isFinite || interval <= 0 {
            throw CommandFailure(message: "A script interval must be greater than zero.")
        }
        var next = next
        next.series = next.series?.mapValues { Array($0.suffix(60)) }
        // Kept apart from the output, which a new time would otherwise change on every update of a resting graph.
        points = (next.points ?? [:]).mapValues { Array($0.suffix(60)) }
        next.points = nil
        let previous = diagnostics.lastUpdated == nil ? nil : output
        let outputChanged = next != output
        let changed = outputChanged || error != nil
        if outputChanged { output = next }
        if let value = next.value, !schedule.distinctSamplesOnly || samples.last != value {
            let history = Array((samples + [value]).suffix(60))
            sampleTimes = Array((sampleTimes + [Date()]).suffix(60))
            if history != samples { samples = history }
        }
        if error != nil { error = nil }
        diagnostics.lastUpdated = Date()
        Self.acceptedOutputs += 1
        outputNumber = Self.acceptedOutputs
        if let temporary = next.temporary { lastTemporary = (outputNumber, temporary) }
        if changed || next.temporary != nil { onUpdate?() }
        if let previous, outputChanged { onOutputChange?(previous, next) }
    }

    /// Runs a polled source again, or restarts a continuous one. With `afterOutput`, a continuous source that hasn't sent
    /// anything since it started does so first: refreshed faster than it starts, it would otherwise never send anything.
    func refresh(_ event: ScriptEvent, afterOutput: Bool = false) {
        if makeSource == nil || diagnostics.suspended { return }
        if schedule.continuous {
            if afterOutput, awaitsOutput {
                waitingRefresh = event
                return
            }
            cancel()
            diagnostics.restartCount += 1
            begin(event)
        } else {
            if !event.canWait { rest?.cancel() }
            timer?.cancel()
            events?.yield(event)
        }
    }

    func suspend() {
        if makeSource == nil || diagnostics.suspended { return }
        cancel()
        diagnostics.suspended = true
    }

    func resume() {
        if !diagnostics.suspended { return }
        begin(ScriptEvent(sender: "resume"))
    }

    private func cancel() {
        task?.cancel()
        timer?.cancel()
        rest?.cancel()
        events?.finish()
        source?.stop()
        if let center = schedule.change?.center.notificationCenter {
            changeObservers.forEach(center.removeObserver)
        }
        task = nil
        timer = nil
        rest = nil
        events = nil
        source = nil
        changeObservers = []
        awaitsOutput = false
        waitingRefresh = nil
        diagnostics.running = false
        diagnostics.nextDelay = nil
    }

    func stop() {
        cancel()
        makeSource = nil
        diagnostics.suspended = false
    }
}

private extension Clock where Duration == Swift.Duration {
    /// Starts measuring on this clock: each call of what it returns gives the time since.
    func stopwatch() -> () -> Swift.Duration {
        let start = now
        return { start.duration(to: self.now) }
    }
}

private extension SourceChange.Center {
    var notificationCenter: NotificationCenter {
        switch self {
        case .standard: NotificationCenter.default
        case .workspace: NSWorkspace.shared.notificationCenter
        }
    }
}
