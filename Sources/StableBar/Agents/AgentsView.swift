import AppKit
import SwiftUI

extension EnvironmentValues {
    /// The sessions the Agents widget and its popup show in place of this Mac's, as in the Store's preview.
    @Entry var agentSessionsSample: AgentSessions?
}

/// The Agents widget on the bar. Up to two sessions show their status and name, in the order they started. Beyond that,
/// only the sessions that wait for you or failed are named, and the others are counted by status, so many sessions still
/// fit on the bar.
struct AgentsPillView: View {
    let appearance: WidgetAppearance
    let colors: AgentStatusColors
    let padding: EdgeInsets
    @Environment(\.agentSessionsSample) private var sample
    private var agents: AgentSessions { sample ?? .shared }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let sessions = agents.listed
        let counted = sessions.count > 2
        HStack(spacing: 9) {
            if sessions.isEmpty, agents.showsWidget {
                mark(.waiting)
            } else if sessions.isEmpty {
                Image(systemName: "sparkles")
                    .font(.system(size: appearance.iconSize))
                    .transition(.opacity)
            }
            ForEach(sessions.filter { !counted || [.waiting, .failed].contains(agents.status(of: $0)) }) { session in
                let subagents = session.subagents
                HStack(spacing: 5) {
                    mark(agents.status(of: session))
                    Text(session.name)
                        .font(appearance.font)
                        .lineLimit(1)
                        .frame(maxWidth: 120)
                        .fixedSize()
                    if subagents > 0 {
                        Text("+\(subagents)")
                            .font(.system(size: max(appearance.iconSize - 3, 8), weight: .semibold))
                            .monospacedDigit()
                            .opacity(0.6)
                    }
                }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.8)))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(session.name), \(agents.status(of: session).title)")
            }
            if counted {
                ForEach([AgentSessionMachine.Status.working, .done, .ready], id: \.self) { status in
                    let count = sessions.filter { agents.status(of: $0) == status }.count
                    if count > 0 {
                        HStack(spacing: 4) {
                            mark(status)
                            Text("\(count)").font(appearance.font).monospacedDigit()
                        }
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.8)))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(count) \(status.title)")
                    }
                }
            }
        }
        .foregroundStyle(appearance.foreground)
        .padding(padding)
        .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: sessions.map(\.id))
        .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: sessions.map(agents.status))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(sessions.isEmpty ? "Agents, none running" : "Agents")
    }

    /// A status mark in the room of a symbol at the widget's icon size, so the widget is as tall as one that shows an icon.
    private func mark(_ status: AgentSessionMachine.Status) -> some View {
        Image(systemName: "circle").font(.system(size: appearance.iconSize)).hidden()
            .overlay { AgentStatusMark(status: status, size: appearance.iconSize, foreground: appearance.foreground, colors: colors) }
    }
}

/// A session's status as a mark: a dot that breathes while it works and pulses while it waits for you, a check once it's
/// done, and a cross when it failed.
struct AgentStatusMark: View {
    let status: AgentSessionMachine.Status
    let size: Double
    let foreground: Color
    let colors: AgentStatusColors

    var body: some View {
        Group {
            switch status {
            case .ready:
                Circle().pixelBorder(.foreground.opacity(0.5)).frame(width: size * 0.7, height: size * 0.7)
            case .working:
                PulseDot(color: foreground, period: 2.4, size: size * 0.7)
            case .waiting:
                PulseDot(color: colors.waiting, period: 0.9, size: size * 0.78)
            case .done:
                Image(systemName: "checkmark.circle.fill").font(.system(size: size * 0.85)).foregroundStyle(.green)
            case .failed:
                Image(systemName: "xmark.circle.fill").font(.system(size: size * 0.85)).foregroundStyle(colors.failed)
            }
        }
        .frame(width: size, height: size)
        .contentTransition(.opacity)
        .animation(.snappy(duration: 0.25), value: status)
    }
}

