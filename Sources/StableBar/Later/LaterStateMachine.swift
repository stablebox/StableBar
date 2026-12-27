import Foundation

/// Something kept for later.
struct LaterItem: Codable, Equatable, Identifiable, Sendable {
    let id: String
    /// The person's own words, whatever its title.
    let text: String
    var kind: LaterReading.Kind
    var title: String
    /// When it was saved, or last given a time, which a timer's ring counts from.
    var started: Date
    var due: Date?
    /// The project it's filed under.
    var project: String?
    /// How often it comes back once it's done.
    var repeats: LaterRepeat?
    /// The time it repeats from, which putting it off leaves alone. Set with `repeats`.
    var first: Date?
    /// When its timer was paused, where its time left stands still.
    var pausedAt: Date?
    /// Whether it came due, which it says until it's done or given another time.
    var rang = false

    init(id: String, text: String, reading: LaterReading, at now: Date) {
        self.id = id
        self.text = text
        kind = reading.kind
        title = reading.title
        started = now
        due = reading.when?.date(from: now)
        project = reading.project
        repeats = reading.repeats
        first = repeats == nil ? nil : due
    }

    /// The same item due `when` counted from `now`, or an idea for nil.
    func due(_ when: LaterReading.When?, as kind: LaterReading.Kind? = nil, from now: Date) -> LaterItem {
        LaterItem(id: id, text: text, reading: reading.due(when, as: kind), at: now)
    }

    private var reading: LaterReading { LaterReading(kind: kind, title: title, repeats: repeats, project: project) }

    /// When it rings next. A reminder that repeats rings again at its next time, even if it's still waiting to be done.
    var nextRing: Date? {
        guard pausedAt == nil, let due else { return nil }
        guard rang else { return due }
        guard let repeats, repeats.unit != .second else { return nil }
        return repeats.next(after: due, from: first!)
    }

    /// What's left of it once it's done at `now`: its next time, or nil when it doesn't repeat.
    func following(_ now: Date) -> LaterItem? {
        guard let repeats, let due else { return nil }
        var item = self
        item.started = now
        item.due = repeats.unit == .second ? now.addingTimeInterval(Double(repeats.every)) : repeats.next(after: max(due, now), from: first!)
        item.pausedAt = nil
        item.rang = false
        return item
    }

    /// The same item kept again at `now`, out of History: a timer starts over, and a reminder whose time has passed comes
    /// back without one, unless it repeats.
    func again(at now: Date, id: String) -> LaterItem {
        let when: LaterReading.When? = switch due {
        case let due? where kind == .timer: .after(due.timeIntervalSince(started))
        case let due? where due > now: .at(due)
        case .some: repeats.map { .at($0.next(after: now, from: first!)) }
        case nil: nil
        }
        return LaterItem(id: id, text: text, reading: reading.due(when), at: now)
    }

    /// When it's due as seen at `now`: a timer in the time it has left.
    func when(at now: Date) -> LaterReading.When? {
        due.map { kind == .timer ? .after(max($0.timeIntervalSince(pausedAt ?? now), 60)) : .at($0) }
    }

    /// When it's due as its time picker shows it: one that repeats at its next time, whether or not it's put off.
    func scheduled(at now: Date) -> LaterReading.When? {
        guard let repeats else { return when(at: now) }
        return repeats.unit == .second ? .after(Double(repeats.every)) : .at(repeats.next(after: now, from: first!))
    }

    /// The share of its time left at `date`, from 1 to 0.
    func remaining(at date: Date) -> Double {
        guard let due, due > started else { return 0 }
        return min(max(due.timeIntervalSince(date) / due.timeIntervalSince(started), 0), 1)
    }
}

/// Something done, as History lists it.
struct LaterDone: Codable, Equatable, Identifiable, Sendable {
    let item: LaterItem
    let date: Date

    /// One that repeats is done many times.
    var id: String { "\(item.id)-\(date.timeIntervalSince1970)" }
}

/// What Later saves.
struct LaterContents: Codable, Equatable, Sendable {
    /// In the order they were saved.
    var items: [LaterItem] = []
    /// What's done, oldest first.
    var history: [LaterDone] = []
    /// The names of projects something was filed under, in the order they were first used.
    var projects: [String] = []
}

