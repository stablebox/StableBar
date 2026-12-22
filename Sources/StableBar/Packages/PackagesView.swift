import AppKit
import SwiftUI

extension EnvironmentValues {
    /// The package or included widget a scene shows in front of the Store's wall, by its ID.
    @Entry var storeItemInFront: String?
    /// How a scene shows the Store, in place of the way last chosen.
    @Entry var storeLayout: StoreLayout?
}

struct PackagesView: View {
    let store: BarStore
    var selectedPackageID: String?
    var reviewing: WidgetPackageInspection?
    /// The source the reviewed package is added from; nil for a folder.
    var reviewingSourceID: String?
    /// The settings the review starts from, in place of the ones the bar has saved for the package.
    var reviewingSettings: [String: ConfigurationValue]?
    var onEnable: ((WidgetPackageInspection, [String: ConfigurationValue]) throws -> Void)?
    var onAdded: (() -> Void)?
    var onWorkingChanged: ((Bool) -> Void)?
    @Binding var searchTarget: String?
    let pictures: StorePictures
    @State private var library: PackageLibrary
    @State private var tab = PackageDetailTab.overview
    @State private var additions: [String] = []
    @State private var gallery: ThemeGallery
    @State private var setup: WidgetSetup
    @State private var selection = StoreSelection()
    /// The item the wall scrolls to.
    @State private var revealed: String?
    /// Whether the Store and the themes have loaded, which a page to show waits for.
    @State private var loaded = false
    /// Whether the wall has waited long enough for downloads.
    @State private var showsWhatLoaded = false
    @State private var work = StoreWork()
    @State private var showsLoading = false
    @State private var showingSources = false
    @State private var sourceLink: PackageSourceLink?
    @FocusState private var wallFocused: Bool
    /// Whether the arrow keys chose the wall's highlighted item, which the pointer needs no ring for.
    @State private var usesKeyboard = false
    @AppStorage("storeLayout") private var chosenLayout = StoreLayout.grid
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.offscreenSnapshot) private var offscreen
    @Environment(\.storeItemInFront) private var itemInFront
    @Environment(\.storeLayout) private var sceneLayout

    init(store: BarStore, indexURL: URL = PackageIndex.url, selectedPackageID: String? = nil,
         reviewing: WidgetPackageInspection? = nil, reviewingSourceID: String? = nil,
         reviewingSettings: [String: ConfigurationValue]? = nil,
         onEnable: ((WidgetPackageInspection, [String: ConfigurationValue]) throws -> Void)? = nil,
         onAdded: (() -> Void)? = nil, onWorkingChanged: ((Bool) -> Void)? = nil,
         searchTarget: Binding<String?> = .constant(nil), gallery: ThemeGallery? = nil, pictures: StorePictures = StorePictures()) {
        self.store = store
        self.pictures = pictures
        self.selectedPackageID = selectedPackageID
        self.reviewing = reviewing
        self.reviewingSourceID = reviewingSourceID
        self.reviewingSettings = reviewingSettings
        self.onEnable = onEnable
        self.onAdded = onAdded
        self.onWorkingChanged = onWorkingChanged
        _searchTarget = searchTarget
        let packages = WidgetPackageStore(directory: store.configurationStore.configurationURL.deletingLastPathComponent().appending(path: "packages"))
        // A review shares the app's client, which knows the private source it installs for.
        let client = indexURL == PackageIndex.url ? nil : PackageStoreClient(packages: packages, indexURL: indexURL)
        _gallery = State(initialValue: gallery ?? ThemeGallery(store: store, client: client))
        _setup = State(initialValue: WidgetSetup(store: store, client: client))
        if reviewing != nil || client != nil {
            _library = State(initialValue: PackageLibrary(store: store, client: client, reviewing: reviewing != nil))
        } else {
            _library = State(initialValue: store.packageLibrary)
        }
    }

    var body: some View {
        Group {
            if reviewing != nil {
                review
            } else {
                browser
            }
        }
        .task {
            await library.loadInstalled()
            if let reviewing {
                // The source's index, which the client has by now, may list the package's symbol.
                if reviewingSourceID != nil { await library.loadStore() }
                await library.select(reviewing.directory, sourceID: reviewingSourceID, settings: reviewingSettings)
            } else {
                // An installed package's page has nothing to wait for.
                let installed = library.installedPackages.contains { $0.id == selectedPackageID }
                if installed { showPackage(selectedPackageID!) }
                async let themes: Void = gallery.refresh()
                await library.loadStore()
                await themes
                loaded = true
                if !installed, let selectedPackageID { showPackage(selectedPackageID) }
            }
        }
        .task(id: searchTarget) {
            if let target = searchTarget {
                if target != SettingsSearchResult.packageSources.id {
                    library.filter = switch SettingsSearchResult(rawValue: target) {
                    case .library: .installed
                    case .packageUpdates: .updates
                    default: .widgets
                    }
                    library.search = ""
                    perform(.returned)
                }
                showingSources = target == SettingsSearchResult.packageSources.id
                searchTarget = nil
            }
        }
        .confirmationDialog("Review additional access", isPresented: Binding(get: { library.pendingUpdate != nil }, set: { if !$0 { library.pendingUpdate = nil } }),
                            presenting: library.pendingUpdate) { draft in
            Button("Update package") {
                Task {
                    await library.confirmUpdate(draft)
                    if selection.mode == .wall, let entry = library.entry(of: draft) { showFailure(of: .entry(entry)) }
                }
            }
        } message: { _ in
            Text("This version adds:\n\(library.updateAdditions.joined(separator: "\n"))")
        }
        .sheet(isPresented: $showingSources) { PackageSourcesView(library: library, link: $sourceLink) }
        .onAppear(perform: openPendingSourceLink)
        .onChange(of: store.pendingLinks.source) { openPendingSourceLink() }
        .onAppear(perform: openPendingPackageLink)
        .onChange(of: store.pendingLinks.package) { openPendingPackageLink() }
        .onChange(of: busy) { openPendingPackageLink() }
        .onChange(of: store.effectiveDocument) { library.configurationChanged() }
        .onChange(of: selectedPackageID) { _, id in
            if let id, loaded { showPackage(id) }
        }
    }

    /// The wall, with the item in front of it or an item's page in its place. The wall keeps its scroll position under them.
    private var browser: some View {
        let items = library.storeItems(themes: gallery.choices.filter(\.isBundled))
        let shown = library.shown(items)
        // Offscreen drawings are twice their size in points.
        let style = StorePictures.Style(document: store.effectiveDocument, dark: colorScheme == .dark, scale: offscreen ? 2 : displayScale)
        let layout = sceneLayout ?? chosenLayout
        let entries = (layout == .list ? StoreCatalog.listed(shown) : shown).map(entry)
        let wallPage = library.search.isEmpty
            ? StoreWallPage(tab: library.filter, group: library.filter == .widgets ? library.group : .everything, layout: layout) : nil
        let arrangement = StoreWallArrangement(entries, layout: layout, loading: !loaded && library.loadedSources.isEmpty, waiting: !showsWhatLoaded)
        // The packages to download: those without a picture, and the one in front, which shows live.
        let missing = entries.filter { $0.picture.needsContent || $0.id == selection.front?.id }.map(\.item)
        var item: StoreItem?
        var onPage = false
        if case let .page(row) = selection.mode {
            onPage = true
            item = items.first { $0.id == row?.id } ?? items.first { $0.package != nil && $0.package == row?.package }
        }
        return VStack(spacing: 0) {
            if onPage {
                SettingsPageHeader(item?.name ?? library.draft?.inspection.manifest.name ?? "Package",
                                   parent: (title: CustomizationSection.packages.rawValue, open: { perform(.returned) }))
            } else {
                topBar(first: arrangement.placed.first)
                filterBar(items, shown: shown.count, layout: layout)
            }
            Divider()
            ZStack {
                wall(arrangement, page: wallPage, items: items)
                    .opacity(onPage ? 0 : 1)
                    .animation(onPage ? nil : .easeOut(duration: 0.15), value: onPage)
                    .allowsHitTesting(!onPage)
                    .accessibilityHidden(onPage || selection.front != nil)
                if let front = arrangement.placed.first(where: { $0.id == selection.front?.id }), let look = store.configuration {
                    showcase(front, look: look, style: style, layout: layout, among: arrangement.placed).transition(.identity)
                }
                if onPage {
                    // A package keeps its page when the Store loads and lists it under its source.
                    page(item).id(item?.package ?? item?.id)
                        .background { Button("") { perform(.returned) }.keyboardShortcut(.cancelAction).hidden() }
                        .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.15)), removal: .identity))
                }
            }
        }
        .onChange(of: selection.mode) { old, mode in
            pictures.hold(for: .milliseconds(600))
            if case .page = old { library.error = nil }
            if case .forward = old { return }
            if mode == .wall { wallFocused = true }
        }
        .onChange(of: arrangement.placed.map(\.item.row), initial: true) { _, rows in
            perform(.listed(rows))
            if let itemInFront, selection.mode == .wall, let row = rows.first(where: { $0.package == itemInFront || $0.id == "builtIn:\(itemInFront)" }) {
                perform(.opened(row))
            }
        }
        .onChange(of: wallPage) { perform(.returned) }
        // What a search finds shows on the wall.
        .onChange(of: library.search) { if selection.front != nil { perform(.returned) } }
        .onChange(of: Drawn(versions: entries.map { "\($0.id)/\($0.version)/\($0.isLoading)" }, loaded: loaded, style: style), initial: true) {
            guard let look = store.configuration else { return }
            pictures.draw(StorePictures.Job(entries: entries, isLoading: !loaded, look: look, style: style))
        }
        .task(id: PreviewLoads(items: missing.map { "\($0.id)/\(packageVersion($0))" }, loadingStore: library.loadingStore)) {
            await loadPreviews(missing)
        }
        .task(id: library.filter) {
            // Nobody wants to look at an empty wall for as long as a slow download takes.
            showsWhatLoaded = false
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { showsWhatLoaded = true }
        }
        .sheet(item: $setup.review, content: review)
    }

    /// What the pictures on the wall are drawn from.
    private struct Drawn: Equatable {
        let versions: [String]
        let loaded: Bool
        let style: StorePictures.Style
    }

    private struct PreviewLoads: Equatable {
        let items: [String]
        let loadingStore: Bool
    }

    private func loadPreviews(_ items: [StoreItem]) async {
        await withTaskGroup(of: Void.self) { group in
            for item in items {
                switch item {
                case let .entry(entry): group.addTask { await library.loadPreview(entry) }
                case let .unlisted(manifest): group.addTask { await library.loadPreview(manifest) }
                case .builtIn, .theme: break
                }
            }
        }
    }

    private func entry(_ item: StoreItem) -> StoreWallEntry {
        let picture = pictures.picture(item.id, isTheme: item.category == nil)
        var content = content(item)
        var version = packageVersion(item), isStandIn = false
        if case let .unavailable(symbol) = content {
            if !picture.needsContent {
                // It has its picture from an earlier time.
                content = .loading
            } else if item.category != nil {
                // A widget whose package didn't load shows its symbol on the bar.
                content = .widgets(PackagePreviewData(), symbol: symbol)
                version += " failed"
                isStandIn = true
            }
        }
        return StoreWallEntry(item: item, picture: picture, content: content, version: version, isStandIn: isStandIn)
    }

    private func packageVersion(_ item: StoreItem) -> String {
        switch item {
        case .builtIn, .theme: ""
        case let .entry(entry): entry.version
        case let .unlisted(manifest): manifest.version
        }
    }

    private func topBar(first: StoreWallEntry?) -> some View {
        let updates = library.updates.count
        return HStack(spacing: 12) {
            SettingsPageTitle(CustomizationSection.packages.rawValue)
            SettingsSegments(selection: $library.filter, options: [(.widgets, "Widgets"), (.themes, "Themes"), (.installed, "Installed"),
                                                                    (.updates, updates == 0 ? "Updates" : "Updates \(updates)")],
                             stretches: false)
                .fixedSize()
            Spacer(minLength: 0)
            if library.loadingStore { ProgressView().controlSize(.small) }
            SettingsSearchField(text: $library.search, prompt: "Search")
                .frame(minWidth: 140, maxWidth: 220)
                .onSubmit { if let first { perform(.opened(first.item.row)) } }
                .onKeyPress(.downArrow) {
                    guard let first else { return .ignored }
                    wallFocused = true
                    usesKeyboard = true
                    perform(.highlighted(first.item.row))
                    return .handled
                }
            Menu {
                Button("Reload Store", systemImage: "arrow.clockwise") { Task { await library.loadStore(reload: true) } }
                    .disabled(library.loadingStore)
                Button("Sources…", systemImage: "tray.2") { showingSources = true }
                Button("Open a folder…", systemImage: "folder", action: chooseFolder)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Reload the Store, manage sources or open a package folder")
            .accessibilityLabel("More")
        }
        .frame(minHeight: 28)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    /// Under the tabs, the groups of widgets, or how many items there are; under the search, how the wall shows them.
    private func filterBar(_ items: [StoreItem], shown: Int, layout: StoreLayout) -> some View {
        HStack(alignment: .bottom, spacing: 16) {
            if library.filter == .widgets, library.search.isEmpty {
                FlowLayout(spacing: 0, lineSpacing: 2) {
                    ForEach(library.groups(items), id: \.self) { group in
                        StoreGroupChip(group: group, selected: group == library.group) { library.group = group }
                    }
                }
                // The first chip's text lines up with the title.
                .padding(.leading, -10)
            } else {
                HStack(spacing: 12) {
                    Text(shown == 1 ? "1 item" : "\(shown) items").font(.system(size: 12.5)).foregroundStyle(.secondary)
                    if library.filter == .updates, library.search.isEmpty, library.updates.count > 1 {
                        Button("Update all", action: updateAll).buttonStyle(.borderedProminent).disabled(!library.updating.isEmpty)
                    }
                }
                .frame(height: 24)
            }
            Spacer(minLength: 0)
            SettingsSegments(selection: Binding(get: { layout }, set: { chosenLayout = $0 }), options: [(.grid, "Grid"), (.list, "List")],
                             symbols: [.grid: "square.grid.2x2", .list: "list.bullet"], stretches: false)
                .fixedSize()
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    private var busy: Bool {
        library.draft?.working == true || !additions.isEmpty || library.pendingUpdate != nil || work.isAdding
    }

    private func wall(_ arrangement: StoreWallArrangement, page: StoreWallPage?, items: [StoreItem]) -> some View {
        let last = arrangement.placed.first { $0.id == selection.highlighted?.id }
        let highlighted = wallFocused && usesKeyboard ? last : nil
        let target = highlighted ?? (library.search.isEmpty ? nil : arrangement.placed.first)
        return StoreWall(arrangement: arrangement, pictures: pictures, page: page, search: library.search,
                         away: selection.front?.id, highlighted: highlighted?.id, revealed: $revealed) { item in
            usesKeyboard = false
            perform(.opened(item.row))
        } header: {
            VStack(alignment: .leading, spacing: 0) {
                if let linkError = library.linkError {
                    SettingsCallout(systemImage: "link", text: Text(linkError)).textSelection(.enabled).padding(.bottom, 10)
                }
                if let error = library.error { StoreErrorLabel(error).padding(.bottom, 10) }
                ForEach(failedSources, id: \.self) { id in
                    SettingsCallout(systemImage: "wifi.exclamationmark",
                                    text: Text(sourceErrorSummary(id) + "\n") + Text(library.sourceErrors[id] ?? "").font(.caption)) {
                        Button("Try again") { Task { await library.loadStore(reload: true) } }.disabled(library.loadingStore)
                    }
                    .textSelection(.enabled)
                    .padding(.bottom, 10)
                }
            }
        } marks: { item in
            marks(item)
        } offer: { item, hovering in
            offer(item, hovering: hovering)
        } describe: { item in
            var actions = [(title: "Details", run: { perform(.openedPage(item.row)) })]
            if let action = action(item) { actions.append(action) }
            let removable = removable(item).filter(store.canRemove)
            if removable.count == 1 {
                actions.append((title: "Remove", run: { remove(removable[0], of: item) }))
            } else if removable.count > 1 {
                actions += store.titled(removable).map { title, widget in (title: "Remove \(title)", run: { remove(widget, of: item) }) }
            }
            return (status(item).text, actions)
        } empty: {
            nothing(among: items)
        }
        .focusable(interactions: .edit)
        .focused($wallFocused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            usesKeyboard = true
            // The first press shows where the keyboard is.
            if let next = highlighted == nil && last != nil ? last : arrangement.neighbor(of: last, towards: press.key, visible: pictures.visible) {
                perform(.highlighted(next.item.row))
            }
            return .handled
        }
        .onKeyPress(keys: [.return, .space]) { _ in
            guard let highlighted else { return .ignored }
            perform(.opened(highlighted.item.row))
            return .handled
        }
        .onChange(of: wallFocused) {
            // Tab came here, so the wall shows where the keyboard is.
            guard wallFocused, let event = NSApplication.shared.currentEvent, event.type == .keyDown,
                  event.specialKey == .tab || event.specialKey == .backTab else { return }
            usesKeyboard = true
            if last == nil, let first = arrangement.neighbor(of: nil, towards: .downArrow, visible: pictures.visible) {
                perform(.highlighted(first.item.row))
            }
        }
        .background {
            if selection.mode == .wall, let target {
                Button("") { action(target.item)?.run() }.keyboardShortcut(.return, modifiers: .command).hidden()
            }
        }
    }

    /// What an empty wall says, and where there's more.
    private func nothing(among items: [StoreItem]) -> some View {
        VStack(spacing: 12) {
            if !library.search.isEmpty {
                Text("Nothing here matches “\(library.search)”.")
                ForEach([(PackageFilter.widgets, "Widgets"), (.themes, "Themes")], id: \.0) { tab, title in
                    let count = library.shown(items, in: tab).count
                    if count > 0 {
                        Button(count == 1 ? "1 match in \(title)" : "\(count) matches in \(title)") { library.filter = tab }
                    }
                }
            } else if library.filter == .updates {
                Text("Everything is up to date.")
            } else {
                Text("The widgets and themes you add from the Store show here.")
                Button("Browse widgets") { library.filter = .widgets }
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    private func showcase(_ entry: StoreWallEntry, look: Configuration, style: StorePictures.Style, layout: StoreLayout,
                          among entries: [StoreWallEntry]) -> some View {
        let item = entry.item
        let index = entries.firstIndex { $0.id == entry.id }!
        return StoreShowcase(entry: entry, look: look, style: style, layout: layout, visible: pictures.visible,
                             returning: selection.mode == .returning(item.row), movedForward: selection.movedForward,
                             canStep: { entries.indices.contains(index + $0) }, step: { perform(.moved($0)) }, close: { perform(.closed) },
                             settled: { perform(.settled) }) {
            HStack(spacing: 6) {
                PackageOriginBadge(source: origin(item))
                Text(details(item).joined(separator: " · ")).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
        } actions: {
            let status = status(item)
            VStack(alignment: .leading, spacing: 10) {
                FlowLayout(spacing: 8, lineSpacing: 8) {
                    Group {
                        if case .working = status { ProgressView().controlSize(.small) }
                        if case .installedElsewhere = status { StatusLabel(status: status) }
                        if [.onBar, .inUse].contains(status) { StatusLabel(status: status) }
                        if let action = action(item) {
                            Button(action.title, action: action.run).buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
                        }
                        if !widgets(item).isEmpty {
                            WidgetEditing(store: store, widgets: widgets(item))
                            WidgetRemoval(store: store, widgets: removable(item)) { remove($0, of: item) }
                        }
                        Button("Details") { perform(.openedPage(item.row)) }
                    }
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.9).combined(with: .opacity))
                }
                .animation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.25), value: status)
                .disabled(work.isAdding)
                if let failure = work[item.id].failure { StoreErrorLabel(failure) }
            }
        }
    }

    /// Beside an item's name on the wall: where it comes from unless that's the Store, and whether it's on the bar.
    @ViewBuilder private func marks(_ item: StoreItem) -> some View {
        let status = status(item)
        if let origin = badge(item) { PackageOriginBadge(source: origin, style: .icon) }
        if [.onBar, .inUse].contains(status) {
            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(SettingsPalette.success).help(status.text)
        }
        if let failure = work[item.id].failure {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).help(failure)
        }
    }

    /// What you can do with an item, under the pointer. An update shows its button at all times.
    private func offer(_ item: StoreItem, hovering: Bool) -> some View {
        let status = status(item)
        return Group {
            if case .working = status {
                ProgressView().controlSize(.mini)
            } else if let action = action(item), hovering || status == .update {
                Button(action.title, action: action.run).buttonStyle(.borderedProminent).disabled(hovering && work.isAdding)
            } else if hovering, !removable(item).isEmpty {
                WidgetRemoval(store: store, widgets: removable(item)) { remove($0, of: item) }.disabled(work.isAdding)
            } else if [.installed, .notOnBar].contains(status) {
                Text("Installed").font(.system(size: 11)).foregroundStyle(.tertiary)
            } else if case .installedElsewhere = status {
                Text(status.text).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
            }
        }
        .controlSize(.small)
    }

    private func status(_ item: StoreItem) -> StoreStatus {
        if work[item.id].isAdding { return .working(updating: false) }
        return switch item {
        case let .builtIn(choice): store.widgets(of: choice).isEmpty ? .get : .onBar
        case let .theme(choice): choice.key == gallery.selectedKey ? .inUse : .get
        case let .entry(entry): library.storeStatus(entry)
        case let .unlisted(manifest): library.installedStatus(manifest)
        }
    }

    /// Adds or updates an item, or uses a theme; nil when there's nothing left to do.
    private func action(_ item: StoreItem) -> (title: String, run: () -> Void)? {
        switch status(item) {
        case .get, .notOnBar, .installed: (item.category == nil ? "Use theme" : "Add to bar", { add(item) })
        case .update: ("Update", { update(item) })
        case .working, .installedElsewhere, .onBar, .inUse: nil
        }
    }

    /// The widgets on the bar that come from an item.
    private func widgets(_ item: StoreItem) -> [WidgetConfiguration] {
        switch item {
        case let .builtIn(choice): store.widgets(of: choice)
        case .theme: []
        case let .entry(entry) where library.installedElsewhere(entry) != nil: []
        case .entry, .unlisted: store.configuration?.widgets.filter { store.widgetPackageIDs[$0.id] == item.package } ?? []
        }
    }

    /// Those of an item's widgets that leave the bar one by one: a package's go together.
    private func removable(_ item: StoreItem) -> [WidgetConfiguration] {
        if case .builtIn = item { widgets(item) } else { Array(widgets(item).prefix(1)) }
    }

    /// Where an item comes from, for its place on the wall: nil for what StableBar's maintainers made or reviewed.
    private func badge(_ item: StoreItem) -> PackageOrigin? {
        switch origin(item) {
        case .included, .builtIn, .store, .listed, .installed: nil
        case let origin: origin
        }
    }

    private func origin(_ item: StoreItem) -> PackageOrigin {
        switch item {
        case .builtIn, .theme: .included
        case let .entry(entry): library.origin(of: entry)
        case let .unlisted(manifest): library.origin(of: manifest) ?? .installed
        }
    }

    /// `item`'s page; without an item, that of the package opened from a folder. It scrolls outside its form, which would move
    /// when a scroll bar shows for a longer tab.
    private func page(_ item: StoreItem?) -> some View {
        // A form has margins of its own.
        SettingsScrollView(margin: 0) { _ in
            form(item).scrollDisabled(true).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// `item`'s stage and sections.
    private func form(_ item: StoreItem?) -> some View {
        Form {
            if let look = store.configuration {
                Section {} header: {
                    StoreStage(content: stage(item), look: look)
                }
            }
            switch item {
            case let .builtIn(choice)?:
                IncludedWidgetDetail(store: store, choice: choice, onBar: store.widgets(of: choice), adding: work.isAdding,
                                     error: work[StoreItem.builtIn(choice).id].failure) {
                    add(.builtIn(choice))
                } remove: { widget in
                    remove(widget, of: .builtIn(choice))
                }
            case let .theme(choice)?:
                includedTheme(choice)
            default:
                if let draft = draft(of: item) {
                    PackageDetailView(store: store, library: library, draft: draft, reviewing: false, tab: $tab, additions: $additions, onUninstalled: {
                        // Without its last version there's no page left, unless a source lists it.
                        if library.draft == nil, !library.entries.contains(where: { $0.id == draft.inspection.manifest.id }) { perform(.returned) }
                    })
                } else {
                    loadingPackage(item)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    /// What an item's page draws: its own settings, once its package has loaded.
    private func stage(_ item: StoreItem?) -> StoreStage.Content {
        if let draft = draft(of: item) {
            let preview = library.preview(draft)
            return preview.theme.map(StoreStage.Content.theme) ?? .widgets(preview, symbol: item?.symbol ?? "shippingbox")
        }
        if let item { return content(item) }
        return library.error == nil ? .loading : .unavailable(symbol: "shippingbox")
    }

    private func content(_ item: StoreItem) -> StoreStage.Content {
        let preview: PackagePreviewData?, failed: Bool
        switch item {
        case let .builtIn(choice):
            (preview, failed) = (PackagePreviewData(widgets: [choice.sampleWidget]), false)
        case let .theme(choice):
            (preview, failed) = (gallery.previews[choice.key].map { PackagePreviewData(theme: $0) }, gallery.error(for: choice.key) != nil)
        case let .entry(entry):
            (preview, failed) = (library.previews[entry.key], library.failedPreviews.contains(entry.key))
        case let .unlisted(manifest):
            (preview, failed) = (library.previews[manifest.versionKey], library.failedPreviews.contains(manifest.versionKey))
        }
        if let theme = preview?.theme { return .theme(theme) }
        if let preview { return .widgets(preview, symbol: item.symbol) }
        return failed ? .unavailable(symbol: item.symbol) : .loading
    }

    /// The library's draft when it's `item`'s: the installed copy, or the download from the entry's source. With no item,
    /// whatever it has.
    private func draft(of item: StoreItem?) -> PackageDraft? {
        guard let draft = library.draft else { return nil }
        let id = draft.inspection.manifest.id
        return switch item {
        case let .entry(entry)?: id == entry.id && (draft.sourceID == entry.sourceID || draft.sourceID == nil && library.isInstalled(draft)) ? draft : nil
        case let .unlisted(manifest)?: id == manifest.id ? draft : nil
        case .builtIn?, .theme?: nil
        case nil: draft
        }
    }

    /// A package's header while its draft loads, which loading it replaces.
    private func loadingPackage(_ item: StoreItem?) -> some View {
        Section {} header: {
            VStack(alignment: .leading, spacing: 14) {
                if let item {
                    StoreItemHeader(symbol: item.symbol, category: item.category, name: item.name, origin: origin(item), details: details(item)) {
                        if library.loading { ProgressView().controlSize(.small) }
                    }
                }
                if let error = library.error, !library.loading { StoreErrorLabel(error) }
                if let description = item?.description {
                    Text(description).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                }
            }
            .task {
                switch item {
                case let .entry(entry)?:
                    if library.installedPackages.contains(where: { $0.id == entry.id }) {
                        await library.selectPackage(entry.id)
                    } else {
                        await library.selectStore(entry)
                    }
                case let .unlisted(manifest)?:
                    await library.selectPackage(manifest.id)
                default:
                    break
                }
            }
            .font(.body)
            .foregroundStyle(.primary)
            .padding(.top, 6)
            .padding(.bottom, 10)
        }
    }

    private func details(_ item: StoreItem) -> [String] {
        let kind = item.category?.title ?? "Theme"
        return switch item {
        case let .entry(entry): [entry.author.map { "by \($0)" }, entry.version, kind].compactMap { $0 }
        case let .unlisted(manifest): [manifest.author.map { "by \($0)" }, manifest.version, kind].compactMap { $0 }
        case .builtIn, .theme: [kind]
        }
    }

    private func includedTheme(_ choice: ThemeChoice) -> some View {
        Section {} header: {
            VStack(alignment: .leading, spacing: 14) {
                StoreItemHeader(symbol: "paintpalette", category: nil, name: choice.title, origin: .included, details: ["Theme"]) {
                    if choice.key == gallery.selectedKey {
                        StatusLabel(status: .inUse)
                    } else {
                        Button("Use theme") { add(.theme(choice)) }.buttonStyle(.borderedProminent)
                    }
                }
                if let error = gallery.error(for: choice.key) { StoreErrorLabel(error) }
                if let description = choice.manifest.description {
                    Text(description).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.body)
            .foregroundStyle(.primary)
            .padding(.top, 6)
            .padding(.bottom, 10)
        }
    }

    /// A package being reviewed before it's added, without the Store around it.
    private var review: some View {
        VStack(spacing: 0) {
            if let draft = library.draft {
                Form {
                    PackageDetailView(store: store, library: library, draft: draft, reviewing: true, tab: $tab, additions: $additions,
                                      onEnable: onEnable, onAdded: onAdded, onWorkingChanged: onWorkingChanged)
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            } else if library.loading {
                ProgressView("Loading package…")
                    .opacity(showsLoading ? 1 : 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task {
                        do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                        showsLoading = true
                    }
                    .onDisappear { showsLoading = false }
            } else {
                Spacer()
                if let error = library.error { StoreErrorLabel(error).padding(12).frame(maxWidth: .infinity, alignment: .leading) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The review of a package that runs commands or has settings, before it goes on the bar.
    private func review(_ review: WidgetSetup.Review) -> some View {
        VStack(spacing: 0) {
            PackagesView(store: store, reviewing: review.inspection, reviewingSourceID: review.sourceID, onEnable: { inspection, settings in
                _ = try setup.enable(inspection, settings: settings, position: review.position)
            }, onAdded: {
                setup.beginSheet()
                report("\(review.inspection.manifest.name) added to the right side of your bar.")
                Task { await library.loadInstalled() }
            }, onWorkingChanged: { setup.reviewIsWorking = $0 })
            Divider()
            HStack {
                Spacer()
                Button("Cancel", action: setup.cancelReview).keyboardShortcut(.cancelAction).disabled(setup.reviewIsWorking)
            }
            .padding(12)
        }
        .frame(width: 620, height: 560)
        .interactiveDismissDisabled(setup.reviewIsWorking)
    }

    private func perform(_ event: StoreSelection.Event) {
        for effect in selection.handle(event) {
            switch effect {
            case let .reveal(row):
                revealed = row.id
            case .showPage:
                tab = .overview
                library.error = nil
            }
        }
    }

    /// Shows a package on its Settings tab, as a widget's inspector asks. An included widget's ID shows its page, as a
    /// scene asks.
    private func showPackage(_ id: String) {
        let items = library.storeItems(themes: gallery.choices.filter(\.isBundled))
        if let item = items.first(where: { $0.package == id }) ?? items.first(where: { $0.id == "builtIn:\(id)" }) {
            perform(.openedPage(item.row))
        } else {
            perform(.openedPage(nil))
            library.deselect()
            Task { await library.selectPackage(id) }
        }
        tab = .settings
    }

    private func add(_ item: StoreItem) {
        work.isAdding = true
        work[item.id].isAdding = true
        work[item.id].failure = nil
        Task {
            let error = await addError(item)
            await library.loadInstalled()
            work.isAdding = false
            work[item.id].isAdding = false
            work[item.id].failure = error
        }
    }

    /// Adds a widget to the right side of the bar, or uses a theme, and returns why that didn't work. A package that needs a
    /// review gets it first.
    private func addError(_ item: StoreItem) async -> String? {
        if let installed = library.installedPackages.first(where: { $0.id == item.package }) {
            await library.selectInstalled(installed)
            guard let draft = draft(of: item) else { return library.error }
            if library.needsReview(draft) {
                setup.beginSheet()
                setup.review = WidgetSetup.Review(inspection: draft.inspection, position: .right, before: nil)
                return nil
            }
            await library.add(draft)
            if let error = draft.error ?? draft.credentialsError { return error }
        } else {
            switch item {
            case let .theme(theme):
                gallery.select(theme)
                if let error = gallery.errors[theme.key] { return error }
            case let .entry(entry) where entry.kind == .theme:
                await gallery.get(entry)
                if let error = gallery.errors[entry.key] ?? gallery.errors[entry.versionKey] { return error }
            case let .entry(entry):
                setup.beginSheet()
                let choice = WidgetAddChoice(id: entry.id, name: entry.name, symbol: item.symbol, description: "", package: entry)
                guard await setup.add(choice, to: .right) != nil else { return setup.error }
            case let .builtIn(choice):
                setup.beginSheet()
                guard await setup.add(choice, to: .right) != nil else { return setup.error }
            case .unlisted:
                return nil
            }
        }
        report(item.category == nil ? "Your bar uses \(item.name) now. Undo brings the last theme back."
               : "\(item.name) added to the right side of your bar.")
        return nil
    }

    private func update(_ item: StoreItem) {
        Task {
            await library.update(library.installedPackages.first { $0.id == item.package }!)
            showFailure(of: item)
        }
    }

    /// Updates one package after another, up to the first that asks for more access or fails.
    private func updateAll() {
        Task {
            for (manifest, entry) in library.updates.map({ ($0, library.update(for: $0)!) }) {
                await library.update(manifest)
                if library.pendingUpdate != nil || library.error != nil { return showFailure(of: .entry(entry)) }
            }
        }
    }

    /// Moves why an item's update failed to its place on the wall. Its page shows the library's error itself.
    private func showFailure(of item: StoreItem) {
        guard selection.rows.contains(item.row) else { return }
        work[item.id].failure = library.error
        library.error = nil
    }

    private func remove(_ widget: WidgetConfiguration, of item: StoreItem) {
        do {
            try setup.remove(widget.id)
            work[item.id].failure = nil
            report("\(item.name) removed from your bar. Undo brings it back.")
        } catch {
            work[item.id].failure = errorMessage(error)
        }
    }

    /// Says at the bottom of the window, and to VoiceOver, what an action did.
    private func report(_ message: String) {
        store.customizationHistory.showNotice(message)
        AccessibilityNotification.Announcement(message).post()
    }

    /// The Store first, then the private sources in their configured order.
    private var failedSources: [String] {
        library.sources.map(\.id).filter { library.sourceErrors[$0] != nil }
    }

    private func sourceErrorSummary(_ id: String) -> String {
        id == PackageSource.storeID ? "Store unavailable. Installed packages are still available."
            : "\(library.sourceName(id)) is unavailable. Other sources and installed packages still work."
    }

    /// A join link opens the sources sheet with its Add source form; the store's copy is cleared once taken.
    private func openPendingSourceLink() {
        guard reviewing == nil, let link = store.pendingLinks.source else { return }
        store.pendingLinks.source = nil
        sourceLink = link
        showingSources = true
    }

    /// A package link shows its package once nothing is being added or updated; the store's copy is cleared once taken. A
    /// package that Essentials replaced shows the included widget, and a link that finds nothing the wall, which says why.
    private func openPendingPackageLink() {
        guard reviewing == nil, !busy, let link = store.pendingLinks.package else { return }
        store.pendingLinks.package = nil
        library.deselect()
        perform(.openedPage(nil))
        Task {
            await library.open(link)
            // Esc went back to the wall while it loaded.
            guard selection.mode == .page(nil) else { return }
            let items = library.storeItems(themes: gallery.choices.filter(\.isBundled))
            if library.draft != nil {
                perform(.openedPage(items.first { draft(of: $0) != nil }?.row))
            } else if library.linkError == nil, let item = items.first(where: { item in
                switch item {
                case let .builtIn(choice): choice.replacesPackage == link.id
                case let .entry(entry): entry.id == link.id && (link.sourceID == nil || entry.sourceID == link.sourceID)
                case .theme, .unlisted: false
                }
            }) {
                perform(.openedPage(item.row))
            } else {
                perform(.returned)
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Review package"
        if panel.runModal() == .OK, let url = panel.url {
            library.deselect()
            perform(.openedPage(nil))
            Task { await library.select(url) }
        }
    }
}

/// What the Store does for its items. Each has a state of its own, so that adding one draws only its place on the wall again.
@MainActor @Observable
private final class StoreWork {
    @MainActor @Observable
    final class Item {
        var isAdding = false
        /// Why its last action didn't work.
        var failure: String?
    }

    /// Whether any item is being added, which the others wait for.
    var isAdding = false
    @ObservationIgnored private var items: [String: Item] = [:]

    subscript(id: String) -> Item {
        if let item = items[id] { return item }
        let item = Item()
        items[id] = item
        return item
    }
}

/// An installed package's state beside its actions.
struct StatusLabel: View {
    let status: StoreStatus

    var body: some View {
        Group {
            switch status {
            case .onBar, .inUse: Label(status.text, systemImage: "checkmark").foregroundStyle(SettingsPalette.success)
            default: Text(status.text).foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 11.5))
    }
}

/// Whether a Store item is on the bar or in use, and what there's left to do. Another source's install counts as its own state.
enum StoreStatus: Equatable {
    case working(updating: Bool), update, installedElsewhere(String), installed, onBar, notOnBar, inUse, get

    var text: String {
        switch self {
        case let .working(updating): updating ? "Updating…" : "Adding…"
        case .update: "Update available"
        case let .installedElsewhere(source): "Installed from \(source)"
        case .installed: "Installed"
        case .onBar: "On your bar"
        case .notOnBar: "Not on your bar"
        case .inUse: "In use"
        case .get: ""
        }
    }
}

/// One of the groups above the Store's wall.
private struct StoreGroupChip: View {
    let group: StoreGroup
    let selected: Bool
    let choose: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 4) {
                Image(systemName: group.symbol).font(.system(size: 15)).frame(height: 18)
                Text(group.title).font(.system(size: 11, weight: selected ? .semibold : .regular))
            }
            .foregroundStyle(selected || hovering ? .primary : .secondary)
            .padding(.horizontal, 10)
            .frame(height: 46)
                .background(selected ? SettingsPalette.control : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension PackageLibrary {
    func storeStatus(_ entry: PackageIndex.Entry) -> StoreStatus {
        if hasUpdate(entry) { return updating.contains(entry.id) ? .working(updating: true) : .update }
        if let name = installedElsewhere(entry) { return .installedElsewhere(name) }
        if let manifest = installedPackages.first(where: { $0.id == entry.id }) { return installedStatus(manifest) }
        return installed.contains { $0.id == entry.id } ? .installed : .get
    }

    /// A theme is in use or only installed; a widget package is on the bar or not.
    func installedStatus(_ manifest: WidgetPackageManifest) -> StoreStatus {
        if manifest.kind == .theme { return isActive(manifest) ? .inUse : .installed }
        return isActive(manifest) ? .onBar : .notOnBar
    }
}

extension WidgetPackageManifest {
    var versionKey: String { "\(id)/\(version)" }
}

struct PackageSettingsFields: View {
    @Bindable var draft: PackageDraft
    var includesCredentials = true
    let set: (String, ConfigurationValue) -> Void

    var body: some View {
        ForEach(draft.inspection.manifest.settingNames.filter {
            includesCredentials || draft.inspection.manifest.settings[$0]!.type != "secret"
        }, id: \.self) { name in
            let setting = draft.inspection.manifest.settings[name]!
            let title = setting.title ?? name
            VStack(alignment: .leading, spacing: 4) {
                if setting.type == "secret" {
                    let saved = draft.savedSecrets?.contains(name) == true && draft.secrets[name] == nil
                    LabeledContent(title) {
                        HStack {
                            SecureField(title, text: Binding(get: { draft.secrets[name, default: ""] }, set: { draft.secrets[name] = $0 }),
                                        prompt: Text(draft.savedSecrets == nil ? "Not checked" : saved ? "Saved" : "Not set"))
                                .labelsHidden()
                            if saved { Button("Remove") { draft.secrets[name] = "" }.buttonStyle(.borderless) }
                        }
                    }
                } else if let choices = setting.choices, case let .string(text) = draft.settings[name]! {
                    Picker(title, selection: Binding(get: { text }, set: { set(name, .string($0)) })) {
                        ForEach(choices, id: \.self) { Text($0).tag($0) }
                    }
                } else {
                    PackageSettingField(title: title, value: Binding(get: { draft.settings[name]! }, set: { set(name, $0) }))
                }
                if let description = setting.description { Text(description).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

struct WidgetPackageSettings: View {
    let store: BarStore
    let packageID: String
    let onManage: () -> Void
    private var library: PackageLibrary { store.packageLibrary }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let draft = library.draft, draft.inspection.manifest.id == packageID, library.isActive(draft) {
                let manifest = draft.inspection.manifest
                Text(manifest.settings.isEmpty
                     ? "Content comes from \(manifest.name). Use Technical details for per-widget JSON overrides."
                     : "Content settings are shared by widgets from \(manifest.name). Per-widget JSON overrides are in Technical details.")
                    .font(.caption).foregroundStyle(.secondary)
                if !manifest.settings.isEmpty {
                    PackageSettingsFields(draft: draft, includesCredentials: false,
                                          set: { name, value in library.setSetting(name, value: value, in: draft) })
                    if manifest.settings.values.contains(where: { $0.type == "secret" }) {
                        Button(draft.secrets.isEmpty ? "Manage credentials…" : "Review unsaved credentials…", action: onManage)
                    }
                }
                if let error = draft.error ?? draft.credentialsError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red).font(.caption).textSelection(.enabled)
                }
                Button("Manage package…", action: onManage)
            } else if let error = library.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red).font(.caption).textSelection(.enabled)
                Button("Open package library…", action: onManage)
            } else {
                ProgressView("Loading package settings…").controlSize(.small)
            }
        }
        .task(id: packageID) {
            await library.loadInstalled()
            await library.selectPackage(packageID)
        }
        .onChange(of: store.effectiveDocument) { library.configurationChanged() }
    }
}

private struct PackageSettingField: View {
    let title: String
    @Binding var value: ConfigurationValue
    @FocusState private var focused: Bool

    var body: some View {
        switch value {
        case let .string(text):
            LabeledContent(title) {
                field(TextField(title, text: Binding(get: { text }, set: { value = .string($0) })))
            }
        case let .number(number):
            LabeledContent(title) {
                field(TextField(title, value: Binding(get: { number }, set: { value = .number($0) }), format: .number))
            }
        case let .bool(enabled):
            Toggle(title, isOn: Binding(get: { enabled }, set: { value = .bool($0) }))
        default:
            EmptyView()
        }
    }

    /// Drawn as Settings' number fields are: a grouped form leaves a text field without a border.
    private func field(_ field: TextField<Text>) -> some View {
        field
            .textFieldStyle(.plain)
            .labelsHidden()
            .focused($focused)
            .padding(.horizontal, 7)
            .frame(width: 220, height: 24)
            .background(SettingsPalette.field, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).pixelBorder(focused ? Color.accentColor : SettingsPalette.groupBorder,
                                                                     width: focused ? 2 : 1))
    }
}
