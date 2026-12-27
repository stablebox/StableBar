import AppKit
import SwiftUI

/// What's kept for later: timers, reminders and ideas, from the Later widget's field and the command palette.
/// `LaterStateMachine` decides what a sentence becomes and what's due; this owner holds the file, the model's answers
/// and the alarm.
@MainActor @Observable
final class Later {
    static var shared = Later()

    /// In the order they were saved.
    private(set) var items: [LaterItem] = []
    /// The names of projects something was filed under.
    private(set) var projects: [String] = []
    private(set) var draft: LaterStateMachine.Draft?
    /// What's open for editing in its row.
    private(set) var edit: LaterStateMachine.Edit?
    /// What's done, oldest first.
    private(set) var history: [LaterDone] = []
    /// What can come back until the popup closes.
    private(set) var undoable: LaterStateMachine.Undoable?
    private(set) var configuration = LaterConfiguration()
    /// Whether the popup shows History in place of the list.
    var showsHistory = false
    @ObservationIgnored weak var store: BarStore?
    @ObservationIgnored private var machine = LaterStateMachine()
    @ObservationIgnored private var file: LaterFile?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var alarm: Task<Void, Never>?
    @ObservationIgnored private var saving = LatestWrite<LaterContents>()
    /// Called once the saves under way have finished, so StableBar can quit.
    @ObservationIgnored private var saved: (@MainActor () -> Void)?

    init() {}

    /// The items as a scene draws them, without a file or an alarm: with `typed` in the field, the time picker open for
    /// `picking`, the `things` the model found or what it `asks` for, and the item with the id `editing` open for editing.
    init(sample contents: LaterContents, configuration: LaterConfiguration = LaterConfiguration(), typed: String = "",
         picking: LaterReading.Kind? = nil, things: [String] = [], asks: [String] = [], editing: String? = nil, at now: Date) {
        self.configuration = configuration
        var events: [LaterStateMachine.Event] = [.configure(active: true, configuration, at: now), .loaded(contents, at: now),
                                                 .typed(typed, agentProjects: agentProjects, at: now)]
        if let picking { events.append(.pick(picking, at: now)) }
        if let editing { events.append(.beginEdit(editing, isPicking: true, at: now)) }
        for event in events { _ = machine.handle(event) }
        if let draft = machine.draft, !(things + asks).isEmpty {
            let parts = LaterSentence.parts(things, of: typed, context, now: now)
            let requests = LaterSentence.requests(asks.map { ($0, $0, "") }, in: typed, under: draft.reading.project, context, now: now)
            _ = machine.handle(.understood(draft.id, text: typed, LaterAnswer(reading: draft.reading, parts: parts, requests: requests), at: now))
        }
        publish()
    }

    /// Whether a Later widget is on the bar and its items are read, so there's somewhere to keep more.
    var isOn: Bool { machine.mode == .on }

    /// What the bar shows: what's due, or the next one its settings choose.
    var shown: LaterItem? {
        items.first(where: \.rang) ?? {
            switch configuration.shows {
            case .timer: LaterStateMachine.nextTimer(items)
            case .next: LaterStateMachine.next(items)
            case .icon: nil
            }
        }()
    }

    /// What VoiceOver reads of `shown`.
    var status: String? {
        shown.map { $0.rang ? "\($0.title) is due" : "\($0.title), \($0.kind == .timer ? "ends at " : "")\(LaterTime.label($0.due!, now: .now))" }
    }

    /// The projects coding agents work in.
    var agentProjects: [String] { AgentSessions.shared.sessions.map(\.project) }

    /// What sentences are read with.
    var context: LaterContext { LaterContext(projects: projects, agentProjects: agentProjects, hours: configuration.hours) }

    /// What a sentence in the command palette can ask about.
    var contents: LaterContents { machine.contents }

    var knownProjects: [String] { LaterSentence.knownProjects(context) }

    /// `active` while a Later widget is on the bar.
    func configure(active: Bool, _ configuration: LaterConfiguration, file: LaterFile) {
        let old = self.file
        self.file = file
        if let old, old.url != file.url { send(.moved) }
        if self.configuration != configuration { self.configuration = configuration }
        send(.configure(active: active, configuration, at: .now))
    }

