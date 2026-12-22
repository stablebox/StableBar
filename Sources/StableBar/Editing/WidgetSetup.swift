import AppKit
import Observation

@MainActor @Observable
final class WidgetSetup {
    struct Review: Identifiable {
        let inspection: WidgetPackageInspection
        let position: WidgetPosition
        let before: String?
        /// The source the package is added from, which the review installs it for.
        var sourceID: String?
        var id: String { "\(sourceID ?? ""):\(inspection.manifest.versionKey)" }
    }

    private let store: BarStore
    private let client: PackageStoreClient
    @ObservationIgnored private let widgetsForInsertion: () throws -> [WidgetConfiguration]
    /// The source a new Workspaces widget reads, given the one the configuration names.
    @ObservationIgnored private let workspaceSource: (WorkspaceSource?) -> WorkspaceSource
    private(set) var choices = WidgetAddCatalog.compose()
    private(set) var storeUnavailable = false
    private(set) var storeError: String?
    private(set) var isLoading = false
    private(set) var isAdding = false
    private(set) var requestStarted = false
    var review: Review?
    var reviewIsWorking = false
    var error: String?

    init(store: BarStore, client: PackageStoreClient? = nil, widgetsForInsertion: (() throws -> [WidgetConfiguration])? = nil,
         workspaceSource: ((WorkspaceSource?) -> WorkspaceSource)? = nil) {
        self.store = store
        self.client = client ?? store.packageStoreClient
        self.workspaceSource = workspaceSource ?? {
            WorkspaceSource.detected(path: shellEnvironment.withLock { $0["PATH", default: ""] }, configured: $0)
        }
        self.widgetsForInsertion = widgetsForInsertion ?? {
            var loader = ConfigurationLoader()
            loader.themesDirectory = store.configurationStore.themesDirectory
            let root = try store.configurationStore.editedDocument([], replaying: store.configurationStore.customizationEdits)
            return try loader.load(store.configurationStore.configurationURL, data: configurationData(root), context: store.configurationStore.context).widgets
        }
    }

    func addAnchor(at position: WidgetPosition) throws -> String? {
        guard position == .right || position == .notchLeft else { return nil }
        return try WidgetPlacement.addAnchor(at: position, widgets: widgetsForInsertion())
    }

    func beginSheet() {
        requestStarted = false
        review = nil
        error = nil
    }