/// What Later keeps, what the sentence in its field becomes, and when the next item is due. A sentence takes shape as
/// it's typed; what StableBar can't read itself goes to the on-device model, if it's on, and saving never waits for that. Its owner,
/// `Later`, holds the file, the model's answers and the alarm.
struct LaterStateMachine: StateMachine, Equatable {
    enum Mode: Equatable {
        /// The items haven't been read yet.
        case unloaded
        case loading
        case on
        /// No Later widget is on the bar, so nothing comes due.
        case off
    }

    /// The sentence in the field, which its item keeps the id of. Its text can be empty once it has a time or a project.
    struct Draft: Equatable, Sendable {
        let id: String
        var text: String
        var reading: LaterReading
        var spans: [LaterSpan] = []
        var completion: String?
        /// The words the person made plain text, though they read as a time or a project.
        var dismissed: Set<String> = []
        /// The reading whose time the person set, or took away, which typing more leaves alone; nil while the words decide.
        var chosen: LaterReading?
        var chosenProject: String?
        /// What it asks for without saying when, so Return opens the time picker first.
        var wants: LaterReading.Kind?
        /// Whether the time picker is open.
        var isPicking = false
        /// When the model takes it to be for, for the person to accept.
        var suggestion: LaterReading.When?
        /// The several things the model found in it, which are kept one by one. While it's read again, those of the text
        /// before stay, so they don't come and go with each letter.
        var parts: [LaterPart] = []
        /// What the model found that a message asks for, for the person to accept as `parts`.
        var requests: [LaterPart] = []
        /// What it asks of what's already kept. While its `ids` are empty, the model still looks for what it means.
        var request: LaterRequest?
        /// Whether Return was pressed while the model looked, so it's kept if that finds nothing.
        var isSubmitted = false
        /// Whether the person wants it kept as it is: not as `parts`, nor for its `request`.
        var staysWhole = false
        /// Whether the model is still reading it.
        var isWaiting = false

        /// The words to highlight; several things each have their own.
        var highlights: [LaterSpan] { parts.isEmpty ? spans : [] }
        /// The request once what it's about is found.
        var found: LaterRequest? { request.flatMap { $0.ids.isEmpty ? nil : $0 } }
        var hasWords: Bool { text.contains { !$0.isWhitespace } }
        /// Whether there's something to keep: words, or a time, which is enough for a timer.
        var canKeep: Bool { hasWords || reading.when != nil }
    }

    /// Something kept that's open for editing in its row.
    struct Edit: Equatable, Sendable {
        let id: String
        var title: String
        /// Its new time, or none; nil while it keeps the one it has, so its timer counts on.
        var when: LaterReading.When??
        /// What `when` makes it.
        var kind: LaterReading.Kind
        var repeats: LaterRepeat?
        var project: String?
        /// Whether the time picker is open.
        var isPicking = false
    }

    /// What can come back until the popup closes.
    enum Undoable: Equatable, Sendable {
        case done([LaterDone])
        /// Items as they were.
        case changed([LaterItem])
        case cleared([LaterDone])
    }

