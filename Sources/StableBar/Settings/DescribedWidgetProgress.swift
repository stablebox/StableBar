import SwiftUI

/// The work on a widget as the person sees it, in order.
private enum WidgetStep: CaseIterable {
    case plan, think, layout, sample, script, check

    var title: String {
        switch self {
        case .plan: "Plan"
        case .think: "Thinking it through"
        case .layout: "Layout"
        case .sample: "Sample values"
        case .script: "Script"
        case .check: "StableBar’s check"
        }
    }

    var activity: String {
        switch self {
        case .plan: "Planning"
        case .think: "Thinking it through"
        case .layout: "Laying it out"
        case .sample: "Writing sample values"
        case .script: "Writing how it gets its values"
        case .check: "Checking it"
        }
    }

    init(_ building: DescribedWidgets.Building) {
        self = switch building.next {
        case .reply, .plan: building.idea == nil ? .plan : .think
        case .package, .layoutNote, .config: .layout
        case .sample: .sample
        case .scriptNote, .script, .summary: .script
        case nil: .check
        }
    }
}

private extension DescribedWidgetDraft {
    /// What's written of `field` so far, unless that's nothing.
    func text(_ field: DescribedWidgetFiles.Field) -> String? {
        let text = finished[field] ?? (writing == field ? self.text : "")
        return text.isEmpty ? nil : text
    }

    /// The end of the newest file.
    var newestLines: String {
        let files: [DescribedWidgetFiles.Field] = [.script, .sample, .config, .package]
        guard let file = files.first(where: { $0 == writing || finished[$0]?.isEmpty == false }) else { return "Its files show here as they’re written." }
        let lines = (writing == file ? text : finished[file]!).split(separator: "\n").suffix(WidgetFileBeingWritten.lines)
        let indent = lines.map { $0.prefix { $0 == " " }.count }.min() ?? 0
        return lines.map { $0.dropFirst(indent) }.joined(separator: "\n")
    }
}

extension DescribedWidgets {
    /// What's happening now, in a few words.
    var progress: String {
        guard let request = machine.request else { return "" }
        if request.writer == .chat { return "Waiting for the answer from your chat app" }
        return "\(WidgetStep(building).activity)…"
    }

    /// What the writer of `request` says about `step`.
    fileprivate func note(on step: WidgetStep, of request: DescribeWidgetStateMachine.Request) -> String? {
        switch step {
        case .plan: draft.text(.reply) ?? draft.text(.plan) ?? building.idea ?? "Thinking…"
        case .think where draft.thoughts > 0:
            // A word is about four thirds of a token.
            "About \((draft.thoughts * 3 / 4).formatted()) words of thought so far"
        case .think where request.writer == .antigravity && request.model?.hasSuffix("-low") != true && draft == DescribedWidgetDraft():
            "It doesn’t show its thoughts, and this model can take minutes. A Low one starts sooner."
        case .layout: draft.text(.layoutNote)
        case .script: draft.finished[.script] == "" ? "It needs none." : draft.text(.scriptNote)
        case .think, .sample, .check: nil
        }
    }
}

/// What's happening now, on one line, with ways to follow and stop it.
struct WidgetProgressRow: View {
    let described: DescribedWidgets
    let watch: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if described.machine.request?.writer != .chat { ProgressView().controlSize(.small) }
            Text(described.progress).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Button("Watch", action: watch)
            Button("Cancel") { described.send(.cancel) }
        }
    }
}