    func popupOpened() {
        if configuration.appleIntelligence { LaterModel.prewarm() }
    }

    func type(_ text: String) { send(.typed(text, agentProjects: agentProjects, at: .now)) }
    func submit() { send(.submit(at: .now)) }
    func add(_ text: String, as reading: LaterReading? = nil) {
        let reading = reading ?? LaterSentence.analyze(text, context, now: .now).reading
        send(.add(text, reading, at: .now))
    }
    /// Does what `text`, a sentence in the command palette, asks. What it looks for shows in the popup.
    func answer(_ text: String, _ request: LaterRequest) {
        guard request.isSearch else { return send(.apply(request, at: .now)) }
        send(.search(text, agentProjects: agentProjects, at: .now))
        openPopup()
    }
    func pick(_ kind: LaterReading.Kind) { send(.pick(kind, at: .now)) }
    func endPick() { send(.endPick) }
    func choose(_ id: String, _ when: LaterReading.When?, as kind: LaterReading.Kind? = nil) { send(.choose(id, when, as: kind, at: .now)) }
    func `repeat`(_ repeats: LaterRepeat?) { send(.repeat(repeats, at: .now)) }
    func snooze(_ id: String) { send(.snooze(id, at: .now)) }
    func acceptRequests() { send(.acceptRequests) }
    func keepWhole() { send(.keepWhole(at: .now)) }
    /// Files the item with this id, or what's in the field for nil.
    func file(_ id: String? = nil, under project: String?) { send(.file(id, under: project, at: .now)) }
    func forget(project: String) { send(.forgetProject(project)) }
    func togglePause(_ id: String) { send(.togglePause(id, at: .now)) }
    func beginEdit(_ id: String, isPicking: Bool = false) { send(.beginEdit(id, isPicking: isPicking, at: .now)) }
    func change(_ edit: LaterStateMachine.Edit) { send(.edit(edit)) }
    func commitEdit() { send(.commitEdit(at: .now)) }
    func cancelEdit() { send(.cancelEdit) }
    func done(_ id: String) { send(.done(id, at: .now)) }
    func stopRepeating(_ id: String) { send(.stopRepeating(id, at: .now)) }
    func restore(_ done: LaterDone) { send(.restore(done, at: .now)) }
    func clearHistory() { send(.clearHistory(at: .now)) }
    func undo() { send(.undo(at: .now)) }
    func popupClosed() {
        showsHistory = false
        send(.popupClosed(at: .now))
    }

    /// The command palette's command that keeps what's typed, whatever it is.
    static var paletteEntry: PaletteEntry {
        var command = PaletteCommand(id: CommandPaletteStateMachine.laterID, title: "Save for Later", kind: .stableBar,
                                     subtitle: "A timer, a reminder or an idea", symbol: "bookmark",
                                     keywords: ["remind", "reminder", "timer", "idea", "note", "todo"], verb: "Save")
        command.argument = "Timer, reminder or idea"
        command.isFallback = true
        return PaletteEntry(command: command, runWithInput: { shared.add($0) }) {}
    }

    /// Saves what isn't saved yet and calls `done` once it's written; false when there's nothing to write, and `done`
    /// isn't called.
    func finishSaving(done: @escaping @MainActor () -> Void) -> Bool {
        send(.flush(at: .now))
        guard saving.mode != .idle else { return false }
        saved = done
        return true
    }

    private func send(_ event: LaterStateMachine.Event) {
        let effects = machine.handle(event)
        publish()
        for effect in effects { perform(effect) }
    }

    /// The bar draws the items, so what changes only the popup, such as typing, leaves them alone.
    private func publish() {
        if items != machine.contents.items { items = machine.contents.items }
        if projects != machine.contents.projects { projects = machine.contents.projects }
        if draft != machine.draft { draft = machine.draft }
        if edit != machine.edit { edit = machine.edit }
        if history != machine.contents.history { history = machine.contents.history }
        if undoable != machine.undoable { undoable = machine.undoable }
    }

