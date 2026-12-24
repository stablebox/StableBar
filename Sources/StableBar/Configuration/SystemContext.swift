import AppKit
import CoreWLAN
import IOKit.ps

@MainActor
final class SystemContext {
    private struct Privacy: Equatable, Sendable {
        var camera: Bool
        var microphone: Bool
    }

    private struct SlowState: Equatable, Sendable {
        var wifi: String?
        /// Nil when the read failed, so the next refresh reads again instead of taking both as off.
        var privacy: Privacy?
    }

    /// What a watch read in the background: a `wifi` of nil wasn't read, a `.some(nil)` is no network.
    private struct WatchedReads {
        var wifi: String??
        var privacy: Privacy?
    }

    private var powerSource: CFRunLoopSource?
    private var appearanceObserver: NSObjectProtocol?
    private let wifi = WiFiMonitor(monitorLinkQuality: false)
    private let privacy = PrivacyMonitor()
    private var watchesWiFi = false
    private var watchesPrivacy = false
    /// What the watch last read, so a refresh between changes doesn't read CoreWLAN, CoreAudio and CoreMediaIO on the
    /// main thread again; nil before its first read.
    private var lastSlow: SlowState?
    private var slowTask: Task<Void, Never>?
    private var slowPending = false
    /// Counts changes to what's watched, so a read that started before one neither publishes nor clears a newer task.
    private var slowGeneration = 0
    /// The app's watch, whose reads every `current(checking:)` reuses. Another watch, such as Settings', keeps its
    /// reads to itself, so it can't replace the app's reading with an older one.
    private static weak var shared: SystemContext?
    private let clock: DayClockWatch
    let changed: () -> Void

    init(sharesReads: Bool = false, changed: @escaping () -> Void) {
        self.changed = changed
        clock = DayClockWatch(changed: changed)
        if sharesReads { Self.shared = self }
    }

    /// The Mac's state. The Wi-Fi network, camera and microphone are read only when a profile in `profiles` checks
    /// them. Without Location access, macOS gives no network name, so a Wi-Fi condition never matches.
    static func current(checking profiles: [ConfigurationProfile] = []) -> ConfigurationContext {
        current(checking: profiles, reads: shared?.watchedReads ?? WatchedReads())
    }

    /// The Mac's state, reusing what this watch read.
    func context(checking profiles: [ConfigurationProfile]) -> ConfigurationContext {
        Self.current(checking: profiles, reads: watchedReads)
    }

    private var watchedReads: WatchedReads {
        guard let lastSlow else { return WatchedReads() }
        return WatchedReads(wifi: watchesWiFi ? .some(lastSlow.wifi) : nil, privacy: watchesPrivacy ? lastSlow.privacy : nil)
    }

    private static func current(checking profiles: [ConfigurationProfile], reads: WatchedReads) -> ConfigurationContext {
        let power = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        var context = ConfigurationContext(
            appearance: NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? "dark" : "light",
            onBattery: IOPSGetProvidingPowerSourceType(power).takeUnretainedValue() as String == kIOPSBatteryPowerValue,
            displayCount: NSScreen.screens.count,
            externalDisplay: NSScreen.screens.contains { !BarDisplay(screen: $0).isBuiltIn },
            displays: NSScreen.screens.map(\.localizedName),
            app: NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "",
            clock: DayClock(at: Date()))
        let checks = checks(profiles)
        if checks.wifi { context.wifi = (reads.wifi ?? wifiNetwork()) ?? "" }
        if checks.privacy, let privacy = reads.privacy ?? readPrivacy(PrivacyMonitor()) {
            context.camera = privacy.camera
            context.microphone = privacy.microphone
        }
        return context
    }

    private nonisolated static func readPrivacy(_ monitor: PrivacyMonitor) -> Privacy? {
        guard let fields = try? monitor.read().fields else { return nil }
        return Privacy(camera: fields["camera"] == "true", microphone: fields["microphone"] == "true")
    }

    /// The Wi-Fi network's name, as the `wifi` provider reads it, without asking for Location access.
    nonisolated static func wifiNetwork() -> String? {
        CWWiFiClient.shared().interface()?.ssid()
    }

    private static func checks(_ profiles: [ConfigurationProfile]) -> (wifi: Bool, privacy: Bool) {
        let conditions = profiles.compactMap(\.when)
        return (conditions.contains { $0.wifi != nil }, conditions.contains { $0.camera != nil || $0.microphone != nil })
    }

    func start() {
        appearanceObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.changed() }
            }
        powerSource = IOPSNotificationCreateRunLoopSource({ context in
            MainActor.assumeIsolated {
                Unmanaged<SystemContext>.fromOpaque(context!).takeUnretainedValue().changed()
            }
        }, Unmanaged.passUnretained(self).toOpaque()).takeRetainedValue()
        CFRunLoopAddSource(CFRunLoopGetMain(), powerSource, .commonModes)
    }

    /// Watches the Wi-Fi network, camera, microphone and time while `profiles` check them. A watch that starts reads them
    /// once the reload that called this is done.
    func watch(_ profiles: [ConfigurationProfile]) {
        clock.watch(profiles.compactMap(\.when?.time))
        let checks = Self.checks(profiles)
        guard checks.wifi != watchesWiFi || checks.privacy != watchesPrivacy else { return }
        let slowChanged: @Sendable () -> Void = { [weak self] in MainActor.assumeIsolated { self?.scheduleSlowCheck() } }
        if checks.wifi != watchesWiFi {
            if checks.wifi { watchesWiFi = (try? wifi.start(changed: slowChanged)) != nil } else { wifi.stop(); watchesWiFi = false }
        }
        if checks.privacy != watchesPrivacy {
            if checks.privacy { watchesPrivacy = (try? privacy.start(changed: slowChanged)) != nil } else { privacy.stop(); watchesPrivacy = false }
        }
        forgetSlowReads()
        scheduleSlowCheck()
        // A check whose monitor didn't start has no background read, so a refresh reads it once the reload is done.
        if (checks.wifi && !watchesWiFi) || (checks.privacy && !watchesPrivacy) {
            DispatchQueue.main.async { [weak self] in self?.changed() }
        }
    }

    /// Drops what was read for the previous watch and the read still running for it.
    private func forgetSlowReads() {
        slowGeneration += 1
        slowTask?.cancel()
        slowTask = nil
        slowPending = false
        lastSlow = nil
    }

    private func scheduleSlowCheck() {
        guard watchesWiFi || watchesPrivacy else { return }
        if slowTask != nil {
            slowPending = true
            return
        }
        slowPending = false
        let generation = slowGeneration
        slowTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.slowGeneration == generation {
                let readWiFi = self.watchesWiFi
                let readPrivacy = self.watchesPrivacy ? self.privacy : nil
                let next = try? await BlockingWork.run {
                    SlowState(wifi: readWiFi ? Self.wifiNetwork() : nil, privacy: readPrivacy.flatMap(Self.readPrivacy))
                }
                guard !Task.isCancelled, self.slowGeneration == generation else { break }
                if let next, next != self.lastSlow {
                    self.lastSlow = next
                    self.changed()
                }
                if !self.slowPending { break }
                self.slowPending = false
            }
            if let self, self.slowGeneration == generation { self.slowTask = nil }
        }
    }

    func stop() {
        if let powerSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), powerSource, .commonModes) }
        if let appearanceObserver { DistributedNotificationCenter.default().removeObserver(appearanceObserver) }
        powerSource = nil
        appearanceObserver = nil
        forgetSlowReads()
        wifi.stop()
        privacy.stop()
        clock.watch([])
        watchesWiFi = false
        watchesPrivacy = false
    }
}
