import AppKit

/// The time of day a profile's `time` condition compares with: noon by default, for what's drawn without a clock.
struct DayClock: Equatable, Sendable {
    private enum Sun: Equatable, Sendable {
        case fixed(SunTimes)
        case place(zone: String, dayOfYear: Int, hoursFromGMT: Double)
    }

    /// Minutes after midnight.
    let minute: Int
    private let place: Sun

    init(minute: Int = 12 * 60, sun: SunTimes = SunTimes()) {
        self.minute = minute
        place = .fixed(sun)
    }

    /// The clock at `date` in `zone`. When the clocks change, the sun's times move with them.
    init(at date: Date, in zone: TimeZone = .current) {
        minute = Int(Self.secondsOfDay(date, in: zone)) / 60
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        place = .place(zone: zone.identifier, dayOfYear: calendar.ordinality(of: .day, in: .year, for: date)!,
                       hoursFromGMT: Double(zone.secondsFromGMT(for: date)) / 3600)
    }

    /// Worked out only when asked, as most conditions name no sunrise or sunset.
    var sun: SunTimes {
        switch place {
        case let .fixed(sun): sun
        case let .place(zone, dayOfYear, hoursFromGMT): SunTimes(zone: zone, dayOfYear: dayOfYear, hoursFromGMT: hoursFromGMT)
        }
    }

    static func secondsOfDay(_ date: Date, in zone: TimeZone) -> TimeInterval {
        // The reference date is a midnight in GMT.
        let seconds = (date.timeIntervalSinceReferenceDate + TimeInterval(zone.secondsFromGMT(for: date))).truncatingRemainder(dividingBy: 86400)
        return seconds < 0 ? seconds + 86400 : seconds
    }
}

/// A moment of any day: a time such as `22:00`, or `sunrise` or `sunset`, with an offset such as `sunset-1:30`.
struct DayMoment: Equatable, Sendable {
    private enum Base { case midnight, sunrise, sunset }

    let text: String
    private let base: Base
    private let offset: Int

    /// `9:00` and `09:00` are one moment, however it's written, and so are `sunset-1:00` and `sunset+23:00`.
    static func == (one: DayMoment, other: DayMoment) -> Bool {
        one.base == other.base && (one.offset - other.offset).isMultiple(of: 1440)
    }

    var followsSun: Bool { base != .midnight }

    init?(_ text: String) {
        self.text = text
        func minutes(_ time: Substring) -> Int? {
            let parts = time.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, (1...2).contains(parts[0].count), parts[1].count == 2, time.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ":") }),
                  let hours = Int(parts[0]), let minutes = Int(parts[1]), hours < 24, minutes < 60 else { return nil }
            return hours * 60 + minutes
        }
        for (name, base) in [("sunrise", Base.sunrise), ("sunset", .sunset)] where text.hasPrefix(name) {
            self.base = base
            let rest = text.dropFirst(name.count)
            if rest.isEmpty {
                offset = 0
            } else {
                guard let sign = rest.first, "+-".contains(sign), let minutes = minutes(rest.dropFirst()) else { return nil }
                offset = sign == "-" ? -minutes : minutes
            }
            return
        }
        guard let minutes = minutes(text[...]) else { return nil }
        base = .midnight
        offset = minutes
    }

    /// Minutes after midnight, on a day with `sun`.
    func minute(_ sun: @autoclosure () -> SunTimes) -> Int {
        let start = switch base {
        case .midnight: 0
        case .sunrise: sun().sunrise
        case .sunset: sun().sunset
        }
        return ((start + offset) % 1440 + 1440) % 1440
    }
}

/// A profile's `time`: from one moment of the day up to another, past midnight when the second is the earlier one.
struct TimeCondition: Codable, Equatable, Sendable {
    let from: DayMoment
    let to: DayMoment

    enum CodingKeys: String, CodingKey, CaseIterable { case from, to }

    init(from: DayMoment, to: DayMoment) {
        (self.from, self.to) = (from, to)
    }

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func moment(_ key: CodingKeys) throws -> DayMoment {
            guard let moment = DayMoment(try values.decode(String.self, forKey: key)) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: values,
                    debugDescription: "Use a time such as 22:00, or sunrise or sunset with an offset, such as sunset-1:30.")
            }
            return moment
        }
        from = try moment(.from)
        to = try moment(.to)
        guard from != to else {
            throw DecodingError.dataCorruptedError(forKey: .to, in: values, debugDescription: "Use another time than from.")
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(from.text, forKey: .from)
        try values.encode(to.text, forKey: .to)
    }

    func contains(_ clock: DayClock) -> Bool {
        let start = from.minute(clock.sun), end = to.minute(clock.sun)
        return start <= end ? start <= clock.minute && clock.minute < end : clock.minute >= start || clock.minute < end
    }

    /// The next moment one of `conditions` can start or stop matching: one of their times, midnight for those that
    /// follow the sun, whose times are then another day's, or when the clocks change, which can repeat or skip a time.
    static func nextChange(of conditions: [TimeCondition], after date: Date, in zone: TimeZone = .current) -> Date? {
        let moments = conditions.flatMap { [$0.from, $0.to] }
        guard !moments.isEmpty else { return nil }
        let clock = DayClock(at: date, in: zone), elapsed = DayClock.secondsOfDay(date, in: zone)
        let minutes = moments.map { $0.minute(clock.sun) } + (moments.contains(where: \.followsSun) ? [0] : [])
        let next = minutes.map { minute in
            let wait = TimeInterval(minute * 60) - elapsed
            return date.addingTimeInterval(wait > 0 ? wait : wait + 86400)
        }.min()!
        return min(next, zone.nextDaylightSavingTimeTransition(after: date) ?? next)
    }
}

/// Reports when a time condition of a profile starts or stops matching, with one timer for the next such moment.
@MainActor
final class DayClockWatch {
    private let changed: () -> Void
    private var conditions: [TimeCondition] = []
    private var timer: Timer?
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    init(changed: @escaping () -> Void) { self.changed = changed }

    func watch(_ conditions: [TimeCondition]) {
        guard conditions != self.conditions else { return }
        self.conditions = conditions
        // The configuration that brought new conditions was read with the clock of the last change. Told once the reload
        // that called this is done.
        if !conditions.isEmpty { DispatchQueue.main.async { [weak self] in self?.changed() } }
        for observer in observers { observer.center.removeObserver(observer.token) }
        observers = []
        if !conditions.isEmpty {
            // Sleep, a clock set by hand and another time zone all move the next moment.
            for (center, name) in [(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification),
                                   (.default, .NSSystemClockDidChange), (.default, .NSSystemTimeZoneDidChange)] {
                observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.passed() }
                }))
            }
        }
        schedule()
    }

    private func passed() {
        schedule()
        changed()
    }

    private func schedule() {
        timer?.invalidate()
        timer = nil
        guard let next = TimeCondition.nextChange(of: conditions, after: Date()) else { return }
        let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.passed() } }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}
