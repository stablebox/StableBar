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

    /// The screen is shared, as the person said with `StableBar --sharing on`.
    var screenSharing = false
    /// The apps that make calls, the first of which runs while the microphone or camera is in use.
    var callApps = DuckingRule.callApps
    private let changed: @MainActor () -> Void
    private var needs = Needs()
    private let privacy = PrivacyMonitor()
    private let power = PowerMonitor()
    private let wifi = WiFiMonitor()
    private var displayObserver: NSObjectProtocol?
    private var appObserver: NSObjectProtocol?
    private var meetingTask: Task<Void, Never>?
    private var meeting = false

    init(changed: @escaping @MainActor () -> Void) { self.changed = changed }

    func watch(_ needs: Needs) {
        guard needs != self.needs else { return }
        let relay: @Sendable () -> Void = { [weak self] in MainActor.assumeIsolated { self?.changed() } }
        if needs.privacy != self.needs.privacy {
            if needs.privacy { try? privacy.start(changed: relay) } else { privacy.stop() }
        }
        if needs.power != self.needs.power {
            if needs.power { try? power.start(changed: relay) } else { power.stop() }
        }
        if needs.wifi != self.needs.wifi {
            if needs.wifi { try? wifi.start(changed: relay) } else { wifi.stop() }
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
        if needs.wifi { facts.wifi = SystemContext.wifiNetwork() }
        if needs.privacy, let fields = try? privacy.read().fields {
            facts.camera = fields["camera"] == "true"
            facts.microphone = fields["microphone"] == "true"
        }
        if facts.microphone || facts.camera { facts.callApp = callApp(front: facts.frontApp) }
        return facts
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