    func cancelReview() {
        guard !reviewIsWorking else { return }
        review = nil
        requestStarted = false
    }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        let catalog = await client.catalog()
        let names = Dictionary(await client.sources.map { ($0.id, $0.name) }) { first, _ in first }
        choices = WidgetAddCatalog.compose(catalog.widgets, sourceNames: names)
        storeError = catalog.errors[PackageSource.storeID]
        storeUnavailable = storeError != nil
    }

    func add(_ choice: WidgetAddChoice, to position: WidgetPosition, before anchor: String? = nil) async -> String? {
        guard !requestStarted, !Task.isCancelled else { return nil }
        requestStarted = true
        isAdding = true
        defer { isAdding = false }
        do {
            error = nil
            if let entry = choice.package {
                let inspection = try await client.packageForAdding(entry)
                try Task.checkCancellation()
                if inspection.requiresReview || !inspection.manifest.settings.isEmpty || inspection.widgets.count > 1 {
                    review = Review(inspection: inspection, position: position, before: anchor, sourceID: entry.sourceID)
                    return nil
                }
                let installed = try await client.installWithoutReview(entry)
                try Task.checkCancellation()
                let settings = try savedSettings(for: installed.manifest)
                return try enable(installed, settings: settings, position: position, before: anchor)
            }
            let id = "widget-" + UUID().uuidString.prefix(8).lowercased()
            let widgets = try anchor == nil ? [] : widgetsForInsertion()
            guard var edits = choice.add(position: position, id: id, before: anchor, widgets: widgets) else {
                throw CommandFailure(message: "Choose a widget to add.")
            }
            // Without a named source, workspaces read AeroSpace even where it isn't running.
            if choice.properties?["type"] == .string("workspaces") {
                let source = workspaceSource(store.namedWorkspaceSource)
                if source != store.configuration?.workspaceSource ?? .aerospace {
                    var edit = ConfigurationEdit(action: .workspaceSource, name: source.rawValue)
                    // An active profile's source wins over the main file's, so change it in that profile.
                    edit.profile = store.origins["workspaceSource"]?.profile
                    edits.append(edit)
                }
            }
            try store.customizationHistory.change(edits)
            return id
        } catch {
            requestStarted = false
            self.error = error is CancellationError ? nil : errorMessage(error)
            // History reports a write failure too; keep Add errors at their point of use.
            store.customizationHistory.error = nil
            return nil
        }
    }

    func savedSettings(for manifest: WidgetPackageManifest) throws -> [String: ConfigurationValue] {
        var loader = ConfigurationLoader()
        loader.themesDirectory = store.configurationStore.themesDirectory
        let root = try store.configurationStore.editedDocument([], replaying: store.configurationStore.customizationEdits)
        let document = try loader.compose(store.configurationStore.configurationURL, data: configurationData(root), context: store.configurationStore.context)
        var selections = try document["packages"]?.decoded([WidgetPackageSelection].self) ?? []
        if let theme = document["theme"] { selections.append(try theme.decoded(WidgetPackageSelection.self)) }
        return (selections.first { $0.id == manifest.id }?.settings ?? [:]).filter { name, value in
            manifest.settings[name]?.accepts(value) == true
        }
    }

    func enable(_ inspection: WidgetPackageInspection, settings: [String: ConfigurationValue], position: WidgetPosition, before anchor: String? = nil) throws -> String? {
        try store.customizationHistory.flush()
        let selection = ConfigurationEdit(action: .package, properties: [
            "id": .string(inspection.manifest.id), "version": .string(inspection.manifest.version),
            "enabled": .bool(true), "settings": .object(settings)
        ])
        var loader = ConfigurationLoader()
        loader.themesDirectory = store.configurationStore.themesDirectory
        let root = try store.configurationStore.editedDocument([selection], replaying: [])
        let configured = try loader.load(store.configurationStore.configurationURL, data: configurationData(root), context: store.configurationStore.context)
        // Package widget IDs are global. Include existing disabled widgets when adding a
        // previously enabled package again, and leave unrelated widgets in place.
        var packageLoader = ConfigurationLoader()
        let layer = try packageLoader.readPackage(at: inspection.directory, manifest: inspection.manifest, settings: settings)
        let packageConfiguration = try ConfigurationValue.object(packageLoader.finish(layer, context: store.configurationStore.context)).decoded(Configuration.self)
        let ids = Set(packageConfiguration.widgets.map(\.id))
        let added = configured.widgets.filter { ids.contains($0.id) }
        guard !added.isEmpty else { throw CommandFailure(message: "This package has no widgets for the current setup.") }
        let selections = try store.effectiveDocument["packages"]?.decoded([WidgetPackageSelection].self) ?? []
        if selections.contains(where: { $0.id == inspection.manifest.id && $0.enabled }),
           let existing = store.configuration?.widgets.first(where: { ids.contains($0.id) && $0.enabled }) {
            let previous = store.configuration?.widgets ?? []
            var edits = [selection]
            for widget in previous where ids.contains(widget.id) {
                if configured.widgets.first(where: { $0.id == widget.id })?.position != widget.position {
                    edits.append(ConfigurationEdit(action: .set, id: widget.id, properties: ["position": .string(widget.position.rawValue)]))
                }
            }
            let configuredIDs = configured.widgets.map(\.id)
            let previousIDs = previous.map(\.id)
            let order = previousIDs.filter { configuredIDs.contains($0) } + configuredIDs.filter { !previousIDs.contains($0) }
            if order != configuredIDs { edits.append(ConfigurationEdit(action: .reorder, ids: order)) }
            try store.customizationHistory.change(edits)
            store.customizationHistory.showNotice("\(inspection.manifest.name) is already on the bar. Its widget is selected.")
            return existing.id
        }
        var edits = [selection]
        for widget in added {
            edits.append(ConfigurationEdit(action: .set, id: widget.id, properties: ["position": .string(position.rawValue), "enabled": .bool(true)]))
        }
        let remaining = configured.widgets.filter { !ids.contains($0.id) }
        let insertion = WidgetPlacement.insertionIndex(at: position, before: anchor, widgets: remaining)
        var order = remaining.map(\.id)
        order.insert(contentsOf: added.map(\.id), at: insertion)
        edits.append(ConfigurationEdit(action: .reorder, ids: order))
        try store.customizationHistory.change(edits)
        return added.first?.id
    }

    func move(_ id: String, to position: WidgetPosition, before anchor: String? = nil, on kind: ScreenKind? = nil) throws {
        try store.configurationStore.requireSavedWidget(id)
        try store.customizationHistory.change(editsMoving(id, to: position, before: anchor, on: kind))
    }

    func editsMoving(_ id: String, to position: WidgetPosition, before anchor: String? = nil, on kind: ScreenKind? = nil) throws -> [ConfigurationEdit] {
        // Without its own layout, a screen shows the shared one in the groups of its own theme, which move together.
        let widgets = (kind.flatMap { store.configuration?.onScreen($0) } ?? store.configuration)?.widgets ?? []
        if let kind, let configuration = store.configuration, hasOwnLayout(kind, in: configuration) {
            return [layoutEdit(try WidgetPlacement.arrangement(moving: id, to: position, before: anchor, widgets: configuration.onScreen(kind).widgets), shownOn: kind, on: kind)]
        }
        var edits = try WidgetPlacement.move(id, to: position, before: anchor, widgets: widgets)
        if store.customizationHistory.editingProfile != nil, anchor == nil, edits.contains(where: { $0.action == .set }) {
            edits.removeAll { $0.action == .reorder }
        }
        return edits
    }

    func move(_ id: String, by offset: Int, on kind: ScreenKind? = nil, listed: (WidgetConfiguration) -> Bool = { _ in true }) throws {
        try store.configurationStore.requireSavedWidget(id)
        try store.customizationHistory.change(editsMoving(id, by: offset, on: kind, listed: listed))
    }

    func editsMoving(_ id: String, by offset: Int, on kind: ScreenKind? = nil, listed: (WidgetConfiguration) -> Bool = { _ in true }) throws -> [ConfigurationEdit] {
        let widgets = (kind.flatMap { store.configuration?.onScreen($0) } ?? store.configuration)?.widgets ?? []
        if let kind, let configuration = store.configuration, hasOwnLayout(kind, in: configuration) {
            return [layoutEdit(try WidgetPlacement.arrangement(moving: id, by: offset, widgets: configuration.onScreen(kind).widgets, listed: listed), shownOn: kind, on: kind)]
        }
        return try WidgetPlacement.move(id, by: offset, widgets: widgets, listed: listed)
    }

    /// Moves `id` before `anchor` among the members of `group`, in the places they take: on a screen with a layout of its
    /// own, in that layout, else in the shared order. Never an edit of the theme.
    func editsReordering(_ id: String, inGroup group: String, before anchor: String?, on kind: ScreenKind? = nil) throws -> [ConfigurationEdit] {
        guard let configuration = store.configuration else { return [] }
        if let kind, hasOwnLayout(kind, in: configuration) {
            let screen = configuration.onScreen(kind)
            return [layoutEdit(try WidgetPlacement.arrangement(reordering: id, inGroup: group, before: anchor, widgets: screen.widgets,
                                                               groups: screen.groups), shownOn: kind, on: kind)]
        }
        let shown = kind.map(configuration.onScreen) ?? configuration
        return try WidgetPlacement.reordering(id, inGroup: group, before: anchor, widgets: shown.widgets, groups: shown.groups)
    }

    /// Moves `id` `delta` places among the members of its group, as `editsReordering` places them.
    func editsMovingInGroup(_ id: String, by delta: Int, on kind: ScreenKind? = nil) throws -> [ConfigurationEdit] {
        guard let configuration = store.configuration else { return [] }
        if let kind, hasOwnLayout(kind, in: configuration) {
            let screen = configuration.onScreen(kind)
            return [layoutEdit(try WidgetPlacement.arrangement(movingInGroup: id, by: delta, widgets: screen.widgets, groups: screen.groups),
                               shownOn: kind, on: kind)]
        }
        let shown = kind.map(configuration.onScreen) ?? configuration
        return try WidgetPlacement.movingInGroup(id, by: delta, widgets: shown.widgets, groups: shown.groups)
    }

    /// `grouping`'s edits, which take `id` into `group` or out of every group, with those that place it before `anchor` in
    /// `position`, for one Undo step. A screen with its own layout gets that layout; the shared order starts from the one
    /// `grouping` leaves, such as a pill that keeps its place.
    func editsPlacing(_ id: String, inGroup group: String?, at position: WidgetPosition, before anchor: String?, on kind: ScreenKind? = nil,
                      after grouping: [ConfigurationEdit]) throws -> [ConfigurationEdit] {
        guard let configuration = store.configuration, !grouping.isEmpty else { return grouping }
        try store.configurationStore.requireSavedWidget(id)
        if let kind, hasOwnLayout(kind, in: configuration) {
            let screen = configuration.onScreen(kind)
            let arranged = try WidgetPlacement.arrangement(placing: id, inGroup: group, at: position, before: anchor,
                                                           widgets: screen.widgets, groups: screen.groups)
            return grouping + [layoutEdit(arranged, shownOn: kind, on: kind)]
        }
        let shown = kind.map(configuration.onScreen) ?? configuration
        var widgets = shown.widgets
        if let order = grouping.last(where: { $0.action == .reorder })?.ids {
            let byID = Dictionary(widgets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            widgets = order.compactMap { byID[$0] } + widgets.filter { !order.contains($0.id) }
        }
        let arranged = try WidgetPlacement.arrangement(placing: id, inGroup: group, at: position, before: anchor, widgets: widgets,
                                                       groups: shown.groups)
        var placing = WidgetPlacement.edits(from: shown.widgets, to: arranged)
        if store.customizationHistory.editingProfile != nil, anchor == nil, placing.contains(where: { $0.action == .set }) {
            placing.removeAll { $0.action == .reorder }
        }
        return grouping.filter { $0.action != .reorder } + placing
    }

    private func hasOwnLayout(_ kind: ScreenKind, in configuration: Configuration) -> Bool {
        configuration.screenLayouts[kind.rawValue] != nil || Set(store.configurationStore.screenSetup?.kinds ?? []).count > 1
    }

    /// Whether placing a widget on `kind`'s bar arranges that screen's own layout rather than the shared one.
    func hasOwnLayout(_ kind: ScreenKind) -> Bool {
        store.configuration.map { hasOwnLayout(kind, in: $0) } ?? false
    }

    private func arrange(_ widgets: [WidgetConfiguration], on kind: ScreenKind) throws {
        try store.customizationHistory.change([layoutEdit(widgets, shownOn: kind, on: kind)])
    }

    func splitScreen(_ kind: ScreenKind) throws {
        try arrange(store.configuration!.onScreen(kind).widgets, on: kind)
    }

    func copyScreen(_ source: ScreenKind, to kind: ScreenKind) throws {
        let configuration = store.configuration!
        let displays = NSScreen.screens.map(BarDisplay.init)
        var edits = configuration.widgets.compactMap { widget -> ConfigurationEdit? in
            let shown = source.shows(widget.display, among: displays, activeID: store.appWatcher.activeDisplayID)
            guard shown != kind.shows(widget.display, among: displays, activeID: store.appWatcher.activeDisplayID) else { return nil }
            let kinds = ScreenKind.allCases.filter { $0 == kind ? shown : $0.shows(widget.display, among: displays, activeID: store.appWatcher.activeDisplayID) }
            return ConfigurationEdit(action: .set, id: widget.id, properties: ["display": .array(kinds.map { .string($0.selection) })])
        }
        edits.append(ConfigurationEdit(action: .unset, properties: ["screens": .object([kind.rawValue: .object(["bar": .null])])]))
        edits.append(layoutEdit(configuration.onScreen(source).widgets, shownOn: source, on: kind))
        let screens = try store.effectiveDocument["screens"]?.decoded([String: [String: ConfigurationValue]].self) ?? [:]
        if let bar = screens[source.rawValue]?["bar"] {
            edits.append(ConfigurationEdit(action: .screens, properties: [kind.rawValue: .object(["bar": bar])]))
        }
        try store.customizationHistory.change(edits)
    }

    func joinScreen(_ kind: ScreenKind) throws {
        try store.customizationHistory.change([ConfigurationEdit(action: .unset, properties: ["screens": .object([kind.rawValue: .null])])])
    }

    private func layoutEdit(_ widgets: [WidgetConfiguration], shownOn source: ScreenKind, on kind: ScreenKind) -> ConfigurationEdit {
        let displays = NSScreen.screens.map(BarDisplay.init)
        let shown = widgets.filter { source.shows($0.display, among: displays, activeID: store.appWatcher.activeDisplayID) }
        let layout = Dictionary(uniqueKeysWithValues: WidgetPosition.allCases.map { position in
            (position.rawValue, ConfigurationValue.array(shown.filter { $0.position == position }.map { .string($0.id) }))
        })
        return ConfigurationEdit(action: .screens, properties: [kind.rawValue: .object(["layout": .object(layout)])])
    }

    func remove(_ id: String) throws {
        if let package = store.widgetPackageIDs[id] {
            var selection = try store.effectiveDocument["packages"]!.decoded([[String: ConfigurationValue]].self).first { $0["id"] == .string(package) }!
            selection["enabled"] = .bool(false)
            return try store.customizationHistory.change(ConfigurationEdit(action: .package, properties: selection))
        }
        try store.customizationHistory.change(ConfigurationEdit(action: .remove, id: id))
    }
}

extension BarStore {
    func definedInMainFile(_ widget: WidgetConfiguration) -> Bool {
        origins["widgets.\(widget.id).id"]?.file == configurationStore.configurationURL.standardizedFileURL.path
    }

    func canRemove(_ widget: WidgetConfiguration) -> Bool {
        widgetPackageIDs[widget.id] != nil || definedInMainFile(widget)
    }

    /// The widgets of an included `choice`'s type, without those of a package, which come and go with the whole package.
    func widgets(of choice: WidgetAddChoice) -> [WidgetConfiguration] {
        configuration?.widgets.filter { widget in
            choice.properties?["type"] == .string(widget.typeName)
                && (widgetPackageIDs[widget.id] == nil || builtInWidgetIDs.contains(widget.id))
        } ?? []
    }
}
