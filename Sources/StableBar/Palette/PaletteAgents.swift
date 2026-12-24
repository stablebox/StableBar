import AppKit

/// The coding agents in the palette: their sessions, to switch to, and a question for each agent installed whose
/// command-line tool answers without a terminal, which the palette shows the answer of.
@MainActor
enum PaletteAgents {
    private static let askers: [AgentKind: (tool: String, arguments: (String) -> [String])] = [
        .claude: ("claude", { ["-p", "--permission-mode", "plan", "--no-session-persistence", "--", $0] }),
        .codex: ("codex", { ["exec", "--skip-git-repo-check", "--ephemeral", "-s", "read-only", "-C", NSHomeDirectory(), "--", $0] }),
    ]
    private static let askPrefix = "agent:ask:"

    static func entries(_ sessions: AgentSessions = .shared) -> [PaletteEntry] {
        let path = withToolFolders(shellEnvironment.withLock { $0 })["PATH"]!
        let asks = askers.keys.sorted { $0.name < $1.name }.compactMap { kind -> PaletteEntry? in
            guard executableFile(named: askers[kind]!.tool, path: path) != nil else { return nil }
            var command = PaletteCommand(id: askPrefix + kind.rawValue, title: "Ask \(kind.name)", kind: .agent, keywords: ["ai", "question"])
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
        let kind = AgentKind(rawValue: String(CommandPaletteStateMachine.commandID(of: command).dropFirst(askPrefix.count)))!
        let asker = askers[kind]!
        guard let tool = executableFile(named: asker.tool, path: withToolFolders(shellEnvironment.withLock { $0 })["PATH"]!) else {
            throw CommandFailure(message: "\(kind.name) isn’t installed.")
        }
        // From the home folder, as in a new terminal, rather than StableBar's working folder, the root of the disk.
        let output = try await runCommand(tool.path, arguments: asker.arguments(question), timeout: 300,
                                          directory: FileManager.default.homeDirectoryForCurrentUser.path)
        return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