    enum Event: Equatable {
        /// Whether a Later widget is on the bar, and its settings.
        case configure(active: Bool, LaterConfiguration, at: Date)
        case loaded(LaterContents, at: Date)
        /// The file couldn't be read, which is tried again with the next configuration.
        case loadFailed
        /// The file holds these.
        case saved(LaterContents)
        /// Turning Sync with iCloud on or off gave the file another name.
        case moved
        /// StableBar quits: keeps the open edit, and saves what the file doesn't hold yet.
        case flush(at: Date)
        /// The field holds this text, while coding agents work in these projects.
        case typed(String, agentProjects: [String] = [], at: Date)
        /// The field shows this search from the command palette until the popup closes.
        case search(String, agentProjects: [String] = [], at: Date)
        /// Keeps what the field holds, or does what it asks.
        case submit(at: Date)
        /// Does what a sentence in the command palette asks.
        case apply(LaterRequest, at: Date)
        /// Keeps a sentence from the command palette.
        case add(String, LaterReading, at: Date)
        /// The title of what the model takes the draft's request to be about, or nil for none of what's kept.
        case matched(String, text: String, title: String?, at: Date)
        /// What the model read in the text of the draft or the item with this id, or nil when it couldn't.
        case understood(String, text: String, LaterAnswer?, at: Date)
        /// Opens the time picker for a timer or a reminder, with or without a sentence yet, or closes it.
        case pick(LaterReading.Kind, at: Date)
        /// Closes the time picker and keeps the time.
        case endPick
        /// Gives the draft or the item with this id another time, or none, which makes it an idea.
        case choose(String, LaterReading.When?, as: LaterReading.Kind? = nil, at: Date)
        /// Sets how often the draft comes back, or only once for nil.
        case `repeat`(LaterRepeat?, at: Date)
        /// Puts off what's due.
        case snooze(String, at: Date)
        /// Takes what the draft's message asks for as its parts.
        case acceptRequests
        /// Keeps the draft as one thing, though the model found several or it asks something of what's kept.
        case keepWhole(at: Date)
        /// Files the item with this id, or the draft for nil, under a project, or none.
        case file(String?, under: String?, at: Date)
        /// Stops a timer where it is, or lets it go on.
        case togglePause(String, at: Date)
        /// Opens an item for editing in its row, and keeps the changes to the one open before.
        case beginEdit(String, isPicking: Bool = false, at: Date)
        case edit(Edit)
        case commitEdit(at: Date)
        case cancelEdit
        /// Takes a project off the ones offered; what's filed under it stays.
        case forgetProject(String)
        /// Moves an item to History. One that repeats stays until its next time.
        case done(String, at: Date)
        /// Takes what was just done, and comes back, off the list.
        case stopRepeating(String, at: Date)
        /// Keeps something from History again.
        case restore(LaterDone, at: Date)
        case clearHistory(at: Date)
        /// Brings back what was last done or cleared.
        case undo(at: Date)
        case popupClosed(at: Date)
        case alarm(at: Date)
    }

    enum Effect: Equatable {
        case load
        case save(LaterContents)
        /// Sends `alarm` at this time, in place of the one set before; nil sets none.
        case setAlarm(Date?)
        /// Asks the model about the draft once typing pauses, in place of what it was asked before.
        case understandDraft(id: String, text: String, LaterReading)
        /// Asks the model which of these titles the draft's phrase means, in the same way.
        case matchDraft(id: String, text: String, phrase: String, titles: [String])
        /// Asks the model about an item already saved.
        case understand(id: String, text: String, LaterReading)
        /// The command palette's sentence is kept.
        case confirm(LaterItem)
        /// What the command palette's sentence asked is done to these items, given as they were.
        case confirmChange(LaterRequest, [LaterItem])
        /// Puts what was found on the clipboard.
        case copy(String)
        /// Items came due.
        case ring
    }

