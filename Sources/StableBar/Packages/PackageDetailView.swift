import AppKit
import SwiftUI

enum PackageDetailTab {
    case overview, settings, access, versions
}

struct PackageDetailView: View {
    let store: BarStore
    let library: PackageLibrary
    let draft: PackageDraft
    let reviewing: Bool
    /// Reviewed with other packages in one Form that adds them all, so it draws only its sections, without an Add button.
    var reviewingWithOthers = false
    @Binding var tab: PackageDetailTab
    @Binding var additions: [String]
    var onEnable: ((WidgetPackageInspection, [String: ConfigurationValue]) throws -> Void)?
    var onAdded: (() -> Void)?
    var onWorkingChanged: ((Bool) -> Void)?
    var onUninstalled: (() -> Void)?
    @State private var confirmingClear = false
    @State private var confirmingUninstall = false
    @State private var uninstalling: WidgetPackageManifest?
    @State private var showingCommands = false

    /// Its sections, for a Form the caller draws them in.
    var body: some View {
        let manifest = draft.inspection.manifest
        Group {
            Section {} header: { confirmations(top) }
            if reviewing {
                overview
                settings
                access
            } else {
                switch tab {
                case .overview: overview
                case .settings: settings
                case .access: access
                case .versions: versions
                }
            }
        }
        .disabled(!reviewingWithOthers && (draft.working || library.updating.contains(manifest.id)))
    }

