import Foundation

/// What a sentence becomes in Later: a timer that counts down, a reminder at a time, or an idea without one.
struct LaterReading: Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case timer, reminder, idea

        var symbol: String {
            switch self {
            case .timer: "timer"
            case .reminder: "bell"
            case .idea: "lightbulb"
            }
        }

        /// What it's called without other words.
        var name: String {
            switch self {
            case .timer: "Timer"
            case .reminder: "Reminder"
            case .idea: "Idea"
            }
        }

        /// The time the picker starts at: `minutes` for a timer, and about an hour from now for a reminder.
        func firstWhen(timer minutes: Int, now: Date) -> When {
            self == .timer ? .after(Double(minutes) * 60) : LaterTimeStep.nudge(.at(now.addingTimeInterval(45 * 60)), by: 1, now: now)!.when
        }
    }

    enum When: Equatable, Sendable {
        /// This many seconds after it's saved.
        case after(TimeInterval)
        case at(Date)

        func date(from now: Date) -> Date {
            switch self {
            case let .after(seconds): now.addingTimeInterval(seconds)
            case let .at(date): date
            }
        }
    }

    var kind: Kind
    var title: String
    /// nil for an idea.
    var when: When?
    /// How often it comes back, counted from `when`.
    var repeats: LaterRepeat?
    /// The project it's filed under.
    var project: String?

    /// The same item due `when`, or an idea for nil. Unless `kind` says otherwise, only a timer given another duration is
    /// a timer. It repeats as before, a timer after its new duration, until it becomes something else.
    func due(_ when: When?, as kind: Kind? = nil) -> LaterReading {
        var reading = self
        reading.when = when
        reading.kind = switch when {
        case nil: .idea
        case .after where (kind ?? self.kind) == .timer: .timer
        default: .reminder
        }
        reading.repeats = switch (reading.kind, when, repeats?.unit) {
        case let (.timer, .after(seconds), .second): LaterRepeat(every: Int(seconds), unit: .second)
        case (.reminder, _, .day), (.reminder, _, .week), (.reminder, _, .month), (.reminder, _, .year): repeats
        default: nil
        }
        return reading
    }

    /// The same item coming back as `repeats` says, from the first day that fits it.
    func repeating(_ repeats: LaterRepeat?, now: Date) -> LaterReading {
        var reading = self
        reading.repeats = repeats
        if let repeats, case let .at(date) = when { reading.when = .at(repeats.next(after: now, from: date)) }
        return reading
    }
}

/// What a sentence is read with besides its words.
struct LaterContext: Equatable, Sendable {
    /// The names of projects something was filed under.
    var projects: [String] = []
    /// The projects coding agents work in.
    var agentProjects: [String] = []
    var hours = LaterHours()
}

/// Words Later understood as a time or a project, which the field highlights.
struct LaterSpan: Equatable, Sendable {
    enum Role: Equatable, Sendable { case when, project }
    let role: Role
    let range: Range<String.Index>
}

/// What Later understood in a sentence.
struct LaterAnalysis: Equatable, Sendable {
    var reading: LaterReading
    var spans: [LaterSpan]
    /// What could follow the text, such as "orrow 9:00" after "tom".
    var completion: String?
    /// Whether it can only be something for later, so the command palette puts it before apps and commands.
    var isClear: Bool
    /// What it asks for without saying when, as "remind me to call Alex" does.
    var wants: LaterReading.Kind?
}

/// One of several things a sentence holds, in the person's own words.
struct LaterPart: Equatable, Sendable {
    let text: String
    var reading: LaterReading

    /// The same part under the project chosen for them all, unless its own words name one.
    func filed(under project: String?) -> LaterPart {
        var part = self
        part.reading.project = reading.project ?? project
        return part
    }
}

/// What Apple's on-device model adds to a sentence.
struct LaterAnswer: Equatable, Sendable {
    /// The sentence's reading with a shorter title and, in a language StableBar doesn't read, its time.
    var reading: LaterReading
    /// The separate things the model found in it.
    var parts: [LaterPart] = []
    /// What a message asks of the person, who accepts to keep that instead of the message or not.
    var requests: [LaterPart] = []
    /// When it may be for, such as 13:00 for "after lunch", which the person accepts or not.
    var suggestion: LaterReading.When?
}

/// Reads timers, reminders, projects and ideas written in English or French, in full or in shorthand, at once and on
/// every macOS. What it can't read, such as a time in another language or a shorter title for a long idea, `LaterModel`
/// can add.
enum LaterSentence {
    /// `dismissed` holds words, as `words` gives them, to leave as plain text.
    static func analyze(_ text: String, _ context: LaterContext, dismissed: Set<String> = [], now: Date,
                        calendar: Calendar = .autoupdatingCurrent) -> LaterAnalysis {
        LaterReader(text: text, context: context, dismissed: dismissed, now: now, calendar: calendar).analysis()
    }

    /// What `text` asks of what's already kept.
    static func request(in text: String, _ context: LaterContext, now: Date, calendar: Calendar = .autoupdatingCurrent) -> LaterRequest? {
        LaterReader(text: text, context: context, now: now, calendar: calendar).request()
    }

    /// The time `text` gives, such as in 20 minutes, at 16:30, tomorrow at 9 or monday morning.
    static func time(in text: String, _ context: LaterContext, now: Date, calendar: Calendar = .autoupdatingCurrent) -> LaterReading.When? {
        LaterReader(text: text, context: context, now: now, calendar: calendar).time(around: [])?.when
    }

