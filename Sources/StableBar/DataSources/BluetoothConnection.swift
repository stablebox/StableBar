import Foundation

/// A paired or connected Bluetooth device shown in the Quick toggles' Bluetooth card.
struct BluetoothDevice: Equatable, Sendable, Identifiable {
    let id: String
    let address: String?
    let name: String
    let icon: String
    let connected: Bool
    /// Compact charge text matching `bluetooth` provider's `lists.devices` rows, such as `76% · 77% · 40%`.
    let battery: String
    /// Detailed charge text for the popup subline, such as `L 76% · R 77% · Case 40%`.
    let batteryDetail: String
    /// Lowest whole battery percentage reported for the device, or nil when none is available.
    let level: Int?
    /// Unix epoch seconds from `IOBluetoothDevice.recentAccessDate()`, or nil when unknown.
    let lastUsed: Double?

    static let genericIcon = "dot.radiowaves.left.and.right"

    /// Normalizes `IOBluetoothDevice`'s hyphenated lowercase addresses and `system_profiler`'s colon form to `AA:BB:CC:DD:EE:FF`.
    static func normalize(address: String) -> String {
        address.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: ":")
            .uppercased()
    }

    /// Returns a copy of this device with `connected` updated, clearing battery readings when disconnected.
    func withConnected(_ connected: Bool) -> BluetoothDevice {
        BluetoothDevice(
            id: id,
            address: address,
            name: name,
            icon: icon,
            connected: connected,
            battery: connected ? battery : "",
            batteryDetail: connected ? batteryDetail : "",
            level: connected ? level : nil,
            lastUsed: lastUsed
        )
    }

    /// Combines paired devices from `IOBluetoothDevice` (when authorized) with the `bluetooth` provider's readings,
    /// keeping connected devices first and ordering each group by most recently used. A device is connected when either
    /// source says so, unless `settled` holds the state StableBar just set for it.
    static func merged(paired: [BluetoothDevice]?, provider: [BluetoothDevice], recentOrder: [String: Double],
                       settled: [String: Bool] = [:]) -> [BluetoothDevice] {
        var result: [BluetoothDevice]
        if let paired {
            var providerByID: [String: BluetoothDevice] = [:]
            for device in provider {
                let existing = providerByID[device.id]
                if existing == nil || (device.connected && existing?.connected == false) {
                    providerByID[device.id] = device
                }
            }
            var matchedProviderIDs: Set<String> = []
            // `pairedDevices()` can return the same device twice.
            var seen: Set<String> = []
            result = paired.filter { seen.insert($0.id).inserted }.map { device in
                guard let info = providerByID[device.id] else { return device }
                matchedProviderIDs.insert(info.id)
                return enriched(device, with: info)
            }

            // Keep unmatched connected provider records separate so name collisions never redirect Disconnect.
            for info in provider where info.connected && !matchedProviderIDs.contains(info.id) {
                result.append(info)
                matchedProviderIDs.insert(info.id)
            }
        } else {
            // Without Bluetooth authorization, deduplicate disconnected entries that share an address with a connected one.
            var byID: [String: BluetoothDevice] = [:]
            var order: [String] = []
            for device in provider {
                if let existing = byID[device.id] {
                    if device.connected && !existing.connected {
                        byID[device.id] = device
                    }
                } else {
                    byID[device.id] = device
                    order.append(device.id)
                }
            }
            result = order.compactMap { byID[$0] }
        }
        if !settled.isEmpty {
            result = result.map { device in settled[device.id].map(device.withConnected) ?? device }
        }

        return result.sorted { first, second in
            if first.connected != second.connected { return first.connected }
            let firstUsed = effectiveLastUsed(first, recentOrder: recentOrder)
            let secondUsed = effectiveLastUsed(second, recentOrder: recentOrder)
            switch (firstUsed, secondUsed) {
            case let (a?, b?) where a != b: return a > b
            case (_?, nil): return true
            case (nil, _?): return false
            default: break
            }
            let byName = first.name.localizedCaseInsensitiveCompare(second.name)
            if byName != .orderedSame { return byName == .orderedAscending }
            return first.id < second.id
        }
    }

    private static func enriched(_ device: BluetoothDevice, with info: BluetoothDevice) -> BluetoothDevice {
        let icon = info.icon != genericIcon ? info.icon : device.icon
        // Once a process has called `pairedDevices()`, `isConnected()` can say false for a connected headset;
        // `system_profiler` reads in a fresh process (#1136).
        let connected = device.connected || info.connected
        return BluetoothDevice(
            id: device.id,
            address: device.address ?? info.address,
            name: device.name.isEmpty ? info.name : device.name,
            icon: icon,
            connected: connected,
            battery: connected ? (info.battery.isEmpty ? device.battery : info.battery) : "",
            batteryDetail: connected ? (info.batteryDetail.isEmpty ? device.batteryDetail : info.batteryDetail) : "",
            level: connected ? (info.level ?? device.level) : nil,
            lastUsed: device.lastUsed ?? info.lastUsed
        )
    }

    private static func effectiveLastUsed(_ device: BluetoothDevice, recentOrder: [String: Double]) -> Double? {
        switch (device.lastUsed, recentOrder[device.id]) {
        case let (a?, b?): max(a, b)
        case let (a?, nil): a
        case let (nil, b?): b
        case (nil, nil): nil
        }
    }
}

