import Foundation

/// The places the palette's world clock shows while nothing is typed: here first, then UTC, New York and Tokyo, leaving
/// out those whose time is the same as here.
enum PaletteWorldClock {
    struct Place: Equatable, Sendable {
        let name: String
        let zone: TimeZone
        /// Here, shown larger than the others.
        let prominent: Bool
    }

    static let zones: [(name: String, identifier: String)] = [("UTC", "UTC"), ("New York", "America/New_York"), ("Tokyo", "Asia/Tokyo")]

    static func places(here: TimeZone, at date: Date) -> [Place] {
        let offset = here.secondsFromGMT(for: date)
        let others = zones.compactMap { zone in TimeZone(identifier: zone.identifier).map { (zone.name, $0) } }
            .filter { $0.1.secondsFromGMT(for: date) != offset }
        return [Place(name: "Here", zone: here, prominent: true)] + others.prefix(3).map { Place(name: $0.0, zone: $0.1, prominent: false) }
    }

    /// The place's time at `date`, as the clock shows and copies it, such as 14:05 or 2:05 PM.
    static func time(_ place: Place, at date: Date, locale: Locale = .autoupdatingCurrent) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale)
        style.timeZone = place.zone
        return date.formatted(style)
    }
}
