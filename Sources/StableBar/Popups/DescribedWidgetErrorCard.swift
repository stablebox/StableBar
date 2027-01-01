import SwiftUI

/// In the popup of a described widget that stopped: what went wrong, another try and a fix by the chosen writer.
struct DescribedWidgetErrorCard: View {
    let name: String
    let script: ScriptWidget
    let widget: WidgetConfiguration
    let appearance: WidgetAppearance
    let store: BarStore
    /// How often the script had failed when it was asked to try again.
    @State private var failuresBefore: Int?
    @Environment(\.fixedDate) private var fixedDate
    @Environment(\.offscreenSnapshot) private var offscreen

    private var writer: WidgetWriter { store.packageLibrary.described.choice.writer }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(name) stopped updating").fontWeight(.semibold)
                    TimelineView(.everyMinute) { context in
                        Text(status(at: fixedDate ?? context.date)).font(appearance.font(size: 12)).foregroundStyle(appearance.foreground.opacity(0.7))
                    }
                }
            }
            Text(script.report)
                .font(.system(size: 11, design: .monospaced))
                .lineLimit(6)
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(appearance.foreground.opacity(0.08), in: RoundedRectangle(cornerRadius: min(appearance.cornerRadius, 6)))
            Text("The error goes to \(writer.name), without your saved tokens. Your bar changes only when you say so.")
                .font(appearance.font(size: 11)).foregroundStyle(appearance.foreground.opacity(0.7))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { actions }
                VStack(alignment: .leading, spacing: 8) { actions }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .task { if !offscreen { await store.packageLibrary.described.choice.assistants.find() } }
    }

    @ViewBuilder private var actions: some View {
        let described = store.packageLibrary.described
        Button {
            failuresBefore = script.diagnostics.failureCount
            store.widgetScripts.refresh(widget, event: ScriptEvent(sender: "mouse.clicked"))
        } label: {
            Text("Try again").font(appearance.font(size: 12, weight: .medium))
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(appearance.foreground.opacity(0.1), in: RoundedRectangle(cornerRadius: min(appearance.cornerRadius, 6)))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressButtonStyle())
        .modifier(FocusRing(cornerRadius: appearance.cornerRadius))
        .disabled(script.diagnostics.running)
        Spacer(minLength: 8)
        if described.machine.request?.changing?.id == widget.id {
            ProgressView().controlSize(.small)
            AccentButton(title: "Watch", appearance: appearance, action: showPage)
        } else if described.hasFix(for: widget.id) {
            AccentButton(title: "See the fix", appearance: appearance, action: showPage)
        } else if case let .answered(request, _) = described.machine.mode, request.changing?.id == widget.id {
            AccentButton(title: "Read \(request.writer.name)’s answer", appearance: appearance, action: showPage)
        } else {
            AccentButton(title: "Fix with \(writer.name)", appearance: appearance) {
                Task { await described.fix(widget.id, error: script.report) }
                showPage()
            }
            .disabled(described.machine.request != nil)
        }
    }

    private func showPage() {
        store.popup.close()
        store.onWindowRequest?(.customizeDescribed(widget.id))
    }

    private func status(at date: Date) -> String {
        if let failuresBefore {
            return script.diagnostics.failureCount == failuresBefore ? "Trying again…" : "Tried again just now, with the same result."
        }
        guard let updated = script.diagnostics.lastUpdated else { return "It hasn’t shown anything yet." }
        return "It still shows what it knew \(Self.ago.localizedString(for: updated, relativeTo: date))."
    }

    private static let ago = RelativeDateTimeFormatter()
}

extension ScriptWidget {
    /// The error, with what the script printed when that's what couldn't be read.
    var report: String {
        let error = error ?? ""
        return unreadOutput.map { "\(error)\nIt printed:\n\($0.prefix(2000))" } ?? error
    }
}
