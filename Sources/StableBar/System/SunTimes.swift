import Foundation
import os

/// Sunrise and sunset in the city that names a time zone, in minutes after midnight and right within some minutes. They
/// need no Location access.
struct SunTimes: Equatable, Sendable {
    var sunrise = 6 * 60
    var sunset = 18 * 60

    init() {}

    /// The usual 6:00 and 18:00 for a time zone without a city, such as GMT.
    init(zone: String, dayOfYear: Int, hoursFromGMT: Double) {
        let city = Self.cities.withLock { cities in
            if let known = cities[zone] { return known }
            let city = Self.coordinates(of: zone)
            cities[zone] = .some(city)
            return city
        }
        guard let city else { self.init(); return }
        self.init(dayOfYear: dayOfYear, latitude: city.latitude, longitude: city.longitude, hoursFromGMT: hoursFromGMT)
    }

    /// The places read from the table of time zones, or nil for a zone without one.
    private static let cities = OSAllocatedUnfairLock<[String: (latitude: Double, longitude: Double)?]>(initialState: [:])

    /// NOAA's approximation. Near the poles, where the sun can stay up or down all day, each lasts at least an hour.
    init(dayOfYear: Int, latitude: Double, longitude: Double, hoursFromGMT: Double) {
        let turn = 2 * Double.pi / 365 * (Double(dayOfYear) - 0.5)
        let drift = 229.18 * (0.000075 + 0.001868 * cos(turn) - 0.032077 * sin(turn) - 0.014615 * cos(2 * turn) - 0.040849 * sin(2 * turn))
        let tilt = 0.006918 - 0.399912 * cos(turn) + 0.070257 * sin(turn) - 0.006758 * cos(2 * turn) + 0.000907 * sin(2 * turn)
            - 0.002697 * cos(3 * turn) + 0.00148 * sin(3 * turn)
        let latitude = latitude * .pi / 180
        // The sun's center is 0.833° below the horizon when its edge appears.
        let angle = cos(90.833 * .pi / 180) / (cos(latitude) * cos(tilt)) - tan(latitude) * tan(tilt)
        let halfDay = min(max(acos(min(max(angle, -1), 1)) * 12 / .pi, 0.5), 11.5) * 60
        let noon = (12 + hoursFromGMT - longitude / 15) * 60 - drift
        sunrise = Self.minuteOfDay(noon - halfDay)
        sunset = Self.minuteOfDay(noon + halfDay)
    }

    private static func minuteOfDay(_ minutes: Double) -> Int { (Int(minutes.rounded()) % 1440 + 1440) % 1440 }

    /// Zones that macOS names in an older way than its own table of cities does.
    private static let renamed = ["America/Godthab": "America/Nuuk", "Asia/Calcutta": "Asia/Kolkata", "Asia/Katmandu": "Asia/Kathmandu",
                                  "Asia/Rangoon": "Asia/Yangon", "Europe/Kiev": "Europe/Kyiv"]

    /// The place of a zone's city, from lines such as `CH<tab>+4723+00832<tab>Europe/Zurich`.
    static func coordinates(of zone: String) -> (latitude: Double, longitude: Double)? {
        guard let table = try? String(contentsOfFile: "/usr/share/zoneinfo/zone.tab", encoding: .utf8) else { return nil }
        let name = renamed[zone] ?? zone
        for line in table.split(separator: "\n") where !line.hasPrefix("#") && line.contains(name) {
            let columns = line.split(separator: "\t")
            guard columns.count > 2, columns[2] == name,
                  let split = columns[1].dropFirst().firstIndex(where: { "+-".contains($0) }),
                  let latitude = degrees(columns[1][..<split], wholeDigits: 2),
                  let longitude = degrees(columns[1][split...], wholeDigits: 3) else { continue }
            return (latitude, longitude)
        }
        return nil
    }

    /// `+4723` or `+472300` as degrees.
    private static func degrees(_ text: Substring, wholeDigits: Int) -> Double? {
        let digits = text.dropFirst()
        guard let whole = Double(digits.prefix(wholeDigits)), let minutes = Double(digits.dropFirst(wholeDigits).prefix(2)) else { return nil }
        return (whole + minutes / 60) * (text.first == "-" ? -1 : 1)
    }
}
