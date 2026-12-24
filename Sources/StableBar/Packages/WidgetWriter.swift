import AppKit
import os

/// What writes described widgets: a command-line tool of the user's, with its own sign-in, or any chat app through copy
/// and paste.
enum WidgetWriter: String, CaseIterable, Decodable, Sendable {
    case claude, codex, antigravity, chat

    /// How long a model thinks before it writes.
    enum Effort: String, CaseIterable, Encodable, Sendable {
        case low, medium, high, xhigh, max

        var name: String { self == .xhigh ? "Extra high" : rawValue.capitalized }
    }

    struct Model: Equatable, Sendable {
        let id: String
        let name: String
        /// From the shortest, or none when it can't be chosen.
        var efforts: [Effort] = []
    }

    /// What StableBar knows of one on this Mac.
    enum Status: Equatable, Sendable {
        case missing
        /// It's there, and hasn't said yet whether it can write.
        case found
        case signedOut
        /// It runs into this error.
        case broken(String)
        case ready([Model])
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

    /// The command to sign in with, in Terminal.
    var signIn: String {
        switch self {
        case .claude: "claude auth login"
        // The ChatGPT app's copy isn't on the terminal's `PATH`.
        case .codex: tool.map { $0.path.contains(".app/") ? "'\($0.path)' login" : "codex login" } ?? ""
        case .antigravity: "agy login"
        case .chat: ""
        }
    }

    var website: URL {
        switch self {
        case .claude: URL(string: "https://claude.com/claude-code")!
        case .codex: URL(string: "https://developers.openai.com/codex/cli")!
        case .antigravity: URL(string: "https://antigravity.google")!
        case .chat: URL(string: "https://claude.ai")!
        }
    }

    /// What the tools are found and run with, as in the user's terminal: one installed with npm needs the `node` on its `PATH`,
    /// and a sign-in can depend on a variable such as `CLAUDE_CONFIG_DIR`.
    static var environment: [String: String] {
        withToolFolders(terminalEnvironment.withLock { $0 } ?? shellEnvironment.withLock { $0 })
    }

    var tool: URL? {
        let path = Self.environment["PATH"]!
        switch self {
        case .claude: return executableFile(named: "claude", path: path)
        case .codex:
            // The ChatGPT app brings a copy.
            let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex")
            return executableFile(named: "codex", path: path)
                ?? app.flatMap { executableFile(named: "codex", path: $0.appending(path: "Contents/Resources/codex-cli/bin").path) }
        case .antigravity: return executableFile(named: "agy", path: path)
        case .chat: return nil
        }
    }

