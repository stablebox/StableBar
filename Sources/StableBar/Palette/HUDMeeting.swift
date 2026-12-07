import AppKit
import EventKit
import os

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
    @ObservationIgnored private var machine = HUDMeetingStateMachine()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let reader = HUDMeetingReader()

    func watch(_ watches: Bool) {
        perform(machine.handle(.watch(watches)))
    }

    /// Reads `calendars`, by title, or every one when empty.
    func read(_ calendars: [String]) {
        perform(machine.handle(.calendars(calendars)))
    }

    private func perform(_ effects: [HUDMeetingStateMachine.Effect]) {
        for effect in effects {
            switch effect {
            case .stop:
                task?.cancel()
                task = nil
                meeting = nil
            case let .start(calendars):
                task = Task { [weak self, reader] in
                    while !Task.isCancelled {
                        let found = await reader.meeting(calendars: calendars, at: Date())
                        guard !Task.isCancelled else { return }
                        if let self, found != self.meeting { self.meeting = found }
                        // The countdown counts in minutes.
                        try? await Task.sleep(for: .seconds(15))
                    }
                }
            }
        }
    }

    /// The calendars the bar's calendar widgets read: every one when one of them names none, or without one, as a calendar
    /// widget added to the bar would.
    static func calendars(in configuration: Configuration) -> [String] {
        let named = configuration.activeProviders.compactMap { configuration.providers[$0] }
            .filter { $0.type == DataSourceType.calendar.name }.map(\.calendars)
        return named.contains(where: \.isEmpty) ? [] : Set(named.joined()).sorted()
    }
}

/// Reads the calendars through `BlockingWork`, since a read of a busy calendar can take a while, one read at a time. The
/// store, slow to make, is made there too, by the first read.
private final class HUDMeetingReader: Sendable {
    private let store = OSAllocatedUnfairLock<EKEventStore?>(uncheckedState: nil)

    func meeting(calendars: [String], at now: Date) async -> HUDMeeting.Meeting? {
        let store = store
        return (try? await BlockingWork.run {
            store.withLockUnchecked { store in
                let events = store ?? EKEventStore()
                store = events
                return Self.meeting(in: events, calendars: calendars, at: now)
            }
        }) ?? nil
    }

    private static func meeting(in store: EKEventStore, calendars: [String], at now: Date) -> HUDMeeting.Meeting? {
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
