import AppKit
import Darwin
import EventKit
import Foundation
import IOKit
import os

/// The data states a System monitor with details warns with when it has no rules of its own. Heat
/// concerns the whole Mac; CPU use, and memory use or pressure, concern only the CPU or the memory.
struct SystemWarnings: Equatable {
    let heat: String?
    let cpu: String?
    let memory: String?

    init?(_ output: ScriptOutput, provider: ProviderConfiguration) {
        guard let values = output.values else { return nil }
        let thermal = output.fields?["thermal"], pressure = output.fields?["pressure"]
        heat = thermal == "critical" ? "critical" : thermal == "serious" ? "warning" : nil
        cpu = severest(heat, values["cpu", default: 0] > provider.cpuWarning ? "warning" : nil)
        memory = severest(heat, pressure == "critical" ? "critical" : pressure == "warning" ? "warning" : nil,
                          values["memory", default: 0] > provider.memoryWarning ? "warning" : nil)
    }

    /// The state of a widget that warns as a whole.
    var any: String? { severest(cpu, memory) }

    /// The metric that warns the most: `critical` before `warning`, then heat, memory and CPU. Heat
    /// folds into the CPU and memory states, which then tie it, so only critical memory pressure beats it.
    var strain: String? {
        let states = [("heat", heat), ("memory", memory), ("cpu", cpu)]
        return (states.first { $0.1 == "critical" } ?? states.first { $0.1 == "warning" })?.0
    }
}

/// The most severe of `states`: `critical`, then `warning`.
private func severest(_ states: String?...) -> String? {
    states.contains("critical") ? "critical" : states.contains("warning") ? "warning" : nil
}

struct NetworkCounters: Sendable {
    let received: UInt64
    let sent: UInt64

    func rates(since previous: NetworkCounters, elapsed: Double) -> (download: Double, upload: Double) {
        let received = received >= previous.received ? received - previous.received : 0
        let sent = sent >= previous.sent ? sent - previous.sent : 0
        return (Double(received) / elapsed, Double(sent) / elapsed)
    }
}

struct CPUTicks: Sendable {
    let user: UInt32
    let system: UInt32
    let idle: UInt32
    let nice: UInt32

    /// The fractions of time spent running programs, including niced ones, and in the kernel.
    func usage(since previous: CPUTicks) -> (user: Double, system: Double) {
        let user = UInt64(user &- previous.user) + UInt64(nice &- previous.nice)
        let system = UInt64(system &- previous.system)
        let total = user + system + UInt64(idle &- previous.idle)
        return total == 0 ? (0, 0) : (Double(user) / Double(total), Double(system) / Double(total))
    }
}

/// A process's program, its memory footprint in bytes and the CPU time it has used in nanoseconds.
struct ProcessSample: Sendable {
    let pid: pid_t
    let path: String
    let memory: UInt64
    let cpuTime: UInt64
}

/// Extracts the enclosing `.app` bundle path from an executable path without Foundation Unicode scanning.
func appBundlePath(of path: String) -> String? {
    let utf8 = path.utf8
    let needle: [UInt8] = [0x2e, 0x61, 0x70, 0x70, 0x2f] // ".app/"
    var index = utf8.startIndex
    while index < utf8.endIndex {
        if utf8[index] == needle[0] {
            var cursor = index
            var matched = true
            for byte in needle {
                guard cursor < utf8.endIndex, utf8[cursor] == byte else {
                    matched = false
                    break
                }
                cursor = utf8.index(after: cursor)
            }
            if matched {
                let end = utf8.index(index, offsetBy: 4)
                return String(path[..<end])
            }
        }
        index = utf8.index(after: index)
    }
    return nil
}

/// The final path component without bridging to `NSString`.
private func lastPathComponentFast(_ path: String) -> String {
    let utf8 = path.utf8
    var end = utf8.endIndex
    while end > utf8.startIndex {
        let prev = utf8.index(before: end)
        if utf8[prev] != 0x2f { break } // '/'
        end = prev
    }
    var start = end
    while start > utf8.startIndex {
        let prev = utf8.index(before: start)
        if utf8[prev] == 0x2f { break }
        start = prev
    }
    return String(path[start..<end])
}