    /// Whether it can write, and with which models, the usual one first.
    func status() async -> Status {
        guard let tool else { return self == .chat ? .ready([]) : .missing }
        do {
            switch self {
            case .claude:
                struct Account: Decodable { let loggedIn: Bool }
                do {
                    _ = try await runCommand(tool.path, arguments: ["auth", "status"], timeout: 30, environment: Self.environment)
                } catch let failure as CommandFailure {
                    guard let account = try? JSONDecoder().decode(Account.self, from: failure.stdout), !account.loggedIn else { throw failure }
                    return .signedOut
                }
                // Claude Code lists no models, but always knows the newest of each family by these names.
                return .ready(["Sonnet", "Opus", "Haiku", "Fable"].map { Model(id: $0.lowercased(), name: $0, efforts: Effort.allCases) })
            case .codex:
                return try await CodexServer.run(tool, environment: Self.environment) { server in
                    let account = try JSONDecoder().decode(CodexReply<CodexAccount>.self, from: await server.call("account/read")).result
                    if account.account == nil, account.requiresOpenaiAuth { return .signedOut }
                    let models = try JSONDecoder().decode(CodexReply<CodexModels>.self, from: await server.call("model/list")).result.data
                    return .ready(models.map { model in
                        let efforts = model.supportedReasoningEfforts.map(\.reasoningEffort)
                        return Model(id: model.model, name: model.displayName, efforts: Effort.allCases.filter { efforts.contains($0.rawValue) })
                    })
                }
            case .antigravity:
                do {
                    _ = try await runCommand(tool.path, arguments: ["login", "--status"], timeout: 30, environment: Self.environment)
                } catch let failure as CommandFailure where failure.exitStatus == 1 {
                    return .signedOut
                } catch let failure as CommandFailure where failure.exitStatus == 2 {
                    // An older one doesn't know the question.
                }
                let output = try await runCommand(tool.path, arguments: ["models"], timeout: 30, environment: Self.environment)
                return .ready(antigravityModels(String(decoding: output, as: UTF8.self)))
            case .chat: return .ready([])
            }
        } catch {
            return .broken(errorMessage(error))
        }
    }
}

/// The environment of the user's terminal once it's been read.
private let terminalEnvironment = OSAllocatedUnfairLock<[String: String]?>(initialState: nil)

struct CodexReply<Result: Decodable>: Decodable { let result: Result }
private struct CodexAccount: Decodable {
    struct Account: Decodable {}
    let account: Account?
    let requiresOpenaiAuth: Bool
}
private struct CodexModels: Decodable {
    struct Model: Decodable {
        struct Effort: Decodable { let reasoningEffort: String }
        let model: String
        let displayName: String
        let supportedReasoningEfforts: [Effort]
    }
    let data: [Model]
}

/// The models `agy models` lists, one for each effort, such as `gemini-4-neon-low⇥Gemini Neon (Low)`.
func antigravityModels(_ output: String) -> [WidgetWriter.Model] {
    var models: [WidgetWriter.Model] = []
    for line in output.split(separator: "\n") {
        let parts = line.split(separator: "\t")
        // Its orchestrators only hand out work.
        guard parts.count == 2, !parts[0].contains("orchestrator") else { continue }
        guard let (id, effort) = antigravityEffort(String(parts[0])) else {
            models.append(.init(id: String(parts[0]), name: String(parts[1])))
            continue
        }
        if !models.contains(where: { $0.id == id }) { models.append(.init(id: id, name: String(parts[1].replacing(/\ \([^(]+\)$/, with: "")))) }
        let index = models.firstIndex { $0.id == id }!
        models[index].efforts = WidgetWriter.Effort.allCases.filter { $0 == effort || models[index].efforts.contains($0) }
    }
    return models
}

/// The model and the effort in an ID such as `gemini-4-neon-low`.
private func antigravityEffort(_ id: String) -> (model: String, effort: WidgetWriter.Effort)? {
    id.wholeMatch(of: /(.+)-(low|medium|high|xhigh|max)/).map { (String($0.1), WidgetWriter.Effort(rawValue: String($0.2))!) }
}

/// Which writer, model and effort the person chose, among those on this Mac.
@MainActor @Observable
final class WidgetWriterChoice {
    private(set) var statuses: [WidgetWriter: WidgetWriter.Status] = [.chat: .ready([])]
    private var chosen: WidgetWriter?
    /// Writer → the ID of its model, and how long that thinks.
    private var chosenModels: [String: String]
    private var chosenEfforts: [String: String]
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var check: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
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

    /// The chosen one while it's on this Mac, or the first that can write.
    var writer: WidgetWriter {
        if let chosen, let status = statuses[chosen], status != .missing { return chosen }
        return WidgetWriter.allCases.first { writer in
            switch statuses[writer] {
            case .found, .ready: true
            case .missing, .signedOut, .broken, nil: false
            }
        }!
    }

    var model: WidgetWriter.Model? { model(of: writer) }
    var effort: WidgetWriter.Effort? { model.flatMap { effort(of: writer, with: $0) } }

    func models(of writer: WidgetWriter) -> [WidgetWriter.Model] {
        if case let .ready(models) = statuses[writer] { models } else { [] }
    }

    func model(of writer: WidgetWriter) -> WidgetWriter.Model? {
        let chosen = chosenModels[writer.rawValue], models = models(of: writer)
        // Before its models are known.
        if models.isEmpty { return chosen.map { .init(id: $0, name: $0) } }
        return models.first { $0.id == chosen } ?? models.first
    }

    /// The chosen effort, or the nearest shorter one that `model` has.
    func effort(of writer: WidgetWriter, with model: WidgetWriter.Model) -> WidgetWriter.Effort? {
        let chosen = chosenEfforts[writer.rawValue].flatMap(WidgetWriter.Effort.init)
        if models(of: writer).isEmpty { return chosen }
        // The others can think for minutes before they write.
        let wanted = WidgetWriter.Effort.allCases.prefix { $0 != chosen ?? (writer == .claude ? .medium : .low) }.count
        return model.efforts.last { WidgetWriter.Effort.allCases.firstIndex(of: $0)! <= wanted } ?? model.efforts.first
    }

    /// Such as “Codex, GPT-6.3-Astra”.
    func title(_ writer: WidgetWriter, model: String?) -> String {
        [writer.title, models(of: writer).first { $0.id == model }?.name].compactMap { $0 }.joined(separator: ", ")
    }

    func choose(_ writer: WidgetWriter, model: WidgetWriter.Model?, effort: WidgetWriter.Effort? = nil) {
        chosen = writer
        defaults.set(writer.rawValue, forKey: "widgetWriter")
        guard let model else { return }
        chosenModels[writer.rawValue] = model.id
        chosenEfforts[writer.rawValue] = (effort ?? self.effort(of: writer, with: model))?.rawValue
        defaults.set(chosenModels, forKey: "widgetWriterModels")
        defaults.set(chosenEfforts, forKey: "widgetWriterEfforts")
    }

    /// Finds the tools on this Mac, first where they usually are, then as the user's terminal does.
    func findWriters() async {
        for writer in WidgetWriter.allCases where writer.tool != nil && (statuses[writer] ?? .missing) == .missing { statuses[writer] = .found }
        let variables = await readTerminalEnvironment()
        guard !Task.isCancelled else { return }
        terminalEnvironment.withLock { $0 = variables ?? $0 }
        for writer in WidgetWriter.allCases where writer != .chat {
            if writer.tool == nil { statuses[writer] = .missing } else if (statuses[writer] ?? .missing) == .missing { statuses[writer] = .found }
        }
    }

    /// Finds the tools and asks each whether it can write, in place of a check that still runs.
    func checkWriters() {
        check?.cancel()
        check = Task { [weak self] in
            await self?.findWriters()
            await withTaskGroup(of: (WidgetWriter, WidgetWriter.Status).self) { group in
                for writer in WidgetWriter.allCases { group.addTask { (writer, await writer.status()) } }
                for await (writer, status) in group where !Task.isCancelled && self?.statuses[writer] != status { self?.statuses[writer] = status }
            }
        }
    }

    /// What a render shows, whatever is on the Mac that draws it.
    func showSample() {
        chosen = nil
        chosenModels = [:]
        chosenEfforts = [:]
        let models = ["Sonnet", "Opus", "Haiku", "Fable"].map { WidgetWriter.Model(id: $0.lowercased(), name: $0, efforts: WidgetWriter.Effort.allCases) }
        statuses = [.claude: .ready(models), .codex: .signedOut, .antigravity: .missing, .chat: .ready([])]
    }
}
