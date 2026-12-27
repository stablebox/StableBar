import Foundation

/// The assistants on this Mac, for every feature that asks one: whether each can answer, and which one, with which model, the
/// person prefers.
@MainActor @Observable
final class Assistants {
    static let shared = Assistants()

    private(set) var statuses: [AgentTool: AgentTool.Status] = [:]
    /// Nil while each feature chooses for itself, and so are its model and effort.
    private(set) var preferred: AgentTool?
    private(set) var model: String?
    private(set) var effort: AgentTool.Effort?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var checking: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        preferred = defaults.string(forKey: "assistant").flatMap(AgentTool.init)
        model = defaults.string(forKey: "assistantModel")
        effort = defaults.string(forKey: "assistantEffort").flatMap(AgentTool.Effort.init)
        for tool in (defaults.stringArray(forKey: "disconnectedAssistants") ?? []).compactMap(AgentTool.init) { statuses[tool] = .disconnected }
    }

    func disconnect(_ tool: AgentTool) {
        statuses[tool] = .disconnected
        if preferred == tool { prefer(nil) }
        saveDisconnected()
    }

    func connect(_ tool: AgentTool) {
        statuses[tool] = .found
        saveDisconnected()
    }

    private func saveDisconnected() {
        defaults.set(AgentTool.allCases.filter { statuses[$0] == .disconnected }.map(\.rawValue), forKey: "disconnectedAssistants")
    }

    func prefer(_ tool: AgentTool?, model: String? = nil, effort: AgentTool.Effort? = nil) {
        preferred = tool
        self.model = model
        self.effort = effort
        defaults.set(tool?.rawValue, forKey: "assistant")
        defaults.set(model, forKey: "assistantModel")
        defaults.set(effort?.rawValue, forKey: "assistantEffort")
    }

    /// Finds the tools on this Mac, first where they usually are, then as the user's terminal does.
    func find() async {
        for tool in AgentTool.allCases where tool.executable != nil && (statuses[tool] ?? .missing) == .missing { statuses[tool] = .found }
        await loadTerminalEnvironment()
        guard !Task.isCancelled else { return }
        for tool in AgentTool.allCases where statuses[tool] != .disconnected {
            if tool.executable == nil { statuses[tool] = .missing } else if (statuses[tool] ?? .missing) == .missing { statuses[tool] = .found }
        }
    }

    /// Finds the tools and asks each whether it can answer, in place of a check that still runs.
    func check() {
        checking?.cancel()
        checking = Task { [weak self] in
            await self?.find()
            let connected = AgentTool.allCases.filter { self?.statuses[$0] != .disconnected }
            await withTaskGroup(of: (AgentTool, AgentTool.Status).self) { group in
                for tool in connected { group.addTask { (tool, await tool.status()) } }
                for await (tool, status) in group where !Task.isCancelled && ![status, .disconnected].contains(self?.statuses[tool]) {
                    self?.statuses[tool] = status
                }
            }
        }
    }

    /// Checks again after an error, showing that it does.
    func retry(_ tool: AgentTool) {
        statuses[tool] = .found
        check()
    }

    /// What a render shows, whatever is on the Mac that draws it.
    func showSample() {
        preferred = nil
        model = nil
        effort = nil
        let models = ["Sonnet", "Opus", "Haiku", "Fable"].map { AgentTool.Model(id: $0.lowercased(), name: $0, efforts: AgentTool.Effort.allCases) }
        statuses = [.claude: .ready(models, account: "mia@example.com"), .codex: .signedOut, .antigravity: .missing]
    }
}