    private func perform(_ effect: LaterStateMachine.Effect) {
        switch effect {
        case .load:
            let file = file!
            Task {
                do {
                    send(.loaded(try await BlockingWork.run { try file.load() }, at: .now))
                } catch {
                    send(.loadFailed)
                    FeedbackToast.shared.show("Couldn’t read what you kept for later", detail: errorMessage(error), symbol: "bookmark", tone: .warning)
                }
            }
        case let .save(contents): save(saving.handle(.set(contents)))
        case let .setAlarm(date):
            alarm?.cancel()
            alarm = date.map { date in
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(max(date.timeIntervalSinceNow, 0)), tolerance: .milliseconds(200))
                    guard !Task.isCancelled else { return }
                    self?.send(.alarm(at: .now))
                }
            }
        case let .understandDraft(id, text, found):
            let context = context
            reading?.cancel()
            reading = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                let understood = await LaterModel.read(text, reading: found, context, now: .now)
                self?.send(.understood(id, text: text, understood, at: .now))
            }
        case let .matchDraft(id, text, phrase, titles):
            reading?.cancel()
            reading = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                let title = await LaterModel.title(for: phrase, among: titles)
                self?.send(.matched(id, text: text, title: title, at: .now))
            }
        case let .understand(id, text, found):
            Task {
                let understood = await LaterModel.read(text, reading: found, context, now: .now)
                send(.understood(id, text: text, understood, at: .now))
            }
        case let .confirm(item):
            let detail = [item.project, item.repeats.map { LaterTime.label($0, from: item.first!) } ?? item.due.map { LaterTime.label($0, now: .now) } ?? "Saved for later"]
                .compactMap { $0 }.joined(separator: " · ")
            FeedbackToast.shared.show(item.title, detail: detail, symbol: item.kind.symbol, tone: .neutral)
        case let .confirmChange(request, items):
            let now = Date.now
            FeedbackToast.shared.show(LaterTime.names(items), detail: LaterTime.label(request, items, now: now, isDone: true), symbol: request.action.symbol, tone: .neutral)
        case let .copy(text): ClipboardHistory.shared.put(text, pasting: false)
        case .ring:
            if configuration.sounds { ControlSounds.shared.play(.attention) }
            // It lists everything kept, so it stays closed while the screen is shared.
            if configuration.openPopup, !Autopilot.shared.screenSharing { openPopup(leavesKeyboard: true) }
        }
    }

    /// Opens the Later widget's popup on the active display.
    private func openPopup(leavesKeyboard: Bool = false) {
        guard let store, let widget = store.configuration?.widgets.first(where: { $0.enabled && $0.content == .later }),
              store.widgetScripts.popupWidgetID != widget.id else { return }
        try? store.openPopup(widget.id, leavesKeyboard: leavesKeyboard)
    }

    /// Writes the items and projects off the main thread; while one save runs, only the latest waits.
    private func save(_ effects: [LatestWrite<LaterContents>.Effect]) {
        for case let .write(contents) in effects {
            let file = file!
            Task {
                do {
                    try await BlockingWork.run { try file.save(contents) }
                    send(.saved(contents))
                } catch {
                    FeedbackToast.shared.show("Couldn’t save what you kept for later", detail: errorMessage(error), symbol: "bookmark", tone: .warning)
                }
                save(saving.handle(.finished))
                if saving.mode == .idle, let saved {
                    self.saved = nil
                    saved()
                }
            }
        }
    }
}

/// The file that holds what's kept for later, readable only by its user. Bars started with different `--config` files each
/// keep their own.
struct LaterFile: Sendable {
    static let root = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Application Support/StableBar/Later", directoryHint: .isDirectory)

    let url: URL

    init(configuration: URL, root: URL = Self.root) {
        url = root.appending(path: "\(configurationKey(configuration)).json")
    }

    func load() throws -> LaterContents {
        guard FileManager.default.fileExists(atPath: url.path) else { return LaterContents() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(LaterContents.self, from: Data(contentsOf: url))
    }

    func save(_ contents: LaterContents) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manager = FileManager.default
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try encoder.encode(contents).write(to: url, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
