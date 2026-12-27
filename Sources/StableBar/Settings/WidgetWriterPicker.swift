import SwiftUI

/// Who writes widgets, with which model and how much it thinks. Opens the panel that changes them.
struct WidgetWriterButton: View {
    let choice: WidgetWriterChoice
    @State private var isOpen = false

    var body: some View {
        Button { isOpen = true } label: {
            HStack(spacing: 6) {
                if let problem = choice.writer.problem(choice.status(of: choice.writer)) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(SettingsPalette.warning).help(problem)
                }
                Text(choice.writer.shortName)
                Text([choice.model?.name, choice.effort?.name].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(.secondary)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
            }
            .font(.callout)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(SettingsPalette.control, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).pixelBorder(SettingsPalette.groupBorder))
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("Who writes your widgets")
        .accessibilityLabel("Written by")
        // Not at the middle, which moves with the name of the model.
        .popover(isPresented: $isOpen, attachmentAnchor: .rect(.rect(CGRect(x: 0, y: 0, width: 90, height: 24))), arrowEdge: .bottom) { WidgetWriterPanel(choice: choice, shown: choice.writer) }
    }
}

/// The assistants, and the models and thinking of the one that shows. It stays open, so they're chosen one after another.
struct WidgetWriterPanel: View {
    let choice: WidgetWriterChoice
    /// One that's missing shows what it needs without being chosen.
    @State var shown: WidgetWriter
    @State private var hovered: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSegments(selection: Binding(get: { shown }, set: { show($0) }), options: WidgetWriter.allCases.map { ($0, $0.shortName) },
                             symbols: Dictionary(uniqueKeysWithValues: WidgetWriter.allCases.filter { $0.problem(choice.status(of: $0)) != nil }
                                 .map { ($0, "exclamationmark.triangle") }))
            Group {
                if let problem = shown.problem(choice.status(of: shown)) {
                    WidgetWriterProblem(tool: shown.tool!, assistants: choice.assistants, text: problem)
                } else if choice.status(of: shown) == .found {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Asking \(shown.name) for its models…").foregroundStyle(.secondary)
                    }
                } else if let model = choice.model(of: shown) {
                    models(model)
                } else {
                    Text(shown.note).foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if choice.isOwn {
                Button("Use the default from AI assistants") {
                    choice.useDefault()
                    shown = choice.writer
                }
                .buttonStyle(.link)
                .font(.caption)
            }
        }
        .font(.system(size: 13))
        .padding(14)
        // One size for all of them: the popover doesn't always follow when it changes.
        .frame(width: 460, height: 336)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.2), value: shown)
    }

    private func models(_ model: AgentTool.Model) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            section("Model") {
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(spacing: 1) { ForEach(choice.models(of: shown), id: \.id) { row($0, isChosen: $0.id == model.id) } }
                    }
                    .onAppear { scroll.scrollTo(model.id) }
                }
                .id(shown)
            }
            if let effort = choice.effort(of: shown, with: model) {
                section("Thinking") {
                    SettingsSegments(selection: Binding(get: { effort }, set: { choice.choose(shown, model: model, effort: $0) }),
                                     options: model.efforts.map { ($0, $0.name) })
                }
                Text("More thinking takes longer and uses more of your plan.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func show(_ writer: WidgetWriter) {
        shown = writer
        if ![.missing, .disconnected].contains(choice.status(of: writer)) { choice.choose(writer, model: nil) }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            content()
        }
    }

    private func row(_ model: AgentTool.Model, isChosen: Bool) -> some View {
        Button { choice.choose(shown, model: model) } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tint).opacity(isChosen ? 1 : 0)
                Text(model.name)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(isChosen || hovered == model.id ? SettingsPalette.control : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hovered = model.id } else if hovered == model.id { hovered = nil }
        }
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

/// Why an assistant can't write, and what to do about it.
private struct WidgetWriterProblem: View {
    let tool: AgentTool
    let assistants: Assistants
    let text: String
    @State private var error: String?

    var body: some View {
        VStack(spacing: 8) {
            Text(text).lineLimit(8).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            AssistantFixButton(tool: tool, assistants: assistants, error: $error)
            switch assistants.statuses[tool] {
            case .missing: caption("Your terminal opens with \(tool.maker)’s installer, then its sign-in. Come back here when it’s done.")
            case .signedOut: caption("Your terminal opens with \(tool.name)’s own sign-in. Come back here when it’s done.")
            default: EmptyView()
            }
            if let error { StoreErrorLabel(error) }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

extension WidgetWriter {
    var shortName: String { self == .chat ? "Chat app" : name }

    /// Why it can't write, in words.
    func problem(_ status: AgentTool.Status?) -> String? {
        switch status {
        case .missing:
            switch self {
            case .claude: "StableBar can’t find Claude Code, and the Claude app alone can’t build widgets for you. With a paid Claude plan, install Claude Code and sign in with the same account. Otherwise, choose Chat app."
            case .codex: "StableBar can’t find Codex or the ChatGPT app. Either one can build widgets."
            case .antigravity: "StableBar can’t find agy, Antigravity’s command-line tool. The Antigravity app doesn’t bring it."
            case .chat: nil
            }
        case .disconnected: "You disconnected \(name) from StableBar."
        case .signedOut: "\(name) isn’t signed in."
        case let .broken(error): "\(name) is on this Mac, but doesn’t run:\n\(error)"
        case .found, .ready, nil: nil
        }
    }
}
