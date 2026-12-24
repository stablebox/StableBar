import AppKit

/// The coding agents in the palette: their sessions, to switch to, and a question for each agent installed whose
/// command-line tool answers without a terminal, which the palette shows the answer of.
@MainActor
enum PaletteAgents {
    private static let askers: [AgentTool: (String) -> [String]] = [
        .claude: { ["-p", "--permission-mode", "plan", "--no-session-persistence", "--", $0] },
        .codex: { ["exec", "--skip-git-repo-check", "--ephemeral", "-s", "read-only", "-C", NSHomeDirectory(), "--", $0] },
    ]
    private static let askPrefix = "agent:ask:"

    static func entries(_ sessions: AgentSessions = .shared) -> [PaletteEntry] {
        let asks = askers.keys.sorted { $0.name < $1.name }.compactMap { tool -> PaletteEntry? in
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
        // From the home folder, as in a new terminal, rather than StableBar's working folder, the root of the disk.
        let output = try await runCommand(executable.path, arguments: askers[tool]!(question), timeout: 300, environment: terminalEnvironment,
                                          directory: FileManager.default.homeDirectoryForCurrentUser.path)
        return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
