import Foundation
import IOKit
import IOKit.ps
import os

/// Parsed smart-battery and power-adapter telemetry from public IOKit properties.
struct SmartBatteryTelemetry: Equatable, Sendable {
    var cycles: Int?
    var capacity: Int?
    var updateTime: Int?
    /// Signed watts into (+) or out of (-) the battery cells.
    var batteryWatts: Double?
    /// Live watts entering the Mac from the power adapter (Apple Silicon `PowerTelemetryData.SystemPowerIn`).
    var powerIn: Double?
    /// Total live watts consumed by the Mac (`PowerTelemetryData.SystemLoad`, or `abs(batteryWatts)` on battery).
    var systemWatts: Double?
    /// Negotiated power adapter ceiling in watts.
    var adapterWatts: Int?

    static func parse(smartBattery properties: [String: Any], adapterDetails: [String: Any]? = nil, onAC: Bool) -> Self {
        // Recent macOS releases keep the capacities only under `BatteryData`, earlier ones at the top level.
        func intValue(_ raw: Any?) -> Int? {
            if let value = raw as? Int { return value }
            if let number = raw as? NSNumber { return number.intValue }
            return nil
        }
        func signedInt64(_ raw: Any?) -> Int64? {
            if let number = raw as? NSNumber { return number.int64Value }
            if let value = raw as? Int { return Int64(value) }
            return nil
        }
        func batteryDataInt(_ key: String) -> Int? {
            intValue((properties["BatteryData"] as? [String: Any])?[key]) ?? intValue(properties[key])
        }

        var result = Self()
        result.cycles = batteryDataInt("CycleCount")
        if let nominal = batteryDataInt("NominalChargeCapacity"), let design = batteryDataInt("DesignCapacity"), design > 0 {
            result.capacity = Int((Double(nominal * 100) / Double(design)).rounded(.up))
        }
        result.updateTime = intValue(properties["UpdateTime"])

        let telemetry = properties["PowerTelemetryData"] as? [String: Any]
        // Prefer `PowerTelemetryData.BatteryPower`, which matches `SystemLoad` and `SystemPowerIn`,
        // falling back to `Voltage × InstantAmperage` on Macs without `PowerTelemetryData`.
        if let rawBatteryPower = signedInt64(telemetry?["BatteryPower"]) {
            let watts = Double(rawBatteryPower) / 1000.0
            if watts.isFinite, abs(watts) < 500 {
                result.batteryWatts = abs(watts) < 0.05 ? 0 : watts
            }
        } else if let voltage = intValue(properties["Voltage"]), voltage > 0,
                  let amperage = signedInt64(properties["InstantAmperage"]) ?? signedInt64(properties["Amperage"]) {
            let watts = Double(voltage) * Double(amperage) / 1_000_000.0
            if watts.isFinite, abs(watts) < 500 {
                result.batteryWatts = abs(watts) < 0.05 ? 0 : watts
            }
        }

        if onAC, let rawIn = signedInt64(telemetry?["SystemPowerIn"]) {
            let watts = Double(rawIn) / 1000.0
            if watts.isFinite, watts >= 0, watts < 500 {
                result.powerIn = abs(watts) < 0.05 ? 0 : watts
            }
        }
        if let rawLoad = signedInt64(telemetry?["SystemLoad"]) {
            let watts = Double(rawLoad) / 1000.0
            if watts.isFinite, watts >= 0, watts < 500 {
                result.systemWatts = abs(watts) < 0.05 ? 0 : watts
            }
        } else if !onAC, let batteryWatts = result.batteryWatts, batteryWatts < -0.05 {
            result.systemWatts = abs(batteryWatts)
        }

        if onAC {
            let adapter = intValue(adapterDetails?[kIOPSPowerAdapterWattsKey])
                ?? intValue((properties["AdapterDetails"] as? [String: Any])?["Watts"])
            if let adapter, adapter > 0 { result.adapterWatts = adapter }
        }
        return result
    }
}