/// Keeps the top `count` elements in descending order according to `comesBefore`, avoiding sorting the entire array.
private func topElements<T>(_ elements: some Sequence<T>, count: Int, by comesBefore: (T, T) -> Bool) -> [T] {
    guard count > 0 else { return [] }
    var best: [T] = []
    best.reserveCapacity(min(count, 64) + 1)
    for item in elements {
        if best.count == count, !comesBefore(item, best[count - 1]) { continue }
        var insertAt = best.count
        while insertAt > 0, comesBefore(item, best[insertAt - 1]) {
            insertAt -= 1
        }
        if best.count == count {
            best.removeLast()
        }
        best.insert(item, at: insertAt)
    }
    return best
}

/// The `count` rows using the most memory and the most CPU. A process whose program lies inside the
/// bundle of a running app in `apps`, keyed by bundle path, adds to that app's row, which has the
/// app's PID; other processes have rows of their own. `cpu` holds each PID's share of one core.
func processLists(_ samples: [ProcessSample], cpu: [pid_t: Double], apps: [String: (pid: pid_t, name: String)],
                  count: Int) -> [String: [[String: String]]] {
    struct Row {
        let name: String
        let pid: pid_t
        let path: String
        var memory: UInt64 = 0
        var cpu = 0.0
    }
    var rows: [String: Row] = [:]
    rows.reserveCapacity(min(samples.count, 256))
    for sample in samples {
        let bundle = appBundlePath(of: sample.path)
        let key: String
        var row: Row
        if let bundle, let app = apps[bundle] {
            key = bundle
            row = rows[key] ?? Row(name: app.name, pid: app.pid, path: bundle)
        } else {
            key = String(sample.pid)
            row = Row(name: lastPathComponentFast(sample.path), pid: sample.pid, path: sample.path)
        }
        row.memory += sample.memory
        row.cpu += cpu[sample.pid] ?? 0
        rows[key] = row
    }
    let fields = { (row: Row) in
        ["name": row.name, "pid": String(row.pid), "path": row.path, "cpu": String(Int(row.cpu * 100)),
         "memory": ByteCountFormatter.string(fromByteCount: Int64(row.memory), countStyle: .memory)]
    }
    let byMemory = topElements(rows.values, count: count) { $0.memory != $1.memory ? $0.memory > $1.memory : $0.name < $1.name }
    let byCPU = topElements(rows.values, count: count) { $0.cpu != $1.cpu ? $0.cpu > $1.cpu : $0.name < $1.name }
    return ["memory": byMemory.map(fields), "cpu": byCPU.map(fields)]
}

/// Tracks running apps (including accessory and background apps) by resolved bundle path via KVO on
/// `NSWorkspace.shared.runningApplications` so `ProcessMetrics` doesn't hit LaunchServices XPC on every poll.
final class RunningAppsCache: @unchecked Sendable {
    static let shared = RunningAppsCache()

    private struct AppInfo: Sendable {
        let pid: pid_t
        let bundlePath: String
        let name: String
    }

    private struct State: Sendable {
        var started = false
        var appsByBundle: [String: (pid: pid_t, name: String)] = [:]
    }

    private struct CachedApp {
        // Retains the live NSRunningApplication only until the next sync drops terminated apps,
        // preventing allocator address reuse from colliding on ObjectIdentifier.
        let app: NSRunningApplication
        let info: AppInfo
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    // Main-actor-only KVO token and per-instance metadata cache so unchanged apps avoid re-querying LaunchServices.
    private var observation: NSKeyValueObservation?
    private var instanceCache: [ObjectIdentifier: CachedApp] = [:]
    private var resolvedPaths: [URL: String] = [:]

