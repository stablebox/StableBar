import AppKit
import CoreWLAN
import IOKit.ps

@MainActor
final class SystemContext {
    private struct SlowState: Equatable, Sendable {
        var wifi: String?
        var camera = false
        var microphone = false
    }

    private var powerSource: CFRunLoopSource?
    private var appearanceObserver: NSObjectProtocol?
    private let wifi = WiFiMonitor(monitorLinkQuality: false)
    private let privacy = PrivacyMonitor()
    private var watchesWiFi = false
    private var watchesPrivacy = false
    private var lastSlow: SlowState?
    private var slowTask: Task<Void, Never>?
    private var slowPending = false
    /// Counts changes to what's watched, so a read that started before one neither publishes nor clears a newer task.
    private var slowGeneration = 0
    /// What the watch last read, so a refresh between changes doesn't read CoreWLAN, CoreAudio and CoreMediaIO on the
    /// main thread again; nil while that isn't watched or before its first read.
    private static var watchedWiFi: String??
    private static var watchedPrivacy: (camera: Bool, microphone: Bool)?
    let changed: () -> Void

    init(changed: @escaping () -> Void) { self.changed = changed }

    /// The Mac's state. The Wi-Fi network, camera and microphone are read only when a profile in `profiles` checks
    /// them. Without Location access, macOS gives no network name, so a Wi-Fi condition never matches.
    static func current(checking profiles: [ConfigurationProfile] = []) -> ConfigurationContext {
        let power = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        var context = ConfigurationContext(
            appearance: NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? "dark" : "light",
            onBattery: IOPSGetProvidingPowerSourceType(power).takeUnretainedValue() as String == kIOPSBatteryPowerValue,
            displayCount: NSScreen.screens.count,
            externalDisplay: NSScreen.screens.contains { !BarDisplay(screen: $0).isBuiltIn },
            displays: NSScreen.screens.map(\.localizedName),
            app: NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")
        let checks = checks(profiles)
        if checks.wifi { context.wifi = (watchedWiFi ?? wifiNetwork()) ?? "" }
        if checks.privacy {
            if let watched = watchedPrivacy {
                context.camera = watched.camera
                context.microphone = watched.microphone
            } else if let fields = try? PrivacyMonitor().read().fields {
                context.camera = fields["camera"] == "true"
                context.microphone = fields["microphone"] == "true"
            }
        }
        return context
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

    /// Watches the Wi-Fi network, camera and microphone while `profiles` check them. A watch that starts reads them
    /// once the reload that called this is done.
    func watch(_ profiles: [ConfigurationProfile]) {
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
    }

    /// Drops what was read for the previous watch and the read still running for it.
    private func forgetSlowReads() {
        slowGeneration += 1
        slowTask?.cancel()
        slowTask = nil
        slowPending = false
        lastSlow = nil
        Self.watchedWiFi = nil
        Self.watchedPrivacy = nil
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
                let next = try? await BlockingWork.run { () -> SlowState in
                    var state = SlowState()
                    if readWiFi { state.wifi = Self.wifiNetwork() }
                    if let readPrivacy, let fields = try? readPrivacy.read().fields {
                        state.camera = fields["camera"] == "true"
                        state.microphone = fields["microphone"] == "true"
                    }
                    return state
                }
                guard !Task.isCancelled, self.slowGeneration == generation else { break }
                if let next {
                    Self.watchedWiFi = readWiFi ? .some(next.wifi) : nil
                    Self.watchedPrivacy = readPrivacy == nil ? nil : (next.camera, next.microphone)
                    if next != self.lastSlow {
                        self.lastSlow = next
                        self.changed()
                    }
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
        watchesWiFi = false
        watchesPrivacy = false
    }
}
