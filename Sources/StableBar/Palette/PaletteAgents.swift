import AppKit

/// The coding agents in the palette: their sessions, to switch to, and a question for each agent installed whose
/// command-line tool answers without a terminal, which the palette shows the answer of.
@MainActor
enum PaletteAgents {
    private static let askers: [AgentTool: (_ model: String?, _ effort: String?) -> [String]] = [
        .claude: { ["-p", "--permission-mode", "plan", "--no-session-persistence"] + option("--model", $0) + option("--effort", $1) },
        .codex: {
            ["exec", "--skip-git-repo-check", "--ephemeral", "-s", "read-only", "-C", NSHomeDirectory()]
                + option("-m", $0) + option("-c", $1.map { "model_reasoning_effort=\"\($0)\"" })
        },
    ]
    private static let askPrefix = "agent:ask:"

    static func entries(_ sessions: AgentSessions = .shared) -> [PaletteEntry] {
        // The default assistant first.
        let assistants = Assistants.shared, preferred = assistants.preferred
        let tools = AgentTool.allCases.filter { askers[$0] != nil && assistants.statuses[$0] != .disconnected }
        let asks = (tools.filter { $0 == preferred } + tools.filter { $0 != preferred }).compactMap { tool -> PaletteEntry? in
            guard tool.executable != nil else { return nil }
            var command = PaletteCommand(id: askPrefix + tool.rawValue, title: "Ask \(tool.name)", kind: .agent, keywords: ["ai", "question"])
            command.verb = "Ask"
            command.argument = "Question"
            command.isFallback = true
            command.listedBeforeTyping = .whenRecent
            // The palette asks it itself, and shows the answer.
            return PaletteEntry(command: command) {}
        }
        return sessions.listed.map { session in
            PaletteEntry(command: PaletteCommand(id: "agent:\(session.id)", title: session.name, kind: .agent,
                                                 subtitle: [session.agent, session.machine.status.title, session.task].compactMap { $0 }
                                                     .joined(separator: " · "),
                                                 appIcon: session.host?.bundleID)) {
                sessions.jump(to: session)
            }
        } + asks
    }

    /// What the agent of `command`, a question for one, answers to `question`.
    static func answer(_ question: String, for command: PaletteCommand) async throws -> String {
        let tool = AgentTool(rawValue: String(CommandPaletteStateMachine.commandID(of: command).dropFirst(askPrefix.count)))!
        guard let executable = tool.executable else {
            throw CommandFailure(message: "\(tool.name) isn’t installed.")
        }
        do {
            // From the home folder, as in a new terminal, rather than StableBar's working folder, the root of the disk.
            let output = try await runCommand(executable.path, arguments: arguments(for: tool, question), timeout: 300,
                                              environment: terminalEnvironment, directory: FileManager.default.homeDirectoryForCurrentUser.path)
            return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        } catch let failure as CommandFailure {
            throw await tool.status() == .signedOut ? AssistantSignedOut(tool: tool) : failure
        }
    }

    /// Read-only, with the tool's own model and effort unless it's the default assistant and those are set.
    static func arguments(for tool: AgentTool, _ question: String, assistants: Assistants = .shared) -> [String] {
        let isPreferred = tool == assistants.preferred
        return askers[tool]!(isPreferred ? assistants.model : nil, isPreferred ? assistants.effort?.rawValue : nil) + ["--", question]
    }

    private static func option(_ name: String, _ value: String?) -> [String] { value.map { [name, $0] } ?? [] }
}

/// Return on it in the palette opens Settings › AI assistants.
struct AssistantSignedOut: LocalizedError {
    let tool: AgentTool
    var errorDescription: String? { "\(tool.name) isn’t signed in." }
}