    @MainActor
    func start() {
        let shouldStart = state.withLock { state -> Bool in
            guard !state.started else { return false }
            state.started = true
            return true
        }
        guard shouldStart else { return }
        sync(NSWorkspace.shared.runningApplications)
        observation = NSWorkspace.shared.observe(\.runningApplications, options: []) { [weak self] _, _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.sync(NSWorkspace.shared.runningApplications) }
            } else {
                Task { @MainActor [weak self] in self?.sync(NSWorkspace.shared.runningApplications) }
            }
        }
    }

    @MainActor
    private func sync(_ applications: [NSRunningApplication]) {
        var nextInstanceCache: [ObjectIdentifier: CachedApp] = [:]
        nextInstanceCache.reserveCapacity(applications.count)
        var byBundle: [String: (pid: pid_t, name: String)] = [:]
        byBundle.reserveCapacity(applications.count)
        for app in applications {
            let key = ObjectIdentifier(app)
            let info: AppInfo
            if let cached = instanceCache[key], cached.app === app {
                info = cached.info
            } else {
                guard let url = app.bundleURL else { continue }
                let resolved = Self.resolve(url, cache: &resolvedPaths)
                info = AppInfo(pid: app.processIdentifier, bundlePath: resolved,
                               name: app.localizedName ?? url.deletingPathExtension().lastPathComponent)
            }
            nextInstanceCache[key] = CachedApp(app: app, info: info)
            if byBundle[info.bundlePath] == nil {
                byBundle[info.bundlePath] = (pid: info.pid, name: info.name)
            }
        }
        instanceCache = nextInstanceCache
        let snapshot = byBundle
        state.withLock { $0.appsByBundle = snapshot }
    }

    private static func resolve(_ url: URL, cache: inout [URL: String]) -> String {
        if let cached = cache[url] { return cached }
        if cache.count >= 512 { cache.removeAll(keepingCapacity: true) }
        let resolved = url.resolvingSymlinksInPath().path
        cache[url] = resolved
        return resolved
    }

    /// Returns the cached running apps map, falling back to a one-time direct read if `start()` wasn't called (e.g. unit tests).
    func snapshot() -> [String: (pid: pid_t, name: String)] {
        let (started, apps) = state.withLock { ($0.started, $0.appsByBundle) }
        if started { return apps }
        var fallback: [String: (pid: pid_t, name: String)] = [:]
        var resolvedCache: [URL: String] = [:]
        for app in NSWorkspace.shared.runningApplications {
            guard let url = app.bundleURL else { continue }
            let resolved = Self.resolve(url, cache: &resolvedCache)
            if fallback[resolved] == nil {
                fallback[resolved] = (pid: app.processIdentifier, name: app.localizedName ?? url.deletingPathExtension().lastPathComponent)
            }
        }
        return fallback
    }
}

/// Samples your own processes off the main thread, where reading each one takes too long.
actor ProcessMetrics {
    private struct CachedProcess {
        let startTime: UInt64
        let path: String
    }

    private let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()
    private var times: [pid_t: UInt64] = [:]
    private var time: ContinuousClock.Instant?
    private var processPaths: [pid_t: CachedProcess] = [:]
    private var generation: UInt64 = 0

    func reset() {
        generation &+= 1
        times.removeAll(keepingCapacity: false)
        time = nil
        processPaths.removeAll(keepingCapacity: false)
    }

    func lists(count: Int) async -> (lists: [String: [[String: String]]], hadBaseline: Bool) {
        generation &+= 1
        let myGeneration = generation
        let previousTime = time
        let previousTimes = times
        let cachedPaths = processPaths
        let timebase = timebase
        let raw: (samples: [ProcessSample], nextPaths: [pid_t: CachedProcess]) = (try? await BlockingWork.run {
            var size = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), nil, 0)
            var pids = [pid_t](repeating: 0, count: max(Int(size) / MemoryLayout<pid_t>.size + 64, 64))
            size = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
            let pidCount = max(Int(size) / MemoryLayout<pid_t>.size, 0)
            var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
            var samples: [ProcessSample] = []
            samples.reserveCapacity(pidCount)
            var nextPaths: [pid_t: CachedProcess] = [:]
            nextPaths.reserveCapacity(pidCount)
            for pid in pids.prefix(pidCount) where pid > 0 {
                var usage = rusage_info_v0()
                let status = withUnsafeMutablePointer(to: &usage) {
                    $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V0, $0) }
                }
                guard status == 0 else { continue }
                let resolvedPath: String
                if let cached = cachedPaths[pid], cached.startTime == usage.ri_proc_start_abstime {
                    resolvedPath = cached.path
                    nextPaths[pid] = cached
                } else {
                    guard proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count)) > 0 else { continue }
                    resolvedPath = pathBuffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
                    nextPaths[pid] = CachedProcess(startTime: usage.ri_proc_start_abstime, path: resolvedPath)
                }
                samples.append(ProcessSample(pid: pid, path: resolvedPath, memory: usage.ri_phys_footprint,
                                             cpuTime: (usage.ri_user_time + usage.ri_system_time) * UInt64(timebase.numer) / UInt64(timebase.denom)))
            }
            return (samples, nextPaths)
        }) ?? ([], cachedPaths)

        let now = ContinuousClock.now
        let hadBaseline = previousTime != nil
        var cpu: [pid_t: Double] = [:]
        if let previousTime {
            let elapsed = previousTime.duration(to: now) / .nanoseconds(1)
            if elapsed > 0 {
                cpu.reserveCapacity(raw.samples.count)
                for sample in raw.samples {
                    if let previous = previousTimes[sample.pid], sample.cpuTime >= previous {
                        cpu[sample.pid] = Double(sample.cpuTime - previous) / elapsed
                    }
                }
            }
        }
        // Only commit baseline and cache if no newer call or reset happened while BlockingWork ran.
        if !Task.isCancelled && generation == myGeneration {
            processPaths = raw.nextPaths
            times = Dictionary(raw.samples.map { ($0.pid, $0.cpuTime) }) { first, _ in first }
            time = now
        }
        let apps = RunningAppsCache.shared.snapshot()
        return (processLists(raw.samples, cpu: cpu, apps: apps, count: count), hadBaseline)
    }
}