/// A dot whose opacity Core Animation pulses, so it costs the bar nothing between frames. Reduce Motion and the bar's
/// measuring copy hold it still.
struct PulseDot: View {
    let color: Color
    let period: Double
    let size: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.measuringBarWidths) private var measuring
    @Environment(\.offscreenSnapshot) private var offscreen

    var body: some View {
        if reduceMotion || measuring || offscreen {
            Circle().fill(color).frame(width: size, height: size)
        } else {
            PulseLayer(color: color, period: period).frame(width: size, height: size)
        }
    }
}

private struct PulseLayer: NSViewRepresentable {
    let color: Color
    let period: Double

    func makeNSView(context: Context) -> PulseLayerView { PulseLayerView() }

    func updateNSView(_ view: PulseLayerView, context: Context) {
        view.update(color: color.resolve(in: context.environment).cgColor, period: period)
    }
}

final class PulseLayerView: NSView {
    private var period = 0.0

    init() {
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // A layer loses its animations when its view leaves the window.
        if window != nil { pulse() }
    }

    func update(color: CGColor, period: Double) {
        layer?.backgroundColor = color
        guard period != self.period else { return }
        self.period = period
        pulse()
    }

    private func pulse() {
        guard let layer, period > 0 else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = 0.25
        pulse.duration = period / 2
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(pulse, forKey: "pulse")
    }
}

/// The colors of a session that waits for you and of one that failed: the theme's warning and critical accents, or orange
/// and red.
struct AgentStatusColors {
    let waiting: Color
    let failed: Color

    init(_ stateAccents: [String: Color]) {
        waiting = stateAccents["warning"] ?? .orange
        failed = stateAccents["critical"] ?? .red
    }
}

/// A dot in a workspace's cell for the agents last prompted in its windows, the most pressing one's.
struct AgentWorkspaceMarker: View {
    let windows: [Int]
    let size: Double
    let colors: AgentStatusColors

    var body: some View {
        switch AgentSessions.shared.status(inWindows: windows) {
        case .waiting: PulseDot(color: colors.waiting, period: 0.9, size: size)
        case .working: Circle().fill(.foreground.opacity(0.55)).frame(width: size, height: size)
        case .done: Circle().fill(.green).frame(width: size, height: size)
        case .failed: Circle().fill(colors.failed).frame(width: size, height: size)
        case .ready, nil: EmptyView()
        }
    }
}

// MARK: Popup

/// The Agents widget's popup: the approvals agents wait on, then every session, to jump to its window.
struct AgentSessionsDetails: View {
    let appearance: WidgetAppearance
    /// The popup's look under the pointer, which a session's row takes while hovered.
    let hover: WidgetAppearance
    let colors: AgentStatusColors
    @Environment(\.agentSessionsSample) private var sample
    private var agents: AgentSessions { sample ?? .shared }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let approvals = agents.sessions.flatMap { session in session.machine.approvals.map { (session: session, approval: $0) } }
            .sorted { $0.approval.asked < $1.approval.asked }
        VStack(alignment: .leading, spacing: 10) {
            ForEach(approvals, id: \.approval.id) { item in
                AgentApprovalCard(session: item.session, parent: agents.parent(of: item.session), approval: item.approval,
                                  appearance: appearance, colors: colors, takesShortcuts: item.approval.id == approvals.first?.approval.id)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
            if agents.listed.isEmpty, approvals.isEmpty {
                Text("No agent is running. Connect your coding agents in Settings › Labs › Coding agents, then start a session.")
                    .font(.system(size: 12))
                    .opacity(0.6)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(4)
            } else if agents.configuration.groupByProject {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(projects, id: \.self) { project in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(project).font(.system(size: 12, weight: .semibold)).opacity(0.6).lineLimit(1).padding(.leading, 8).padding(.bottom, 2)
                            ForEach(agents.listed.filter { $0.project == project }) { session in
                                AgentSessionRow(session: session, appearance: appearance, hover: hover, colors: colors)
                            }
                        }
                    }
                }
            } else {
                VStack(spacing: 2) {
                    ForEach(agents.listed) { session in
                        AgentSessionRow(session: session, appearance: appearance, hover: hover, colors: colors)
                    }
                }
            }
        }
        .foregroundStyle(appearance.foreground)
        .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: approvals.map(\.approval.id))
        .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: agents.listed.map(\.id))
    }

    /// The sessions' projects, in the order their first session started.
    private var projects: [String] {
        var seen = Set<String>()
        return agents.listed.map(\.project).filter { seen.insert($0).inserted }
    }
}

