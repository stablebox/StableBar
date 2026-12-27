import Foundation

/// `later`: what the Later widget shows ahead of time, what happens when something is due, the times that words such as
/// tomorrow and tonight mean, how long its history goes back, and whether it uses Apple's on-device model.
struct LaterConfiguration: Decodable, Equatable, Sendable {
    /// What the bar shows until something is due.
    enum Shown: String, CaseIterable, Decodable, Sendable {
        case timer, next, icon

        var title: String {
            switch self {
            case .timer: "Next timer"
            case .next: "Next timer or reminder"
            case .icon: "Only the icon"
            }
        }
    }

    var shows = Shown.timer
    var sounds = true
    var openPopup = true
    /// How many minutes what's due waits when it's put off.
    var snooze = 15
    /// The minutes a new timer starts at.
    var timer = 25
    var hours = LaterHours()
    /// How many days History keeps what's done; 0 keeps nothing.
    var historyDays = 30
    var appleIntelligence = true

    enum CodingKeys: String, CodingKey, CaseIterable {
        case shows, sounds, openPopup, snooze, timer, morning, afternoon, evening, historyDays, appleIntelligence
    }

    init() {}

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func number(_ key: CodingKeys, in range: ClosedRange<Int>, default fallback: Int) throws -> Int {
            let number = try values.decodeIfPresent(Int.self, forKey: key) ?? fallback
            guard range.contains(number) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: values,
                                                       debugDescription: "\(key.stringValue) must be from \(range.lowerBound) to \(range.upperBound).")
            }
            return number
        }
        func time(_ key: CodingKeys, default fallback: Int) throws -> Int {
            guard let text = try values.decodeIfPresent(String.self, forKey: key) else { return fallback }
            guard let minutes = LaterHours.minutes(text) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: values, debugDescription: "\(key.stringValue) must be a quarter hour such as 08:30.")
            }
            return minutes
        }
        shows = try values.decodeIfPresent(Shown.self, forKey: .shows) ?? .timer
        sounds = try values.decodeIfPresent(Bool.self, forKey: .sounds) ?? true
        openPopup = try values.decodeIfPresent(Bool.self, forKey: .openPopup) ?? true
        snooze = try number(.snooze, in: 1...1440, default: snooze)
        timer = try number(.timer, in: 1...1440, default: timer)
        hours.morning = try time(.morning, default: hours.morning)
        hours.afternoon = try time(.afternoon, default: hours.afternoon)
        hours.evening = try time(.evening, default: hours.evening)
        historyDays = try number(.historyDays, in: 0...3650, default: historyDays)
        appleIntelligence = try values.decodeIfPresent(Bool.self, forKey: .appleIntelligence) ?? true
    }
}

/// The times that tomorrow, this afternoon and tonight mean in Later, in minutes since midnight.
struct LaterHours: Equatable, Sendable {
    var morning = 9 * 60
    var afternoon = 14 * 60
    var evening = 19 * 60

    /// The minutes since midnight of a quarter hour such as 08:30.
    static func minutes(_ text: String) -> Int? {
        guard let match = text.wholeMatch(of: #/(\d{1,2}):(00|15|30|45)/#), let hour = Int(match.1), hour < 24 else { return nil }
        return hour * 60 + Int(match.2)!
    }
}
