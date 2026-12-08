import AppKit
import EventKit

/// Follows what Autopilot's reflexes check, only what some reflex uses, and reads the facts on each change.
@MainActor
final class AutopilotSensors {
    /// What the reflexes check, so the rest isn't followed.
    struct Needs: Equatable {
        var privacy = false
        var power = false
        var displays = false
        var wifi = false
        var frontApp = false
        var meetings = false

        init() {}

        init(_ reflexes: [AutopilotReflex]) {
            for reflex in reflexes {
                let when = reflex.when
                let usesCallApp = reflex.actions.rewind.contains(AutopilotActions.callApp) || reflex.actions.muteApps.contains(AutopilotActions.callApp)
                privacy = privacy || when.micActive != nil || when.cameraActive != nil || when.callActive != nil || usesCallApp
                power = power || when.onBattery != nil
                displays = displays || when.externalDisplayConnected != nil
                wifi = wifi || when.watchesWiFi
                // The call app is the one in front, when it's a call app, so bringing another forward can change it.
                frontApp = frontApp || when.frontApp != nil || usesCallApp
                meetings = meetings || when.watchesMeetings
            }
        }
    }

    private struct SlowFacts: Equatable, Sendable {
        var wifi: String?
        var camera = false
        var microphone = false
        /// Whether the camera and microphone were read, so a failed read isn't kept as both off.
        var readPrivacy = false
    }

    /// The screen is shared, as the person said with `StableBar --sharing on`.
    var screenSharing = false
    /// The apps that make calls, the first of which runs while the microphone or camera is in use.
    var callApps = DuckingRule.callApps
    private let changed: @MainActor () -> Void
    private var needs = Needs()
    private let privacy = PrivacyMonitor()
    private let power = PowerMonitor()
    private let wifi = WiFiMonitor(monitorLinkQuality: false)
    private var displayObserver: NSObjectProtocol?
    private var appObserver: NSObjectProtocol?
    private var meetingTask: Task<Void, Never>?
    private var slowFacts: SlowFacts?
    private var slowReadTask: Task<Void, Never>?
    private var slowReadPending = false
    /// Counts changes to what's watched, so a read that started before one neither publishes nor clears a newer task.
    private var slowGeneration = 0
    /// Whether the monitors that keep `slowFacts` current started; without them each sense reads again.
    private var followsWiFi = false
    private var followsPrivacy = false
    private var meeting = false

    init(changed: @escaping @MainActor () -> Void) { self.changed = changed }

