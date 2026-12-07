import AppKit
import EventKit

/// The meeting going on, or the next one within the hour, for the contextual HUD's `meeting` countdown. It reads the
/// calendars the calendar widgets read, and shows nothing without access to them, which those widgets ask for.
@MainActor @Observable
final class HUDMeeting {
    struct Meeting: Equatable, Sendable {
        let title: String
        /// Such as `in 5m` or `12m left`.
        let countdown: String
        let live: Bool
        let link: URL?
    }

    private(set) var meeting: Meeting?
    /// The calendars to read, by title, or every one when empty. Another choice drops the meeting shown and reads again.
    @ObservationIgnored var calendars: [String] = [] {
        didSet {
            guard calendars != oldValue, task != nil else { return }
            watch(false)
            watch(true)
        }
    }
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let reader = HUDMeetingReader()

    func watch(_ watches: Bool) {
        guard watches != (task != nil) else { return }
        task?.cancel()
        task = nil
        guard watches else {
            meeting = nil
            return
        }
        task = Task { [weak self, reader] in
            while !Task.isCancelled {
                guard let calendars = self?.calendars else { return }
                let found = await reader.meeting(calendars: calendars, at: Date())
                guard !Task.isCancelled else { return }
                if let self, found != self.meeting { self.meeting = found }
                // The countdown counts in minutes.
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    /// The calendars the bar's calendar providers read: every one when a provider names none, or without a provider, as a
    /// calendar widget added to the bar would.
    static func calendars(in configuration: Configuration) -> [String] {
        let named = configuration.providers.values.filter { $0.type == DataSourceType.calendar.name }.map(\.calendars)
        return named.contains(where: \.isEmpty) ? [] : Set(named.joined()).sorted()
    }
}

/// Reads the calendars off the main actor, as `CalendarMetrics` does, since a read of a busy calendar can take a while.
private actor HUDMeetingReader {
    private lazy var store = EKEventStore()

    func meeting(calendars: [String], at now: Date) -> HUDMeeting.Meeting? {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return nil }
        let events = store.events(matching: store.predicateForEvents(withStart: now.addingTimeInterval(-12 * 3600),
                                                                     end: now.addingTimeInterval(3600), calendars: nil))
            .filter { !$0.isAllDay && $0.endDate > now && (calendars.isEmpty || calendars.contains($0.calendar.title)) }
            .sorted { $0.startDate < $1.startDate }
        // The meeting that began last among those going on, as a call that runs over gives way to the next.
        guard let event = events.last(where: { $0.startDate <= now }) ?? events.first else { return nil }
        let countdown = meetingCountdown(start: event.startDate, end: event.endDate, at: now, soon: 15, now: 1)
        let live = countdown.phase == "live"
        let link = meetingLink([event.url?.absoluteString, event.location, event.notes].compactMap { $0 }).flatMap(URL.init(string:))
        return HUDMeeting.Meeting(title: event.title ?? "Meeting", countdown: meetingCountdownText(minutes: countdown.minutes, live: live),
                                  live: live, link: link)
    }
}
