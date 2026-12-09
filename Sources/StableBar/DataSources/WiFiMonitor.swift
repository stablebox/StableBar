import CoreLocation
import CoreWLAN
import Foundation
import os

/// The default Wi-Fi interface as CoreWLAN reports it.
struct WiFiState: Equatable, Sendable {
    var interface: String
    /// Nil without a network, or without Location access.
    var ssid: String?
    var power: Bool
    /// dBm; nil without a network.
    var rssi: Int?
}

/// The default Wi-Fi interface from CoreWLAN, whose client reports when the network, the link, its
/// quality or the power changes. Since macOS 14, CoreWLAN gives the network's name only to apps
/// allowed to use Location Services, so the first read asks for that access.
final class WiFiMonitor: NSObject, ChangeMonitor, CWEventDelegate, CLLocationManagerDelegate, @unchecked Sendable {
    private struct ReadCache: Sendable {
        var lastRSSI: Int?
        var state: WiFiState?
        var access: CLAuthorizationStatus?
        var needsFullRead = true
        var generation: UInt64 = 0
        var rssiVersion: UInt64 = 0
    }

    // `start` and `stop` run on the main actor; `read` can run on PushSource's background queue so
    // CoreWLAN's synchronous XPC calls don't stall bar animations.
    var readsOffMainActor: Bool { true }
    private let monitorLinkQuality: Bool
    private let client = CWWiFiClient()
    private let relay = MainQueueRelay()
    private let cache = OSAllocatedUnfairLock(initialState: ReadCache())
    private lazy var location: CLLocationManager = {
        let manager = CLLocationManager()
        manager.delegate = self
        Self.access.requestWhenInUseAuthorization()
        return manager
    }()
    /// Follows Location access without asking for it, for callers that only read the network's name: macOS gives the
    /// name only with that access, so a change of access changes what they read.
    private lazy var accessObserver: CLLocationManager = {
        let manager = CLLocationManager()
        manager.delegate = self
        return manager
    }()
    /// Asks for Location access and lives as long as the app: macOS withdraws its prompt when the manager that asked
    /// goes away, and a monitor goes away whenever its provider stops, such as when the Quick toggles panel closes.
    nonisolated(unsafe) private static let access = CLLocationManager()

    /// Callers that only check the network name (`AutopilotSensors`, `SystemContext`) pass
    /// `monitorLinkQuality: false` so RSSI and transmit-rate fluctuations don't wake them.
    init(monitorLinkQuality: Bool = true) {
        self.monitorLinkQuality = monitorLinkQuality
        super.init()
    }

    deinit { stop() }

    func invalidateCache() {
        cache.withLock {
            $0.generation &+= 1
            $0.needsFullRead = true
        }
    }

    /// Seeds cached Wi-Fi state for tests without talking to CoreWLAN.
    func seedCacheForTesting(state: WiFiState, access: CLAuthorizationStatus) {
        cache.withLock {
            $0.generation &+= 1
            $0.state = state
            $0.lastRSSI = state.rssi ?? 0
            $0.access = access
            $0.needsFullRead = false
        }
    }

    func read() throws -> ScriptOutput {
        // RSSI-only updates carry the new value in the delegate callback, so reuse the cached SSID/power
        // without making synchronous XPC calls to airportd.
        let snapshot = cache.withLock { state -> (cached: (WiFiState, CLAuthorizationStatus)?, generation: UInt64, rssiVersion: UInt64, access: CLAuthorizationStatus?) in
            if !state.needsFullRead, let wifi = state.state, let access = state.access {
                return ((wifi, access), state.generation, state.rssiVersion, access)
            }
            return (nil, state.generation, state.rssiVersion, state.access)
        }
        if let cached = snapshot.cached {
            return Self.output(cached.0, access: cached.1)
        }
        guard let interface = client.interface(), let name = interface.interfaceName else {
            throw CommandFailure(message: "This Mac has no Wi-Fi interface.")
        }
        // CoreWLAN reports an RSSI of 0 while the interface isn't on a network.
        let rssi = interface.rssiValue()
        let access = snapshot.access ?? location.authorizationStatus
        let wifiState = WiFiState(interface: name, ssid: interface.ssid(), power: interface.powerOn(), rssi: rssi == 0 ? nil : rssi)
        let committed = cache.withLock { state -> WiFiState in
            // Only commit the cache if no invalidation arrived while the full XPC read was in flight.
            guard state.generation == snapshot.generation else { return wifiState }
            var merged = wifiState
            if state.rssiVersion == snapshot.rssiVersion {
                state.lastRSSI = rssi
            } else {
                // Keep a newer RSSI callback that arrived while this full read was in flight.
                merged.rssi = state.lastRSSI.flatMap { $0 == 0 ? nil : $0 }
            }
            state.state = merged
            state.access = access
            state.needsFullRead = false
            return merged
        }
        return Self.output(committed, access: access)
    }

