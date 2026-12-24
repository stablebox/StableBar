import AppKit

/// What writes described widgets: a command-line tool of the user's, with its own sign-in, or any chat app through copy
/// and paste.
enum WidgetWriter: String, CaseIterable, Sendable {
    case claude, codex, antigravity, chat

    struct Model: Equatable, Sendable {
        let id: String
        let name: String
    }

    var name: String {
        switch self {
        case .claude: AgentKind.claude.name
        case .codex: AgentKind.codex.name
        case .antigravity: AgentKind.antigravity.name
        case .chat: "a chat app"
        }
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

    var tool: URL? {
        let path = shellEnvironment.withLock { $0["PATH"] } ?? ""
        switch self {
        case .claude: return executableFile(named: "claude", path: path)
        case .codex:
            // The ChatGPT app brings a copy, which shares its sign-in.
            let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex")
            return executableFile(named: "codex", path: path)
                ?? app.flatMap { executableFile(named: "codex", path: $0.appending(path: "Contents/Resources/codex-cli/bin").path) }
        case .antigravity: return executableFile(named: "agy", path: path)
        case .chat: return nil
        }
    }

    /// The models of the user's account, the usual one first.
    func models() async throws -> [Model] {
        guard let tool else { return [] }
        switch self {
        case .claude:
            // Claude Code lists no models, but always knows the newest of each family by these names.
            return ["Sonnet", "Opus", "Haiku", "Fable"].map { Model(id: $0.lowercased(), name: $0) }
        case .codex:
            struct Reply: Decodable {
                struct Result: Decodable { let data: [Entry] }
                struct Entry: Decodable { let model: String; let displayName: String }
                let result: Result
            }
            let reply = try await CodexServer.run(tool) { try await $0.call("model/list") }
            return try JSONDecoder().decode(Reply.self, from: reply).result.data.map { Model(id: $0.model, name: $0.displayName) }
        case .antigravity:
            // One a line, as `gemini-4-neon-low⇥Gemini Neon (Low)`. Its orchestrators only hand out work.
            let output = String(decoding: try await runCommand(tool.path, arguments: ["models"], timeout: 30), as: UTF8.self)
            let models = output.split(separator: "\n").compactMap { line -> Model? in
                let parts = line.split(separator: "\t")
                guard parts.count == 2, !parts[0].contains("orchestrator") else { return nil }
                return Model(id: String(parts[0]), name: String(parts[1]))
            }
            // The others can think for minutes before they write.
            return models.filter { $0.id.hasSuffix("-low") } + models.filter { !$0.id.hasSuffix("-low") }
        case .chat: return []
        }
    }
}

/// Which writer and model the person chose, among those on this Mac.
@MainActor @Observable
final class WidgetWriterChoice {
    private(set) var writers: [WidgetWriter] = [.chat]
    private(set) var models: [WidgetWriter: [WidgetWriter.Model]] = [:]
    private var chosen: WidgetWriter?
    /// Writer → the ID of its model.
    private var chosenModels: [String: String]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        chosen = defaults.string(forKey: "widgetWriter").flatMap(WidgetWriter.init)
        chosenModels = defaults.dictionary(forKey: "widgetWriterModels") as? [String: String] ?? [:]
    }

    var writer: WidgetWriter { chosen.flatMap { writers.contains($0) ? $0 : nil } ?? writers[0] }
    var model: WidgetWriter.Model? {
        let chosen = chosenModels[writer.rawValue]
        guard let models = models[writer] else { return chosen.map { .init(id: $0, name: $0) } }
        return models.first { $0.id == chosen } ?? models.first
    }

    /// Such as “Codex, GPT-6.3-Astra”.
    func title(_ writer: WidgetWriter, model: String?) -> String {
        [writer.title, models[writer]?.first { $0.id == model }?.name].compactMap { $0 }.joined(separator: ", ")
    }

    func choose(_ writer: WidgetWriter, model: WidgetWriter.Model?) {
        chosen = writer
        if let model { chosenModels[writer.rawValue] = model.id }
        defaults.set(writer.rawValue, forKey: "widgetWriter")
        defaults.set(chosenModels, forKey: "widgetWriterModels")
    }

    /// Finds the tools on this Mac.
    func findWriters() {
        let found = WidgetWriter.allCases.filter { $0 == .chat || $0.tool != nil }
        if found != writers { writers = found }
    }

    /// Asks each tool for its models, once.
    func loadModels() async {
        await withTaskGroup(of: (WidgetWriter, [WidgetWriter.Model]?).self) { group in
            for writer in writers where models[writer] == nil { group.addTask { (writer, try? await writer.models()) } }
            for await (writer, found) in group { models[writer] = found }
        }
    }

    /// What a render shows, whatever is on the Mac that draws it.
    func showSample() {
        chosen = nil
        chosenModels = [:]
        writers = [.claude, .codex, .antigravity, .chat]
        models = [.claude: [.init(id: "sonnet", name: "Sonnet")]]
    }
}
