import Foundation

/// Moves a time earlier or later as it's dragged, scrolled or nudged with the arrow keys.
enum LaterTimeStep {
    enum Size: Equatable, Sendable {
        /// 15 minutes; for a timer, more the longer it is.
        case normal
        /// With Shift: an hour, or a minute of a timer.
        case shift
        /// With Option: a day, or an hour of a timer.
        case option
    }

    /// `when` moved by `steps`, and whether that ran into the earliest or the latest time it can have. Something without a
    /// time gets the next quarter hour, and nil when it's moved earlier. The latest is a day for a timer and a year for a
    /// reminder, or what was typed when that's later.
    static func nudge(_ when: LaterReading.When?, by steps: Int, size: Size = .normal, now: Date,
                      calendar: Calendar = .autoupdatingCurrent) -> (when: LaterReading.When, hitsEnd: Bool)? {
        switch when {
        case nil:
            guard steps > 0 else { return nil }
            let first = roundedUp(now.addingTimeInterval(15 * 60), to: 15, calendar: calendar)
            return steps == 1 ? (.at(first), false) : nudge(.at(first), by: steps - 1, size: size, now: now, calendar: calendar)
        case var .after(seconds):
            let longest = max(seconds, 86400)
            for _ in 0..<abs(steps) {
                let step = timerStep(seconds, up: steps > 0, size: size)
                seconds = steps > 0 ? (seconds / step).rounded(.down) * step + step : (seconds / step).rounded(.up) * step - step
            }
            let clamped = min(max(seconds, 60), longest)
            return (.after(clamped), clamped != seconds)
        case let .at(date):
            let moved = switch size {
            case .option: calendar.date(byAdding: .day, value: steps, to: date)!
            case .shift: calendar.date(byAdding: .hour, value: steps, to: date)!
            case .normal: roundedUp(date, to: 15, calendar: calendar).addingTimeInterval(
                    Double(steps - (steps > 0 && calendar.component(.minute, from: date) % 15 != 0 ? 1 : 0)) * 15 * 60)
            }
            let clamped = min(max(moved, roundedUp(now.addingTimeInterval(5 * 60), to: 5, calendar: calendar)),
                              max(date, calendar.date(byAdding: .year, value: 1, to: now)!))
            return (.at(clamped), clamped != moved)
        }
    }

    private static func timerStep(_ seconds: TimeInterval, up: Bool, size: Size) -> TimeInterval {
        /// Whether a step from `seconds` stays under `limit`; one down from it does.
        func under(_ limit: TimeInterval) -> Bool { up ? seconds < limit : seconds <= limit }
        return switch size {
        case .option: 3600
        case .shift: 60
        case .normal: under(300) ? 60 : under(3600) ? 300 : under(4 * 3600) ? 900 : 1800
        }
    }

    /// The start of `date`'s minute, moved on to a multiple of `minutes`, such as 15:15 or 15:30.
    private static func roundedUp(_ date: Date, to minutes: Int, calendar: Calendar) -> Date {
        let start = calendar.dateInterval(of: .minute, for: date)!.start
        let past = calendar.component(.minute, from: start) % minutes
        return start.addingTimeInterval(Double((minutes - past) % minutes) * 60)
    }
}
