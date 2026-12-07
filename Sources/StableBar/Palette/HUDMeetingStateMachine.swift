/// Whether the contextual HUD's meeting countdown reads the calendars, and which: another choice of calendars starts the
/// read again, so a meeting from a calendar left out doesn't stay.
struct HUDMeetingStateMachine: StateMachine {
    enum Mode: Equatable {
        case off, watching
    }

    enum Event {
        case watch(Bool)
        /// The calendars to read, by title, or every one when empty.
        case calendars([String])
    }

    enum Effect: Equatable {
        /// Drops the meeting shown and stops reading.
        case stop
        case start([String])
    }

    private(set) var mode = Mode.off
    private(set) var calendars: [String] = []

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case let .watch(watches):
            guard watches != (mode == .watching) else { return [] }
            mode = watches ? .watching : .off
            return watches ? [.start(calendars)] : [.stop]
        case let .calendars(calendars):
            guard calendars != self.calendars else { return [] }
            self.calendars = calendars
            return mode == .watching ? [.stop, .start(calendars)] : []
        }
    }
}