/// Connects or disconnects one paired Bluetooth device at a time from the Quick toggles' Bluetooth card.
struct BluetoothConnection: StateMachine, Equatable {
    enum Action: Equatable, Sendable {
        case connect
        case disconnect
    }

    enum Mode: Equatable {
        case idle
        case pending(id: String, name: String, action: Action)
        case failed(id: String, action: Action, message: String)
    }

    enum Event: Equatable {
        case toggle(BluetoothDevice)
        case succeeded(operation: UInt64, id: String, connected: Bool)
        case failed(operation: UInt64, id: String, message: String)
        case denied(operation: UInt64)
        case reconcile([BluetoothDevice])
        /// The `bluetooth` provider's devices changed.
        case providerRead([BluetoothDevice])
        case holdExpired(operation: UInt64, id: String)
        /// The popup closed.
        case closed
        case cleared
    }

    enum Effect: Equatable {
        case connect(operation: UInt64, id: String, address: String, name: String)
        case disconnect(operation: UInt64, id: String, address: String, name: String)
        case applySuccess(id: String, connected: Bool)
        case refreshPaired
        /// Sends `.holdExpired` once the provider has had time to read the device again.
        case expireHold(operation: UInt64, id: String)
    }

    private(set) var mode = Mode.idle
    private var nextOperation: UInt64 = 0
    private var activeOperation: UInt64?
    /// Tracks the in-flight worker past `.cleared` so power-off never allows overlapping native calls.
    private var runningOperation: UInt64?
    private var runningDeviceID: String?
    /// The state a device was just connected or disconnected to, by the operation that did it.
    private struct Hold: Equatable {
        let operation: UInt64
        let connected: Bool
    }
    /// A provider reading that started before a change still shows the old state, so the new one holds until a
    /// reading agrees or it expires, even across a closed popup.
    private var holds: [String: Hold] = [:]

    var isBusy: Bool { runningOperation != nil }
    var settled: [String: Bool] { holds.mapValues(\.connected) }

    static func failureMessage(_ action: Action, name: String) -> String {
        switch action {
        case .connect: "Couldn’t connect to \(name). Make sure it’s turned on and in range."
        case .disconnect: "Couldn’t disconnect \(name)."
        }
    }

    /// Whether a fresh `bluetooth` provider reading shows the device in the requested state, or doesn't list it at all.
    static func reading(_ devices: [BluetoothDevice], confirms connected: Bool, for id: String) -> Bool {
        let rows = devices.filter { $0.id == id }
        return rows.isEmpty || rows.contains { $0.connected == connected }
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case let .toggle(device):
            if runningOperation != nil { return [] }
            let action: Action = device.connected ? .disconnect : .connect
            guard let address = device.address, !address.isEmpty else {
                mode = .failed(id: device.id, action: action, message: "This device has no Bluetooth address.")
                return []
            }
            nextOperation &+= 1
            activeOperation = nextOperation
            runningOperation = nextOperation
            runningDeviceID = device.id
            mode = .pending(id: device.id, name: device.name, action: action)
            return action == .disconnect
                ? [.disconnect(operation: nextOperation, id: device.id, address: address, name: device.name)]
                : [.connect(operation: nextOperation, id: device.id, address: address, name: device.name)]
        case let .succeeded(operation, id, connected):
            if runningOperation == operation, runningDeviceID == id {
                runningOperation = nil
                runningDeviceID = nil
            }
            guard activeOperation == operation, case let .pending(pendingID, _, _) = mode, pendingID == id else { return [] }
            activeOperation = nil
            mode = .idle
            holds[id] = Hold(operation: operation, connected: connected)
            return [.applySuccess(id: id, connected: connected), .expireHold(operation: operation, id: id)]
        case let .failed(operation, id, message):
            if runningOperation == operation, runningDeviceID == id {
                runningOperation = nil
                runningDeviceID = nil
            }
            guard activeOperation == operation, case let .pending(pendingID, _, action) = mode, pendingID == id else { return [] }
            activeOperation = nil
            mode = .failed(id: id, action: action, message: message)
            return [.refreshPaired]
        case let .denied(operation):
            if runningOperation == operation {
                runningOperation = nil
                runningDeviceID = nil
            }
            if activeOperation == operation {
                activeOperation = nil
                mode = .idle
            }
            return []
        case let .reconcile(devices):
            guard case let .failed(failedID, action, _) = mode,
                  let device = devices.first(where: { $0.id == failedID }),
                  (action == .connect && device.connected) || (action == .disconnect && !device.connected) else {
                return []
            }
            mode = .idle
            return []
        case let .providerRead(devices):
            for (id, hold) in holds where Self.reading(devices, confirms: hold.connected, for: id) {
                holds[id] = nil
            }
            return []
        case let .holdExpired(operation, id):
            if holds[id]?.operation == operation { holds[id] = nil }
            return []
        case .closed:
            if case .failed = mode { mode = .idle }
            return []
        case .cleared:
            activeOperation = nil
            mode = .idle
            holds = [:]
            return []
        }
    }
}