    /// `reading`, which `text` gave, with what the model understood where that adds something: a title for an idea, or a
    /// time StableBar couldn't read. `when` is the model's own words for the time, in English.
    static func adopting(_ reading: LaterReading, text: String, kind: LaterReading.Kind, title: String, when: String,
                         _ context: LaterContext, now: Date, calendar: Calendar = .autoupdatingCurrent) -> LaterReading {
        let title = Self.title(title, of: text) ?? reading.title
        let reader = LaterReader(text: when, context: context, now: now, calendar: calendar)
        // For a timer, it often gives the duration alone.
        if kind != .idea, let when = reader.time(around: [])?.when ?? reader.duration(in: when[...], isSaid: true).map({ .after($0.seconds) }) {
            return LaterReading(kind: kind, title: title, when: when)
        }
        return LaterReading(kind: .idea, title: title)
    }

    /// The model's `title` for `text`, or nil when it isn't mostly the person's words: it sometimes answers with its
    /// instructions or in another language.
    static func title(_ title: String, of text: String) -> String? {
        let words = title.split { !$0.isLetter && !$0.isNumber }
        guard words.count(where: { text.localizedCaseInsensitiveContains($0) }) * 2 > words.count else { return nil }
        return title.prefix(1).uppercased() + title.dropFirst()
    }

    /// When the model takes `text` to be for, from the words it quotes for it and the moment they mean, in English. It
    /// makes up a moment for text that gives none, but then quotes nothing, or all of it, and it finds one in any long text.
    static func suggestion(quoting quote: String, meaning moment: String, in text: String, _ context: LaterContext, now: Date,
                           calendar: Calendar = .autoupdatingCurrent) -> LaterReading.When? {
        guard !quote.isEmpty, quote.count * 3 < text.count * 2, text.split(whereSeparator: \.isWhitespace).count <= 12,
              text.localizedCaseInsensitiveContains(quote) else { return nil }
        return time(in: moment, context, now: now, calendar: calendar)
    }