/// Everything the writer is doing: each step with its note. For a chat app, what to do there.
struct WidgetProgressSteps: View {
    let described: DescribedWidgets
    @Environment(\.fixedDate) private var fixedDate
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if case let .writing(request, refusal) = described.machine.mode {
            VStack(alignment: .leading, spacing: 10) {
                if let refusal {
                    Label(request.writer == .chat ? "StableBar can’t use that answer: \(refusal.error)" : "StableBar sent the first try back: \(refusal.error)",
                          systemImage: "arrow.uturn.left")
                        .font(.caption).foregroundStyle(SettingsPalette.warning).lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true).help(refusal.error)
                }
                if request.writer == .chat { ChatExchange(described: described, isCorrecting: refusal != nil) } else { steps(of: request) }
                HStack {
                    if request.writer != .chat {
                        TimelineView(.periodic(from: described.building.started, by: 1)) { context in
                            let seconds = Int((fixedDate ?? context.date).timeIntervalSince(described.building.started))
                            Text("\(described.choice.title(request.writer, model: request.model)) · \(seconds) s")
                                .monospacedDigit().font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    Button("Cancel") { described.send(.cancel) }
                }
            }
            .animation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.25), value: WidgetStep(described.building))
        }
    }

    private func steps(of request: DescribeWidgetStateMachine.Request) -> some View {
        let current = WidgetStep(described.building)
        return ForEach(WidgetStep.allCases, id: \.self) { step in
            let index = WidgetStep.allCases.firstIndex(of: step)!, now = WidgetStep.allCases.firstIndex(of: current)!
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                ZStack {
                    if index < now {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(SettingsPalette.success)
                    } else if index == now {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "circle").foregroundStyle(.tertiary)
                    }
                }
                .frame(width: 16)
                VStack(alignment: .leading, spacing: 3) {
                    Text(step.title).foregroundStyle(index > now ? .secondary : .primary)
                    if let note = described.note(on: step, of: request) {
                        Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityValue(index < now ? "Done" : index == now ? "In progress" : "")
        }
    }
}

/// What the writer said instead of writing a widget.
struct WidgetReply: View {
    let request: DescribeWidgetStateMachine.Request
    let reply: String
    let described: DescribedWidgets

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "text.bubble").foregroundStyle(.tint).frame(width: 16)
            VStack(alignment: .leading, spacing: 3) {
                Text(reply).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Text("\(described.choice.title(request.writer, model: request.model)) · \(request.changing == nil ? "Nothing is built yet" : "The widget is unchanged")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { described.send(.cancel) } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Dismiss")
                .accessibilityLabel("Dismiss the answer")
        }
    }
}

/// The newest lines of the file being written.
struct WidgetFileBeingWritten: View {
    static let lines = 14

    let described: DescribedWidgets

    var body: some View {
        Text(described.draft.newestLines)
            .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary)
            .lineLimit(Self.lines, reservesSpace: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityHidden(true)
            .groupRow()
    }
}

/// Asking a chat app by hand: the request goes there through the clipboard, and its answer comes back the same way.
private struct ChatExchange: View {
    let described: DescribedWidgets
    let isCorrecting: Bool

    /// Claude's and ChatGPT's apps on this Mac.
    private static let apps = ["com.anthropic.claudefordesktop", "com.openai.codex", "com.openai.chat"].compactMap {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
    }

    var body: some View {
        step(1, isCorrecting ? "What’s wrong is on your clipboard. Paste it into the same chat." : "The request is on your clipboard. Paste it into a chat app.") {
            ForEach(Self.apps, id: \.self) { app in
                Button("Open \(app.deletingPathExtension().lastPathComponent)") { NSWorkspace.shared.open(app) }
            }
            Button("Copy again") { described.copyPromptAgain() }
        }
        step(2, "Copy the whole answer there, then paste it here.") {
            PasteButton(payloadType: String.self) { if let answer = $0.first { described.paste(answer) } }
        }
    }

    private func step(_ number: Int, _ text: String, @ViewBuilder actions: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number)").monospacedDigit().foregroundStyle(.secondary).frame(width: 16)
            VStack(alignment: .leading, spacing: 6) {
                Text(text).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) { actions() }.controlSize(.small)
            }
        }
    }
}

/// Chooses who writes widgets, among what's on this Mac, and with which model.
struct WidgetWriterMenu: View {
    let choice: WidgetWriterChoice

    var body: some View {
        Menu(choice.title(choice.writer, model: choice.model?.id)) {
            ForEach(choice.writers, id: \.self) { writer in
                if let models = choice.models[writer], !models.isEmpty {
                    Menu(writer.title) { ForEach(models, id: \.id) { item($0.name, writer, $0) } }
                } else {
                    item(writer.title, writer, nil)
                }
            }
        }
        .fixedSize()
        .help("Who writes your widgets")
        .accessibilityLabel("Written by")
    }

    private func item(_ title: String, _ writer: WidgetWriter, _ model: WidgetWriter.Model?) -> some View {
        Toggle(title, isOn: Binding(get: { choice.writer == writer && (model == nil || choice.model == model) },
                                    set: { _ in choice.choose(writer, model: model) }))
    }
}
