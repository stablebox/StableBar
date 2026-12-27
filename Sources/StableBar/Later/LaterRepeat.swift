import Foundation

/// How often something comes back.
struct LaterRepeat: Codable, Equatable, Sendable {
    enum Unit: String, Codable, Sendable {
        /// For a timer, which starts over once it's done.
        case second
        case day, week, month, year

        fileprivate var component: Calendar.Component {
            switch self {
            case .second: .second
            case .day: .day
            case .week: .weekOfYear
            case .month: .month
            case .year: .year
            }
        }
    }

    var every = 1
    var unit: Unit
    /// The days of a weekly one, 1 for Sunday, unless it's only the day it started on.
    var weekdays: [Int] = []

    static let onWeekdays = LaterRepeat(unit: .week, weekdays: [2, 3, 4, 5, 6])
    static let onWeekends = LaterRepeat(unit: .week, weekdays: [7, 1])

    /// The first time after `date`. Times are counted from `first`, so one on the 31st comes back to the 31st after
    /// February, and every other Monday and Thursday are in the same week. Weeks start on Monday, which keeps a weekend whole.
    func next(after date: Date, from first: Date, calendar: Calendar = .autoupdatingCurrent) -> Date {
        let weekday = calendar.component(.weekday, from: first)
        let starts = weekdays.isEmpty ? [first] : weekdays.map { calendar.date(byAdding: .day, value: ($0 + 5) % 7 - (weekday + 5) % 7, to: first)! }
        return starts.map { start in
            var count = max(calendar.dateComponents([unit.component], from: start, to: date).value(for: unit.component)! / every, 0)
            while true {
                let next = calendar.date(byAdding: unit.component, value: count * every, to: start)!
                if next > date, next >= first { return next }
                count += 1
            }
        }.min()!
    }
}
