import SwiftUI

/// The Store's page for a widget included with StableBar: how it looks on the bar with its popup, and what it starts with.
struct IncludedWidgetDetail: View {
    let store: BarStore
    let choice: WidgetAddChoice
    let adding: Bool
    let add: () -> Void
    @State private var tab = PackageDetailTab.overview
    @Environment(\.fixedVersion) private var fixedVersion

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    SettingsSegments(selection: $tab, options: [(.overview, "Overview"), (.settings, "Settings")], stretches: false)
                        .fixedSize()
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
            if tab == .settings { settings } else { overview }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: choice.symbol)
                .font(.system(size: 16))
                .frame(width: 34, height: 34)
                .background(SettingsPalette.control, in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                Text(choice.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                HStack(spacing: 6) {
                    PackageOriginBadge(source: .included)
                    Text(choice.category.title).lineLimit(1)
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if let id = onBarID {
                StatusLabel(status: .onBar)
                Button("Edit widget…") { store.onWindowRequest?(.customizeItem(.widget(id))) }
            } else {
                Button("Add to bar", action: add).buttonStyle(.borderedProminent).disabled(adding)
            }
        }
    }

    @ViewBuilder private var overview: some View {
        if let look = store.configuration {
            Section {
                WidgetPreview(widgets: [choice.sampleWidget], look: look)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
        }
        Section {
            LabeledContent {
                PackageOriginBadge(source: .included)
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Included with StableBar")
                        Text((fixedVersion ?? AppVersion()).version.map { "Part of StableBar \($0), and updated with it." }
                             ?? "Updated with StableBar.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } icon: { Image(systemName: "sparkle") }
            }
        } header: {
            VStack(alignment: .leading, spacing: 12) {
                Text(choice.description).font(.system(size: 13)).foregroundStyle(.primary)
                Text("Where it comes from")
            }
        }
    }

    private var settings: some View {
        Section {
            Text(String(decoding: try! configurationData(choice.properties!), as: UTF8.self))
                .font(.system(size: 11.5, design: .monospaced))
                .textSelection(.enabled)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(SettingsPalette.field, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).pixelBorder(SettingsPalette.groupBorder))
        } header: {
            Text("Starts with")
        } footer: {
            Text(onBarID == nil ? "Each one you add has its own settings, which you can change once it’s on your bar."
                 : "Each one on your bar has its own settings. Edit widget opens them.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// The first widget of this type in the configuration, which Edit widget opens.
    private var onBarID: String? {
        guard case let .array(widgets)? = store.effectiveDocument["widgets"] else { return nil }
        for case let .object(widget) in widgets where widget["type"] == choice.properties?["type"] {
            if case let .string(id)? = widget["id"] { return id }
        }
        return nil
    }
}
