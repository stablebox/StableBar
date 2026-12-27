import Foundation

/// What a sentence asks of what's already kept, such as "push the call to friday", "done with the invoice" or "what did I
/// do last week".
struct LaterRequest: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        case finish
        /// Takes it off the list, also when it repeats.
        case remove
        /// To this time or, unless the sentence `saysTime`, to its day at the time it has now.
        case move(LaterReading.When, saysTime: Bool)
        case postpone(TimeInterval)
        case pause, resume
        /// Shows it, also when it's done.
        case find
        /// Shows what was done between these dates, or ever.
        case recall(Range<Date>?)

        var symbol: String {
            switch self {
            case .finish: "checkmark"
            case .remove: "xmark.bin"
            case .move: "calendar"
            case .postpone: "goforward"
            case .pause: "pause.fill"
            case .resume: "play.fill"
            case .find, .recall: "magnifyingglass"
            }
        }
    }

    let action: Action
    /// The words that say which, such as "the invoice".
    let phrase: String
    /// What it's about: items, and what's done for `find` and `recall`. Empty until something is found.
    var ids: [String] = []

    init(_ action: Action, _ phrase: some StringProtocol) {
        self.action = action
        self.phrase = phrase.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
    }

    /// Whether it only shows what it's about.
    var isSearch: Bool {
        switch action {
        case .find, .recall: true
        default: false
        }
    }

    /// What its button says, such as Move or, for several, Move 3.
    var verb: String {
        let verb = switch action {
        case .finish: "Done"
        case .remove: "Remove"
        case .move: "Move"
        case .postpone: "Add"
        case .pause: "Pause"
        case .resume: "Resume"
        case .find, .recall: "Copy"
        }
        return ids.count == 1 ? verb : "\(verb) \(ids.count)"
    }

    /// The same request for what its words name: each starts a word of the title or the project. "The timer" is the one that
    /// ends next, and "everything" what's due before the time it moves to.
    func matching(_ contents: LaterContents, now: Date) -> LaterRequest {
        let spoken = Self.words(phrase)
        let isAll = spoken.contains { Self.everything.contains($0) || Self.kinds[$0] != nil && $0.hasSuffix("s") }
        let words = names
        var candidates = candidates(contents).filter { _, item in
            let own = Self.words([item.title, item.project ?? "", isSearch ? item.text : ""].joined(separator: " "))
            return words.allSatisfy { word in own.contains { $0.hasPrefix(word) || $0.count > 3 && word.hasPrefix($0) } }
        }
        if case .recall = action {
            // Without a name, it's everything done then.
        } else if words.isEmpty {
            guard isAll || kind != nil && !isSearch else { return self }
            if let kind { candidates.removeAll { $0.item.kind != kind } }
            if !isAll { candidates = candidates.min { ($0.item.due ?? .distantFuture) < ($1.item.due ?? .distantFuture) }.map { [$0] } ?? [] }
        }
        if isAll, case let .move(when, saysTime) = action {
            let date = when.date(from: now), limit = saysTime ? date : Calendar.autoupdatingCurrent.startOfDay(for: date)
            candidates.removeAll { $0.item.kind != .reminder || $0.item.repeats != nil || $0.item.due! >= limit }
        }
        var request = self
        request.ids = candidates.map(\.id)
        return request
    }

    /// The same request for what's called `title`.
    func about(_ title: String, in contents: LaterContents) -> LaterRequest {
        var request = self
        request.ids = candidates(contents).filter { $0.item.title == title }.map(\.id)
        return request
    }

    /// The same request for what it still applies to, or nil once that's nothing.
    func remaining(in contents: LaterContents) -> LaterRequest? {
        var request = self
        request.ids = candidates(contents).map(\.id).filter(ids.contains)
        return request.ids.isEmpty ? nil : request
    }

    /// The items it's about, those kept first.
    func items(in contents: LaterContents) -> [LaterItem] {
        candidates(contents).filter { ids.contains($0.id) }.map(\.item)
    }

    /// What the model can pick from when no words match. A long phrase is a sentence of its own, not the name of something,
    /// and the model loses its way among more than 40.
    func titles(_ contents: LaterContents) -> [String] {
        guard !names.isEmpty, phrase.split(whereSeparator: \.isWhitespace).count <= 6 else { return [] }
        let titles = candidates(contents).map(\.item.title).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return Array(titles.prefix(40))
    }

    /// `item` as a change leaves it.
    func applied(to item: LaterItem, at now: Date) -> LaterItem {
        var item = item
        switch action {
        case let .move(when, saysTime):
            var date = when.date(from: now)
            if !saysTime, item.kind == .reminder {
                let time = Calendar.autoupdatingCurrent.dateComponents([.hour, .minute], from: item.due!)
                date = Calendar.autoupdatingCurrent.date(bySettingHour: time.hour!, minute: time.minute!, second: 0, of: date)!
            }
            // One that repeats is only put off this time.
            guard item.repeats != nil, item.kind == .reminder else { return item.due(.at(date), from: now) }
            item.put(off: date, from: now)
        case let .postpone(seconds):
            item.put(off: max(item.due!, item.pausedAt ?? now) + seconds, from: item.rang ? now : item.started)
        case .pause, .resume: item.togglePause(at: now)
        case .finish, .remove, .find, .recall: break
        }
        return item
    }

    /// What it can be about. "The pasta timer" leaves out an idea called Pasta, but not one called Timer widget.
    private func candidates(_ contents: LaterContents) -> [(id: String, item: LaterItem)] {
        let kind = kind, kept = contents.items.filter { item in
            isSearch || kind == nil || item.kind == kind || Self.words(item.title).contains { Self.kinds[$0] == kind }
        }.map { (id: $0.id, item: $0) }
        let done = contents.history.reversed()
        return switch action {
        case .finish, .remove, .move: kept
        case .postpone: kept.filter { $0.item.due != nil }
        case .pause: kept.filter { $0.item.kind == .timer && !$0.item.rang && $0.item.pausedAt == nil }
        case .resume: kept.filter { $0.item.pausedAt != nil }
        case .find: kept + done.map { ($0.id, $0.item) }
        case let .recall(dates): done.filter { dates?.contains($0.date) != false }.map { ($0.id, $0.item) }
        }
    }

    // MARK: Words

    /// The kind its words name, as "the pasta timer" does.
    private var kind: LaterReading.Kind? { Self.words(phrase).lazy.compactMap { Self.kinds[$0] }.first }

    /// The words of `phrase` that can name something.
    private var names: [String] {
        Self.words(phrase).filter { !Self.fillers.contains($0) && !Self.everything.contains($0) && Self.kinds[$0] == nil }
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static let kinds: [String: LaterReading.Kind] = [
        "timer": .timer, "timers": .timer, "countdown": .timer, "minuteur": .timer, "minuteurs": .timer, "chrono": .timer,
        "reminder": .reminder, "reminders": .reminder, "rappel": .reminder, "rappels": .reminder,
        "idea": .idea, "ideas": .idea, "idee": .idea, "idees": .idea,
    ]
    private static let everything: Set = ["everything", "all", "every", "tout", "tous", "toutes"]
    private static let fillers: Set = [
        "a", "an", "the", "my", "that", "this", "these", "those", "it", "of", "for", "to", "with", "about", "on", "in", "at", "i", "me", "was", "is",
        "s", "today", "please", "thing", "things", "stuff", "something", "anything", "note", "notes", "write", "wrote", "say", "said", "save", "saved", "have",
        "le", "la", "les", "l", "un", "une", "des", "du", "de", "d", "mon", "ma", "mes", "ce", "cet", "cette", "ces", "que", "qu", "pour", "avec",
        "sur", "au", "aux", "chez", "c", "j", "ai", "aujourd", "hui", "truc", "chose", "quelque", "ecrit", "dit",
    ]
}

