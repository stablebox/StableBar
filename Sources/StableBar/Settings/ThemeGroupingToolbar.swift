import SwiftUI

struct ThemeGroupingToolbar: View {
    let editor: ConfigurationEditor
    let provenance: GroupProvenance
    let names: [String: String]
    let groups: [String: WidgetGroupConfiguration]
    let count: Int

    private enum Confirmation { case keep, reset }
    @State private var confirmation: Confirmation?

    var body: some View {
        let theme = editor.selectedTheme.name
        let paused = provenance.summary.paused
        let changes = provenance.groupingChanges
        HStack(spacing: 10) {
            Menu {
                if paused {
                    Button("Resume Grouping") { editor.setThemeGrouping(true) }
                } else {
                    Button("Pause Grouping") { editor.setThemeGrouping(false) }
                    Button("Keep Groups Across Themes…") { confirmation = .keep }
                        .disabled(!provenance.memberships.values.contains { membership in
                            guard let id = membership.group else { return false }
                            return provenance.groups[id]?.isTheme == true
                        })
                }
                if !changes.isEmpty {
                    Divider()
                    Button("Reset Grouping…") { confirmation = .reset }
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "paintpalette").font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary)
                    Text("\(theme) grouping").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                }
                .frame(height: 24)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .accessibilityLabel("\(theme) grouping")
            .help("Manage automatic grouping for \(theme)")
            Divider().frame(height: 14)
            if paused {
                Text("Paused").foregroundStyle(.secondary)
                Button("Resume") { editor.setThemeGrouping(true) }
                    .help("Resume automatic grouping for \(theme)")
            } else {
                Text(count == 1 ? "1 group" : "\(count) groups")
                    .foregroundStyle(.secondary)
                    .help("Groups from \(theme) on this screen")
                if !changes.isEmpty {
                    GroupChangesButton(label: changes.count == 1 ? "1 change" : "\(changes.count) changes",
                                       title: "\(theme) grouping changes", changes: changes, store: editor.store,
                                       names: names, groups: groups, memberships: provenance.memberships)
                }
            }
        }
        .font(.system(size: 12))
        .lineLimit(1)
        .confirmationDialog(confirmation == .keep ? "Keep these groups across themes?" : "Reset \(theme) grouping?",
                            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
                            presenting: confirmation) { action in
            switch action {
            case .keep: Button("Keep Groups") { editor.adoptAllThemeGroups() }
            case .reset: Button("Reset Grouping") { editor.resetThemeGrouping() }
            }
        } message: { action in
            Text(action == .keep
                 ? "Copy \(theme)’s groups to your bar and pause its automatic grouping. Switching themes will keep the widgets together. Their appearance still follows the theme."
                 : "Remove your changes to \(theme)’s grouping rules and widget assignments. Colors and styles stay as they are.")
        }
    }
}

struct GroupChangesButton: View {
    let label: String
    let title: String
    let changes: [ThemeEdit]
    let store: BarStore
    let names: [String: String]
    let groups: [String: WidgetGroupConfiguration]
    let memberships: [String: GroupProvenance.Membership]
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            HStack(spacing: 4) {
                Text(label)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color.accentColor)
        }
        .buttonStyle(.link)
        .fixedSize()
        .help(title)
        .accessibilityLabel("\(label), \(title)")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            details
        }
    }

    var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            ViewThatFits(in: .vertical) {
                rows.fixedSize(horizontal: false, vertical: true)
                ScrollView { rows.padding(.trailing, 8) }
            }
            .frame(maxHeight: 310)
        }
        .font(.system(size: 12))
        .foregroundStyle(.primary)
        .lineLimit(nil)
        .frame(width: 340)
        .padding(16)
    }

    private var rows: some View {
        let tokens = store.themeTokenColors
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(changes) { change in
                if change.id != changes.first?.id { Divider() }
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(subject(change)).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    value(change, tokens: tokens).multilineTextAlignment(.trailing)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func subject(_ change: ThemeEdit) -> String {
        switch change.path.first {
        case "widgetOverrides": names[change.path[1]] ?? change.path[1]
        case "groups" where change.path.last == "members":
            WidgetGroupConfiguration.title(of: change.path[1], in: groups) + " rules"
        case "groups" where change.path.count > 3 && change.path[2] == "style":
            styleTitle(Array(change.path.dropFirst(3)))
        default: change.title
        }
    }

    @ViewBuilder private func value(_ change: ThemeEdit, tokens: [ThemeTokenColor]) -> some View {
        if change.path.first == "widgetOverrides", change.path.last == "group" {
            if case let .string(id) = change.value {
                Text("Pinned to \(WidgetGroupConfiguration.title(of: id, in: groups))")
            } else {
                Text("Unpinned")
            }
        } else if change.path.first == "widgetOverrides", change.path.last == "autoGroup", change.value == .bool(false),
                  case let .brokenOut(id, _)? = memberships[change.path[1]] {
            Text("Removed from \(WidgetGroupConfiguration.title(of: id, in: groups))")
        } else if let text = groupingValueText(path: change.path, value: change.value) {
            Text(text)
        } else {
            ThemeEditValue(path: change.path, value: change.value, tokens: tokens)
        }
    }
}

struct GroupingHelpButton: View {
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            Image(systemName: "questionmark.circle")
                .font(.system(size: 15))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .accessibilityLabel("How to group widgets")
        .help("How to group widgets")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Grouping widgets").font(.headline)
                Text("Drag a widget onto another to group them. Drag it out to remove it from the group.")
                Text("⌘-click several widgets and press ⌘G to group them. Select a group and press ⇧⌘G to ungroup it.")
                Text("Turn on X-Ray to see where groups come from and why each widget belongs.")
            }
            .foregroundStyle(.primary)
            .font(.system(size: 12))
            .frame(width: 280)
            .fixedSize(horizontal: false, vertical: true)
            .padding(16)
        }
    }
}
