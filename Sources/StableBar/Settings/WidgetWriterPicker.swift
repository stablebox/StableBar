import SwiftUI

/// Who writes widgets, with which model and how much it thinks. Opens the panel that changes them.
struct WidgetWriterButton: View {
    let choice: WidgetWriterChoice
    @State private var isOpen = false

    var body: some View {
        Button { isOpen = true } label: {
            HStack(spacing: 6) {
                if let problem = choice.writer.problem(choice.statuses[choice.writer]) {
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
        .popover(isPresented: $isOpen, arrowEdge: .bottom) { WidgetWriterPanel(choice: choice, shown: choice.writer) }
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
            SettingsSegments(selection: Binding(get: { shown }, set: show), options: WidgetWriter.allCases.map { ($0, $0.shortName) },
                             symbols: Dictionary(uniqueKeysWithValues: WidgetWriter.allCases.filter { $0.problem(choice.statuses[$0]) != nil }
                                 .map { ($0, "exclamationmark.triangle") }))
            Group {
                if let problem = shown.problem(choice.statuses[shown]) {
                    WidgetWriterProblem(writer: shown, status: choice.statuses[shown]!, text: problem)
                } else if choice.statuses[shown] == .found {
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
        }
        .font(.system(size: 13))
        .padding(14)
        // One size for all of them: the popover doesn't always follow when it changes.
        .frame(width: 460, height: 309)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.2), value: shown)
    }

    private func models(_ model: WidgetWriter.Model) -> some View {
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
        if choice.statuses[writer] != .missing { choice.choose(writer, model: nil) }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            content()
        }
    }

    private func row(_ model: WidgetWriter.Model, isChosen: Bool) -> some View {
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
    let writer: WidgetWriter
    let status: WidgetWriter.Status
    let text: String
    @State private var error: String?

    var body: some View {
        VStack(spacing: 8) {
            Text(text).lineLimit(8).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if status == .missing {
                Button("Install \(writer.name)…") { runInTerminal(writer.installCommand) }
                caption("Your terminal opens with \(writer.maker)’s installer, then its sign-in. Come back here when it’s done.")
            } else if status == .signedOut {
                Button("Sign in…") { runInTerminal(writer.signInCommand) }
                caption("Your terminal opens with \(writer.name)’s own sign-in. Come back here when it’s done.")
            }
            if let error { StoreErrorLabel(error) }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func runInTerminal(_ command: String) {
        do {
            try openInTerminal(command, script: FileManager.default.temporaryDirectory.appending(path: "StableBar-\(writer.rawValue)"))
        } catch {
            self.error = errorMessage(error)
        }
    }
}

extension WidgetWriter {
    var shortName: String { self == .chat ? "Chat app" : name }

    fileprivate var maker: String {
        switch self {
        case .claude: "Anthropic"
        case .codex: "OpenAI"
        case .antigravity: "Google"
        case .chat: ""
        }
    }

    /// Why it can't write, in words.
    func problem(_ status: Status?) -> String? {
        switch status {
        case .missing:
            switch self {
            case .claude: "StableBar can’t find Claude Code, and the Claude app alone can’t build widgets for you. With a paid Claude plan, install Claude Code and sign in with the same account. Otherwise, choose Chat app."
            case .codex: "StableBar can’t find Codex or the ChatGPT app. Either one can build widgets."
            case .antigravity: "StableBar can’t find agy, Antigravity’s command-line tool. The Antigravity app doesn’t bring it."
            case .chat: nil
            }
        case .signedOut: "\(name) isn’t signed in."
        case let .broken(error): "\(name) is on this Mac, but doesn’t run:\n\(error)"
        case .found, .ready, nil: nil
        }
    }
}
