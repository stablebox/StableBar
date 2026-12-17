import Foundation
import Testing
@testable import StableBar

private let utc = TimeZone(identifier: "UTC")!

private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = utc
    return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
}

private func us() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.firstWeekday = 1
    calendar.minimumDaysInFirstWeek = 1
    return calendar
}

@Test func isoWeeksNumberEachRowAcrossTheYearBoundary() {
    let iso = Calendar(identifier: .iso8601)
    let december = ClockMonth(date: day(2026, 12, 17), offset: 0, calendar: iso, timeZone: utc)
    // 2026 starts on a Thursday, so it has an ISO week 53, which runs into January 2027.
    #expect(december.weeks == [49, 50, 51, 52, 53, nil])
    #expect(december.currentWeekRow == 2)
    let january = ClockMonth(date: day(2026, 12, 17), offset: 1, calendar: iso, timeZone: utc)
    #expect(january.weeks == [53, 1, 2, 3, 4, nil])
    #expect(january.currentWeekRow == nil)
}

@Test func weeksFollowTheCalendarsOwnRule() {
    let january = ClockMonth(date: day(2027, 1, 1), offset: 0, calendar: us(), timeZone: utc)
    // A Sunday start with week 1 holding 1 January, as in the US: Friday the 1st puts the 31st in a sixth row.
    #expect(january.weeks == [1, 2, 3, 4, 5, 6])
    #expect(january.currentWeekRow == 0)
}

@Test func theCurrentWeekIsMarkedInTheNextMonthToo() {
    let iso = Calendar(identifier: .iso8601)
    // Thursday 29 October 2026 is in week 44, which ends on Sunday 1 November.
    let november = ClockMonth(date: day(2026, 10, 29), offset: 1, calendar: iso, timeZone: utc)
    #expect(november.weeks.first == 44)
    #expect(november.currentWeekRow == 0)
    let october = ClockMonth(date: day(2026, 10, 29), offset: 0, calendar: iso, timeZone: utc)
    #expect(october.currentWeekRow == 4)
}

@Test func aWeekEndingWithItsMonthMarksNoRowInTheNext() {
    // Week 4 of 2027 ends on Sunday 31 January, and February starts a week of its own.
    #expect(ClockMonth(date: day(2027, 1, 28), offset: 1, calendar: Calendar(identifier: .iso8601), timeZone: utc).currentWeekRow == nil)
    #expect(ClockMonth(date: day(2026, 10, 28), offset: 1, calendar: us(), timeZone: utc).currentWeekRow == nil)
}

@Test func clockWidgetsOptIntoWeekNumbers() throws {
    let plain = try JSONDecoder().decode(WidgetConfiguration.self, from: Data(#"{"id":"c","type":"clock","position":"right"}"#.utf8))
    #expect(!plain.weekNumbers)
    let numbered = try JSONDecoder().decode(WidgetConfiguration.self,
                                            from: Data(#"{"id":"c","type":"clock","position":"right","weekNumbers":true}"#.utf8))
    #expect(numbered.weekNumbers)
    guard case let .essentials(kind, _, weekNumbers) = EssentialsPopup.clock.popup(timeZone: nil, weekNumbers: true).layout.content else {
        Issue.record("The clock's popup isn't its details")
        return
    }
    #expect(kind == .clock)
    #expect(weekNumbers)
}
