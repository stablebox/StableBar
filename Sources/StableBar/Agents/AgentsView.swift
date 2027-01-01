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
                            .font(appearance.font(size: max(appearance.iconSize - 3, 8), weight: .semibold))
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
                Text("No agent is running. Connect your coding agents in Settings › Coding agents, then start a session.")
                    .font(appearance.font(size: 12))
                    .opacity(0.6)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(4)
            } else if agents.configuration.groupByProject {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(projects, id: \.self) { project in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(project).font(appearance.font(size: 12, weight: .semibold)).opacity(0.6).lineLimit(1).padding(.leading, 8).padding(.bottom, 2)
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
                    Text(session.name).font(appearance.font(size: 13, weight: .semibold)).lineLimit(1)
                    if let branch = session.branch {
                        Text(branch).font(appearance.font(size: 11)).opacity(0.55).lineLimit(1).truncationMode(.middle)
                    }
                }
                if let task = session.task {
                    Text(task).font(appearance.font(size: 11)).opacity(0.7).lineLimit(1)
                }
                reply(opacity: 0.55)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text("\(detail) · \(Self.elapsed(from: session.since, to: fixedDate ?? context.date))")
                        .font(appearance.font(size: 11))
                        .monospacedDigit()
                        .opacity(0.6)
                        .lineLimit(1)
                }
                if configuration.showSource {
                    Text(session.agent).font(appearance.font(size: 11)).opacity(0.45).lineLimit(1)
                }
            }
        }
    }

    /// The session by its thread's title or its task, as its project heads it, with its status, branch and agent below.
    private var sidebarLabel: some View {
        let headline = session.title ?? session.task ?? session.agent
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(headline).font(appearance.font(size: 13, weight: .medium)).lineLimit(1)
                if let task = session.task, task != headline {
                    Text(task).font(appearance.font(size: 11)).opacity(0.75).lineLimit(1)
                }
                HStack(spacing: 4) {
                    if let icon = appIcon { Image(nsImage: icon).resizable().frame(width: 12, height: 12) }
                    Text([detail, session.branch, configuration.showSource ? session.agent : nil].compactMap { $0 }.joined(separator: " · "))
                        .font(appearance.font(size: 11)).opacity(0.55).lineLimit(1)
                }
                reply(opacity: 0.75)
            }
            Spacer(minLength: 8)
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(Self.elapsed(from: session.since, to: fixedDate ?? context.date))
                    .font(appearance.font(size: 11))
                    .monospacedDigit()
                    .opacity(0.5)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder private func reply(opacity: Double) -> some View {
        if session.machine.status == .done, let reply = session.reply {
            Text(reply).font(appearance.font(size: 11)).opacity(opacity).lineLimit(2).fixedSize(horizontal: false, vertical: true)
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
                        .font(appearance.font(size: 11))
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
                                Text(subthread.title.isEmpty ? "Starting…" : subthread.title).font(appearance.font(size: 12)).lineLimit(1)
                                Spacer(minLength: 8)
                                Text(subthread.status.title).font(appearance.font(size: 11)).opacity(0.5).lineLimit(1)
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
    @Environment(\.colorScheme) private var colorScheme
    /// The most lines of a command or a change the card shows.
    private static let lineLimit = 12

    var body: some View {
        let radius = max(appearance.cornerRadius - 2, 6)
        let cardShape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    AgentStatusMark(status: .waiting, size: 11, foreground: appearance.foreground, colors: colors)
                    Text((parent ?? session).name).font(appearance.font(size: 12, weight: .semibold)).lineLimit(1)
                    if let branch = (parent ?? session).branch {
                        Text(branch).font(appearance.font(size: 11)).opacity(0.5).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 6)
                    Text(session.agent).font(appearance.font(size: 11)).opacity(0.45)
                }
                if let task = session.delegated ? session.title ?? session.task : session.task {
                    Text(task).font(appearance.font(size: 11)).opacity(0.55).lineLimit(1)
                }
            }
            .padding(.horizontal, 11).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(appearance.foreground.opacity(colorScheme == .dark ? 0.035 : 0.03))
            Rectangle().fill(appearance.foreground.opacity(0.08)).frame(height: 1)
            VStack(alignment: .leading, spacing: 8) {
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
            .padding(11)
        }
        .background(cardShape.fill(appearance.foreground.opacity(colorScheme == .dark ? 0.05 : 0.04)))
        .clipShape(cardShape)
        .overlay(cardShape.pixelBorder(appearance.foreground.opacity(colorScheme == .dark ? 0.12 : 0.1)))
    }

    /// What an approval allows, and its buttons, stay in the system font: a theme's font could draw one button as another.
    @ViewBuilder private func tool(radius: Double) -> some View {
        let appearance = self.appearance.withSystemFont
        let wellRadius = min(radius, 7)
        let wellShape = RoundedRectangle(cornerRadius: wellRadius, style: .continuous)
        let buttonRadius = min(appearance.cornerRadius, 6)
        VStack(alignment: .leading, spacing: 2) {
            Text(approval.call.title).font(appearance.font(size: 13, weight: .semibold))
            if let summary = approval.call.summary {
                Text(summary).font(appearance.font(size: 12)).opacity(0.72).fixedSize(horizontal: false, vertical: true)
            }
        }
        preview
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(wellShape.fill(Color.black.opacity(colorScheme == .dark ? 0.26 : 0.04)))
            .clipShape(wellShape)
            .overlay(wellShape.pixelBorder(appearance.foreground.opacity(colorScheme == .dark ? 0.09 : 0.09)))
        if !approval.rules.isEmpty {
            Text("Always Allow adds \(approval.rules.joined(separator: ", ")) to \(session.agent)’s rules.")
                .font(appearance.font(size: 11)).opacity(0.5).fixedSize(horizontal: false, vertical: true)
        }
        if denying {
            TextField("What should \(session.agent) do instead? (optional)", text: $message)
                .textFieldStyle(.plain).font(appearance.font(size: 12))
                .padding(.horizontal, 9).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: buttonRadius, style: .continuous).fill(Color.black.opacity(colorScheme == .dark ? 0.24 : 0.04)))
                .overlay(RoundedRectangle(cornerRadius: buttonRadius, style: .continuous).pixelBorder(appearance.foreground.opacity(0.14)))
                .focused($typesMessage)
                .onSubmit(deny)
                .onExitCommand { denying = false }
                .onAppear { typesMessage = true }
        }
        HStack(spacing: 6) {
            AgentSecondaryButton(title: denying ? "Deny" : "Deny…", appearance: appearance, action: denying ? deny : { denying = true })
                .keyboardShortcut(takesShortcuts ? KeyboardShortcut(.delete, modifiers: .command) : nil)
                .help("Deny it, and tell the agent what to do instead (⌘⌫)")
            AgentTerminalButton(appearance: appearance) {
                AgentSessions.shared.decide(approval.id, .release)
                AgentSessions.shared.jump(to: session)
            }
            .help("Answer in the terminal instead")
            Spacer(minLength: 4)
            if !approval.rules.isEmpty {
                AgentSecondaryButton(title: "Always Allow", appearance: appearance) {
                    AgentSessions.shared.decide(approval.id, .allowAlways)
                }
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
                .opacity(0.9)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 9).padding(.vertical, 7)
        case let .change(file, lines):
            VStack(alignment: .leading, spacing: 0) {
                Text(file)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .opacity(0.65)
                    .lineLimit(1).truncationMode(.head)
                    .padding(.horizontal, 9).padding(.vertical, 5)
                Rectangle().fill(appearance.foreground.opacity(0.08)).frame(height: 1)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(lines.prefix(Self.lineLimit).enumerated()), id: \.offset) { _, line in
                        Text(Self.sign(line.kind) + line.text)
                            .font(.system(size: 11, design: .monospaced))
                            .lineLimit(1)
                            .padding(.horizontal, 9).padding(.vertical, 1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(tint(line.kind), in: Rectangle())
                    }
                    if lines.count > Self.lineLimit {
                        Text("\(lines.count - Self.lineLimit) more lines")
                            .font(.system(size: 11)).opacity(0.5)
                            .padding(.horizontal, 9).padding(.top, 3)
                    }
                }
                .padding(.vertical, 4)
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

    private func tint(_ kind: AgentToolCall.DiffLine.Kind) -> Color {
        switch kind {
        case .added: .green.opacity(colorScheme == .dark ? 0.14 : 0.12)
        case .removed: .red.opacity(colorScheme == .dark ? 0.16 : 0.12)
        case .unchanged: .clear
        }
    }
}