    /// Whether `text` could hold several things to keep, which the model can tell apart.
    static func mayHoldSeveral(_ text: String) -> Bool {
        text.split(whereSeparator: \.isWhitespace).count > 5 && text.contains(#/[,;.\n]\s*\p{L}|\s(?:and|then|also|et|puis|aussi)\s/#.ignoresCase())
    }

    /// The `things` the model found in `text`, each read as a sentence of its own. None unless they are the person's exact
    /// words, in order, and all but the ones that join them, and two say when or that they're an idea: the model also cuts up
    /// a list for one errand or a single idea, and can miss one of several things.
    static func parts(_ things: [String], of text: String, _ context: LaterContext, now: Date,
                      calendar: Calendar = .autoupdatingCurrent) -> [LaterPart] {
        var rest = text[...], left = ""
        for thing in things {
            guard let range = rest.range(of: thing, options: .caseInsensitive) else { return [] }
            left += rest[..<range.lowerBound] + " "
            rest = rest[range.upperBound...]
        }
        let isAll = (left + rest).split { !$0.isLetter }.allSatisfy { joiners.contains($0.lowercased()) }
        let read = things.map { analyze($0, context, now: now, calendar: calendar) }
        guard isAll, read.count(where: { $0.reading.when != nil || $0.isClear }) > 1 else { return [] }
        return zip(things, read).map { LaterPart(text: $0, reading: $1.reading) }
    }

    private static let joiners: Set = ["and", "then", "also", "plus", "oh", "ok", "so", "et", "puis", "aussi", "ensuite", "alors"]

    /// Whether `text` could be a message that asks its reader for something: long enough, and speaking to someone or in lines.
    static func mayAsk(_ text: String) -> Bool {
        text.split(whereSeparator: \.isWhitespace).count >= 15 && text.firstMatch(of: LaterReader.idea) == nil
            && text.contains(#/\n|\b(?:you|your|please|thanks|tu|te|toi|ton|ta|tes|vous|votre|vos|peux|pouvez|merci|stp|svp)\b|\bt['’]/#.ignoresCase())
    }

    /// The `found` requests that the message `text` does make, filed under `project`. One that quotes other words, or says
    /// the same as another, is left out, and its quote says when before the model does.
    static func requests(_ found: [(title: String, quote: String, when: String)], in text: String, under project: String?,
                         _ context: LaterContext, now: Date, calendar: Calendar = .autoupdatingCurrent) -> [LaterPart] {
        found.reduce(into: []) { requests, request in
            guard let quote = Self.title(request.quote, of: text) else { return }
            let title = Self.title(request.title, of: text) ?? quote
            guard !requests.contains(where: { $0.reading.title == title }) else { return }
            let when = time(in: request.quote, context, now: now, calendar: calendar) ?? time(in: request.when, context, now: now, calendar: calendar)
            requests.append(LaterPart(text: request.quote, reading: LaterReading(kind: .idea, title: title, project: project).due(when, as: .reminder)))
        }
    }

    /// The projects a `#` can name: the saved ones, then the first word of each one a coding agent works in.
    static func knownProjects(_ context: LaterContext) -> [String] {
        context.agentProjects.compactMap(firstWord).reduce(into: context.projects) { known, name in
            if !known.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { known.append(name) }
        }
    }

    /// The first word of a coding agent's project, such as acme for acme-website, unless it's as short as my or a.
    fileprivate static func firstWord(_ project: String) -> String? {
        project.split { !$0.isLetter && !$0.isNumber }.first.flatMap { $0.count > 2 ? String($0) : nil }
    }

    /// `text` in lowercase with single spaces and without the `#` of a project, for comparing.
    static func words(_ text: Substring) -> String {
        text.lowercased().split { $0.isWhitespace || $0 == "#" }.joined(separator: " ")
    }
}

/// Reads one sentence. Ranges called `used` are words already taken for something else.
struct LaterReader {
    typealias Words = Range<String.Index>

    let text: String
    let context: LaterContext
    var dismissed: Set<String> = []
    let now: Date
    let calendar: Calendar

    /// What makes a sentence safe to put before apps and commands in the command palette.
    enum Clarity {
        /// The time alone, such as in 20 or tom 9.
        case always
        /// A time and something to do, such as call mum tonight, since tonight alone could be a search.
        case withTask
        /// Nothing: tom could also be a contact.
        case never
    }

    /// What opens an idea.
    static var idea: Regex<Substring> {
        #/^\s*(?:i\s+(?:just\s+)?(?:had|have|got)\s+an?\s+idea\b|(?:(?:new|an)\s+)?idea\s*:|j['’]?ai\s+une\s+id[eé]e\b|(?:(?:nouvelle|une)\s+)?id[eé]e\s*:)/#.ignoresCase()
    }

    func analysis() -> LaterAnalysis {
        if let opener = text.firstMatch(of: Self.idea) {
            return analysis(.idea, opener: [opener.range], clarity: .withTask)
        }
        let asks = text.firstMatch(of: #/^\s*(?:(?:please|s['’]il\s+te\s+pla[iî]t)\s+)?(?:(?<asks>remind\s+me|rappelle[- ]moi)|reminder|rappel)\b/#.ignoresCase())
        let opener = asks.map { [$0.range] } ?? []
        // A project beside a time still leaves the time at the start or the end of the sentence.
        let project = project(around: []).map { [$0.range] } ?? []
        if let interval = interval(around: opener + project) {
            return analysis(.timer, .after(interval.seconds), repeats: LaterRepeat(every: Int(interval.seconds), unit: .second), opener: opener,
                            time: [interval.range], clarity: .always)
        }
        if text.contains(#/\b(?:timer|countdown|minuteur|chrono|compte\s+[àa]\s+rebours)\b/#.ignoresCase()),
           let duration = duration(in: text[...], isSaid: true) {
            return analysis(.timer, .after(duration.seconds), time: [duration.range], clarity: .always)
        }
        // "Set a timer" or "timer for pasta", but not "timer widget".
        if let opener = text.firstMatch(of: #/^\s*(?:(?:(?:start|set|run|make|create|lancer?|mets|mettre|d[eé]marrer?)\s+(?:an?\s+|the\s+|un\s+|le\s+)?)(?:timer|countdown|minuteur|chrono)\b|(?:timer|minuteur)(?=\s*$|\s+(?:for|pour)\b))/#.ignoresCase()) {
            return analysis(.idea, opener: [opener.range], clarity: .never, wants: .timer)
        }
        if let asks {
            if let time = time(around: opener) {
                return analysis(.reminder, time.when, repeats: time.repeats, opener: opener, time: time.ranges, completion: time.completion, clarity: .always)
            }
            if asks.asks != nil { return analysis(.idea, opener: opener, clarity: .never, wants: .reminder) }
        }
        if let time = time(around: project) {
            return analysis(.reminder, time.when, repeats: time.repeats, time: time.ranges, completion: time.completion, clarity: time.clarity)
        }
        if let duration = timer(around: project) {
            return analysis(.timer, .after(duration.seconds), time: [duration.range], clarity: .always)
        }
        return analysis(.idea, clarity: .never)
    }

    /// Files the sentence under its project, and titles it with the words that nothing else took.
    private func analysis(_ kind: LaterReading.Kind, _ when: LaterReading.When? = nil, repeats: LaterRepeat? = nil, opener: [Words] = [],
                          time: [Words] = [], completion: String? = nil, clarity: Clarity, wants: LaterReading.Kind? = nil) -> LaterAnalysis {
        var used = opener + time
        var spans = time.map { LaterSpan(role: .when, range: $0) }
        let project = project(around: used)
        if let project {
            spans.append(LaterSpan(role: .project, range: project.range))
            if !project.isInSentence { used.append(project.range) }
        }
        var rest = removing(used)
        if kind == .timer {
            rest.replace(#/^\s*(?:(?:please|s['’]il\s+te\s+pla[iî]t)\s+)?(?:(?:start|set|run|make|create|lancer?|mets|mettre|d[eé]marrer?)\s+)?(?:an?\s+|the\s+|un\s+|le\s+)?(?:timer|countdown|minuteur|chrono|compte\s+[àa]\s+rebours)\b/#.ignoresCase(), with: "")
        }
        // An idea is titled with its first line and keeps the others as its text.
        let title = used.isEmpty ? firstLine(of: text) : title(kind == .idea ? firstLine(of: rest) : rest)
        let isClear = switch clarity {
        case .always: true
        case .withTask: title != nil || project != nil
        case .never: title != nil && project?.isTagged == true
        }
        return LaterAnalysis(reading: LaterReading(kind: kind, title: title ?? project?.name ?? (wants ?? kind).name, when: when, repeats: repeats, project: project?.name),
                             spans: spans, completion: projectCompletion ?? completion, isClear: isClear, wants: wants)
    }

    // MARK: Durations

    /// The first duration in `text`, such as 1h30, 25m, half an hour or 1 hour and 15 minutes. Unless other words say it
    /// is one, as in "timer 8h" or "in 8h", 8h and 14h30 are times of day.
    func duration(in text: Substring, isSaid: Bool, around used: [Words] = []) -> (seconds: TimeInterval, range: Words)? {
        let pattern = #/\b(?:(?<half>(?:une?\s+)?demi[- ]heure|half\s+(?:an?\s+)?hour)|(?<hours>\d{1,2})h(?<past>[0-5]\d)(?<suffix>m(?:ins?)?)?|(?<amount>\d+(?:[.,]\d+)?|an?|une?)[\s-]*(?<unit>hours?|hrs?|heures?|h|minutes?|mins?|mn|m|seconds?|secs?|secondes?|s)(?<andHalf>\s+(?:and\s+a\s+half|et\s+demie?))?(?:\s*(?:(?:and|et)\s+)?(?<minutes>\d{1,2})\s*(?:minutes?|mins?|mn|m))?)\b/#
        for match in text.matches(of: pattern.ignoresCase().asciiOnlyDigits()) where isFree(match.range, around: used) {
            let seconds: TimeInterval
            if match.half != nil {
                seconds = 1800
            } else if let hours = match.hours {
                guard isSaid || match.suffix != nil || (1...6).contains(Int(hours)!) else { continue }
                seconds = Double(hours)! * 3600 + Double(match.past!)! * 60
            } else {
                let amount = Double(match.amount!.replacing(",", with: ".")), unit = match.unit!.lowercased()
                // The am in "I am" isn't a minute.
                guard amount != nil || unit.count > 1 else { continue }
                guard isSaid || unit != "h" || (1...6).contains(amount!) else { continue }
                seconds = ((amount ?? 1) + (match.andHalf == nil ? 0 : 0.5)) * (unit.hasPrefix("h") ? 3600 : unit.hasPrefix("m") ? 60 : 1)
                    + (match.minutes.map { Double($0)! } ?? 0) * 60
            }
            // Longer than a month is a slip of the keyboard, and Date's own limits aren't far behind it.
            guard seconds > 0, seconds <= 31 * 86400 else { continue }
            return (seconds, match.range)
        }
        return nil
    }

    /// A duration that is a timer without saying so: 2hr, 1h30 pasta or pasta 25m. In the middle of a sentence, as in
    /// "Look at the 2 hour outage", it's usually what an idea is about.
    private func timer(around used: [Words]) -> (seconds: TimeInterval, range: Words)? {
        guard let duration = duration(in: text[...], isSaid: false, around: used), standsAtEdge(duration.range, around: used) else { return nil }
        // The command palette converts 2 hours in minutes.
        if text[duration.range.upperBound...].contains(#/^\s*(?:in|to|as|->|→)\s+(?:h|m|s|days?|weeks?)/#.ignoresCase()) { return nil }
        // Beside other words, seconds are more often an 80s playlist or an iPhone 5s.
        if text[duration.range].contains(#/\ds$/#.ignoresCase()), title(removing(used + [duration.range])) != nil { return nil }
        return duration
    }

    // MARK: Times

    struct Time {
        let when: LaterReading.When
        var repeats: LaterRepeat?
        let ranges: [Words]
        let clarity: Clarity
        var completion: String?
        /// Whether its words say a time of day, or a part of it, besides the day.
        var saysTime = true
    }

    func time(around used: [Words]) -> Time? {
        let repeating = repeating(around: used)
        if repeating == nil, let time = timeFromNow(around: used) { return time }
        let day = repeating?.day ?? day(around: used)
        let clock = clock(on: day, around: used)
        guard clock != nil || day?.standsAlone == true else { return nil }

        var hour = clock?.hour ?? day!.time / 60
        let minute = clock?.minute ?? day!.time % 60
        if let clock, clock.isLoose {
            if let day, !day.isToday {
                // At 4 tomorrow is in the afternoon, and at 9 in the morning.
                if hour < 8 { hour += 12 }
            } else {
                // Whichever comes next, and once both have passed today, the one by day: tomorrow at 9:00, or at 14:00.
                let current = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
                let morning = hour % 12 * 60 + minute
                hour = hour % 12 + (morning <= current && (morning + 720 > current || hour % 12 < 8) ? 12 : 0)
            }
        }
        var date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day?.date ?? now)!
        var repeats = repeating?.repeats
        if let every = repeats {
            let first = date
            var start = every
            // Every other Monday starts with the next one.
            if !every.weekdays.isEmpty { start.every = 1 }
            date = start.next(after: now, from: first, calendar: calendar)
            // The later ones are counted from this one, so for the 31st it can't be February 28.
            while every.unit == .month, calendar.component(.day, from: date) != calendar.component(.day, from: first) {
                date = every.next(after: date, from: first, calendar: calendar)
            }
            // One day a week is the day it starts on, and moves with it.
            if every.weekdays.count == 1 { repeats!.weekdays = [] }
        } else if date <= now {
            date = calendar.date(byAdding: day?.next ?? DateComponents(day: 1), to: date)!
        }

        // Words that follow each other are one time.
        let ranges = ([day?.range, clock?.range].compactMap { $0 } + (repeating?.others ?? [])).sorted { $0.lowerBound < $1.lowerBound }
            .reduce(into: [Words]()) { ranges, range in
                if let last = ranges.last, text[last.upperBound..<range.lowerBound].allSatisfy(\.isWhitespace) {
                    ranges[ranges.count - 1] = last.lowerBound..<range.upperBound
                } else {
                    ranges.append(range)
                }
            }
        let clarity: Clarity = day != nil && clock != nil ? .always : day?.clarity ?? .withTask
        let isLast = day?.range.upperBound == text.endIndex
        return Time(when: .at(date), repeats: repeats, ranges: ranges, clarity: clarity, completion: clock == nil && isLast ? day?.completion : nil,
                    saysTime: clock != nil || day?.saysPart == true)
    }

    /// In 20 minutes, dans 1h30, in 3 days or, for minutes, just in 20.
    private func timeFromNow(around used: [Words]) -> Time? {
        for word in text.matches(of: #/\b(?:in(?:\s+about)?|dans(?:\s+environ)?)\s+/#.ignoresCase()) {
            let rest = text[word.range.upperBound...]
            func time(_ when: LaterReading.When, to end: String.Index) -> Time? {
                let range = word.range.lowerBound..<end
                return isFree(range, around: used) ? Time(when: when, ranges: [range], clarity: .always) : nil
            }
            if let duration = duration(in: rest, isSaid: true), duration.range.lowerBound == rest.startIndex {
                if let time = time(.after(duration.seconds), to: duration.range.upperBound) { return time }
            } else if let match = rest.prefixMatch(of: #/(?<count>\d{1,3}|an?|une?)\s+(?<unit>day|week|month|jour|semaine|mois)s?\b/#.ignoresCase().asciiOnlyDigits()) {
                let component: Calendar.Component = switch match.unit.lowercased() {
                case "day", "jour": .day
                case "week", "semaine": .weekOfYear
                default: .month
                }
                let date = calendar.date(byAdding: component, value: Int(match.count) ?? 1, to: now)!
                if let time = time(.at(date), to: match.range.upperBound) { return time }
            } else if let match = rest.prefixMatch(of: #/[1-9]\d{0,2}\b/#), let minutes = Int(match.output), minutes <= 180 {
                let range = word.range.lowerBound..<match.range.upperBound
                // "Split it in 2" isn't about minutes.
                guard isTime(range, around: used), minutes >= 5 || isBlank(text.startIndex..<range.lowerBound, around: used) else { continue }
                if let time = time(.after(Double(minutes) * 60), to: match.range.upperBound) { return time }
            }
        }
        return nil
    }

    private struct Clock {
        let hour: Int
        let minute: Int
        /// Whether it could be in the morning or the afternoon, as at 4 could.
        var isLoose = false
        let range: Words
    }

    /// A time of day, such as 4pm, 16:30, 16h, à 14h, midi or at 9. Right after `day`, 9 is enough.
    private func clock(on day: Day?, around used: [Words]) -> Clock? {
        let pattern = #/\b(?:(?<word>at|by|pour|vers|à|a)\s+)?(?:(?<noon>noon|midi)|(?<hour>\d{1,2})(?:(?<mark>[:.h])(?<minute>[0-5]\d))?(?:\s*(?<half>am|pm)|(?<h>h|\s+heures?))?)\b/#
        let used = used + (day.map { [$0.range] } ?? [])
        let clocks = text.matches(of: pattern.ignoresCase().asciiOnlyDigits()).compactMap { match -> Clock? in
            let range = match.range
            guard isFree(range, around: used) else { return nil }
            if match.noon != nil {
                return match.word != nil || day != nil || standsAtEdge(range, around: used) ? Clock(hour: 12, minute: 0, range: range) : nil
            }
            var hour = Int(match.hour!)!
            guard hour < 24 else { return nil }
            let minute = match.minute.map { Int($0)! } ?? 0
            if let half = match.half {
                return (1...12).contains(hour) ? Clock(hour: hour % 12 + (half.lowercased() == "pm" ? 12 : 0), minute: minute, range: range) : nil
            }
            let isPlaced = match.word != nil || day != nil
            let isLate = day?.isLate == true && (1..<12).contains(hour)
            if isLate { hour += 12 }
            if let mark = match.mark {
                // 9.30 is a number, and 1h30 alone is a duration.
                return mark == ":" || mark != "." && (isPlaced || !(1...6).contains(hour)) ? Clock(hour: hour, minute: minute, range: range) : nil
            }
            if let h = match.h {
                // 14h is a time anywhere, 10h only at either end, as in "dentiste 10h" but not "j'ai dormi 8h cette nuit",
                // and 2h alone is a duration.
                guard isPlaced || h.count == 1 && (hour > 12 || !(1...6).contains(hour) && standsAtEdge(range, around: used)) else { return nil }
                return Clock(hour: hour, minute: 0, isLoose: (1...6).contains(hour), range: range)
            }
            guard follows(range, day) && !countsSomething(after: range)
                || ["at", "à", "vers"].contains(match.word?.lowercased()) && isTime(range, around: used) else { return nil }
            return Clock(hour: hour, minute: 0, isLoose: (1...12).contains(hour) && !isLate, range: range)
        }
        return clocks.first { follows($0.range, day) } ?? clocks.first
    }

    private func follows(_ range: Words, _ day: Day?) -> Bool {
        guard let day, day.range.upperBound <= range.lowerBound else { return false }
        return text[day.range.upperBound..<range.lowerBound].allSatisfy(\.isWhitespace)
    }

    /// Whether a bare number after "at" or "in" is a time where it stands: at either end of the sentence, or before a word
    /// that goes on with it, as in "at 4 to call Alex". Elsewhere it counts something, as in "launch in 12 countries".
    private func isTime(_ range: Words, around used: [Words]) -> Bool {
        !countsSomething(after: range) && (standsAtEdge(range, around: used)
            || text[range.upperBound...].contains(#/^\s+(?:(?:to|for|about|with|and|de|pour|avec|et)\b|d['’])/#.ignoresCase()))
    }

    /// Whether what follows a bare number makes it an amount, as in 5%, 3.5 or 10 km.
    private func countsSomething(after range: Words) -> Bool {
        text[range.upperBound...].contains(#/^(?:[.,:]\d|\s*(?:[%€$£°]|(?:km|mi|kg|lb|[kmgt]b|px|pt|cm|mm|ft|ms|h(?:ou)?rs?|heures?|min(?:ute)?s?|sec(?:ond)?e?s?|days?|weeks?|months?|years?|jours?|semaines?|mois|ans?|people|personnes?)\b))/#.ignoresCase())
    }

    // MARK: Days

    private struct Day {
        let date: Date
        /// The minutes since midnight it means without a time of day.
        let time: Int
        /// Whether it says the afternoon or the evening, so at 8 is 20:00.
        var isLate = false
        /// Whether it says a part of the day.
        var saysPart = false
        /// How much later the next one is, once this one has passed.
        var next = DateComponents(day: 1)
        var isToday = false
        /// Whether it says when without a time of day. Today doesn't, nor does a weekday in the middle of a sentence, as in
        /// "the tuesday build is broken".
        let standsAlone: Bool
        let clarity: Clarity
        var completion: String?
        let range: Words
    }

    private static let weekdays = ["sun": 1, "mon": 2, "tue": 3, "wed": 4, "thu": 5, "fri": 6, "sat": 7,
                                   "dim": 1, "lun": 2, "mar": 3, "mer": 4, "jeu": 5, "ven": 6, "sam": 7]
    /// Short weekdays that are words of their own: mon projet, un jeu, the sun.
    private static let ambiguousDays: Set = ["sun", "mon", "sat", "dim", "mar", "mer", "jeu", "sam"]
    private static let completions = ["tom": "orrow", "tmr": "", "tomorrow": "", "tue": "sday", "wed": "nesday", "thu": "rsday", "fri": "day"]
    private static let frenchCompletions = ["dem": "ain", "demain": "", "lun": "di", "ven": "dredi"]

    /// The rest of a day's name and the time it means, such as orrow 9:00 after tom.
    private func completion(_ day: String) -> String? {
        let hour = context.hours.morning / 60, minute = context.hours.morning % 60
        if let rest = Self.completions[day] { return "\(rest) \(hour):\(minute < 10 ? "0" : "")\(minute)" }
        return Self.frenchCompletions[day].map { "\($0) \(hour)h\(minute == 0 ? "" : "\(minute)")" }
    }

    /// The time that a part of the day means, or a day without one.
    private func time(of part: String?) -> (minutes: Int, isLate: Bool) {
        switch part.map({ $0.hasSuffix("s") ? String($0.dropLast()) : $0 }) {
        case "midi", "noon": (12 * 60, false)
        case "evening", "night", "soir": (context.hours.evening, true)
        case nil, "morning", "matin": (context.hours.morning, false)
        default: (context.hours.afternoon, true)
        }
    }

    private func day(around used: [Words]) -> Day? {
        if let date = calendarDate(around: used) { return date }
        let pattern = #/\b(?:(?<word>on|next)\s+)?(?<day>today|tonight|tomorrow|tmrw?|tom|this|aujourd['’]hui|demain|dem|cet?|week|(?:la\s+)?semaine\s+prochaine|sunday|monday|tuesday|wednesday|thursday|friday|saturday|dimanche|lundi|mardi|mercredi|jeudi|vendredi|samedi|sun|mon|tues?|wed|thu(?:rs?)?|fri|sat|dim|lun|mar|mer|jeu|ven|sam)\b(?!['’])(?:\s+prochain\b)?(?:\s+(?<part>morning|afternoon|evening|night|matin|apr[eè]s[- ]midi|aprem|soir|midi|noon)\b)?/#
        let days = text.matches(of: pattern.ignoresCase()).compactMap { match -> Day? in
            guard isFree(match.range, around: used) else { return nil }
            let name = match.day.lowercased(), part = match.part?.lowercased() ?? (name == "tonight" ? "night" : nil)
            let isWeek = name == "week" || name.hasSuffix("prochaine")
            let isTimed = part != nil || text[match.range.upperBound...].contains(#/^\s+(?:(?:at|à|a)\s+)?\d{1,2}(?:h|:|\s*[ap]m)?/#.ignoresCase())
            if name == "week", match.word?.lowercased() != "next" { return nil }
            let isPart = ["this", "ce", "cet"].contains(name)
            if isPart, part == nil { return nil }
            if Self.ambiguousDays.contains(name), !isTimed, match.word == nil { return nil }
            if ["tom", "sam"].contains(name), match.word == nil, part == nil, isPerson(match.day, isTimed: isTimed) { return nil }

            let time = time(of: part)
            let isToday = name == "today" || name.hasPrefix("aujourd")
            let isTomorrow = ["tomorrow", "tom", "tmr", "tmrw", "demain", "dem"].contains(name)
            let weekday = isWeek ? 2 : Self.weekdays[String(name.prefix(3))]
            var days = isTomorrow ? 1 : weekday.map { ($0 - calendar.component(.weekday, from: now) + 7) % 7 } ?? 0
            // On a Monday, next week starts in seven days.
            if isWeek, days == 0 { days = 7 }
            return Day(date: calendar.date(byAdding: .day, value: days, to: now)!, time: time.minutes, isLate: time.isLate,
                       saysPart: part != nil, next: DateComponents(day: weekday == nil ? 1 : 7), isToday: isToday,
                       standsAlone: part != nil || !isToday && (match.word != nil || standsAtEdge(match.range, around: used)),
                       clarity: isPart || name.count > 4 || isWeek ? .withTask : match.part != nil ? .always : .never,
                       completion: match.word == nil && part == nil ? completion(name) : nil, range: match.range)
        }
        return days.first(where: \.standsAlone) ?? days.first
    }

    /// Whether `name`, tom or sam, is someone: "call tom", "Sam wants a review".
    private func isPerson(_ name: Substring, isTimed: Bool) -> Bool {
        let before = text[..<name.startIndex].split { !$0.isLetter }.last?.lowercased()
        let people: Set = ["call", "ping", "ask", "email", "mail", "text", "message", "tell", "meet", "with", "from", "for", "to", "about", "thank", "help",
                           "appeler", "appelle", "voir", "avec", "chez", "pour", "contacter", "demander", "demande", "écrire", "remercier", "de", "à"]
        return before.map(people.contains) == true || !isTimed && name.first!.isUppercase
    }

    private static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december",
                                 "janvier", "fevrier", "mars", "avril", "mai", "juin", "juillet", "aout", "septembre", "octobre", "novembre", "decembre"]

    /// A date such as 15 jan, march 3, le 3 mars or 15 janvier 2028.
    private func calendarDate(around used: [Words]) -> Day? {
        let dayFirst = text.matches(of: #/\b(?:(?:on|le)\s+)?(?<day>\d{1,2})(?:st|nd|rd|th|er)?\s+(?<month>\p{L}{3,9})\b(?:\s+(?<year>20\d\d)\b)?/#.ignoresCase().asciiOnlyDigits())
            .map { ($0.range, $0.day, $0.month, $0.year) }
        let monthFirst = text.matches(of: #/\b(?:on\s+)?(?<month>\p{L}{3,9})\s+(?<day>\d{1,2})(?:st|nd|rd|th)?\b(?!:\d)(?:,?\s+(?<year>20\d\d)\b)?/#.ignoresCase().asciiOnlyDigits())
            .map { ($0.range, $0.day, $0.month, $0.year) }
        let thisYear = calendar.component(.year, from: now)
        for (range, day, month, year) in dayFirst + monthFirst where isFree(range, around: used) {
            let name = month.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            guard let index = Self.months.firstIndex(where: { $0.hasPrefix(name) }) else { continue }
            let components = DateComponents(year: year.map { Int($0)! } ?? thisYear, month: index % 12 + 1, day: Int(day)!)
            guard components.year! >= thisYear, components.isValidDate(in: calendar) else { continue }
            return Day(date: calendar.date(from: components)!, time: context.hours.morning, next: DateComponents(year: 1), standsAlone: true, clarity: .withTask, range: range)
        }
        return nil
    }

    // MARK: Repeats

    /// How long a timer that starts over runs, as in every 45m, every 2 hours or toutes les heures.
    private func interval(around used: [Words]) -> (seconds: TimeInterval, range: Words)? {
        for word in text.matches(of: #/\b(?:every|each|chaque|toutes\s+les)\s+/#.ignoresCase()) {
            let rest = text[word.range.upperBound...]
            let duration: (seconds: TimeInterval, range: Words)?
            if let match = rest.prefixMatch(of: #/(?:(?<hour>hours?|heures?)|minutes?)\b/#.ignoresCase()) {
                duration = (match.hour == nil ? 60 : 3600, match.range)
            } else {
                duration = self.duration(in: rest, isSaid: true).flatMap { $0.range.lowerBound == rest.startIndex ? $0 : nil }
            }
            guard let duration else { continue }
            let range = word.range.lowerBound..<duration.range.upperBound
            if isFree(range, around: used), standsAtEdge(range, around: used) { return (duration.seconds, range) }
        }
        return nil
    }

    private struct Repeating {
        let repeats: LaterRepeat
        /// The day its times are counted from.
        let day: Day
        /// The words that say it, besides those of the day.
        var others: [Words] = []
    }

    /// Every day, every friday, mondays and thursdays, weekdays, every 2 weeks on friday, the 1st of every month, every
    /// jan 15, tous les soirs or chaque lundi. In the middle of a sentence it needs a time of day.
    private func repeating(around used: [Words]) -> Repeating? {
        if let repeating = monthDay(around: used) { return repeating }
        if let date = calendarDate(around: used),
           let word = text[..<date.range.lowerBound].firstMatch(of: #/\b(?:every|each|chaque|tous\s+les)\s+$/#.ignoresCase()) {
            return Repeating(repeats: LaterRepeat(unit: .year), day: date, others: [word.range])
        }
        let pattern = #/\b(?:(?:every|each|chaque|tous\s+les|toutes\s+les)\s+(?:(?<count>\d{1,2}|other|deux|trois)\s+)?(?:(?<kind>weekdays?|work(?:ing)?\s*days?|week-?ends?|jours?\s+ouvr[ée]s?|jours?\s+de\s+semaine)|(?<unit>days?|weeks?|months?|years?|jours?|semaines?|mois|ann[ée]es?|ans?)|(?<days>(?:(?:\s|,|&|and|et)*\b(?:(?:sun|mon|tues?|wed(?:nes)?|thu(?:rs?)?|fri|sat(?:ur)?)(?:days?)?|(?:lun|mar|mercre|jeu|vendre|same)dis?|dimanches?|lun|mar|mer|ven|sam|dim)\b)+)|(?<alone>mornings?|afternoons?|evenings?|nights?|matins?|apr[eè]s[- ]midis?|soirs?|midis?))|(?<adverb>daily|weekly|monthly|yearly)(?=\s*$|\s+(?:at|on|\d))|(?<on>on\s+)?(?:(?<plain>weekdays|weekends)|(?<plural>(?:(?:\s|,|&|and)*\b(?:sun|mon|tues|wednes|thurs|fri|satur)days\b)+)))\b(?:\s+(?<part>mornings?|afternoons?|evenings?|nights?|matins?|apr[eè]s[- ]midis?|soirs?|midis?)\b)?/#
        for match in text.matches(of: pattern.ignoresCase().asciiOnlyDigits()) where isFree(match.range, around: used) {
            let count = switch match.count?.lowercased() {
            case nil: 1
            case "other", "deux": 2
            case "trois": 3
            case let count?: max(Int(count)!, 1)
            }
            var repeats: LaterRepeat
            if let kind = (match.kind ?? match.plain)?.lowercased() {
                repeats = kind.contains("end") ? .onWeekends : .onWeekdays
            } else if let names = match.days ?? match.plural {
                let days = names.lowercased().split { !$0.isLetter }.compactMap { Self.weekdays[String($0.prefix(3))] }
                repeats = LaterRepeat(unit: .week, weekdays: days)
            } else {
                let unit = (match.unit ?? match.adverb ?? "day").lowercased()
                repeats = LaterRepeat(unit: unit.hasPrefix("w") || unit.hasPrefix("s") ? .week : unit.hasPrefix("mo") ? .month
                    : unit.hasPrefix("y") || unit.hasPrefix("a") ? .year : .day)
            }
            repeats.every = count
            let time = time(of: (match.part ?? match.alone)?.lowercased())
            // Every 2 weeks on friday, or every year on jan 15.
            if repeats.unit != .day, repeats.weekdays.isEmpty, let date = day(around: used + [match.range]), date.standsAlone {
                return Repeating(repeats: repeats, day: date, others: [match.range])
            }
            // "Mondays are hard" is an idea, and "water the plants on mondays" isn't.
            let saysHowOften = match.on != nil || match.plain == nil && match.plural == nil
            let day = Day(date: now, time: time.minutes, isLate: time.isLate,
                          standsAlone: saysHowOften && standsAtEdge(match.range, around: used), clarity: .withTask, range: match.range)
            return Repeating(repeats: repeats, day: day)
        }
        return nil
    }

    /// A day of each month: every 1st, monthly on the 15th, the 1st of every month, tous les 15 du mois or le 1er de
    /// chaque mois.
    private func monthDay(around used: [Words]) -> Repeating? {
        let pattern = #/\b(?:(?:(?:every|each)\s+month|monthly)\s+on(?:\s+the)?\s+(\d{1,2})(?:st|nd|rd|th)?|(?:every|each)\s+(\d{1,2})(?:st|nd|rd|th)(?:\s+of\s+the\s+month)?|(?:on\s+)?(?:the\s+)?(\d{1,2})(?:st|nd|rd|th)\s+of\s+(?:every|each)\s+month|(?:tous\s+les|chaque)\s+mois\s+le\s+(\d{1,2})(?:er)?|(?:tous\s+les|chaque)\s+(\d{1,2})(?:er)?\s+du\s+mois|le\s+(\d{1,2})(?:er)?\s+de\s+chaque\s+mois)\b/#
        guard let match = text.firstMatch(of: pattern.ignoresCase().asciiOnlyDigits()), isFree(match.range, around: used),
              let number = [match.output.1, match.output.2, match.output.3, match.output.4, match.output.5, match.output.6].compactMap(\.self).first,
              // From the first month that has that day.
              let date = calendar.nextDate(after: calendar.startOfDay(for: now) - 1, matching: DateComponents(day: Int(number)!), matchingPolicy: .strict)
        else { return nil }
        return Repeating(repeats: LaterRepeat(unit: .month),
                         day: Day(date: date, time: context.hours.morning, standsAlone: true, clarity: .withTask, range: match.range))
    }

    // MARK: Projects

    private struct Project {
        let name: String
        let range: Words
        /// Whether it's written as #name, which makes a project of any name.
        var isTagged = false
        /// Whether it's a word of the sentence, as in "check the ACME logs", so the title keeps it.
        var isInSentence = false
    }

    private func project(around used: [Words]) -> Project? {
        let saved = Dictionary(context.projects.map { ($0.lowercased(), $0) }) { first, _ in first }
        // Not #1202, nor the end of C#.
        for match in text.matches(of: #/(?:^|[^\p{L}\p{N}_])(?<tag>#(?<name>\p{L}[\p{L}\p{N}_-]+))/#) {
            let range = match.tag.startIndex..<match.tag.endIndex
            guard isFree(range, around: used) else { continue }
            return Project(name: saved[match.name.lowercased()] ?? String(match.name), range: range, isTagged: true)
        }
        let agents = Dictionary(context.agentProjects.compactMap(LaterSentence.firstWord).map { ($0.lowercased(), $0) }) { first, _ in first }
        for match in text.matches(of: #/\b\p{L}[\p{L}\p{N}_-]+/#) where isFree(match.range, around: used) {
            let word = String(match.output), key = word.lowercased()
            let atEdge = standsAtEdge(match.range, around: used)
            // A project can be called docs, so inside a sentence, or when only a coding agent knows it, it counts once it's
            // written like a name: ACME or StableBar.
            let isName = word.count(where: \.isUppercase) > 1
            if let name = saved[key], atEdge || isName {
                return Project(name: name, range: match.range, isInSentence: !atEdge)
            }
            if let name = agents[key], isName {
                return Project(name: name == key ? word : name, range: match.range, isInSentence: !atEdge)
            }
        }
        return nil
    }

    /// The rest of the project whose `#` ends the sentence.
    private var projectCompletion: String? {
        guard let match = text.firstMatch(of: #/(?:^|[^\p{L}\p{N}_])#(?<typed>[\p{L}\p{N}_-]*)$/#) else { return nil }
        let typed = match.typed.lowercased()
        let known = LaterSentence.knownProjects(context)
        guard let name = known.first(where: { $0.lowercased().hasPrefix(typed) && $0.count > typed.count }) else { return nil }
        let rest = String(name.dropFirst(typed.count))
        return match.typed == typed && !typed.isEmpty ? rest.lowercased() : rest
    }

    // MARK: Words

    private func isFree(_ range: Words, around used: [Words]) -> Bool {
        guard !used.contains(where: { $0.overlaps(range) }) else { return false }
        let words = LaterSentence.words(text[range])
        return !dismissed.contains { " \($0) ".contains(" \(words) ") }
    }

    /// Whether only `used` words and punctuation are before or after `range`.
    private func standsAtEdge(_ range: Words, around used: [Words]) -> Bool {
        isBlank(text.startIndex..<range.lowerBound, around: used) || isBlank(range.upperBound..<text.endIndex, around: used)
    }

    private func isBlank(_ range: Words, around used: [Words]) -> Bool {
        text[range].indices.allSatisfy { index in
            text[index].isWhitespace || text[index].isPunctuation || used.contains { $0.contains(index) }
        }
    }

    func removing(_ used: [Words]) -> String {
        var rest = text
        for range in used.sorted(by: { $0.lowerBound > $1.lowerBound }) { rest.replaceSubrange(range, with: " ") }
        return rest
    }

    private func firstLine(of text: String) -> String {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
    }

    /// `rest` without the words that joined it to its time; nil when nothing else is left.
    private func title(_ rest: String) -> String? {
        let words = rest.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacing(#/^(?:(?:for|to|of|about|that|and|then|the|de|pour|et|puis|à)\b|d['’]|[\s,:;.–—-])+/#.ignoresCase(), with: "")
            .replacing(#/[\s,:;–—-]+$/#, with: "")
        return words.isEmpty ? nil : words.prefix(1).uppercased() + words.dropFirst()
    }
}