func networkCounters(_ data: Data) -> [UInt16: NetworkCounters] {
    var counters: [UInt16: NetworkCounters] = [:]
    data.withUnsafeBytes { bytes in
        var offset = 0
        while offset < bytes.count {
            let length = bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self)
            let type = bytes.load(fromByteOffset: offset + 3, as: UInt8.self)
            if type == RTM_IFINFO2 {
                let interface = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                if interface.ifm_flags & IFF_UP != 0 {
                    counters[interface.ifm_index] = NetworkCounters(received: interface.ifm_data.ifi_ibytes,
                                                                  sent: interface.ifm_data.ifi_obytes)
                }
            }
            offset += Int(length)
        }
    }
    return counters
}

/// The local day `date` falls in, and the time the next meeting must start before: `lookahead` hours
/// after `date`, or with `todayOnly` the end of the day when that comes first.
func meetingWindow(at date: Date, lookahead: Double, todayOnly: Bool, calendar: Calendar) -> (today: Date, tomorrow: Date, horizon: Date) {
    let today = calendar.startOfDay(for: date)
    let tomorrow = calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: today)!)
    let horizon = date.addingTimeInterval(lookahead * 3600)
    return (today, tomorrow, todayOnly ? min(horizon, tomorrow) : horizon)
}

func meetingCountdown(start: Date, end: Date, at date: Date, soon: Int, now: Int)
    -> (phase: String, minutes: Int, remaining: Double, target: Double, delay: Double) {
    let live = start <= date
    let left = (live ? end : start).timeIntervalSince(date)
    let span = live ? end.timeIntervalSince(start) : Double(soon * 60)
    let phase = live ? "live" : (left <= Double(now * 60) ? "now" : (left <= Double(soon * 60) ? "soon" : "later"))
    let second = left.truncatingRemainder(dividingBy: 60)
    return (phase, Int((left / 60).rounded(.up)), min(1, left / span), min(1, max(0, left - 60) / span), second == 0 ? 60 : second)
}

/// A duration as `1h 9m`, or `2d 4h` from a day on.
private let shortDuration: Duration.UnitsFormatStyle = .units(allowed: [.days, .hours, .minutes], width: .narrow, maximumUnitCount: 2)

/// A meeting's countdown as a person reads it: `in 1h 9m` before it starts, `49m left` while it runs.
func meetingCountdownText(minutes: Int, live: Bool, locale: Locale = .autoupdatingCurrent) -> String {
    let duration = Duration.seconds(minutes * 60).formatted(shortDuration.locale(locale))
    return live ? "\(duration) left" : "in \(duration)"
}

/// An agenda event's phase: `past` once it has ended, otherwise its countdown's phase.
func agendaPhase(start: Date, end: Date, at date: Date, soon: Int, now: Int) -> String {
    end <= date ? "past" : meetingCountdown(start: start, end: end, at: date, soon: soon, now: now).phase
}

