import Foundation

/// Converts a time between places, as in 3pm tokyo in zurich, 9am pst in cet or 5pm in tokyo, and tells the time
/// somewhere, as in time in tokyo, tokyo time or now in sf.
enum PaletteTimeZones {
    typealias Place = (name: String, zone: TimeZone)

    static func answer(_ query: String, conversion: (source: String, target: String?), now: Date, here: TimeZone,
                       locale: Locale = .autoupdatingCurrent) -> PaletteAnswer? {
        let source: String, target: Place
        if let text = conversion.target, let place = place(text) {
            source = conversion.source
            target = place
        } else if conversion.target == nil, let match = query.firstMatch(of: #/^(?<place>.+)\s+time$/#.ignoresCase()),
                  let place = place(String(match.place)) {
            source = "now"
            target = place
        } else {
            return nil
        }
        let from: Place, moment: Date
        if ["now", "time"].contains(source.lowercased()) {
            from = (city(of: here.identifier), here)
            moment = now
        } else {
            guard let match = source.firstMatch(of: #/^(?<hour>\d{1,2})(?::(?<minute>\d{2}))?\s*(?<meridiem>am|pm)?(?:\s+(?<place>.+))?$/#.ignoresCase()),
                  match.minute != nil || match.meridiem != nil,
                  var hour = Int(match.hour), let minute = Int(match.minute ?? "0"), minute < 60 else { return nil }
            if let meridiem = match.meridiem {
                guard (1...12).contains(hour) else { return nil }
                hour = hour % 12 + (meridiem.lowercased() == "pm" ? 12 : 0)
            }
            guard hour < 24 else { return nil }
            if let text = match.place {
                guard let place = place(String(text)) else { return nil }
                from = place
            } else {
                from = (city(of: here.identifier), here)
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = from.zone
            var components = calendar.dateComponents([.year, .month, .day], from: now)
            components.hour = hour
            components.minute = minute
            guard let date = calendar.date(from: components) else { return nil }
            moment = date
        }
        let shownFrom = time(moment, in: from.zone, weekday: false, locale: locale)
        let shown = time(moment, in: target.zone, weekday: !sameDay(moment, from.zone, target.zone), locale: locale)
        return PaletteAnswer(kind: .time, value: shown, detail: "\(shownFrom) \(from.name) = \(shown) \(target.name)")
    }

    /// The place `text` names: a city of a time zone, a common name for one, or an abbreviation such as PST, ignoring
    /// case and accents.
    private static func place(_ text: String) -> Place? {
        let key = folded(text.trimmingCharacters(in: .whitespaces))
        if let (name, identifier) = names[key] { return TimeZone(identifier: identifier).map { (name, $0) } }
        if let identifier = cities[key] { return TimeZone(identifier: identifier).map { (city(of: identifier), $0) } }
        guard key.count <= 5, key.allSatisfy(\.isLetter), let zone = TimeZone(abbreviation: key.uppercased()) else { return nil }
        return (key.uppercased(), zone)
    }

    /// The city a time zone identifier names, such as New York for America/New_York.
    private static func city(of identifier: String) -> String {
        (identifier as NSString).lastPathComponent.replacingOccurrences(of: "_", with: " ")
    }

    private static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private static let cities: [String: String] = Dictionary(
        TimeZone.knownTimeZoneIdentifiers.map { (folded(city(of: $0)), $0) }, uniquingKeysWith: { first, _ in first })

    /// Common names of places that aren't the city of a time zone identifier.
    private static let names: [String: (String, String)] = [
        "nyc": ("New York", "America/New_York"), "washington": ("Washington", "America/New_York"),
        "boston": ("Boston", "America/New_York"), "sf": ("San Francisco", "America/Los_Angeles"),
        "san francisco": ("San Francisco", "America/Los_Angeles"), "la": ("Los Angeles", "America/Los_Angeles"),
        "seattle": ("Seattle", "America/Los_Angeles"), "beijing": ("Beijing", "Asia/Shanghai"),
        "delhi": ("Delhi", "Asia/Kolkata"), "mumbai": ("Mumbai", "Asia/Kolkata"), "bangalore": ("Bangalore", "Asia/Kolkata"),
        "geneva": ("Geneva", "Europe/Zurich"),
    ]

    private static func sameDay(_ date: Date, _ first: TimeZone, _ second: TimeZone) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = first
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        calendar.timeZone = second
        return calendar.dateComponents([.year, .month, .day], from: date) == day
    }

    private static let timeStyle = Date.FormatStyle(date: .omitted, time: .shortened)
    private static let weekdayStyle = timeStyle.weekday(.abbreviated)

    /// The time at `date` in `zone`, as the world clock shows it, with the weekday when it isn't the same day.
    private static func time(_ date: Date, in zone: TimeZone, weekday: Bool, locale: Locale) -> String {
        var style = weekday ? weekdayStyle : timeStyle
        style.timeZone = zone
        style.locale = locale
        return date.formatted(style)
    }
}
