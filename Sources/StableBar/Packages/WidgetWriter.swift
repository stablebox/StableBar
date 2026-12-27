import Foundation

/// What writes described widgets: a command-line tool of the user's, with its own sign-in, or any chat app through copy
/// and paste.
enum WidgetWriter: String, CaseIterable, Decodable, Sendable {
    case claude, codex, antigravity, chat

    var name: String {
        tool?.name ?? "a chat app"
    }

    /// On its own, as in a menu.
    var title: String { self == .chat ? "A chat app, by copy and paste" : name }

    /// Where the person's words go.
    var note: String {
        switch self {
        case .claude: "Your own Claude Code writes it: your words go to Anthropic and count toward your plan."
        case .codex: "Your own Codex writes it: your words go to OpenAI and count toward your plan."
        case .antigravity: "Your own Antigravity writes it: your words go to Google and count toward your plan."
        case .chat: "You paste the request into Claude, ChatGPT or another chat app, and its answer back here."
        }
    }

    /// The tool that writes, or nil for a chat app.
    var tool: AgentTool? { AgentTool(rawValue: rawValue) }
}

/// Which writer, model and effort the person chose for widgets, or the shared default while they chose none.
@MainActor @Observable
final class WidgetWriterChoice {
    let assistants: Assistants
    private var chosen: WidgetWriter?
    /// Writer → the ID of its model, and how long that thinks.
    private var chosenModels: [String: String]
    private var chosenEfforts: [String: String]
    @ObservationIgnored private let defaults: UserDefaults

    init(assistants: Assistants = .shared, defaults: UserDefaults = .standard) {
        self.assistants = assistants
        self.defaults = defaults
        chosen = defaults.string(forKey: "widgetWriter").flatMap(WidgetWriter.init)
        chosenModels = defaults.dictionary(forKey: "widgetWriterModels") as? [String: String] ?? [:]
        chosenEfforts = defaults.dictionary(forKey: "widgetWriterEfforts") as? [String: String] ?? [:]
        // StableBar 0.24.0 saved them as one.
        let antigravity = WidgetWriter.antigravity.rawValue
        if chosenEfforts[antigravity] == nil, let (model, effort) = chosenModels[antigravity].flatMap(antigravityEffort) {
            chosenModels[antigravity] = model
            chosenEfforts[antigravity] = effort.rawValue
        }
    }

    func status(of writer: WidgetWriter) -> AgentTool.Status? {
        writer.tool.map { assistants.statuses[$0] } ?? .ready([])
    }

    /// The chosen one while it's there to use, or the first that can write.
    var writer: WidgetWriter {
        for writer in [chosen, assistants.preferred.flatMap { WidgetWriter(rawValue: $0.rawValue) }] {
            if let writer, let status = status(of: writer), ![.missing, .disconnected].contains(status) { return writer }
        }
        return WidgetWriter.allCases.first { writer in
            switch status(of: writer) {
            case .found, .ready: true
            case .missing, .disconnected, .signedOut, .broken, nil: false
            }
        }!
    }

    var model: AgentTool.Model? { model(of: writer) }
    var effort: AgentTool.Effort? { model.flatMap { effort(of: writer, with: $0) } }
    /// Until the person signs in, asking it can only fail.
    var isSignedOut: Bool { status(of: writer) == .signedOut }
    /// Whether the person chose one for widgets, apart from the default.
    var isOwn: Bool { chosen != nil }

    func models(of writer: WidgetWriter) -> [AgentTool.Model] {
        if case let .ready(models, _) = status(of: writer) { models } else { [] }
    }

    func model(of writer: WidgetWriter) -> AgentTool.Model? {
        let chosen = chosenModels[writer.rawValue] ?? (followsDefault(writer) ? assistants.model : nil), models = models(of: writer)
        // Before its models are known.
        if models.isEmpty { return chosen.map { .init(id: $0, name: $0) } }
        return models.first { $0.id == chosen } ?? models.first
    }

    /// The chosen effort, or the nearest shorter one that `model` has.
    func effort(of writer: WidgetWriter, with model: AgentTool.Model) -> AgentTool.Effort? {
        let chosen = chosenEfforts[writer.rawValue].flatMap(AgentTool.Effort.init) ?? (followsDefault(writer) ? assistants.effort : nil)
        if models(of: writer).isEmpty { return chosen }
        // The others can think for minutes before they write.
        let wanted = AgentTool.Effort.allCases.prefix { $0 != chosen ?? (writer == .claude ? .medium : .low) }.count
        return model.efforts.last { AgentTool.Effort.allCases.firstIndex(of: $0)! <= wanted } ?? model.efforts.first
    }

    /// Whether it uses the default's model and effort: one saved with its own model never does.
    private func followsDefault(_ writer: WidgetWriter) -> Bool {
        chosenModels[writer.rawValue] == nil && writer.tool != nil && writer.tool == assistants.preferred
    }

    /// Such as “Codex, GPT-6.3-Astra”.
    func title(_ writer: WidgetWriter, model: String?) -> String {
        [writer.title, models(of: writer).first { $0.id == model }?.name].compactMap { $0 }.joined(separator: ", ")
    }

    func choose(_ writer: WidgetWriter, model: AgentTool.Model?, effort: AgentTool.Effort? = nil) {
        chosen = writer
        defaults.set(writer.rawValue, forKey: "widgetWriter")
        guard let model else { return }
        chosenModels[writer.rawValue] = model.id
        chosenEfforts[writer.rawValue] = (effort ?? self.effort(of: writer, with: model))?.rawValue
        defaults.set(chosenModels, forKey: "widgetWriterModels")
        defaults.set(chosenEfforts, forKey: "widgetWriterEfforts")
    }

    /// Follows the default again.
    func useDefault() {
        chosen = nil
        chosenModels = [:]
        chosenEfforts = [:]
        for key in ["widgetWriter", "widgetWriterModels", "widgetWriterEfforts"] { defaults.removeObject(forKey: key) }
    }

    /// What a render shows, whatever is on the Mac that draws it.
    func showSample() {
        chosen = nil
        chosenModels = [:]
        chosenEfforts = [:]
        assistants.showSample()
    }
}