/// A quiet bordered action button matching `AccentButton`'s height, for secondary choices like Deny, Back and Always Allow.
private struct AgentSecondaryButton: View {
    let title: String
    let appearance: WidgetAppearance
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: min(appearance.cornerRadius, 6), style: .continuous)
        Button(action: action) {
            Text(title).font(appearance.font(size: 12, weight: .medium))
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(shape.fill(appearance.foreground.opacity(0.08)))
                .overlay(shape.pixelBorder(appearance.foreground.opacity(0.1)))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle())
    }
}

/// A subtle jump link that hands an approval or question back to the agent's own window.
private struct AgentTerminalButton: View {
    let appearance: WidgetAppearance
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text("Terminal")
                Image(systemName: "arrow.up.forward").font(.system(size: 9, weight: .semibold))
            }
            .font(appearance.font(size: 12, weight: .medium))
            .opacity(0.6)
            .padding(.horizontal, 4).padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle())
    }
}

/// An agent's questions with the answers it offers, to pick on the bar. Multiple questions show one step at a time so
/// the popup stays compact.
private struct AgentQuestionsForm: View {
    let questions: [AgentToolCall.Question]
    let appearance: WidgetAppearance
    /// Whether ⌘Return advances or sends the answers: the oldest card's.
    let takesShortcuts: Bool
    let answer: ([String: String]) -> Void
    let terminal: () -> Void
    @State private var stepper: AgentQuestionStepper
    @State private var pendingAdvance: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    init(questions: [AgentToolCall.Question], appearance: WidgetAppearance, takesShortcuts: Bool,
         answer: @escaping ([String: String]) -> Void, terminal: @escaping () -> Void) {
        self.questions = questions
        self.appearance = appearance
        self.takesShortcuts = takesShortcuts
        self.answer = answer
        self.terminal = terminal
        _stepper = State(initialValue: AgentQuestionStepper(questions: questions))
    }