    /// Its header, what it runs and needs, what it does and, in the Store, its tabs.
    private var top: some View {
        let manifest = draft.inspection.manifest
        let entry = library.entry(of: draft)
        let category = manifest.kind == .theme ? nil : WidgetCategory(rawValue: entry?.category ?? "") ?? .utilities
        return VStack(alignment: .leading, spacing: 14) {
            StoreItemHeader(symbol: entry?.symbol ?? (manifest.kind == .theme ? "paintpalette" : "shippingbox"), category: category,
                            name: manifest.name, origin: library.origin(draft),
                            details: [manifest.author.map { "by \($0)" }, manifest.version, category?.title ?? "Theme"].compactMap { $0 },
                            onBar: library.isActive(draft)) {
                if draft.working || draft.checking { ProgressView().controlSize(.small) }
                if !reviewingWithOthers {
                    actions
                    more
                }
            }
            if !reviewingWithOthers, let error = draft.error ?? draft.credentialsError ?? library.error { StoreErrorLabel(error) }
            FlowLayout { chips }
            if let description = manifest.description {
                Text(description).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            }
            if !reviewing {
                SettingsSegments(selection: $tab, options: [(.overview, "Overview"), (.settings, "Settings"), (.access, "Access"), (.versions, "Versions")],
                                 stretches: false)
                    .fixedSize()
                    .padding(.top, 4)
            }
        }
        .font(.body)
        .foregroundStyle(.primary)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    @ViewBuilder private var actions: some View {
        let manifest = draft.inspection.manifest
        let update = reviewing ? nil : library.update(for: manifest)
        Group {
            if let update {
                Button(library.updating.contains(manifest.id) ? "Updating…" : "Update to \(update.version)") { Task { await library.update(manifest) } }
                    .disabled(library.updating.contains(manifest.id))
                    .buttonStyle(.borderedProminent)
            }
            if library.isActive(draft) && !reviewing {
                if manifest.kind != .theme && library.shownWidgets(draft) == 0 {
                    Button("Show widgets") { requestAdd(draft) }.buttonStyle(.borderedProminent)
                } else if update == nil {
                    StatusLabel(status: manifest.kind == .theme ? .inUse : .onBar)
                }
                if manifest.kind == .theme {
                    Button("Use Clear") { confirmingClear = true }
                } else {
                    Button("Remove") { library.deactivate(draft) }
                }
            } else if update == nil {
                Button(manifest.kind == .theme ? "Use theme" : "Add to bar") { requestAdd(draft) }.buttonStyle(.borderedProminent)
            } else {
                Button(manifest.kind == .theme ? "Use theme" : "Add to bar") { requestAdd(draft) }
            }
        }
        .disabled(draft.working || draft.checking)
    }

    private var more: some View {
        let manifest = draft.inspection.manifest
        return Menu {
            Button("Show in Finder") { NSWorkspace.shared.open(draft.inspection.directory) }
            if !reviewing, let link = library.link(for: draft) {
                Button("Copy link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(link.link.absoluteString, forType: .string)
                }
            }
            if let repository = manifest.repository {
                Button("Package source") { NSWorkspace.shared.open(repository) }
            }
            if !reviewing, library.installed.contains(where: { $0.id == manifest.id }) {
                Divider()
                Button("Uninstall…", role: .destructive) { confirmingUninstall = true }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
        .accessibilityLabel("More actions for \(manifest.name)")
    }

    /// What it runs, who reviewed that, and what it needs.
    @ViewBuilder private var chips: some View {
        let manifest = draft.inspection.manifest
        let commands = draft.inspection.commands
        let ran = commands.count == 1 ? "Runs 1 command" : "Runs \(commands.count) commands"
        if commands.isEmpty {
            StoreChip(title: "Runs no commands", symbol: "checkmark.shield", tone: .good)
        } else {
            switch library.origin(draft) {
            case .store?: StoreChip(title: "\(ran) · Reviewed by the Store", symbol: "checkmark.shield", tone: .good)
            case .listed?, .installed?: StoreChip(title: "\(ran) · Review status unknown", symbol: "terminal", tone: .caution)
            default: StoreChip(title: "\(ran) · Not reviewed by StableBar", symbol: "terminal", tone: .caution)
            }
        }
        ForEach(manifest.permissions, id: \.self) { StoreChip(title: "Uses \($0.rawValue.capitalized) access", symbol: "lock") }
        if let host = manifest.hosts.first {
            StoreChip(title: manifest.hosts.count == 1 ? "Connects to \(host)" : "Connects to \(manifest.hosts.count) hosts", symbol: "globe")
        }
        ForEach(manifest.missingTools(path: shellEnvironment.withLock { $0["PATH", default: ""] }), id: \.self) { tool in
            StoreChip(title: "Needs \(tool)", symbol: "exclamationmark.triangle", tone: .caution)
        }
    }

    /// The questions its actions ask before they change the bar or delete files.
    private func confirmations(_ content: some View) -> some View {
        let manifest = draft.inspection.manifest
        return content
            .confirmationDialog("Review additional access", isPresented: Binding(get: { !additions.isEmpty }, set: { if !$0 { additions = [] } })) {
                Button("Add to bar") {
                    draft.working = true
                    onWorkingChanged?(true)
                    Task { await add(draft) }
                }
            } message: {
                Text("This version adds:\n\(additions.joined(separator: "\n"))")
            }
            .confirmationDialog("Use Clear instead?", isPresented: $confirmingClear) {
                Button("Use Clear") { library.deactivate(draft) }
            } message: {
                Text("Clear, the first included theme, will replace this theme. Its files stay installed, but its settings aren’t kept.")
            }
            .confirmationDialog("Uninstall \(manifest.name)?", isPresented: $confirmingUninstall) {
                Button("Uninstall", role: .destructive) {
                    draft.working = true
                    Task {
                        for version in library.installed where version.id == manifest.id { await library.uninstall(version) }
                        draft.working = false
                        onUninstalled?()
                    }
                }
            } message: {
                Text(manifest.kind == .theme
                     ? "Its files will be deleted. A bar that uses it switches to Clear, and a screen that uses it to the bar’s theme, without its settings. This cannot be undone."
                     : "Its files will be deleted and its widgets removed from the bar. Its settings and saved credentials are kept. This cannot be undone.")
            }
            .confirmationDialog(uninstalling.map { "Uninstall \($0.name) \($0.version)?" } ?? "",
                                isPresented: Binding(get: { uninstalling != nil }, set: { if !$0 { uninstalling = nil } }),
                                presenting: uninstalling) { version in
                Button("Uninstall version", role: .destructive) {
                    Task {
                        await library.uninstall(version)
                        onUninstalled?()
                    }
                }
            } message: { _ in
                Text(manifest.kind == .theme
                     ? "This version’s files will be deleted. A bar that uses it switches to Clear, and a screen that uses it to the bar’s theme, without its settings. Other versions stay installed. This cannot be undone."
                     : "This version’s files will be deleted and its widgets removed from the bar if active. Other versions, settings and saved credentials are kept. This cannot be undone.")
            }
    }

    @ViewBuilder private var overview: some View {
        let manifest = draft.inspection.manifest
        if reviewing, manifest.kind == .theme || !draft.inspection.widgets.isEmpty, let look = store.configuration {
            Section {} header: {
                StoreStage(content: manifest.kind == .theme ? draft.themePreview.map { .theme($0) } ?? .loading
                               : .widgets(library.preview(draft), symbol: library.entries.first { $0.id == manifest.id }?.symbol ?? "shippingbox"),
                           look: look)
                .padding(.bottom, 10)
            }
        }
        Section("Where it comes from") {
            switch library.origin(draft) {
            case .store?:
                row("bag", "The StableBar Store", hint: (manifest.author.map { "By \($0). " } ?? "")
                    + "Built and published by the Store, not by its author."
                    + (draft.inspection.commands.isEmpty ? "" : " A maintainer read this version before it was published.")) {
                    PackageOriginBadge(source: .store)
                }
            case .listed?:
                row("bag", "Listed in the Store", hint: "\(path). This package ID is in the Store. This installed copy’s source isn’t recorded.") {
                    PackageOriginBadge(source: .listed)
                }
            case .local?:
                row("folder", "A folder on this Mac", hint: "\(path). StableBar doesn’t review local folders.") {
                    PackageOriginBadge(source: .local)
                }
            case .saved?:
                row("person", "Saved by you with Save as Theme", hint: path) {
                    PackageOriginBadge(source: .saved)
                }
            case .themeLink?:
                row("link", "From a theme link", hint: path) {
                    PackageOriginBadge(source: .themeLink)
                }
            case .barLink?:
                row("person.2", "The look of a shared bar", hint: path) {
                    PackageOriginBadge(source: .barLink)
                }
            case .retired?:
                row("archivebox", "A theme StableBar no longer includes", hint: path) {
                    PackageOriginBadge(source: .retired)
                }
            case .described?:
                row("text.bubble", "Built from your description in Labs", hint: path) {
                    PackageOriginBadge(source: .described)
                }
            case let .privateSource(name)?:
                row("lock", "From \(name)", hint: [library.sourceHost(of: draft), library.privateSourceHint(draft)]
                    .compactMap { $0 }.joined(separator: ". ")) {
                    PackageOriginBadge(source: .privateSource(name))
                }
            default:
                row("folder", "On this Mac", hint: "\(path). The installation source isn’t recorded.") {
                    PackageOriginBadge(source: .installed)
                }
            }
        }
        if !draft.inspection.widgets.isEmpty {
            Section {
                ForEach(draft.inspection.widgets) { widget in
                    row(widget.content.symbol, WidgetDisplayName.title(for: widget.content), hint: widget.id) {
                        if store.configuration?.widgets.contains(where: { $0.id == widget.id && $0.enabled }) == true {
                            Text("On your bar").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Includes")
            } footer: {
                if draft.inspection.widgets.count > 1 {
                    Text("Some may depend on the active profile. Show or hide each one in Layout & widgets.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var settings: some View {
        let manifest = draft.inspection.manifest
        let active = library.isActive(draft) && !reviewing
        if !manifest.settings.isEmpty {
            Section {
                PackageSettingsFields(draft: draft, set: { name, value in library.setSetting(name, value: value, in: draft) })
            } header: {
                Text(manifest.kind == .theme ? "Theme settings" : "Shared by its widgets")
            } footer: {
                HStack(alignment: .firstTextBaseline) {
                    if !active {
                        Text("Settings apply when you add this package. Your draft stays here while you browse.")
                    } else if manifest.settings.values.contains(where: { $0.type == "secret" }) {
                        Text("Settings save automatically. Credentials need Save credentials.")
                    } else {
                        Text("Settings save automatically.")
                    }
                    Spacer()
                    if active && !draft.secrets.isEmpty {
                        Button("Save credentials") { Task { await library.saveCredentials(draft) } }
                            .buttonStyle(.borderedProminent)
                            .disabled(draft.working || draft.checking)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        } else if !reviewing {
            Section { Text("This package has no settings.").foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private var access: some View {
        let manifest = draft.inspection.manifest
        let commands = draft.inspection.commands
        let missing = manifest.missingTools(path: shellEnvironment.withLock { $0["PATH", default: ""] })
        Section("What it can do") {
            LabeledContent {
                if !commands.isEmpty && !reviewing {
                    Button(showingCommands ? "Hide" : "Show") { showingCommands.toggle() }.controlSize(.small)
                }
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(commands.isEmpty ? "Runs no commands" : commands.count == 1 ? "Runs 1 command while it’s on your bar"
                             : "Runs \(commands.count) commands while it’s on your bar")
                        if !commands.isEmpty && (showingCommands || reviewing) {
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(commands, id: \.self) { Text($0) }
                            }
                            .font(.system(size: 11.5, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(SettingsPalette.field, in: RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).pixelBorder(SettingsPalette.groupBorder))
                        }
                    }
                } icon: { Image(systemName: "terminal") }
            }
            row("lock", manifest.permissions.isEmpty ? "Needs no macOS permissions"
                : "Uses \(manifest.permissions.map(\.rawValue.capitalized).formatted(.list(type: .and))) access")
            row("globe", manifest.hosts.isEmpty ? "Doesn’t go online" : "Connects to \(manifest.hosts.formatted(.list(type: .and)))")
            ForEach(manifest.requires, id: \.self) { tool in
                row("wrench.and.screwdriver", "Needs \(tool)") {
                    if missing.contains(tool) {
                        Label("Missing", systemImage: "exclamationmark.triangle.fill").foregroundStyle(SettingsPalette.warning)
                    } else {
                        Label("Found", systemImage: "checkmark").foregroundStyle(SettingsPalette.success)
                    }
                }
            }
            if let minimum = manifest.minimumVersion {
                row("app.badge.checkmark", "Needs StableBar \(minimum) or later")
            }
            switch library.origin(draft) {
            case .store?:
                row("checkmark.shield", commands.isEmpty ? "The Store checked that it runs no commands" : "A maintainer read this version") {
                    Label(commands.isEmpty ? "Checked" : "Reviewed", systemImage: "checkmark").foregroundStyle(SettingsPalette.success)
                }
            case .listed?, .installed?:
                row("shield", "Review status unknown", hint: "This installed copy’s review status isn’t recorded.")
            case .local?:
                row("shield", "StableBar doesn’t review local folders") {
                    Text("Local folder").foregroundStyle(SettingsPalette.warning)
                }
            case let .privateSource(name)?:
                row("shield", "StableBar’s maintainers didn’t review this package") {
                    Text(name).foregroundStyle(SettingsPalette.warning)
                }
            default:
                EmptyView()
            }
        }
    }

    @ViewBuilder private var versions: some View {
        let manifest = draft.inspection.manifest
        let installed = library.installed.filter { $0.id == manifest.id }
            .sorted { $0.version.compare($1.version, options: .numeric) == .orderedDescending }
        Section {
            if let newest = installed.first, let update = library.update(for: newest) {
                LabeledContent(update.version) {
                    HStack {
                        Text("New in the Store").font(.caption).foregroundStyle(.secondary)
                        Button(library.updating.contains(manifest.id) ? "Updating…" : "Update") { Task { await library.update(manifest) } }
                            .buttonStyle(.borderedProminent).disabled(library.updating.contains(manifest.id))
                    }
                }
            }
            ForEach(installed, id: \.version) { version in
                LabeledContent(version.version) {
                    HStack {
                        if library.isActive(version) {
                            PackageTag(title: "In use", tint: SettingsPalette.success)
                        } else {
                            Button("Use") { use(version) }
                        }
                        Button("Uninstall…") { uninstalling = version }
                    }
                }
            }
            if installed.isEmpty {
                Text("Not installed yet.").foregroundStyle(.secondary)
            }
            LabeledContent("Package ID") { Text(manifest.id).textSelection(.enabled) }
        } header: {
            Text("Versions")
        } footer: {
            Text("Versions stay pinned until you choose another. Your compatible settings carry over.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var path: String {
        draft.inspection.directory.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    private func row(_ symbol: String, _ title: String, hint: String? = nil) -> some View {
        row(symbol, title, hint: hint) { EmptyView() }
    }

    private func row<Trailing: View>(_ symbol: String, _ title: String, hint: String? = nil,
                                     @ViewBuilder trailing: () -> Trailing) -> some View {
        LabeledContent {
            trailing()
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if let hint { Text(hint).font(.caption).foregroundStyle(.secondary) }
                }
                .textSelection(.enabled)
            } icon: { Image(systemName: symbol) }
        }
    }

    private func use(_ version: WidgetPackageManifest) {
        Task {
            await library.selectInstalled(version)
            if let draft = library.draft { requestAdd(draft) }
        }
    }

    private func requestAdd(_ draft: PackageDraft) {
        draft.working = true
        onWorkingChanged?(true)
        Task {
            do {
                additions = try await library.accessChanges(draft)
                if additions.isEmpty {
                    await add(draft)
                } else {
                    draft.working = false
                    onWorkingChanged?(false)
                }
            } catch {
                draft.error = errorMessage(error)
                draft.working = false
                onWorkingChanged?(false)
            }
        }
    }

    private func add(_ draft: PackageDraft) async {
        await library.add(draft, onEnable: onEnable)
        onWorkingChanged?(false)
        if draft.error == nil && draft.credentialsError == nil { onAdded?() }
    }
}

/// The top of an item's page in the Store: its icon, its name, where it comes from and what it is, and what you can do
/// with it.
struct StoreItemHeader<Actions: View>: View {
    let symbol: String
    let category: WidgetCategory?
    let name: String
    let origin: PackageOrigin?
    /// Its author, version and category, as it has them.
    let details: [String]
    /// Whether it's on the bar or in use. Its actions fade and grow into the others when that changes.
    var onBar = false
    @ViewBuilder let actions: Actions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // In a narrow window the actions go under the name rather than cut it short.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                title
                Spacer(minLength: 8)
                buttons
            }
            VStack(alignment: .leading, spacing: 12) {
                title
                buttons
            }
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            Group { actions }.transition(reduceMotion ? .opacity : .scale(scale: 0.9).combined(with: .opacity))
        }
        .fixedSize()
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.25), value: onBar)
    }

    private var title: some View {
        HStack(spacing: 12) {
            StoreTile(symbol: symbol, category: category)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.system(size: 18, weight: .semibold)).lineLimit(1)
                HStack(spacing: 6) {
                    if let origin { PackageOriginBadge(source: origin) }
                    Text(details.joined(separator: " · ")).lineLimit(1)
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }
        }
    }
}

/// A Store item's symbol on a rounded square in its category's color; a theme's is pink.
struct StoreTile: View {
    let symbol: String
    let category: WidgetCategory?

    var body: some View {
        let tint: Color = switch category {
        case .apps?: .blue
        case .system?: .green
        case .time?: .orange
        case .developer?: .purple
        case .utilities?: .teal
        case .custom?: .gray
        case nil: .pink
        }
        Image(systemName: symbol)
            .font(.system(size: 21.5, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: 48, height: 48)
            .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Why something in the Store didn't work.
struct StoreErrorLabel: View {
    let error: String

    init(_ error: String) { self.error = error }

    var body: some View {
        Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            .font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
}

/// A short fact on a Store item's page, such as what it runs or needs.
struct StoreChip: View {
    enum Tone { case good, caution, plain }

    let title: String
    let symbol: String
    var tone = Tone.plain

    var body: some View {
        let color: Color = switch tone {
        case .good: SettingsPalette.success
        case .caution: SettingsPalette.warning
        case .plain: .secondary
        }
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
            Text(title).lineLimit(1)
        }
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(tone == .plain ? AnyShapeStyle(SettingsPalette.control) : AnyShapeStyle(color.opacity(0.13)),
                    in: RoundedRectangle(cornerRadius: 6))
    }
}

struct PackageTag: View {
    let title: String
    let tint: Color

    var body: some View {
        Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .frame(height: 17)
            .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
            .fixedSize()
    }
}

extension PackageLibrary {
    /// The host a private package comes from: its configured source's, else the install record's URL.
    func sourceHost(of draft: PackageDraft) -> String? {
        let id = draft.sourceID ?? records[draft.inspection.manifest.id]?.source
        let url = sources.first { $0.id == id }?.url ?? records[draft.inspection.manifest.id].flatMap { $0.source == id ? $0.url : nil }
        return url?.host()
    }

    /// What the "From <source>" row says after the host. An installed copy whose source is still configured
    /// gets its updates from there.
    func privateSourceHint(_ draft: PackageDraft) -> String {
        let manifest = draft.inspection.manifest
        let updates = isInstalledCopy(draft.inspection.directory, of: manifest)
            && records[manifest.id].map { record in sources.contains { $0.id == record.source && !$0.isStore } } == true
        return (updates ? "Updates are checked there. " : "") + "StableBar’s maintainers didn’t review this package."
    }
}