/// The service a meeting link from `meetingLink` opens.
func meetingService(_ link: String) -> String? {
    guard let host = URL(string: link)?.host()?.lowercased() else { return nil }
    if host == "meet.google.com" { return "Google Meet" }
    if host == "zoom.us" || host.hasSuffix(".zoom.us") { return "Zoom" }
    if host == "teams.microsoft.com" || host == "teams.live.com" { return "Microsoft Teams" }
    return nil
}

func meetingLink(_ texts: [String]) -> String? {
    texts.joined(separator: "\n")
        .firstMatch(of: #/https://(?:meet\.google\.com|(?:[a-z0-9-]+\.)*zoom\.us|teams\.microsoft\.com|teams\.live\.com)/[A-Za-z0-9._~%/?=&+#:@-]+/#)
        .map { String($0.output) }
}

actor CalendarMetrics {
    private lazy var eventStore: EKEventStore = {
        let store = EKEventStore()
        store.requestFullAccessToEvents { _, _ in }
        return store
    }()

    func read(_ provider: ProviderConfiguration) -> ScriptOutput {
        let store = eventStore
        let access = EKEventStore.authorizationStatus(for: .event)
        guard access == .fullAccess else {
            return ScriptOutput(text: "No calendar access", icon: "calendar", fields: ["access": access == .notDetermined ? "notDetermined" : "denied"])
        }
        let now = Date()
        let (today, tomorrow, horizon) = meetingWindow(at: now, lookahead: provider.lookahead, todayOnly: provider.todayOnly, calendar: .current)
        let events = store.events(matching: store.predicateForEvents(withStart: today, end: max(tomorrow, horizon), calendars: nil))
            .filter { !$0.isAllDay && (provider.calendars.isEmpty || provider.calendars.contains($0.calendar.title)) }
            .sorted { $0.startDate < $1.startDate }
        let next = events.first(where: { $0.endDate > now && $0.startDate < horizon })
        let agenda = events.filter { $0.startDate < tomorrow }.map { event in
            var fields = meetingFields(event)
            fields["phase"] = agendaPhase(start: event.startDate, end: event.endDate, at: now, soon: provider.soon, now: provider.now)
            if event === next { fields["current"] = "true" }
            return fields
        }
        let date = now.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
        guard let next else {
            return ScriptOutput(text: "No meetings", icon: "calendar", fields: ["access": "granted", "phase": "none", "date": date],
                                lists: ["today": agenda], interval: 60 - now.timeIntervalSince1970.truncatingRemainder(dividingBy: 60))
        }
        let countdown = meetingCountdown(start: next.startDate, end: next.endDate, at: now, soon: provider.soon, now: provider.now)
        var fields = meetingFields(next)
        fields["access"] = "granted"
        fields["phase"] = countdown.phase
        fields["minutes"] = String(countdown.minutes)
        fields["countdown"] = meetingCountdownText(minutes: countdown.minutes, live: countdown.phase == "live")
        fields["date"] = date
        return ScriptOutput(text: next.title ?? "", icon: "calendar", fields: fields, lists: ["today": agenda],
                            values: ["remaining": countdown.remaining], targets: ["remaining": countdown.target],
                            interval: min(countdown.delay, tomorrow.timeIntervalSince(now)))
    }

    private func meetingFields(_ event: EKEvent) -> [String: String] {
        var fields: [String: String] = ["title": event.title ?? "", "start": event.startDate.formatted(date: .omitted, time: .shortened),
                                        "end": event.endDate.formatted(date: .omitted, time: .shortened)]
        if let link = meetingLink([event.url?.absoluteString, event.location, event.notes].compactMap { $0 }) {
            fields["link"] = link
            fields["joinCommand"] = "open '\(link)'"
            fields["service"] = meetingService(link)
        }
        return fields
    }
}

final class NativeMetrics: Sendable {
    private struct State: Sendable {
        var cpu: CPUTicks?
        var cpuHistory: [Double] = []
        var memoryHistory: [Double] = []
        var gpuHistory: [Double] = []
        var systemPoints: [[String: String]] = []
        var gpuPoints: [[String: String]] = []
        var disk: Double?
        var diskReadAt: ContinuousClock.Instant?
        var strain: String?
        var strainHistory: [String?] = []
        var network: [String: NetworkCounters] = [:]
        var networkTime: ContinuousClock.Instant?
        var lastNetworkRates: [String: (download: Double, upload: Double)]?
        var downloadHistory: [Double] = []
        var uploadHistory: [Double] = []
        var downloadPoints: [[String: String]] = []
        var uploadPoints: [[String: String]] = []
    }

    /// Floor in bytes/second shared by the activity graph and idle dimming so background chatter stays quiet at rest.
    static let networkIdleThreshold = 1024.0
    /// Minimum interval between network counter snapshots; shorter gaps (e.g. a rapid path change or refresh) reuse the
    /// previous rates instead of recording an artificial spike.
    static let minimumNetworkSampleInterval = 0.5

    /// Log-scaled throughput in `0...1` from 1 KiB/s to 128 MiB/s (~1 Gbps).
    static func networkActivity(_ bytesPerSecond: Double) -> Double {
        guard bytesPerSecond.isFinite, bytesPerSecond >= networkIdleThreshold else { return 0 }
        return min(max(log2(bytesPerSecond / networkIdleThreshold) / 17, 0), 1)
    }

    /// Added in the order of the names, so the same rates always give the same totals.
    private static func networkTotals(_ rates: [String: (download: Double, upload: Double)]) -> (download: Double, upload: Double) {
        rates.sorted { $0.key < $1.key }.reduce((0, 0)) { ($0.0 + $1.value.download, $0.1 + $1.value.upload) }
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func system(_ provider: ProviderConfiguration) throws -> ScriptOutput {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var load = host_cpu_load_info()
        var loadCount = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let cpuStatus = withUnsafeMutablePointer(to: &load) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(loadCount)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &loadCount)
            }
        }
        guard cpuStatus == KERN_SUCCESS else { throw CommandFailure(message: "Could not read CPU statistics (\(cpuStatus)).") }
        let ticks = CPUTicks(user: load.cpu_ticks.0, system: load.cpu_ticks.1, idle: load.cpu_ticks.2, nice: load.cpu_ticks.3)
        var memory = vm_statistics64()
        var memoryCount = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let memoryStatus = withUnsafeMutablePointer(to: &memory) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(memoryCount)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &memoryCount)
            }
        }
        guard memoryStatus == KERN_SUCCESS else { throw CommandFailure(message: "Could not read memory statistics (\(memoryStatus)).") }
        let total = Double(ProcessInfo.processInfo.physicalMemory)
        let used = (Double(memory.internal_page_count) + Double(memory.wire_count)
                    + Double(memory.compressor_page_count) - Double(memory.purgeable_count))
            * Double(getpagesize())
        let compressed = Double(memory.compressor_page_count) * Double(getpagesize())
        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0)
        var pressure: Int32 = 0
        var pressureSize = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &pressureSize, nil, 0)
        var boot = timeval()
        var bootSize = MemoryLayout<timeval>.size
        sysctlbyname("kern.boottime", &boot, &bootSize, nil, 0)
        var averages = [Double](repeating: 0, count: 3)
        getloadavg(&averages, 3)
        let thermal = switch ProcessInfo.processInfo.thermalState {
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        default: "nominal"
        }
        let percent = { (fraction: Double) in String(Int((fraction * 100).rounded())) }
        let bytes = { (count: Double) in ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .memory) }
        let uptime = Duration.seconds(Date.now.timeIntervalSince1970 - Double(boot.tv_sec))
        let point = ["timestamp": pointTimestamp(.now)]
        let (split, usage, cpuHistory, memoryHistory, points) = state.withLock { state in
            let split = ticks.usage(since: state.cpu ?? CPUTicks(user: 0, system: 0, idle: 0, nice: 0))
            let usage = split.user + split.system
            state.cpu = ticks
            state.cpuHistory = Array((state.cpuHistory + [usage]).suffix(60))
            state.memoryHistory = Array((state.memoryHistory + [used / total]).suffix(60))
            state.systemPoints = Array((state.systemPoints + [point]).suffix(60))
            return (split, usage, state.cpuHistory, state.memoryHistory, state.systemPoints)
        }
        var output = ScriptOutput(text: "\(percent(usage))%", icon: "cpu", value: usage,
                            fields: ["cpu": percent(usage), "cpuUser": percent(split.user), "cpuSystem": percent(split.system),
                                     "memory": percent(used / total), "memoryUsed": bytes(used), "memoryCompressed": bytes(compressed),
                                     "swap": bytes(Double(swap.xsu_used)), "pressure": pressure == 4 ? "critical" : pressure == 2 ? "warning" : "normal",
                                     "load": averages.map { String(format: "%.2f", $0) }.joined(separator: " "), "thermal": thermal,
                                     "uptime": uptime.formatted(shortDuration)],
                            values: ["cpu": usage, "cpuUser": split.user, "cpuSystem": split.system, "memory": used / total,
                                     "memoryUsed": used, "memoryTotal": total],
                            series: ["cpu": cpuHistory, "memory": memoryHistory],
                            points: ["cpu": points, "memory": points])
        if let gpu = gpuUsage() {
            output.fields!["gpu"] = String(Int((gpu * 100).rounded()))
            output.values!["gpu"] = gpu
            (output.series!["gpu"], output.points!["gpu"]) = state.withLock { state in
                state.gpuHistory = Array((state.gpuHistory + [gpu]).suffix(60))
                state.gpuPoints = Array((state.gpuPoints + [point]).suffix(60))
                return (state.gpuHistory, state.gpuPoints)
            }
        }
        if let disk = cachedStartupDiskUsage() {
            output.fields!["disk"] = String(Int((disk * 100).rounded()))
            output.values!["disk"] = disk
        }
        addStrain(to: &output, provider: provider)
        return output
    }

    /// Startup disk used fraction, cached for 30 seconds so 2-second system polls avoid redundant syscalls.
    private func cachedStartupDiskUsage() -> Double? {
        let now = ContinuousClock.now
        if let cached = state.withLock({ state -> Double? in
            guard let disk = state.disk, let readAt = state.diskReadAt,
                  readAt.duration(to: now) < .seconds(30) else { return nil }
            return disk
        }) {
            return cached
        }
        guard let fresh = Self.startupDiskUsage() else { return state.withLock(\.disk) }
        state.withLock { state in
            state.disk = fresh
            state.diskReadAt = now
        }
        return fresh
    }

    /// Matches `DiskMetrics`: purgeable space counts as available, as in System Settings and Finder.
    private static func startupDiskUsage() -> Double? {
        var stats = Darwin.statfs()
        guard statfs("/", &stats) == 0, stats.f_blocks > 0 else { return nil }
        let blockSize = Double(stats.f_bsize)
        let total = Double(stats.f_blocks) * blockSize
        guard total > 0 else { return nil }
        let important = Double(SystemVolumes.availableForImportantUsage(at: URL(filePath: "/")))
        let available = min(max(Double(stats.f_bavail) * blockSize, important), total)
        return (total - available) / total
    }

    /// Adds the metric under strain. A change applies once it holds for 3 samples in a row, so a
    /// widget following it doesn't flicker between metrics.
    func addStrain(to output: inout ScriptOutput, provider: ProviderConfiguration) {
        let latest = SystemWarnings(output, provider: provider)!.strain
        let strain: String? = state.withLock { state in
            state.strainHistory = Array((state.strainHistory + [latest]).suffix(3))
            if state.strainHistory.count == 3, state.strainHistory.allSatisfy({ $0 == latest }) { state.strain = latest }
            return state.strain
        }
        let (icon, level): (String, Double) = switch strain {
        case "heat": ("thermometer.high", ["serious": 0.67, "critical": 1][output.fields!["thermal"]!, default: 0])
        case "memory": ("memorychip", output.values!["memory"]!)
        case "cpu": ("cpu", output.values!["cpu"]!)
        default: ("", 0)
        }
        output.fields!["strain"] = strain ?? ""
        output.fields!["strainIcon"] = icon
        output.values!["strain"] = level
    }

    /// The busiest GPU's utilization, so an idle integrated GPU doesn't hide a busy discrete one.
    private func gpuUsage() -> Double? {
        var services: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &services) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(services) }
        var usage: Double?
        var service = IOIteratorNext(services)
        while service != 0 {
            let statistics = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any]
            if let percent = statistics?["Device Utilization %"] as? Double { usage = max(usage ?? 0, percent / 100) }
            IOObjectRelease(service)
            service = IOIteratorNext(services)
        }
        return usage
    }

    func networkRates(units: NetworkUnits = .bytes) throws -> ScriptOutput {
        var query: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&query, UInt32(query.count), nil, &size, nil, 0) == 0 else {
            throw CommandFailure(message: "Could not read network interfaces: \(String(cString: strerror(errno))).")
        }
        var data = Data(count: size)
        let status = data.withUnsafeMutableBytes { sysctl(&query, UInt32(query.count), $0.baseAddress, &size, nil, 0) }
        guard status == 0 else { throw CommandFailure(message: "Could not read network counters: \(String(cString: strerror(errno))).") }
        var current: [String: NetworkCounters] = [:]
        for (index, counters) in networkCounters(data.prefix(size)) {
            var name = [CChar](repeating: 0, count: Int(IFNAMSIZ))
            if if_indextoname(UInt32(index), &name) != nil {
                let name = name.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
                if name.hasPrefix("en") { current[name] = counters }
            }
        }
        return networkRates(current: current, now: ContinuousClock.now, units: units)
    }

    func networkRates(current: [String: NetworkCounters], now: ContinuousClock.Instant, units: NetworkUnits = .bytes) -> ScriptOutput {
        let (download, upload, interfaceRates, downloadHistory, uploadHistory) = state.withLock { state
            -> (Double, Double, [String: (download: Double, upload: Double)], [Double], [Double]) in
            if let previousTime = state.networkTime {
                let duration = previousTime.duration(to: now)
                let elapsed = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
                if elapsed < Self.minimumNetworkSampleInterval {
                    // Only what's still connected counts, so the totals match the interfaces listed.
                    let cached = (state.lastNetworkRates ?? [:]).filter { current[$0.key] != nil }
                    let totals = Self.networkTotals(cached)
                    return (totals.download, totals.upload, cached, state.downloadHistory, state.uploadHistory)
                }
                var perInterface: [String: (download: Double, upload: Double)] = [:]
                for (name, counters) in current {
                    perInterface[name] = state.network[name].map { counters.rates(since: $0, elapsed: elapsed) } ?? (download: 0.0, upload: 0.0)
                }
                let (download, upload) = Self.networkTotals(perInterface)
                state.network = current
                state.networkTime = now
                state.lastNetworkRates = perInterface
                state.downloadHistory = Array((state.downloadHistory + [Self.networkActivity(download)]).suffix(60))
                state.uploadHistory = Array((state.uploadHistory + [Self.networkActivity(upload)]).suffix(60))
                let point = ["timestamp": pointTimestamp(.now)]
                state.downloadPoints = Array((state.downloadPoints + [point.merging(["rate": units.rate(download)]) { $1 }]).suffix(60))
                state.uploadPoints = Array((state.uploadPoints + [point.merging(["rate": units.rate(upload)]) { $1 }]).suffix(60))
                return (download, upload, perInterface, state.downloadHistory, state.uploadHistory)
            }
            // First read establishes a baseline only; skipping history avoids seeding the graph with a synthetic zero.
            state.network = current
            state.networkTime = now
            return (0, 0, [:], state.downloadHistory, state.uploadHistory)
        }
        let (downloadPoints, uploadPoints) = state.withLock { ($0.downloadPoints, $0.uploadPoints) }
        let sortedNames = current.keys.sorted()
        let interfaces = sortedNames.map { name in
            let rates = interfaceRates[name] ?? (download: 0.0, upload: 0.0)
            return ["name": name, "download": String(Int(rates.download)), "upload": String(Int(rates.upload)),
                    "downloadRate": units.rate(rates.download), "uploadRate": units.rate(rates.upload)]
        }
        let compactDownload = units.compactRate(download)
        let compactUpload = units.compactRate(upload)
        return ScriptOutput(text: "↓\(units.rate(download)) ↑\(units.rate(upload))", icon: "network",
                            fields: ["interface": sortedNames.joined(separator: ", "),
                                     "downloadRate": units.rate(download), "uploadRate": units.rate(upload),
                                     "downloadValue": compactDownload.value, "downloadUnit": compactDownload.unit,
                                     "uploadValue": compactUpload.value, "uploadUnit": compactUpload.unit],
                            lists: ["interfaces": interfaces],
                            values: ["download": download, "upload": upload],
                            series: ["downloadActivity": downloadHistory, "uploadActivity": uploadHistory],
                            points: ["downloadActivity": downloadPoints, "uploadActivity": uploadPoints])
    }
}
