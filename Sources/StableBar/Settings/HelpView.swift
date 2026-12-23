import AppKit
import SwiftUI

enum HelpSelection: Hashable {
    case questions, feedback, status(DiagnosticsSelection)
}

/// Settings › Help: the guide's questions, Send feedback, links to the guide and setup, and Status.
struct HelpView: View {
    @Bindable var editor: ConfigurationEditor

    var body: some View {
        VStack(spacing: 0) {
            SettingsPageHeader(CustomizationSection.help.rawValue)
            Divider()
            HStack(spacing: 0) {
                sidebar.frame(width: 216)
                Divider()
                switch editor.helpSelection {
                case .questions: QuestionsView(editor: editor)
                case .feedback: FeedbackView(editor: editor)
                case .status: DiagnosticsView(editor: editor)
                }
            }
        }
        .task(id: editor.searchTarget) {
            switch editor.searchTarget {
            case SettingsSearchResult.help.id: editor.helpSelection = .questions
            case SettingsSearchResult.feedback.id: editor.helpSelection = .feedback
            case SettingsSearchResult.status.id: editor.helpSelection = .status(.overview)
            default: return
            }
            editor.searchTarget = nil
        }
    }

    private var sidebar: some View {
        List(selection: $editor.helpSelection) {
            Label("Questions", systemImage: "questionmark.circle").foregroundStyle(.primary).tag(HelpSelection.questions)
            Label("Send feedback", systemImage: "text.bubble").foregroundStyle(.primary).tag(HelpSelection.feedback)
            Section {
                Button {
                    NSWorkspace.shared.open(URL(string: "https://github.com/stablebox/StableBar/blob/main/docs/README.md")!)
                } label: {
                    Label("User guide", systemImage: "book")
                }
                Button {
                    NSApp.sendAction(#selector(AppDelegate.showSetup), to: NSApp.delegate, from: nil)
                } label: {
                    Label("Run setup again", systemImage: "sparkles")
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            Section("Status") {
                DiagnosticsSidebarRows(editor: editor)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(SettingsPalette.sidebar)
    }
}

/// Settings › Help › Questions: the guide's Questions page, searchable, one answer open at a time.
private struct QuestionsView: View {
    @Bindable var editor: ConfigurationEditor
    @State private var search = ""

    var body: some View {
        let shown = HelpQuestion.all.filter { $0.matches(search) }
        ScrollViewReader { proxy in
            Form {
                Section {
                    SettingsSearchField(text: $search, prompt: "Search questions")
                    ForEach(shown) { question in
                        DisclosureGroup(question.question, isExpanded: Binding(
                            get: { editor.expandedQuestion == question.id },
                            set: { editor.expandedQuestion = $0 ? question.id : nil })) {
                            HelpAnswer(markdown: question.answer)
                        }
                        .id(question.id)
                    }
                    if shown.isEmpty {
                        Text("No question matches \u{201C}\(search)\u{201D}.").foregroundStyle(.secondary)
                    }
                } header: {
                    SettingsSectionTitle("Questions")
                } footer: {
                    Text("Short answers from the user guide's Questions page, for this version of StableBar. Each links to the guide's full section.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    LabeledContent("Not answered here?") {
                        Button("Send feedback…", action: editor.showFeedback)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .onAppear {
                if let id = editor.expandedQuestion { proxy.scrollTo(id) }
            }
        }
    }
}

/// An answer from the Questions page: paragraphs, one-line bullet lists and fenced code, with inline Markdown.
private struct HelpAnswer: View {
    let markdown: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(markdown.components(separatedBy: "\n\n").enumerated()), id: \.offset) { _, block in
                if block.hasPrefix("```") {
                    Text(block.split(separator: "\n").dropFirst().prefix { !$0.hasPrefix("```") }.joined(separator: "\n"))
                        .font(.system(size: 11.5, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(SettingsPalette.field, in: RoundedRectangle(cornerRadius: 6))
                } else if block.hasPrefix("- ") {
                    ForEach(Array(block.split(separator: "\n").enumerated()), id: \.offset) { _, item in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("•")
                            Self.inline(String(item.dropFirst(2)))
                        }
                    }
                } else {
                    Self.inline(block)
                }
            }
        }
        .padding(.vertical, 4)
        .textSelection(.enabled)
    }

    /// Links to the guide's pages point at the guide on GitHub.
    private static func inline(_ text: String) -> some View {
        let linked = text.replacingOccurrences(of: #"\]\(([a-z-]+\.md)"#, with: "](https://github.com/stablebox/StableBar/blob/main/docs/$1",
                                               options: .regularExpression)
        return Text((try? AttributedString(markdown: linked, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(linked))
            .fixedSize(horizontal: false, vertical: true)
    }
}