    var body: some View {
        let radius = min(max(appearance.cornerRadius - 2, 4), 7)
        VStack(alignment: .leading, spacing: 10) {
            if stepper.isMultiStep { stepBar }
            ZStack(alignment: .topLeading) {
                if let question = stepper.current {
                    questionView(question, radius: radius)
                        .id(stepper.currentIndex)
                        .transition(stepTransition)
                }
            }
            .clipped()
            HStack(spacing: 6) {
                AgentTerminalButton(appearance: appearance, action: terminal)
                    .help("Answer in the terminal instead, such as with an answer of your own")
                Spacer(minLength: 4)
                if stepper.isMultiStep, stepper.canGoBack {
                    AgentSecondaryButton(title: "Back", appearance: appearance) { send(.back) }
                        .help("Previous question")
                }
                if stepper.isMultiStep, !stepper.complete, stepper.canGoNext {
                    AccentButton(title: "Next", appearance: appearance) { send(.next) }
                        .keyboardShortcut(takesShortcuts ? KeyboardShortcut(.return, modifiers: .command) : nil)
                        .help("Next question (⌘↩)")
                } else {
                    AccentButton(title: "Answer", appearance: appearance) { answer(stepper.answers) }
                        .keyboardShortcut(takesShortcuts ? KeyboardShortcut(.return, modifiers: .command) : nil)
                        .disabled(!stepper.complete)
                        .opacity(stepper.complete ? 1 : 0.4)
                        .help("Send these answers (⌘↩)")
                }
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: stepper.picks)
        .onDisappear { pendingAdvance?.cancel() }
    }

    private var stepBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
                    let active = index == stepper.currentIndex
                    let answered = stepper.isAnswered(at: index)
                    let pillShape = RoundedRectangle(cornerRadius: 5, style: .continuous)
                    Button { send(.go(to: index)) } label: {
                        HStack(spacing: 3) {
                            if answered {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 8, weight: .bold))
                            }
                            Text(question.header ?? "\(index + 1)")
                                .font(appearance.font(size: 11, weight: active ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(pillShape.fill(appearance.foreground.opacity(active ? 0.14 : answered ? 0.08 : 0.04)))
                        .overlay(pillShape.pixelBorder(appearance.foreground.opacity(active ? 0.18 : 0)))
                        .opacity(active ? 1 : answered ? 0.8 : 0.55)
                        .contentShape(pillShape)
                    }
                    .buttonStyle(PressButtonStyle(depth: 0.04))
                    .accessibilityLabel("Question \(index + 1)\(question.header.map { ", \($0)" } ?? "")")
                    .accessibilityValue(answered ? "Answered" : "Unanswered")
                }
            }
            Spacer(minLength: 4)
            Text("\(stepper.currentIndex + 1) / \(questions.count)")
                .font(appearance.font(size: 11))
                .monospacedDigit()
                .opacity(0.45)
                .fixedSize()
                .layoutPriority(1)
        }
    }

    private func questionView(_ question: AgentToolCall.Question, radius: Double) -> some View {
        let optionShape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return VStack(alignment: .leading, spacing: 5) {
            Text(question.question).font(appearance.font(size: 13, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 1)
            ForEach(question.options, id: \.label) { option in
                let picked = stepper.picks[question.question, default: []].contains(option.label)
                Button { send(.pick(option.label)) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Image(systemName: question.multiSelect ? (picked ? "checkmark.square.fill" : "square")
                                                               : (picked ? "largecircle.fill.circle" : "circle"))
                            .font(appearance.font(size: 11))
                            .foregroundStyle(picked ? AnyShapeStyle(appearance.accent) : AnyShapeStyle(.primary.opacity(0.45)))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(option.label).font(appearance.font(size: 12, weight: .medium))
                            if let description = option.description {
                                Text(description).font(appearance.font(size: 11)).opacity(0.58).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(optionShape.fill(picked ? appearance.accent.opacity(colorScheme == .dark ? 0.14 : 0.1)
                                                        : Color.black.opacity(colorScheme == .dark ? 0.2 : 0.03)))
                    .overlay(optionShape.pixelBorder(picked ? appearance.accent.opacity(0.45)
                                                            : appearance.foreground.opacity(0.08)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressButtonStyle())
            }
        }
    }

    private var stepTransition: AnyTransition {
        if reduceMotion { return .opacity }
        let insertion: Edge = stepper.direction >= 0 ? .trailing : .leading
        let removal: Edge = stepper.direction >= 0 ? .leading : .trailing
        return .asymmetric(insertion: .move(edge: insertion).combined(with: .opacity),
                           removal: .move(edge: removal).combined(with: .opacity))
    }

    private func send(_ event: AgentQuestionStepper.Event) {
        let origin = stepper.currentIndex
        let effects: [AgentQuestionStepper.Effect]
        switch event {
        case .go, .next, .back:
            effects = withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.25)) {
                stepper.handle(event)
            }
        case .pick:
            effects = stepper.handle(event)
        }
        for effect in effects {
            switch effect {
            case .cancelPendingAdvance:
                pendingAdvance?.cancel()
            case let .scheduleAdvance(target):
                pendingAdvance?.cancel()
                if reduceMotion {
                    send(.go(to: target))
                } else {
                    // Hold briefly so the chosen option lights up before gliding to the next question.
                    pendingAdvance = Task {
                        try? await Task.sleep(for: .milliseconds(180))
                        guard !Task.isCancelled, stepper.currentIndex == origin else { return }
                        send(.go(to: target))
                    }
                }
            }
        }
    }
}
