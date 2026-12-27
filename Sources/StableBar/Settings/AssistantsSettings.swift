import SwiftUI

/// Settings › AI assistants: the assistants on this Mac, what each needs before it answers, and the one features use by default.
struct AssistantsSettings: View {
    let editor: ConfigurationEditor
    private let assistants = Assistants.shared

    var body: some View {
        SettingsGroup("Assistants", detail: "StableBar uses your own, with their own sign-ins.") {
            ForEach(AgentTool.allCases, id: \.self) { AssistantRow(tool: $0, assistants: assistants) }
        }
        .checksAssistants(assistants)
        .searchTarget(SettingsSearchResult.assistants.id)
        SettingsGroup("Default", detail: "A feature where you chose an assistant yourself keeps your choice.") {
            SettingRow(title: "Assistant", hint: "Automatic uses the first one that’s ready.") {
                SettingsMenu(title: "Assistant", selectedTitle: assistants.preferred?.name ?? "Automatic") {
                    choices("Assistant", selection: Binding(get: { assistants.preferred }, set: { assistants.prefer($0) }),
                            AgentTool.allCases.filter { assistants.statuses[$0] != .disconnected }.map { ($0, $0.name) })
                }
            }
            if let tool = assistants.preferred, case let .ready(models, _) = assistants.statuses[tool] {
                let model = models.first { $0.id == assistants.model }
                SettingRow(title: "Model") {
                    SettingsMenu(title: "Model", selectedTitle: model?.name ?? assistants.model ?? "Automatic") {
                        choices("Model", selection: Binding(get: { assistants.model }, set: { assistants.prefer(tool, model: $0) }),
                                models.map { ($0.id, $0.name) })
                    }
                }
                if let model, !model.efforts.isEmpty {
                    SettingRow(title: "Thinking", hint: "More thinking takes longer and uses more of your plan.") {
                        SettingsMenu(title: "Thinking", selectedTitle: assistants.effort?.name ?? "Automatic") {
                            choices("Thinking", selection: Binding(get: { assistants.effort }, set: { assistants.prefer(tool, model: model.id, effort: $0) }),
                                    model.efforts.map { ($0, $0.name) })
                        }
                    }
                }
            }
        }
        SettingsGroup("Where they’re used", detail: "Store widgets such as AI usage and Quick ask use the same sign-ins.") {
            ForEach([LabsFeature.describeWidget, .commandPalette, .agents], id: \.self) { feature in
                link(feature.title, use(of: feature)) {
                    editor.section = .labs
                    editor.labsFeature = feature
                }
            }
            link("Send feedback", "Looks into a problem in your terminal before you report it.") {
                editor.section = .help
                editor.helpSelection = .feedback
            }
        }
    }

    private func use(of feature: LabsFeature) -> String {
        switch feature {
        case .describeWidget:
            let choice = editor.store.packageLibrary.described.choice
            return "Builds widgets from your words, now with \(choice.writer.name)\(choice.isOwn ? ", which you chose there" : "")."
        case .commandPalette: return "Answers questions with Claude Code or Codex."
        default: return feature.summary
        }
    }

    private func choices<Value: Hashable>(_ title: String, selection: Binding<Value?>, _ options: [(Value, String)]) -> some View {
        Picker(title, selection: selection) {
            Text("Automatic").tag(Value?.none)
            ForEach(options, id: \.0) { Text($0.1).tag(Optional($0.0)) }
        }
        .pickerStyle(.inline)
    }

    private func link(_ title: String, _ hint: String, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            SettingRow(title: title, hint: hint) {
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct AssistantRow: View {
    let tool: AgentTool
    let assistants: Assistants
    @State private var error: String?

    var body: some View {
        SettingRow(title: tool.name, hint: error ?? hint) {
            switch assistants.statuses[tool] {
            case nil, .found: ProgressView().controlSize(.small)
            case .ready:
                SettingsCheck("Ready")
                Button("Disconnect") { assistants.disconnect(tool) }
            case .missing, .disconnected, .signedOut, .broken: AssistantFixButton(tool: tool, assistants: assistants, error: $error)
            }
        }
        .onChange(of: assistants.statuses[tool]) { error = nil }
    }

    private var hint: String {
        switch assistants.statuses[tool] {
        case nil, .found: "Checking…"
        case let .ready(_, account): account.map { "Signed in as \($0)." } ?? "Signed in."
        case .disconnected: "Disconnected. StableBar doesn’t use it, and it stays signed in everywhere else."
        case .signedOut: "On this Mac, but not signed in."
        case let .broken(error): "On this Mac, but doesn’t run: \(error)"
        case .missing:
            switch tool {
            case .claude: "Not on this Mac. The Claude app alone isn’t enough. It needs a paid Claude plan."
            case .codex: "Not on this Mac. The ChatGPT app also brings it."
            case .antigravity: "Not on this Mac. The Antigravity app doesn’t bring agy, its command-line tool."
            }
        }
    }
}

/// Gets an assistant to answer: its maker's installer or its own sign-in in the terminal, connecting it again, or another check
/// after an error.
struct AssistantFixButton: View {
    let tool: AgentTool
    let assistants: Assistants
    @Binding var error: String?

    var body: some View {
        switch assistants.statuses[tool] {
        case .missing: Button("Install…") { runInTerminal(tool.installCommand) }.help("Opens your terminal with \(tool.maker)’s installer, then its sign-in")
        case .signedOut: Button("Sign in…") { runInTerminal(tool.signInCommand) }.help("Opens your terminal with \(tool.name)’s own sign-in")
        case .disconnected:
            Button("Connect") {
                assistants.connect(tool)
                assistants.check()
            }
        case .broken: Button("Check again") { assistants.retry(tool) }
        case .found, .ready, nil: EmptyView()
        }
    }

    private func runInTerminal(_ command: String) {
        do {
            try openInTerminal(command, script: FileManager.default.temporaryDirectory.appending(path: "StableBar-\(tool.rawValue)"))
            error = nil
        } catch {
            self.error = errorMessage(error)
        }
    }
}

extension View {
    /// Checks the assistants when this appears, and when the person comes back, such as after signing in to one in Terminal.
    func checksAssistants(_ assistants: Assistants) -> some View { modifier(AssistantsCheck(assistants: assistants)) }
}

private struct AssistantsCheck: ViewModifier {
    let assistants: Assistants
    @Environment(\.offscreenSnapshot) private var offscreen

    func body(content: Content) -> some View {
        content
            .onAppear(perform: check)
            .onReceive(NotificationCenter.default.publisher(for: loginShellEnvironmentLoaded)) { _ in check() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in check() }
    }

    private func check() {
        if !offscreen { assistants.check() }
    }
}