/// A session in the popup: its status, name and task, and once done, the start of its last message. Under its project's
/// header, it lists as T3 Code's sidebar does. Clicking it brings its window to the front.
private struct AgentSessionRow: View {
    let session: AgentSession
    let appearance: WidgetAppearance
    let hover: WidgetAppearance
    let colors: AgentStatusColors
    @State private var hovered = false
    @Environment(\.fixedDate) private var fixedDate

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            row
            if !session.subthreads.isEmpty {
                AgentSubthreadList(session: session, appearance: appearance, colors: colors).padding(.leading, 29)
            }
        }
    }

    private var row: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            // The mark gives way to a dismiss button under the pointer, so the row keeps its width for the text.
            ZStack {
                AgentStatusMark(status: agents.status(of: session), size: 13, foreground: appearance.foreground, colors: colors)
                    .opacity(hovered ? 0 : 1)
                Button { AgentSessions.shared.dismiss(session) } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 13)).opacity(0.55)
                }
                .buttonStyle(PressButtonStyle(depth: 0.08))
                .opacity(hovered ? 1 : 0)
                .help("Dismiss until it does something again")
                .accessibilityLabel("Dismiss \(session.name)")
            }
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            .padding(.leading, 8)
            Button { AgentSessions.shared.jump(to: session) } label: {
                Group {
                    if configuration.groupByProject { sidebarLabel } else { label }
                }
                .padding(.leading, 8).padding(.trailing, 8).padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressButtonStyle())
            .help(session.host == nil ? "The app this agent runs in isn't known" : "Show its window")
            .accessibilityLabel("\(session.name), \(detail)\(session.task.map { ", \($0)" } ?? "")")
        }
        .foregroundStyle(hovered ? hover.foreground : appearance.foreground)
        .background(hovered ? hover.background : AnyShapeStyle(Color.clear), in: RoundedRectangle(cornerRadius: max(appearance.cornerRadius - 4, 4)))
        .onHover { hovered = $0 }
    }

    @Environment(\.agentSessionsSample) private var sample
    private var agents: AgentSessions { sample ?? .shared }
    private var configuration: AgentsConfiguration { agents.configuration }

    private var label: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    if let icon = appIcon { Image(nsImage: icon).resizable().frame(width: 14, height: 14) }
                    Text(session.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    if let branch = session.branch {
                        Text(branch).font(.system(size: 11)).opacity(0.55).lineLimit(1).truncationMode(.middle)
                    }
                }
                if let task = session.task {
                    Text(task).font(.system(size: 11)).opacity(0.7).lineLimit(1)
                }
                reply(opacity: 0.55)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text("\(detail) · \(Self.elapsed(from: session.since, to: fixedDate ?? context.date))")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .opacity(0.6)
                        .lineLimit(1)
                }
                if configuration.showSource {
                    Text(session.agent).font(.system(size: 11)).opacity(0.45).lineLimit(1)
                }
            }
        }
    }

    /// The session by its thread's title or its task, as its project heads it, with its status, branch and agent below.
    private var sidebarLabel: some View {
        let headline = session.title ?? session.task ?? session.agent
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(headline).font(.system(size: 13, weight: .medium)).lineLimit(1)
                if let task = session.task, task != headline {
                    Text(task).font(.system(size: 11)).opacity(0.75).lineLimit(1)
                }
                HStack(spacing: 4) {
                    if let icon = appIcon { Image(nsImage: icon).resizable().frame(width: 12, height: 12) }
                    Text([detail, session.branch, configuration.showSource ? session.agent : nil].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 11)).opacity(0.55).lineLimit(1)
                }
                reply(opacity: 0.75)
            }
            Spacer(minLength: 8)
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(Self.elapsed(from: session.since, to: fixedDate ?? context.date))
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .opacity(0.5)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder private func reply(opacity: Double) -> some View {
        if session.machine.status == .done, let reply = session.reply {
            Text(reply).font(.system(size: 11)).opacity(opacity).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// With Show Source, the icon of the app the agent runs in.
    private var appIcon: NSImage? {
        guard configuration.showSource, let host = session.host,
              let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: host.bundleID) else { return nil }
        return NSWorkspace.shared.icon(forFile: app.path)
    }

    private var detail: String {
        if case let .failed(message) = session.machine.mode { return message }
        let status = agents.status(of: session)
        if session.subagents > 0, status == .working {
            return "Working, \(session.subagents) \(session.subagents == 1 ? "subagent" : "subagents")"
        }
        return status.title
    }

    /// Minutes and hours since `start`, as short as a glance needs.
    static func elapsed(from start: Date, to now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(start) / 60)
        if minutes < 1 { return "now" }
        if minutes < 60 { return "\(minutes)m" }
        return "\(minutes / 60)h \(minutes % 60)m"
    }
}