extension LaterItem {
    /// Due at `date`, its time left counted from `start`; what it repeats from stays.
    mutating func put(off date: Date, from start: Date) {
        started = start
        due = date
        rang = false
    }

    mutating func togglePause(at now: Date) {
        if let pausedAt {
            let pause = now.timeIntervalSince(pausedAt)
            started += pause
            due! += pause
            self.pausedAt = nil
        } else {
            pausedAt = now
        }
    }
}

extension LaterReader {
    /// What the sentence asks of what's kept, which counts only once something kept matches: "cancel my gym membership" is
    /// otherwise something to do.
    func request() -> LaterRequest? {
        guard !text.contains(where: \.isNewline) else { return nil }
        return recall() ?? change() ?? find()
    }

    private func change() -> LaterRequest? {
        if let rest = rest(after: #/^\s*(?:please\s+)?(?:move|push|postpone|delay|shift|reschedule|bump|snooze|d[ée]cale[rz]?|repousse[rz]?|reporte[rz]?|d[ée]place[rz]?)\s+/#) {
            return rest.moving()
        }
        if let rest = rest(after: #/^\s*(?:add|give|ajoute[rz]?|rajoute[rz]?)\s+/#), let duration = rest.duration(in: rest.text[...], isSaid: true),
           duration.range.lowerBound == rest.text.startIndex,
           let word = rest.text[duration.range.upperBound...].prefixMatch(of: #/\s+(?:more\s+)?(?:to|on|for|à|au|aux|sur|pour)\s+/#.ignoresCase()) {
            return LaterRequest(.postpone(duration.seconds), rest.text[word.range.upperBound...])
        }
        // With a time, it's something to do then: "cancel the subscription on friday".
        guard let request = namedChange(), time(around: []) == nil else { return nil }
        return request
    }

    /// A change that starts with its verb and ends with what it's about, or says that something is done.
    private func namedChange() -> LaterRequest? {
        if let match = text.wholeMatch(of: #/\s*(?:mark\s+(?<a>.+?)\s+(?:as\s+)?(?:done|finished)|(?<b>.+?)\s+is\s+(?:done|finished)|marque[rz]?\s+(?<c>.+?)\s+comme\s+(?:fait|fini|termin[ée])e?|(?<d>.+?)\s+(?:c['’])?est\s+(?:fait|fini|termin[ée])e?)\W*/#.ignoresCase()) {
            return LaterRequest(.finish, match.a ?? match.b ?? match.c ?? match.d!)
        }
        if let match = text.wholeMatch(of: #/\s*mets?\s+(.+?)\s+en\s+pause\W*/#.ignoresCase()) { return LaterRequest(.pause, match.output.1) }
        let openers: [(LaterRequest.Action, Regex<Substring>)] = [
            (.finish, #/^\s*(?:(?:i['’]?m|i\s+am|i['’]?ve|i)\s+)?(?:done|finished|completed)\s+(?:with\s+)?/#),
            (.finish, #/^\s*j['’]ai\s+(?:d[ée]j[àa]\s+)?(?:fini|termin[ée]|fait)\s+/#),
            (.remove, #/^\s*(?:please\s+)?(?:cancel|delete|remove|drop|forget|stop|annule[rz]?|supprime[rz]?|enl[èe]ve[rz]?|efface[rz]?|oublie[rz]?|arr[êe]te[rz]?)\s+/#),
            (.pause, #/^\s*(?:pause|mets?\s+en\s+pause)\s+/#),
            (.resume, #/^\s*(?:resume|unpause|continue|reprends?|relance[rz]?)\s+/#),
        ]
        for (action, opener) in openers {
            if let rest = rest(after: opener) { return LaterRequest(action, rest.text) }
        }
        return nil
    }

    /// What follows "move": the call to friday 15h, everything to tomorrow, the call back 30 minutes or l'appel de 2h.
    private func moving() -> LaterRequest? {
        let duration = duration(in: text[...], isSaid: false)
        if let duration, let word = text[..<duration.range.lowerBound].firstMatch(of: #/(?:\s+(?:back|by|for|de))+\s+$|\s+d['’]$/#.ignoresCase()) {
            return LaterRequest(.postpone(duration.seconds), text[..<word.range.lowerBound])
        }
        for word in text.matches(of: #/\s+(?:back\s+)?(?:to|until|till|à|au|pour)\s+/#.ignoresCase()) {
            let when = text[word.range.upperBound...]
            // To 4 is at 4.
            for when in [String(when), "at \(when)"] {
                let reader = reader(when)
                if let time = reader.time(around: []), time.repeats == nil, reader.removing(time.ranges).allSatisfy(\.isWhitespace) {
                    return LaterRequest(.move(time.when, saysTime: time.saysTime), text[..<word.range.lowerBound])
                }
            }
        }
        if let time = time(around: []) {
            return time.repeats == nil ? LaterRequest(.move(time.when, saysTime: time.saysTime), removing(time.ranges)) : nil
        }
        return duration.map { LaterRequest(.postpone($0.seconds), removing([$0.range])) }
    }

    private func find() -> LaterRequest? {
        let openers: [Regex<Substring>] = [
            // "Find a plumber" is something to do.
            #/^\s*(?:find|search(?:\s+for)?|look\s+up|show(?:\s+me)?|trouve|retrouve|cherche|montre(?:[- ]moi)?)\s+(?!(?:an?|some|new|une?|des)\b)/#,
            #/^\s*(?:what|where|when)(?:['’]s|\s+(?:was|is|were|are|did|do))\s+(?:i\s+)?/#,
            #/^\s*(?:did|do|have)\s+i\s+(?:ever\s+)?/#,
            #/^\s*(?:that|cette)\s+(?:note|idea|id[ée]e|thing)\s+(?:about|on|for|sur|de|pour)\s+/#,
            #/^\s*(?:qu['’]est[- ]ce\s+que|est[- ]ce\s+que|quand|c['’](?:était|est)\s+quoi|o[uù]\s+est|quelle?\s+(?:est|était))\s+(?:est[- ]ce\s+que\s+)?(?:j['’]ai\s+)?/#,
        ]
        for opener in openers {
            if let rest = rest(after: opener) { return LaterRequest(.find, rest.text) }
        }
        return nil
    }

    /// What did I do last week, what did I finish for ACME, done yesterday, recap this week or qu'est-ce que j'ai fait hier.
    private func recall() -> LaterRequest? {
        let window = window()
        let words = window.map { removing([$0.range]) } ?? text
        let isQuestion = #/^\s*(?:what\s+(?:(?:did|have)\s+i|i\s+have|i['’]ve|i)\s+(?:(?:get|got|gotten)\s+)?(?:do|done|did|finish(?:ed)?|completed?)|qu['’]est[- ]ce\s+que\s+j['’]ai\s+(?:fait|fini|termin[ée])|(?:ce\s+que\s+)?j['’]ai\s+(?:fait|fini|termin[ée])\s+quoi|ce\s+que\s+j['’]ai\s+(?:fait|fini|termin[ée]))\b/#
        let isHeading = #/^\s*(?:done|finished|recap|summary|history|fait|fini|r[ée]cap|r[ée]sum[ée]|bilan|historique)\b/#
        let reader = reader(words)
        guard let rest = reader.rest(after: isQuestion) ?? (window == nil ? nil : reader.rest(after: isHeading)) else { return nil }
        return LaterRequest(.recall(window?.dates), rest.text)
    }

    /// Today, yesterday, this or last week or month.
    private func window() -> (dates: Range<Date>, range: Range<String.Index>)? {
        guard let match = text.firstMatch(of: #/\b(?:(?<today>today|aujourd['’]hui)|(?<yesterday>yesterday|hier)|(?:(?<last>last)|this)\s+(?<unit>week|month)|cette\s+semaine|ce\s+mois(?:[- ]ci)?|(?<before>(?:la\s+)?semaine\s+(?:derni[èe]re|pass[ée]e)|(?:le\s+)?mois\s+(?:dernier|pass[ée])))(?!\w)/#.ignoresCase())
        else { return nil }
        let unit: Calendar.Component = match.today != nil || match.yesterday != nil ? .day : match.output.0.lowercased().contains(#/mo(?:is|nth)/#) ? .month : .weekOfYear
        let isLast = match.yesterday != nil || match.last != nil || match.before != nil
        let dates = calendar.dateInterval(of: unit, for: isLast ? calendar.date(byAdding: unit, value: -1, to: now)! : now)!
        return (dates.start..<dates.end, match.range)
    }

    /// The sentence after `opener`, or nil when it doesn't start with that or ends there.
    private func rest(after opener: Regex<Substring>) -> LaterReader? {
        text.prefixMatch(of: opener.ignoresCase()).map { reader(String(text[$0.range.upperBound...])) }
    }

    private func reader(_ text: String) -> LaterReader { LaterReader(text: text, context: context, now: now, calendar: calendar) }
}