    /// The output for `state` with Location access `access`. `values.signal` is 0 at -100 dBm and
    /// below, and 1 at -50 dBm and above.
    static func output(_ state: WiFiState, access: CLAuthorizationStatus) -> ScriptOutput {
        var fields = ["ssid": state.ssid ?? "", "interface": state.interface, "power": state.power ? "on" : "off",
                      "access": access == .authorizedAlways ? "granted" : access == .notDetermined ? "notDetermined" : "denied"]
        if let rssi = state.rssi { fields["rssi"] = String(rssi) }
        let signal = state.rssi.map { min(1, max(0, Double($0 + 100) / 50)) } ?? 0
        return ScriptOutput(text: state.ssid ?? "", icon: state.power ? "wifi" : "wifi.slash", fields: fields,
                            values: ["signal": signal, "power": state.power ? 1 : 0])
    }

    func start(changed: @escaping @Sendable () -> Void) throws {
        stop()
        // On the main actor, where the managers deliver their changes. Access is asked for only on a Mac with Wi-Fi.
        if !monitorLinkQuality {
            _ = accessObserver
        } else if client.interface() != nil {
            let status = location.authorizationStatus
            cache.withLock { $0.access = status }
        }
        relay.start(changed)
        client.delegate = self
        var events: [CWEventType] = [.ssidDidChange, .linkDidChange, .powerDidChange]
        if monitorLinkQuality { events.append(.linkQualityDidChange) }
        do {
            for event in events {
                try client.startMonitoringEvent(with: event)
            }
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        relay.stop()
        cache.withLock { state in
            state.generation &+= 1
            state.lastRSSI = nil
            state.state = nil
            state.needsFullRead = true
        }
        try? client.stopMonitoringAllEvents()
    }

    func ssidDidChangeForWiFiInterface(withName interfaceName: String) {
        cache.withLock {
            $0.generation &+= 1
            $0.lastRSSI = nil
            $0.needsFullRead = true
        }
        relay.notify()
    }
    func linkDidChangeForWiFiInterface(withName interfaceName: String) {
        cache.withLock {
            $0.generation &+= 1
            $0.lastRSSI = nil
            $0.needsFullRead = true
        }
        relay.notify()
    }
    func linkQualityDidChangeForWiFiInterface(withName interfaceName: String, rssi: Int, transmitRate: Double) {
        guard linkQualityChanged(rssi: rssi) else { return }
        relay.notify()
    }

    /// Whether a link quality change needs a read: `WiFiState` reports only the RSSI, so transmit-rate jitter doesn't.
    func linkQualityChanged(rssi: Int) -> Bool {
        cache.withLock { state in
            guard state.lastRSSI != rssi else { return false }
            state.lastRSSI = rssi
            state.rssiVersion &+= 1
            if state.state != nil {
                state.state?.rssi = rssi == 0 ? nil : rssi
            }
            return true
        }
    }
    func powerStateDidChangeForWiFiInterface(withName interfaceName: String) {
        cache.withLock {
            $0.generation &+= 1
            $0.lastRSSI = nil
            $0.needsFullRead = true
        }
        relay.notify()
    }
    /// Reads again once access is granted, to show the network's name.
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        cache.withLock {
            $0.generation &+= 1
            $0.access = status
            $0.needsFullRead = true
        }
        relay.notify()
    }
}