/// The T3 Code threads a session's thread delegated, under its row as T3 Code lists them under the thread: how many there
/// are and how many still work, which opens onto each one's status and title. Clicking one opens it in T3 Code.
private struct AgentSubthreadList: View {
    let session: AgentSession
    let appearance: WidgetAppearance
    let colors: AgentStatusColors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let expanded = AgentSessions.shared.expanded.contains(session.id)
        let working = session.subthreads.filter { $0.status == .working }.count
        let count = session.subthreads.count
        VStack(alignment: .leading, spacing: 0) {
            Button { AgentSessions.shared.toggleSubthreads(of: session) } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Text("\(count) \(count == 1 ? "subagent" : "subagents")\(working > 0 ? " · \(working) working" : "")")
                        .font(.system(size: 11))
                }
                .opacity(0.6)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressButtonStyle())
            .accessibilityLabel("\(count) subagents, \(working) working")
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if expanded {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(session.subthreads) { subthread in
                        Button { AgentSessions.shared.open(subthread) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                AgentStatusMark(status: subthread.status, size: 10, foreground: appearance.foreground, colors: colors)
                                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                                Text(subthread.title.isEmpty ? "Starting…" : subthread.title).font(.system(size: 12)).lineLimit(1)
                                Spacer(minLength: 8)
                                Text(subthread.status.title).font(.system(size: 11)).opacity(0.5).lineLimit(1)
                            }
                            .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PressButtonStyle())
                        .help("Open it in T3 Code")
                    }
                }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.bottom, 4)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: expanded)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: session.subthreads)
    }
}

/// A tool an agent waits to run, with what it does and buttons to approve or deny it, or questions it asks, with the
/// answers it offers. Either can be answered in the terminal instead.
private struct AgentApprovalCard: View {
    let session: AgentSession
    /// The session whose T3 Code thread delegated `session`'s, which the card goes by.
    let parent: AgentSession?
    let approval: AgentApproval
    let appearance: WidgetAppearance
    let colors: AgentStatusColors
    /// Whether ⌘Return approves it and ⌘Delete denies it: the oldest card's.
    let takesShortcuts: Bool
    @State private var denying = false
    @State private var message = ""
    @FocusState private var typesMessage: Bool
    /// The most lines of a command or a change the card shows.
    private static let lineLimit = 12