/// Filters transient stale watts immediately after plugging or unplugging and requires two consecutive
/// registry updates at <= -1 W on AC before flagging a slow charger or AC drain.
struct PowerRateTracker: Equatable, Sendable {
    enum ACDrain: String, Equatable, Sendable {
        /// Adapter is near its negotiated wattage limit and the battery is still draining.
        case slow
        /// System load outpaces the adapter while plugged in.
        case load
    }

    struct Filtered: Equatable, Sendable {
        var batteryWatts: Double?
        var powerIn: Double?
        var systemWatts: Double?
        var adapterWatts: Int?
        var acDrain: ACDrain?
    }

    static let acDrainThresholdWatts = -1.0
    static let slowChargerRatio = 0.85

    private var lastOnAC: Bool?
    private var staleUntilUpdateTime: Int?
    private var drainingUpdates = 0
    private var lastDrainingUpdateTime: Int?

    mutating func process(_ telemetry: SmartBatteryTelemetry, onAC: Bool) -> Filtered {
        if let previousAC = lastOnAC, previousAC != onAC {
            drainingUpdates = 0
            lastDrainingUpdateTime = nil
            // The registry can advance `UpdateTime` silently before a plug/unplug event, so always wait
            // for `UpdateTime` to move past the value seen on the first post-change read.
            staleUntilUpdateTime = telemetry.updateTime
        }
        lastOnAC = onAC

        if let stale = staleUntilUpdateTime {
            if let updateTime = telemetry.updateTime, updateTime != stale {
                staleUntilUpdateTime = nil
            } else {
                // Keep adapter rating visible right away (USB-PD updates immediately) while withholding stale watts.
                return Filtered(adapterWatts: telemetry.adapterWatts)
            }
        }

        var drain: ACDrain?
        if onAC, let watts = telemetry.batteryWatts, watts <= Self.acDrainThresholdWatts {
            if let updateTime = telemetry.updateTime {
                if updateTime != lastDrainingUpdateTime {
                    drainingUpdates += 1
                    lastDrainingUpdateTime = updateTime
                }
            } else {
                drainingUpdates += 1
            }
            if drainingUpdates >= 2 {
                if let powerIn = telemetry.powerIn, let adapter = telemetry.adapterWatts, adapter > 0,
                   powerIn >= Double(adapter) * Self.slowChargerRatio {
                    drain = .slow
                } else {
                    drain = .load
                }
            }
        } else {
            drainingUpdates = 0
            lastDrainingUpdateTime = nil
        }

        return Filtered(batteryWatts: telemetry.batteryWatts, powerIn: telemetry.powerIn,
                        systemWatts: telemetry.systemWatts, adapterWatts: telemetry.adapterWatts, acDrain: drain)
    }
}

/// The internal battery's charge and state from IOKit, and whether Low Power Mode is on. Its run
/// loop source fires when the power source, the charge or the time remaining changes, and macOS
/// posts a notification when Low Power Mode changes.
final class PowerMonitor: ChangeMonitor, @unchecked Sendable {
    var readsOffMainActor: Bool { true }
    // `start` and `stop` run on the main actor, and the run loop source calls back on the main run
    // loop, so `source`, `changed` and `lowPowerObserver` are only touched on the main thread. The
    // Low Power Mode notification can arrive on any thread, and `relay` hops to the main queue.
    private var source: CFRunLoopSource?
    private var changed: (@Sendable () -> Void)?
    private let relay = MainQueueRelay()
    private var lowPowerObserver: NSObjectProtocol?
    private let history: BatteryHistory?
    private let detailedReads = OSAllocatedUnfairLock(initialState: false)
    private let fallbackTracker = OSAllocatedUnfairLock(initialState: PowerRateTracker())

    init(history: BatteryHistory? = nil) {
        self.history = history
    }

    deinit { stop() }

    @discardableResult
    func setDetailedReads(_ needed: Bool) -> Bool {
        detailedReads.withLock { current in
            defer { current = needed }
            return needed && !current
        }
    }