    func watch(_ needs: Needs) {
        guard needs != self.needs else { return }
        let relay: @Sendable () -> Void = { [weak self] in MainActor.assumeIsolated { self?.changed() } }
        let slowRelay: @Sendable () -> Void = { [weak self] in MainActor.assumeIsolated { self?.scheduleSlowRead() } }
        if needs.privacy != self.needs.privacy {
            if needs.privacy { followsPrivacy = (try? privacy.start(changed: slowRelay)) != nil } else { privacy.stop(); followsPrivacy = false }
        }
        if needs.power != self.needs.power {
            if needs.power { try? power.start(changed: relay) } else { power.stop() }
        }
        if needs.wifi != self.needs.wifi {
            if needs.wifi { followsWiFi = (try? wifi.start(changed: slowRelay)) != nil } else { wifi.stop(); followsWiFi = false }
        }
        if needs.wifi != self.needs.wifi || needs.privacy != self.needs.privacy {
            // The next sense reads what the new set watches.
            slowGeneration += 1
            slowReadTask?.cancel()
            slowReadTask = nil
            slowReadPending = false
            slowFacts = nil
        }
        if needs.displays != self.needs.displays {
            if needs.displays {
                displayObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                         object: nil, queue: .main) { _ in relay() }
            } else if let displayObserver {
                NotificationCenter.default.removeObserver(displayObserver)
                self.displayObserver = nil
            }
        }
        if needs.frontApp != self.needs.frontApp {
            let center = NSWorkspace.shared.notificationCenter
            if needs.frontApp {
                appObserver = center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { _ in relay() }
            } else if let appObserver {
                center.removeObserver(appObserver)
                self.appObserver = nil
            }
        }
        if needs.meetings != self.needs.meetings {
            meetingTask?.cancel()
            meetingTask = nil
            meeting = false
            if needs.meetings { meetingTask = Task { [weak self] in await self?.followMeetings() } }
        }
        self.needs = needs
    }

    func stop() { watch(Needs()) }

    func read() -> AutopilotFacts {
        var facts = AutopilotFacts(screenSharing: screenSharing, meeting: meeting)
        let context = SystemContext.current()
        facts.onBattery = context.onBattery
        facts.externalDisplay = context.externalDisplay
        facts.frontApp = context.app.isEmpty ? nil : context.app
        if needs.wifi || needs.privacy {
            let slow: SlowFacts
            if let cached = slowFacts {
                slow = cached
            } else {
                slow = Self.readSlowFacts(wifi: needs.wifi, privacy: needs.privacy ? privacy : nil)
                if isFollowed(slow) { slowFacts = slow }
            }
            if needs.wifi { facts.wifi = slow.wifi }
            if needs.privacy {
                facts.camera = slow.camera
                facts.microphone = slow.microphone
            }
        }
        if facts.microphone || facts.camera { facts.callApp = callApp(front: facts.frontApp) }
        return facts
    }

    private nonisolated static func readSlowFacts(wifi: Bool, privacy: PrivacyMonitor?) -> SlowFacts {
        var result = SlowFacts()
        if wifi { result.wifi = SystemContext.wifiNetwork() }
        if let privacy, let fields = try? privacy.read().fields {
            result.camera = fields["camera"] == "true"
            result.microphone = fields["microphone"] == "true"
            result.readPrivacy = true
        }
        return result
    }

    /// Whether `facts` stay current until a monitor says otherwise: every watched monitor started and every read worked.
    private func isFollowed(_ facts: SlowFacts) -> Bool {
        (!needs.wifi || followsWiFi) && (!needs.privacy || (followsPrivacy && facts.readPrivacy))
    }

    /// Reads CoreWLAN, CoreAudio and CoreMediaIO off the main thread and notifies Autopilot only
    /// when a watched fact actually changed.
    private func scheduleSlowRead() {
        guard needs.wifi || needs.privacy else { return }
        if slowReadTask != nil {
            slowReadPending = true
            return
        }
        slowReadPending = false
        let generation = slowGeneration
        slowReadTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.slowGeneration == generation {
                let watchWiFi = self.needs.wifi
                let watchPrivacy = self.needs.privacy ? self.privacy : nil
                let next = (try? await BlockingWork.run {
                    Self.readSlowFacts(wifi: watchWiFi, privacy: watchPrivacy)
                })
                guard !Task.isCancelled, self.slowGeneration == generation else { break }
                // While the microphone or camera is in use, the change can be a call app that started or quit, which
                // the facts don't hold: sense again so the call app is read anew.
                if let next, next != self.slowFacts || next.microphone || next.camera {
                    self.slowFacts = self.isFollowed(next) ? next : nil
                    self.changed()
                }
                if !self.slowReadPending { break }
                self.slowReadPending = false
            }
            if let self, self.slowGeneration == generation { self.slowReadTask = nil }
        }
    }

    /// The call app in front, or else the first that runs.
    private func callApp(front: String?) -> String? {
        if let front, callApps.contains(front) { return front }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        return callApps.first(where: running.contains)
    }

    /// Checks the calendars each minute, without asking for access: a meeting needs StableBar's calendar access, which
    /// the Calendar widget asks for.
    private func followMeetings() async {
        let reader = AutopilotCalendar()
        while !Task.isCancelled {
            let now = await reader.meetingInProgress()
            // Stopped while it read, so another task, or none, follows the meetings now.
            guard !Task.isCancelled else { return }
            if now != meeting {
                meeting = now
                changed()
            }
            try? await Task.sleep(for: .seconds(60))
        }
    }
}

/// Reads whether a meeting is on now: an event, not all day, with attendees or a link to join.
actor AutopilotCalendar {
    private lazy var store = EKEventStore()

    func meetingInProgress() -> Bool {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return false }
        let now = Date()
        let events = store.events(matching: store.predicateForEvents(withStart: now.addingTimeInterval(-12 * 3600), end: now.addingTimeInterval(60),
                                                                     calendars: nil))
        return events.contains { event in
            !event.isAllDay && event.startDate <= now && event.endDate > now
                && (event.hasAttendees || meetingLink([event.url?.absoluteString, event.location, event.notes].compactMap { $0 }) != nil)
        }
    }
}