    var body: some View {
        let radius = max(appearance.cornerRadius - 2, 0)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                AgentStatusMark(status: .waiting, size: 12, foreground: appearance.foreground, colors: colors)
                Text((parent ?? session).name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                if let branch = (parent ?? session).branch { Text(branch).font(.system(size: 11)).opacity(0.55).lineLimit(1) }
                Spacer(minLength: 6)
                Text(session.agent).font(.system(size: 11)).opacity(0.55)
            }
            if let task = session.delegated ? session.title ?? session.task : session.task {
                Text(task).font(.system(size: 11)).opacity(0.55).lineLimit(1)
            }
            if let questions = approval.call.questions {
                AgentQuestionsForm(questions: questions, appearance: appearance, takesShortcuts: takesShortcuts) { answers in
                    AgentSessions.shared.decide(approval.id, .answer(answers))
                } terminal: {
                    AgentSessions.shared.decide(approval.id, .release)
                    AgentSessions.shared.jump(to: session)
                }
            } else {
                tool(radius: radius)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: radius).fill(colors.waiting.opacity(0.1)))
        .overlay(RoundedRectangle(cornerRadius: radius).pixelBorder(colors.waiting.opacity(0.45)))
    }

    @ViewBuilder private func tool(radius: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(approval.call.title).font(.system(size: 13, weight: .semibold))
            if let summary = approval.call.summary {
                Text(summary).font(.system(size: 12)).opacity(0.75).fixedSize(horizontal: false, vertical: true)
            }
        }
        preview
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: min(radius, 6)).fill(appearance.foreground.opacity(0.08)))
        if !approval.rules.isEmpty {
            Text("Always Allow adds \(approval.rules.joined(separator: ", ")) to \(session.agent)’s rules.")
                .font(.system(size: 11)).opacity(0.55).fixedSize(horizontal: false, vertical: true)
        }
        if denying {
            TextField("What should \(session.agent) do instead? (optional)", text: $message)
                .textFieldStyle(.plain).font(.system(size: 12))
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: min(radius, 6)).fill(appearance.foreground.opacity(0.1)))
                .focused($typesMessage)
                .onSubmit(deny)
                .onExitCommand { denying = false }
                .onAppear { typesMessage = true }
        }
        HStack(spacing: 8) {
            Button(denying ? "Deny" : "Deny…", action: denying ? deny : { denying = true })
                .buttonStyle(PressButtonStyle()).font(.system(size: 12, weight: .medium))
                .keyboardShortcut(takesShortcuts ? KeyboardShortcut(.delete, modifiers: .command) : nil)
                .help("Deny it, and tell the agent what to do instead (⌘⌫)")
            Button("Terminal") {
                AgentSessions.shared.decide(approval.id, .release)
                AgentSessions.shared.jump(to: session)
            }
            .buttonStyle(PressButtonStyle()).font(.system(size: 12, weight: .medium)).opacity(0.75)
            .help("Answer in the terminal instead")
            Spacer()
            if !approval.rules.isEmpty {
                Button("Always Allow") { AgentSessions.shared.decide(approval.id, .allowAlways) }
                    .buttonStyle(PressButtonStyle()).font(.system(size: 12, weight: .medium))
                    .help("Run it, and stop asking for what the rule allows")
            }
            AccentButton(title: "Approve", appearance: appearance) { AgentSessions.shared.decide(approval.id, .allow) }
                .keyboardShortcut(takesShortcuts ? KeyboardShortcut(.return, modifiers: .command) : nil)
                .help("Run it once (⌘↩)")
        }
    }

    @ViewBuilder private var preview: some View {
        switch approval.call.preview(cwd: session.cwd) {
        case let .command(text), let .input(text):
            Text(Self.clipped(text))
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case let .change(file, lines):
            VStack(alignment: .leading, spacing: 1) {
                Text(file).font(.system(size: 11, weight: .semibold)).lineLimit(1).truncationMode(.head).padding(.bottom, 3)
                ForEach(Array(lines.prefix(Self.lineLimit).enumerated()), id: \.offset) { _, line in
                    Text(Self.sign(line.kind) + line.text)
                        .font(.system(size: 11, design: .monospaced))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Self.tint(line.kind))
                }
                if lines.count > Self.lineLimit {
                    Text("\(lines.count - Self.lineLimit) more lines").font(.system(size: 11)).opacity(0.55).padding(.top, 2)
                }
            }
        }
    }

    private func deny() {
        let reason = message.trimmingCharacters(in: .whitespacesAndNewlines)
        AgentSessions.shared.decide(approval.id, .deny(reason.isEmpty ? "The user denied this from StableBar." : reason))
    }

    private static func clipped(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        guard lines.count > lineLimit else { return text }
        return lines.prefix(lineLimit).joined(separator: "\n") + "\n… \(lines.count - lineLimit) more lines"
    }

    private static func sign(_ kind: AgentToolCall.DiffLine.Kind) -> String {
        switch kind {
        case .added: "+ "
        case .removed: "- "
        case .unchanged: "  "
        }
    }

    private static func tint(_ kind: AgentToolCall.DiffLine.Kind) -> Color {
        switch kind {
        case .added: .green.opacity(0.16)
        case .removed: .red.opacity(0.16)
        case .unchanged: .clear
        }
    }
}

