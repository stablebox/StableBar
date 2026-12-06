import AppKit
import EventKit

/// The meeting going on, or the next one within the hour, for the contextual HUD's `meeting` countdown. It reads the
/// calendars the calendar widgets read, and shows nothing without access to them, which those widgets ask for.
@MainActor @Observable
final class HUDMeeting {
    struct Meeting: Equatable {
        let title: String
        /// Such as `in 5m` or `12m left`.
        let countdown: String
        let live: Bool
        let link: URL?
    }

    private(set) var meeting: Meeting?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private lazy var store = EKEventStore()

    func watch(_ watches: Bool) {
        guard watches != (task != nil) else { return }
        task?.cancel()
        task = nil
        guard watches else {
            meeting = nil
            return
        }
        task = Task { [weak self] in
            while !Task.isCancelled {
                self?.read()
                // The countdown counts in minutes.
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    private func read() {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
            if meeting != nil { meeting = nil }
            return
        }
        let now = Date()
        let events = store.events(matching: store.predicateForEvents(withStart: now.addingTimeInterval(-12 * 3600),
                                                                     end: now.addingTimeInterval(3600), calendars: nil))
            .filter { !$0.isAllDay && $0.endDate > now }
            .sorted { $0.startDate < $1.startDate }
        // The meeting that began last among those going on, as a call that runs over gives way to the next.
        let next = events.last { $0.startDate <= now } ?? events.first
        let found = next.map { event in
            let countdown = meetingCountdown(start: event.startDate, end: event.endDate, at: now, soon: 15, now: 1)
            let live = countdown.phase == "live"
            let link = meetingLink([event.url?.absoluteString, event.location, event.notes].compactMap { $0 }).flatMap(URL.init(string:))
            return Meeting(title: event.title ?? "Meeting", countdown: meetingCountdownText(minutes: countdown.minutes, live: live),
                           live: live, link: link)
        }
        if found != meeting { meeting = found }
    }
}