    func read() throws -> ScriptOutput {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            throw CommandFailure(message: "Could not read power sources.")
        }
        var output = ScriptOutput(text: "AC", icon: "powerplug", fields: ["state": "ac", "present": "false"], values: [:])
        for source in sources {
            if let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
               let battery = Self.output(battery: description) {
                output = battery
                let onAC = description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
                let telemetry = SmartBatteryTelemetry.parse(
                    smartBattery: Self.smartBatteryProperties(),
                    adapterDetails: onAC ? Self.externalAdapterDetails() : nil,
                    onAC: onAC
                )
                process(battery: &output, telemetry: telemetry, onAC: onAC)
                break
            }
        }
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        output.fields?["lowPower"] = String(lowPower)
        output.values?["lowPower"] = lowPower ? 1 : 0
        return output
    }

    /// Filters smart-battery telemetry (via shared `history` across restarts when present), merges it into
    /// `output`, records the sample, and attaches `lists["history"]` while detailed reads are active.
    func process(battery output: inout ScriptOutput, telemetry: SmartBatteryTelemetry, onAC: Bool, at date: Date = Date()) {
        let filtered = history?.filter(telemetry, onAC: onAC)
            ?? fallbackTracker.withLock { $0.process(telemetry, onAC: onAC) }
        Self.apply(telemetry: telemetry, filtered: filtered, to: &output)

        if let history {
            let kind: BatterySample.Kind = if filtered.acDrain != nil {
                .weak
            } else if output.fields?["state"] == "charging" {
                .charging
            } else if onAC {
                .charged
            } else {
                .battery
            }
            history.record(percent: output.values?["percent"] ?? 0, state: kind, watts: filtered.batteryWatts, at: date)
            if detailedReads.withLock({ $0 }) {
                var lists = output.lists ?? [:]
                lists["history"] = history.rows(at: date)
                output.lists = lists
            }
        }
    }

    /// Merges parsed and filtered smart-battery telemetry into `output`'s `fields` and `values`.
    static func apply(telemetry: SmartBatteryTelemetry, filtered: PowerRateTracker.Filtered, to output: inout ScriptOutput) {
        var fields = output.fields ?? [:]
        var values = output.values ?? [:]
        if let cycles = telemetry.cycles { fields["cycles"] = String(cycles) }
        if let capacity = telemetry.capacity { fields["capacity"] = String(capacity) }
        if let watts = filtered.batteryWatts {
            values["batteryWatts"] = watts
            fields["batteryWatts"] = formatSignedWatts(watts)
        }
        if let powerIn = filtered.powerIn {
            values["powerIn"] = powerIn
            fields["powerIn"] = formatWatts(powerIn)
        }
        if let adapterWatts = filtered.adapterWatts {
            values["adapterWatts"] = Double(adapterWatts)
            fields["adapterWatts"] = "\(adapterWatts) W"
        }
        if let systemWatts = filtered.systemWatts {
            values["systemWatts"] = systemWatts
            fields["systemWatts"] = formatWatts(systemWatts)
        }
        if let acDrain = filtered.acDrain {
            fields["acDrain"] = acDrain.rawValue
        }
        output.fields = fields
        output.values = values
    }

    /// ASCII-signed display string for provider fields (scripts can parse `-` cleanly), such as `+58.4 W`, `-12.8 W`, `0.0 W`.
    static func formatSignedWatts(_ watts: Double) -> String {
        if abs(watts) < 0.05 { return "0.0 W" }
        return String(format: "%@%.1f W", watts > 0 ? "+" : "-", abs(watts))
    }

    static func formatWatts(_ watts: Double) -> String {
        String(format: "%.1f W", abs(watts) < 0.05 ? 0 : watts)
    }

    /// The cycle count and the maximum capacity that System Settings shows under Battery Health, from
    /// the `AppleSmartBattery` registry entry's `properties`. The capacity is the charge the battery
    /// holds when full as a whole percentage of its design capacity, rounded up as System Settings does.
    static func fields(smartBattery properties: [String: Any]) -> [String: String] {
        let telemetry = SmartBatteryTelemetry.parse(smartBattery: properties, onAC: false)
        var fields: [String: String] = [:]
        if let cycles = telemetry.cycles { fields["cycles"] = String(cycles) }
        if let capacity = telemetry.capacity { fields["capacity"] = String(capacity) }
        return fields
    }

    private static func smartBatteryProperties() -> [String: Any] {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return [:] }
        defer { IOObjectRelease(service) }
        var properties: Unmanaged<CFMutableDictionary>?
        IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0)
        return properties?.takeRetainedValue() as? [String: Any] ?? [:]
    }

    private static func externalAdapterDetails() -> [String: Any]? {
        IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any]
    }

    /// Whether this Mac has an internal battery. A Mac mini, Mac Studio, iMac or Mac Pro has none, at most a UPS.
    static func hasInternalBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return false }
        return hasInternalBattery(in: sources.compactMap { IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] })
    }

    /// Whether one of these power source descriptions is an internal battery.
    static func hasInternalBattery(in descriptions: [[String: Any]]) -> Bool {
        descriptions.contains { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType }
    }

    /// The output for a power source's `description`, or nil when it isn't the internal battery.
    /// Its icon shows the charge in quarters, its tooltip the percentage and what the battery is
    /// doing, and its `health` field is `service` when macOS recommends servicing the battery.
    static func output(battery description: [String: Any]) -> ScriptOutput? {
        guard description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
              let current = description[kIOPSCurrentCapacityKey] as? Double,
              let maximum = description[kIOPSMaxCapacityKey] as? Double, maximum > 0 else { return nil }
        let percent = min(max(current / maximum, 0), 1)
        let whole = Int((percent * 100).rounded())
        let charging = description[kIOPSIsChargingKey] as? Bool == true
        let onAC = description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
        // macOS reports -1 minutes while it estimates, and 0 once there's nothing left to estimate.
        let minutes = description[charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int
        // macOS sets the condition when it recommends service, which System Settings shows as the
        // battery's condition. `BatteryHealth` can read "Check Battery" while that says Normal, so
        // only its documented Poor counts.
        let condition = description[kIOPSBatteryHealthConditionKey] as? String ?? ""
        let needsService = !condition.isEmpty || description[kIOPSBatteryHealthKey] as? String == kIOPSPoorValue
        let state = charging ? "charging" : (onAC ? "charged" : "battery")
        var fields = ["state": state, "present": "true", "percent": String(whole), "health": needsService ? "service" : "normal"]
        if let minutes, minutes >= 0 { fields["timeRemaining"] = String(minutes) }
        let estimate = minutes.flatMap { $0 > 0 ? duration($0) : nil }
        let quarter = Int((percent * 4).rounded()) * 25
        var tooltip = switch state {
        case "charging": estimate.map { "\(whole)%, charging, full in \($0)" } ?? "\(whole)%, charging"
        case "charged": description[kIOPSIsChargedKey] as? Bool == true || whole == 100 ? "\(whole)%, charged" : "\(whole)%, plugged in, not charging"
        default: estimate.map { "\(whole)%, \($0) left" } ?? "\(whole)%"
        }
        if needsService { tooltip += "\nService recommended" }
        return ScriptOutput(text: "\(whole)%", icon: charging ? "battery.100percent.bolt" : "battery.\(quarter)percent", tooltip: tooltip,
                            value: percent, fields: fields, values: ["percent": percent])
    }

    /// `minutes` as hours and minutes, such as 1:05.
    private static func duration(_ minutes: Int) -> String {
        "\(minutes / 60):\(String(format: "%02d", minutes % 60))"
    }

    func start(changed: @escaping @Sendable () -> Void) throws {
        stop()
        self.changed = changed
        history?.beginRun()
        guard let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            Unmanaged<PowerMonitor>.fromOpaque(context).takeUnretainedValue().changed?()
        }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue() else {
            self.changed = nil
            throw CommandFailure(message: "Could not watch power sources.")
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        self.source = source
        relay.start(changed)
        lowPowerObserver = NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: nil) { [weak self] _ in
            self?.relay.notify()
        }
    }

    /// Removes and invalidates the run loop source and stops watching Low Power Mode. Stopping a
    /// monitor that isn't listening does nothing, and `start` listens again with a new source.
    func stop() {
        let wasListening = source != nil
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
        }
        source = nil
        changed = nil
        relay.stop()
        if let lowPowerObserver { NotificationCenter.default.removeObserver(lowPowerObserver) }
        lowPowerObserver = nil
        if wasListening { history?.endRun() }
    }
}