/// An agent's questions with the answers it offers, to pick on the bar.
private struct AgentQuestionsForm: View {
    let questions: [AgentToolCall.Question]
    let appearance: WidgetAppearance
    /// Whether ⌘Return sends the answers: the oldest card's.
    let takesShortcuts: Bool
    let answer: ([String: String]) -> Void
    let terminal: () -> Void
    /// The labels picked for each question.
    @State private var picks: [String: Set<String>] = [:]

    var body: some View {
        let radius = min(max(appearance.cornerRadius - 2, 0), 6)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(questions, id: \.question) { question in
                VStack(alignment: .leading, spacing: 4) {
                    Text(question.question).font(.system(size: 13, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    ForEach(question.options, id: \.label) { option in
                        let picked = picks[question.question, default: []].contains(option.label)
                        Button { pick(option.label, in: question) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(systemName: question.multiSelect ? (picked ? "checkmark.square.fill" : "square")
                                                                       : (picked ? "largecircle.fill.circle" : "circle"))
                                    .font(.system(size: 11))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(option.label).font(.system(size: 12, weight: .medium))
                                    if let description = option.description {
                                        Text(description).font(.system(size: 11)).opacity(0.6).fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: radius).fill(appearance.foreground.opacity(picked ? 0.16 : 0.06)))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PressButtonStyle())
                    }
                }
            }
            HStack(spacing: 8) {
                Button("Terminal", action: terminal)
                    .buttonStyle(PressButtonStyle()).font(.system(size: 12, weight: .medium)).opacity(0.75)
                    .help("Answer in the terminal instead, such as with an answer of your own")
                Spacer()
                AccentButton(title: "Answer", appearance: appearance) { answer(answers) }
                    .keyboardShortcut(takesShortcuts ? KeyboardShortcut(.return, modifiers: .command) : nil)
                    .disabled(!complete)
                    .opacity(complete ? 1 : 0.4)
                    .help("Send these answers (⌘↩)")
            }
        }
        .animation(.snappy(duration: 0.2), value: picks)
    }

    private var complete: Bool { questions.allSatisfy { !picks[$0.question, default: []].isEmpty } }

    /// Each question's picks in the order the agent offers them, joined with commas as Claude Code reads them.
    private var answers: [String: String] {
        Dictionary(questions.map { question in
            (question.question, question.options.map(\.label).filter(picks[question.question, default: []].contains).joined(separator: ", "))
        }) { $1 }
    }

    private func pick(_ label: String, in question: AgentToolCall.Question) {
        if question.multiSelect {
            picks[question.question, default: []].formSymmetricDifference([label])
        } else {
            picks[question.question] = [label]
        }
    }
}
