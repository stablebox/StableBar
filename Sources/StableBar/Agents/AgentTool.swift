import AppKit

/// The command-line tool of a coding agent that StableBar runs itself. Every feature finds, installs and signs in to one
/// through this.
enum AgentTool: String, CaseIterable, Sendable {
    case claude, codex, antigravity

    /// How long a model thinks before it answers.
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
        /// The person doesn't want StableBar to use it. It stays signed in for everything else.
        case disconnected
        /// It's there, and hasn't said yet whether it can answer.
        case found
        case signedOut
        /// It runs into this error.
        case broken(String)
        /// The usual model is the first. `account` is the one it says it's signed in to.
        case ready([Model], account: String? = nil)
    }

    var name: String { AgentKind(rawValue: rawValue)!.name }

    var maker: String {
        switch self {
        case .claude: "Anthropic"
        case .codex: "OpenAI"
        case .antigravity: "Google"
        }
    }

    /// The one the user's terminal runs, or nil when it isn't on this Mac. Run it with `terminalEnvironment`.
    var executable: URL? {
        let path = terminalEnvironment["PATH"]!
        switch self {
        case .claude: return executableFile(named: "claude", path: path)
        case .codex:
            if let codex = executableFile(named: "codex", path: path) { return codex }
            // The ChatGPT app brings a copy.
            let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex")
            return app.flatMap { executableFile(named: "codex", path: $0.appending(path: "Contents/Resources/codex-cli/bin").path) }
        case .antigravity: return executableFile(named: "agy", path: path)
        }
    }

    /// Its maker's own installer, which puts it in `~/.local/bin`, then its sign-in.
    var installCommand: String {
        switch self {
        case .claude: "curl -fsSL https://claude.ai/install.sh | bash && ~/.local/bin/claude auth login"
        case .codex: "curl -fsSL https://chatgpt.com/codex/install.sh | CODEX_NON_INTERACTIVE=1 sh && ~/.local/bin/codex login"
        case .antigravity: "curl -fsSL https://antigravity.google/cli/install.sh | bash && ~/.local/bin/agy login"
        }
    }

    /// Its own sign-in.
    var signInCommand: String {
        CommandLineTool.quoted(executable?.path ?? "") + (self == .claude ? " auth login" : " login")
    }

    /// Whether it can answer, as it says itself.
    func status() async -> Status {
        guard let executable else { return .missing }
        do {
            switch self {
            case .claude:
                struct Account: Decodable {
                    let loggedIn: Bool
                    let email: String?
                }
                let output: Data
                do {
                    output = try await runCommand(executable.path, arguments: ["auth", "status"], timeout: 30, environment: terminalEnvironment)
                } catch let failure as CommandFailure {
                    guard let account = try? JSONDecoder().decode(Account.self, from: failure.stdout), !account.loggedIn else { throw failure }
                    return .signedOut
                }
                // Claude Code lists no models, but always knows the newest of each family by these names.
                return .ready(["Sonnet", "Opus", "Haiku", "Fable"].map { Model(id: $0.lowercased(), name: $0, efforts: Effort.allCases) },
                              account: (try? JSONDecoder().decode(Account.self, from: output))?.email)
            case .codex:
                return try await CodexServer.run(executable) { server in
                    let account = try JSONDecoder().decode(CodexReply<CodexAccount>.self, from: await server.call("account/read")).result
                    if account.account == nil, account.requiresOpenaiAuth { return .signedOut }
                    let models = try JSONDecoder().decode(CodexReply<CodexModels>.self, from: await server.call("model/list")).result.data
                    return .ready(models.map { model in
                        let efforts = model.supportedReasoningEfforts.map(\.reasoningEffort)
                        return Model(id: model.model, name: model.displayName, efforts: Effort.allCases.filter { efforts.contains($0.rawValue) })
                    }, account: account.account?.email)
                }
            case .antigravity:
                var account: String?
                do {
                    let output = try await runCommand(executable.path, arguments: ["login", "--status"], timeout: 30, environment: terminalEnvironment)
                    account = String(decoding: output, as: UTF8.self).firstMatch(of: /[^\s<(]+@[^\s>)]+/).map { String($0.0) }
                } catch let failure as CommandFailure where failure.exitStatus == 1 {
                    return .signedOut
                } catch let failure as CommandFailure where failure.exitStatus == 2 {
                    // An older one doesn't know the question.
                }
                let output = try await runCommand(executable.path, arguments: ["models"], timeout: 30, environment: terminalEnvironment)
                return .ready(antigravityModels(String(decoding: output, as: UTF8.self)), account: account)
            }
        } catch {
            return .broken(errorMessage(error))
        }
    }
}

struct CodexReply<Result: Decodable>: Decodable { let result: Result }
private struct CodexAccount: Decodable {
    struct Account: Decodable { let email: String? }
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
func antigravityModels(_ output: String) -> [AgentTool.Model] {
    var models: [AgentTool.Model] = []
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
        models[index].efforts = AgentTool.Effort.allCases.filter { $0 == effort || models[index].efforts.contains($0) }
    }
    return models
}

/// The model and the effort in an ID such as `gemini-4-neon-low`.
func antigravityEffort(_ id: String) -> (model: String, effort: AgentTool.Effort)? {
    id.wholeMatch(of: /(.+)-(low|medium|high|xhigh|max)/).map { (String($0.1), AgentTool.Effort(rawValue: String($0.2))!) }
}
