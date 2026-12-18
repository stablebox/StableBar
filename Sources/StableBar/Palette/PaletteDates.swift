import Foundation

/// Works out dates, as in in 10 days, 3 weeks ago, dec 25 + 2 weeks or days until dec 25.
enum PaletteDates {
    static func answer(_ query: String, now: Date, here: TimeZone, locale: Locale = .autoupdatingCurrent) -> PaletteAnswer? {
        let text = query.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = here
        let today = calendar.startOfDay(for: now)
        var style = dateStyle
        style.timeZone = here
        style.locale = locale

        if let match = text.firstMatch(of: #/^(?<unit>day|week)s until (?<date>.+)$/#) {
            guard let date = date(String(match.date), today: today, calendar: calendar),
                  let days = calendar.dateComponents([.day], from: today, to: date).day else { return nil }
            let count = match.unit == "day" ? Double(days) : Double(days) / 7
            let shown = PaletteNumberFormat.string(count, significant: 3)
            return PaletteAnswer(kind: .date, value: "\(shown) \(match.unit)\(count == 1 ? "" : "s")",
                                 detail: "Until \(date.formatted(style))", number: Double(shown))
        }

        let offset: (start: Date, sign: Int, count: Substring, unit: Substring)
        if let match = text.firstMatch(of: #/^in (?<count>\d+) (?<unit>[a-z]+?)s?$/#) {
            offset = (today, 1, match.count, match.unit)
        } else if let match = text.firstMatch(of: #/^(?<count>\d+) (?<unit>[a-z]+?)s? ago$/#) {
            offset = (today, -1, match.count, match.unit)
        } else if let match = text.firstMatch(of: #/^(?<date>.+?) ?(?<sign>[+-]) ?(?<count>\d+) (?<unit>[a-z]+?)s?$/#),
                  let date = date(String(match.date), today: today, calendar: calendar) {
            offset = (date, match.sign == "+" ? 1 : -1, match.count, match.unit)
        } else {
            return nil
        }
        guard let count = Int(offset.count), let component = components[String(offset.unit)],
              let date = calendar.date(byAdding: component, value: offset.sign * count, to: offset.start) else { return nil }
        let sign = offset.sign > 0 ? "+" : "−"
        return PaletteAnswer(kind: .date, value: date.formatted(style),
                             detail: "\(offset.start.formatted(style)) \(sign) \(count) \(offset.unit)\(count == 1 ? "" : "s") =")
    }

    private static let components: [String: Calendar.Component] = ["day": .day, "week": .weekOfYear, "month": .month, "year": .year]

    private static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september",
                                 "october", "november", "december"]

    private static let dateStyle = Date.FormatStyle(date: .abbreviated, time: .omitted).weekday(.abbreviated)

    /// The day `text` names: today, 2027-03-01, or a month and day such as dec 25 with an optional year. Without a year
    /// it's the next one, today included.
    private static func date(_ text: String, today: Date, calendar: Calendar) -> Date? {
        if text == "today" { return today }
        var components = DateComponents(calendar: calendar)
        if let match = text.firstMatch(of: #/^(?<year>\d{4})-(?<month>\d{1,2})-(?<day>\d{1,2})$/#) {
            (components.year, components.month, components.day) = (Int(match.year), Int(match.month), Int(match.day))
            guard components.isValidDate else { return nil }
            return components.date
        }
        guard let match = text.firstMatch(of: #/^(?<month>[a-z]{3,})\.? (?<day>\d{1,2})(?:,? (?<year>\d{4}))?$/#),
              let month = months.firstIndex(where: { $0.hasPrefix(match.month) }) else { return nil }
        components.month = month + 1
        components.day = Int(match.day)
        if let year = match.year {
            components.year = Int(year)
            return components.isValidDate ? components.date : nil
        }
        // Feb 29 can be eight years away, as from 2096 to 2104.
        let thisYear = calendar.component(.year, from: today)
        for year in thisYear...thisYear + 8 {
            components.year = year
            if components.isValidDate, let date = components.date, date >= today { return date }
        }
        return nil
    }
}