    private(set) var mode = Mode.unloaded
    private(set) var contents = LaterContents()
    /// What the file holds, which a save that failed leaves behind.
    private var onDisk = LaterContents()
    private(set) var draft: Draft?
    /// What was being written when a search from the command palette took the field.
    private var setAside: Draft?
    private(set) var edit: Edit?
    private(set) var undoable: Undoable?
    /// The drafts saved before the model read them.
    private var waiting: [String: Draft] = [:]
    private var agentProjects: [String] = []
    private var configuration = LaterConfiguration()

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case let .configure(active, configuration, now):
            self.configuration = configuration
            switch (active, mode) {
            case (true, .unloaded):
                mode = .loading
                return [.load]
            case (true, .off):
                mode = .on
                return update(at: now, saves: false)
            case (true, .on):
                return update(at: now, saves: false)
            case (false, .loading):
                mode = .unloaded
                return []
            case (false, .on):
                mode = .off
                draft = nil
                setAside = nil
                edit = nil
                return [.setAlarm(nil)]
            default: return []
            }
        case let .loaded(contents, now):
            guard mode == .loading else { return [] }
            self.contents = contents
            onDisk = contents
            mode = .on
            return update(at: now, saves: false)
        case .loadFailed:
            if mode == .loading { mode = .unloaded }
            return []
        case let .saved(contents):
            onDisk = contents
            return []
        case .moved:
            return mode == .on || mode == .off ? [.save(contents)] : []
        case let .flush(now):
            let effects = commitEdit(at: now)
            return effects.isEmpty && contents != onDisk ? [.save(contents)] : effects
        case let .typed(text, agentProjects, now):
            guard mode == .on, text != draft?.text else { return [] }
            guard text.contains(where: { !$0.isWhitespace }) || draft?.chosen?.when != nil || draft?.chosenProject != nil else {
                draft = nil
                return []
            }
            self.agentProjects = agentProjects
            if draft == nil { draft = Draft(id: Self.id(at: now), text: text, reading: LaterReading(kind: .idea, title: text)) }
            draft!.text = text
            return readDraft(at: now)
        case let .search(text, agentProjects, now):
            if let draft, draft.request?.isSearch != true { setAside = draft }
            draft = nil
            return handle(.typed(text, agentProjects: agentProjects, at: now))
        case let .submit(now):
            guard let draft, draft.canKeep else { return [] }
            if let found = draft.found {
                if !found.isSearch { self.draft = nil }
                return apply(found, at: now)
            }
            guard draft.request == nil else {
                self.draft!.isSubmitted = true
                return []
            }
            if let kind = draft.wants, draft.reading.when == nil { return handle(.pick(kind, at: now)) }
            self.draft = nil
            guard draft.parts.isEmpty || draft.isWaiting else {
                keep(draft.parts, from: draft.id, at: now)
                return changed
            }
            return keep(draft, at: now)
        case let .add(text, reading, now):
            guard mode == .on else { return [] }
            let draft = Draft(id: Self.id(at: now), text: text, reading: reading, isWaiting: asksModel(text, reading))
            return keep(draft, at: now) + [.confirm(contents.items.last!)]
        case var .apply(request, now):
            // It was matched when the command palette showed it, and what it named can have been split or done since.
            request.ids = request.matching(contents, now: now).ids.filter(request.ids.contains)
            guard !request.ids.isEmpty else { return [] }
            let items = request.items(in: contents)
            return apply(request, at: now) + [.confirmChange(request, items)]
        case let .matched(id, text, title, now):
            guard let draft, draft.id == id, draft.text == text, let request = draft.request, draft.found == nil else { return [] }
            self.draft!.request = title.map { request.about($0, in: contents) }
            guard self.draft!.found == nil else {
                self.draft!.isWaiting = false
                return []
            }
            let effects = readDraft(at: now, asksAboutKept: false)
            return draft.isSubmitted ? handle(.submit(at: now)) : effects
        case let .understood(id, text, answer, now):
            if draft?.id == id {
                guard draft!.text == text, draft!.isWaiting else { return [] }
                draft!.isWaiting = false
                draft!.suggestion = answer?.suggestion
                let project = draft!.chosenProject
                draft!.parts = draft!.chosen == nil && !draft!.staysWhole ? answer?.parts.map { $0.filed(under: project) } ?? [] : []
                draft!.requests = draft!.chosen == nil && !draft!.staysWhole ? answer?.requests ?? [] : []
                if let reading = answer?.reading {
                    draft!.reading.title = reading.title
                    if draft!.chosen == nil, reading.when != nil { draft!.reading = draft!.reading.due(reading.when, as: reading.kind) }
                }
                return []
            }
            guard let saved = waiting[id], saved.text == text, let index = index(of: id) else { return [] }
            waiting[id] = nil
            guard let answer else { return [] }
            guard answer.parts.isEmpty || saved.chosen != nil || saved.staysWhole else {
                let started = contents.items.remove(at: index).started
                keep(answer.parts.map { $0.filed(under: saved.chosenProject) }, from: id, at: started)
                return update(at: now)
            }
            contents.items[index].title = answer.reading.title
            if saved.chosen == nil, contents.items[index].due == nil, let when = answer.reading.when {
                contents.items[index] = contents.items[index].due(when, as: answer.reading.kind, from: contents.items[index].started)
            }
            return changed
        case let .pick(kind, now):
            guard mode == .on else { return [] }
            if draft?.reading.kind == kind {
                draft!.isPicking.toggle()
                return []
            }
            if draft == nil { draft = Draft(id: Self.id(at: now), text: "", reading: LaterReading(kind: .idea, title: "")) }
            draft!.isPicking = true
            return handle(.choose(draft!.id, kind.firstWhen(timer: configuration.timer, now: now), as: kind, at: now))
        case .endPick:
            draft?.isPicking = false
            edit?.isPicking = false
            return []
        case let .choose(id, when, kind, now):
            if draft?.id == id {
                draft!.parts = []
                if draft!.request != nil {
                    draft!.request = nil
                    draft!.isWaiting = false
                }
                guard when != nil else { return clearTime(at: now) }
                draft!.reading = draft!.reading.due(when, as: kind)
                draft!.chosen = draft!.reading
                nameUntitled()
                return []
            }
            guard let index = index(of: id) else { return [] }
            waiting[id] = nil
            contents.items[index] = contents.items[index].due(when, as: kind, from: now)
            return update(at: now)
        case let .repeat(repeats, now):
            draft!.reading = draft!.reading.repeating(repeats, now: now)
            draft!.chosen = draft!.reading
            return []
        case let .snooze(id, now):
            guard let index = index(of: id) else { return [] }
            waiting[id] = nil
            contents.items[index].put(off: now.addingTimeInterval(Double(configuration.snooze) * 60), from: now)
            return changed
        case .acceptRequests:
            let project = draft!.chosenProject
            draft!.parts = draft!.requests.map { $0.filed(under: project) }
            draft!.requests = []
            return []
        case let .keepWhole(now):
            draft!.staysWhole = true
            return readDraft(at: now)
        case let .file(id, project, now):
            guard let id else {
                if draft == nil { draft = Draft(id: Self.id(at: now), text: "", reading: LaterReading(kind: .idea, title: "")) }
                draft!.chosenProject = project
                draft!.reading.project = project
                if project == nil {
                    if dismiss(.project) { return readDraft(at: now) }
                    endWithoutWords()
                }
                return []
            }
            guard let index = index(of: id) else { return [] }
            contents.items[index].project = saved(project)
            waiting[id]?.chosenProject = project
            return changed
        case let .togglePause(id, now):
            guard let index = index(of: id), contents.items[index].due != nil else { return [] }
            waiting[id] = nil
            contents.items[index].togglePause(at: now)
            return update(at: now)
        case let .beginEdit(id, isPicking, now):
            let effects = commitEdit(at: now)
            guard let index = index(of: id) else { return effects }
            let item = contents.items[index]
            edit = Edit(id: id, title: item.title, kind: item.kind, repeats: item.repeats, project: item.project, isPicking: isPicking)
            return effects
        case let .edit(edit):
            if self.edit?.id == edit.id { self.edit = edit }
            return []
        case let .commitEdit(now):
            return commitEdit(at: now)
        case .cancelEdit:
            edit = nil
            return []
        case let .forgetProject(name):
            contents.projects.removeAll { $0 == name }
            return changed
        case let .done(id, now):
            guard index(of: id) != nil else { return [] }
            finish([id], ends: false, at: now)
            return update(at: now)
        case let .stopRepeating(id, now):
            if edit?.id == id { edit = nil }
            contents.items.removeAll { $0.id == id }
            return update(at: now)
        case let .restore(done, now):
            contents.history.removeAll { $0 == done }
            var item = done.item
            // While it still comes back by itself, what's restored is only the one time.
            if index(of: item.id) != nil { item.repeats = nil }
            contents.items.append(item.again(at: now, id: Self.id(at: now)))
            undoable = nil
            return update(at: now)
        case let .clearHistory(now):
            undoable = .cleared(contents.history)
            contents.history = []
            return update(at: now)
        case let .undo(now):
            switch undoable {
            case let .done(done):
                contents.history.removeAll { done.contains($0) }
                putBack(done.map(\.item))
            case let .changed(items): putBack(items)
            case let .cleared(history): contents.history = history + contents.history
            case nil: return []
            }
            undoable = nil
            return update(at: now)
        case let .popupClosed(now):
            undoable = nil
            let effects = commitEdit(at: now)
            // What it found is no use once it's out of sight.
            guard draft == nil || draft!.request?.isSearch == true else { return effects }
            draft = setAside
            setAside = nil
            return draft == nil ? effects : effects + readDraft(at: now)
        case let .alarm(now):
            guard mode == .on else { return [] }
            return update(at: now, saves: false)
        }
    }

    /// The timer that ends next, which the bar shows.
    static func nextTimer(_ items: [LaterItem]) -> LaterItem? {
        items.filter { $0.kind == .timer && !$0.rang && $0.pausedAt == nil }.min { $0.due! < $1.due! }
    }

    /// The timer or reminder that's due next.
    static func next(_ items: [LaterItem]) -> LaterItem? {
        items.filter { $0.due != nil && !$0.rang && $0.pausedAt == nil }.min { $0.due! < $1.due! }
    }

    /// `items` as text: under each project's name the titles filed there, then the others.
    static func list(_ items: [LaterItem]) -> String {
        let titles = Dictionary(grouping: items, by: \.project).mapValues { $0.map { "- \($0.title)" }.joined(separator: "\n") }
        let filed = titles.keys.compactMap(\.self).sorted().map { "\($0)\n\(titles[$0]!)" }
        return (filed + [titles[nil]].compactMap(\.self)).joined(separator: "\n\n")
    }

    private var context: LaterContext { LaterContext(projects: contents.projects, agentProjects: agentProjects, hours: configuration.hours) }

    /// Reads the draft's text again, under what the person chose for it. Without `asksAboutKept` it's something new to keep.
    private mutating func readDraft(at now: Date, asksAboutKept: Bool = true) -> [Effect] {
        let analysis = LaterSentence.analyze(draft!.text, context, dismissed: draft!.dismissed, now: now)
        var reading = analysis.reading
        if let chosen = draft!.chosen { (reading.kind, reading.when, reading.repeats) = (chosen.kind, chosen.when, chosen.repeats) }
        reading.project = draft!.chosenProject ?? reading.project
        draft!.reading = reading
        nameUntitled()
        draft!.spans = analysis.spans
        draft!.completion = analysis.completion
        draft!.wants = draft!.chosen == nil ? analysis.wants : nil
        draft!.isSubmitted = false
        draft!.request = nil
        if asksAboutKept, !draft!.staysWhole, draft!.chosen == nil,
           let request = LaterSentence.request(in: draft!.text, context, now: now)?.matching(contents, now: now) {
            let titles = configuration.appleIntelligence && request.ids.isEmpty ? request.titles(contents) : []
            if !request.ids.isEmpty || !titles.isEmpty {
                draft!.request = request
                draft!.parts = []
                draft!.requests = []
                draft!.suggestion = nil
                draft!.isWaiting = request.ids.isEmpty
                return request.ids.isEmpty ? [.matchDraft(id: draft!.id, text: draft!.text, phrase: request.phrase, titles: titles)] : []
            }
        }
        draft!.isWaiting = asksModel(draft!.text, reading)
        // What a message asked for goes with its text.
        draft!.requests = []
        guard draft!.isWaiting else {
            draft!.parts = []
            draft!.suggestion = nil
            return []
        }
        return [.understandDraft(id: draft!.id, text: draft!.text, reading)]
    }

    /// A timer or reminder without words is called what it is.
    private mutating func nameUntitled() {
        if !draft!.hasWords { draft!.reading.title = draft!.reading.kind.name }
    }

    /// A draft without words is over once its time and its project are gone.
    private mutating func endWithoutWords() {
        if !draft!.hasWords, draft!.chosen?.when == nil, draft!.chosenProject == nil { draft = nil }
    }

    /// Takes the draft's time away, and words that gave it become plain text.
    private mutating func clearTime(at now: Date) -> [Effect] {
        draft!.isPicking = false
        draft!.chosen = dismiss(.when) ? nil : draft!.reading.due(nil)
        let effects = readDraft(at: now)
        endWithoutWords()
        return effects
    }

    /// Keeps each of several things as its own item, in the place of the one with the id `first`.
    private mutating func keep(_ parts: [LaterPart], from first: String, at now: Date) {
        undoable = nil
        for (index, part) in parts.enumerated() {
            var item = LaterItem(id: String(Int(first)! + index), text: part.text, reading: part.reading, at: now)
            item.project = saved(item.project)
            contents.items.append(item)
        }
        contents.items.sort { $0.id < $1.id }
    }

    /// Makes the words that gave the draft its time or project plain text; false when no words did.
    private mutating func dismiss(_ role: LaterSpan.Role) -> Bool {
        let spans = draft!.spans.filter { $0.role == role }
        draft!.dismissed.formUnion(spans.map { LaterSentence.words(draft!.text[$0.range]) })
        return !spans.isEmpty
    }

    /// Does what the person asks with the items it's about. A search copies them and stays in the field.
    private mutating func apply(_ request: LaterRequest, at now: Date) -> [Effect] {
        guard !request.isSearch else {
            let items = request.items(in: contents)
            return [.copy(items.count == 1 ? items[0].text : Self.list(items))]
        }
        switch request.action {
        case .finish, .remove: finish(request.ids, ends: request.action == .remove, at: now)
        default:
            for id in request.ids { waiting[id] = nil }
            undoable = .changed(request.items(in: contents))
            for index in contents.items.indices where request.ids.contains(contents.items[index].id) {
                contents.items[index] = request.applied(to: contents.items[index], at: now)
            }
        }
        return update(at: now)
    }

    /// Moves items to History. Those that repeat stay until their next time, unless it `ends` them.
    private mutating func finish(_ ids: [String], ends: Bool, at now: Date) {
        for id in ids { waiting[id] = nil }
        if let edit, ids.contains(edit.id) { self.edit = nil }
        let done = contents.items.filter { ids.contains($0.id) }.map { LaterDone(item: $0, date: now) }
        contents.items = contents.items.compactMap { ids.contains($0.id) ? ends ? nil : $0.following(now) : $0 }
        contents.history += done
        undoable = .done(done)
    }

    /// Items back as they were, in their places.
    private mutating func putBack(_ items: [LaterItem]) {
        contents.items.removeAll { item in items.contains { $0.id == item.id } }
        contents.items.append(contentsOf: items)
        contents.items.sort { $0.id < $1.id }
    }

    private mutating func commitEdit(at now: Date) -> [Effect] {
        guard let edit, let index = index(of: edit.id) else { return [] }
        self.edit = nil
        var item = contents.items[index]
        if edit.title.contains(where: { !$0.isWhitespace }) { item.title = edit.title }
        item.project = saved(edit.project)
        if let when = edit.when {
            item.repeats = edit.repeats
            item = item.due(when, as: edit.kind, from: now)
        }
        guard item != contents.items[index] else { return [] }
        waiting[edit.id] = nil
        contents.items[index] = item
        return update(at: now)
    }

    /// The saved project called `name`, in any case, which is saved when it's new.
    private mutating func saved(_ name: String?) -> String? {
        guard let name else { return nil }
        if let project = contents.projects.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { return project }
        contents.projects.append(name)
        return name
    }

    private func index(of id: String) -> Int? { contents.items.firstIndex { $0.id == id } }

    /// When an item was first typed or saved, in milliseconds since 1970, which sorts them.
    private static func id(at now: Date) -> String { String(Int(now.timeIntervalSince1970 * 1000)) }

    /// Whether the model could add to `reading`: a title for an idea or a long message, a time StableBar didn't find, or
    /// the several things it holds. Two words or fewer are their own title.
    private func asksModel(_ text: String, _ reading: LaterReading) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace).count
        return configuration.appleIntelligence && (reading.kind == .idea && words > 2 || words > 10 || LaterSentence.mayHoldSeveral(text))
    }

    private mutating func keep(_ draft: Draft, at now: Date) -> [Effect] {
        var item = LaterItem(id: draft.id, text: draft.text, reading: draft.reading, at: now)
        item.project = saved(item.project)
        contents.items.append(item)
        undoable = nil
        guard draft.isWaiting else { return changed }
        waiting[draft.id] = draft
        return changed + [.understand(id: draft.id, text: draft.text, draft.reading)]
    }

    private var changed: [Effect] { [.save(contents), .setAlarm(next)] }

    /// When something rings next, or History's oldest is old enough to go.
    private var next: Date? {
        let forgets = contents.history.first?.date.addingTimeInterval(Double(configuration.historyDays) * 86400)
        return (contents.items.compactMap(\.nextRing) + [forgets].compactMap { $0 }).min()
    }

    /// Marks what came due by `now`, takes what's old enough out of History, and sets the alarm for what's next. Without
    /// `saves` it saves only when one of those changed something.
    private mutating func update(at now: Date, saves: Bool = true) -> [Effect] {
        let oldest = now.addingTimeInterval(Double(-configuration.historyDays) * 86400), kept = contents.history.count
        contents.history.removeAll { $0.date <= oldest }
        var rang = false
        for index in contents.items.indices {
            // One that repeats may have come round more than once while the Mac slept.
            while let due = contents.items[index].nextRing, due <= now {
                contents.items[index].due = due
                contents.items[index].rang = true
                rang = true
            }
        }
        if let found = draft?.found {
            draft!.request = found.remaining(in: contents)
            // It was done in the list instead.
            if draft!.request == nil { draft = nil }
        }
        let saves = saves || rang || contents.history.count < kept
        return (saves ? [.save(contents)] : []) + [.setAlarm(next)] + (rang ? [.ring] : [])
    }
}
