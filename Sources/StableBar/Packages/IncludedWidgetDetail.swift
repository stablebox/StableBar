import SwiftUI

/// The Store's page for a widget included with StableBar, under the stage that draws it: what it is, and what it
/// starts with.
struct IncludedWidgetDetail: View {
    let store: BarStore
    let choice: WidgetAddChoice
    /// The widgets on the bar that it added.
    let onBar: [WidgetConfiguration]
    let adding: Bool
    let error: String?
    let add: () -> Void
    let remove: (WidgetConfiguration) -> Void
    @State private var tab = PackageDetailTab.overview
    @Environment(\.fixedVersion) private var fixedVersion

    /// Its sections, for the Store's Form.
    var body: some View {
        Section {} header: {
            VStack(alignment: .leading, spacing: 14) {
                StoreItemHeader(symbol: choice.symbol, category: choice.category, name: choice.name, origin: .included,
                                details: [choice.category.title], onBar: !onBar.isEmpty) {
                    if !onBar.isEmpty {
                        StatusLabel(status: .onBar)
                        WidgetEditing(store: store, widgets: onBar)
                        WidgetRemoval(store: store, widgets: onBar, remove: remove)
                    } else {
                        if adding { ProgressView().controlSize(.small) }
                        Button("Add to bar", action: add).buttonStyle(.borderedProminent).disabled(adding)
                    }
                }
                if let error { StoreErrorLabel(error) }
                Text(choice.description).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                SettingsSegments(selection: $tab, options: [(.overview, "Overview"), (.settings, "Settings")], stretches: false)
                    .fixedSize()
                    .padding(.top, 4)
            }
            .font(.body)
            .foregroundStyle(.primary)
            .padding(.top, 6)
            .padding(.bottom, 10)
        }
        if tab == .settings { settings } else { overview }
    }

    private var overview: some View {
        Section("Where it comes from") {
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
            Text(onBar.isEmpty ? "Each one you add has its own settings, which you can change once it’s on your bar."
                 : "Each one on your bar has its own settings. Edit opens them.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Takes a widget off the bar, or with several on the bar, the one chosen.
struct WidgetRemoval: View {
    let store: BarStore
    let widgets: [WidgetConfiguration]
    let remove: (WidgetConfiguration) -> Void

    var body: some View {
        if widgets.count == 1 {
            Button("Remove") { remove(widgets[0]) }
                .disabled(!store.canRemove(widgets[0]))
                .help(store.canRemove(widgets[0]) ? "" : "Another file defines it. Remove it there.")
        } else {
            Menu("Remove") {
                ForEach(store.titled(widgets), id: \.widget.id) { title, widget in
                    Button(title) { remove(widget) }.disabled(!store.canRemove(widget))
                }
            }
            .fixedSize()
        }
    }
}

/// Opens a widget's settings, or with several on the bar, those of the one chosen.
struct WidgetEditing: View {
    let store: BarStore
    let widgets: [WidgetConfiguration]

    var body: some View {
        if widgets.count == 1 {
            Button("Edit…") { edit(widgets[0]) }
        } else {
            Menu("Edit") {
                ForEach(store.titled(widgets), id: \.widget.id) { title, widget in Button(title) { edit(widget) } }
            }
            .fixedSize()
        }
    }

    private func edit(_ widget: WidgetConfiguration) { store.onWindowRequest?(.customizeItem(.widget(widget.id))) }
}

extension BarStore {
    /// Tells `widgets` apart by their name in Settings and their place on the bar.
    func titled(_ widgets: [WidgetConfiguration]) -> [(title: String, widget: WidgetConfiguration)] {
        let names = WidgetDisplayName.names(for: configuration!.widgets, packageNames: widgetPackageNames, providers: configuration!.providers)
        return widgets.map { ("\(names[$0.id]!) (\($0.position.title))", $0) }
    }
}
