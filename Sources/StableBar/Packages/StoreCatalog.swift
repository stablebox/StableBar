import Foundation

/// One item of the Store: a widget or theme included with StableBar, a source's package, or an installed package that no
/// source lists.
enum StoreItem {
    case builtIn(WidgetAddChoice), theme(ThemeChoice), entry(PackageIndex.Entry), unlisted(WidgetPackageManifest)

    /// Leaves out the version, so an item stays open when its package updates.
    var id: String {
        switch self {
        case let .builtIn(choice): "builtIn:\(choice.id)"
        case let .theme(choice): "theme:\(choice.key)"
        case let .entry(entry): "entry:\(entry.sourceID):\(entry.id)"
        case let .unlisted(manifest): "unlisted:\(manifest.id)"
        }
    }

    var package: String? {
        switch self {
        case .builtIn, .theme: nil
        case let .entry(entry): entry.id
        case let .unlisted(manifest): manifest.id
        }
    }

    /// Whether its files can change under the same version, as those of a package made on this Mac do.
    var changesInPlace: Bool {
        switch self {
        case .builtIn, .entry: false
        case let .theme(choice): !choice.isBundled
        case .unlisted: true
        }
    }

    var row: StoreSelection.Row { StoreSelection.Row(id: id, package: package) }

    var name: String {
        switch self {
        case let .builtIn(choice): choice.name
        case let .theme(choice): choice.title
        case let .entry(entry): entry.name
        case let .unlisted(manifest): manifest.name
        }
    }

    var description: String? {
        switch self {
        case let .builtIn(choice): choice.description
        case let .theme(choice): choice.manifest.description
        case let .entry(entry): entry.description
        case let .unlisted(manifest): manifest.description
        }
    }

    /// The description's first sentence, for its place on the wall.
    var tagline: String? {
        description.map { text in text.range(of: ". ").map { String(text[..<$0.lowerBound]) + "." } ?? text }
    }

    var symbol: String {
        switch self {
        case let .builtIn(choice): choice.symbol
        case .theme: "paintpalette"
        case let .entry(entry): entry.symbol ?? (entry.kind == .theme ? "paintpalette" : "shippingbox")
        case let .unlisted(manifest): manifest.kind == .theme ? "paintpalette" : "shippingbox"
        }
    }

    /// nil for a theme.
    var category: WidgetCategory? {
        switch self {
        case let .builtIn(choice): choice.category
        case .theme: nil
        case let .entry(entry): entry.kind == .theme ? nil : WidgetCategory(rawValue: entry.category ?? "") ?? .utilities
        case let .unlisted(manifest): manifest.kind == .theme ? nil : .utilities
        }
    }
}

/// What the Store's Widgets tab is narrowed to.
enum StoreGroup: Hashable {
    case everything
    /// What the sources suggest for the tools and apps on this Mac.
    case forThisMac
    case category(WidgetCategory)

    var title: String {
        switch self {
        case .everything: "Everything"
        case .forThisMac: "For this Mac"
        case let .category(category): category.title
        }
    }

    var symbol: String {
        switch self {
        case .everything: "square.stack"
        case .forThisMac: "laptopcomputer"
        case let .category(category): category.symbol
        }
    }
}

enum StoreCatalog {
    /// The widgets the Store shows first, by the ID of their package or included widget: the most striking and useful. The
    /// others follow by name.
    static let picks = [
        "ai-usage", "agents", "now-playing", "quick-ask", "quickToggles", "calendar", "status-ring", "github-notifications", "weather",
        "audio", "clock", "system", "tailscale", "battery", "network", "disk", "workspaces"
    ]

    /// `items` in the order of the Store's list: by category, themes last, each by name.
    static func listed(_ items: [StoreItem]) -> [StoreItem] {
        let categories: [WidgetCategory?] = WidgetCategory.allCases + [nil]
        return categories.flatMap { category in
            items.filter { $0.category == category }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }
}

extension PackageLibrary {
    /// Everything the Store has, in the order its wall shows it: widgets, first those the sources suggest for this Mac, then
    /// the picks, then the rest by name, and themes by name. `themes` are those included with StableBar.
    func storeItems(themes: [ThemeChoice]) -> [StoreItem] {
        func rank(_ item: StoreItem) -> Int {
            guard item.category != nil else { return .max }
            let id = if case let .builtIn(choice) = item { choice.id } else { item.package! }
            return (isSuggested(item) ? 0 : 1000) + (StoreCatalog.picks.firstIndex(of: id) ?? StoreCatalog.picks.count)
        }
        return (storeEntries.map(StoreItem.entry) + WidgetAddCatalog.builtIns.map(StoreItem.builtIn) + themes.map(StoreItem.theme)
            + unlistedPackages.map(StoreItem.unlisted))
            .enumerated().map { (rank: rank($0.element), offset: $0.offset, item: $0.element) }
            .sorted {
                if $0.rank != $1.rank { return $0.rank < $1.rank }
                // Entries keep their source order when they share a name.
                let order = $0.item.name.localizedStandardCompare($1.item.name)
                return order == .orderedSame ? $0.offset < $1.offset : order == .orderedAscending
            }
            .map(\.item)
    }

    /// Those of `items` the wall shows for its tab, its group and the search, which finds widgets in every group.
    func shown(_ items: [StoreItem]) -> [StoreItem] { shown(items, in: filter) }

    func shown(_ items: [StoreItem], in tab: PackageFilter) -> [StoreItem] {
        let owned = Set(installedPackages.map(\.id))
        return items.filter { item in
            guard search.isEmpty || matchesSearch(item) else { return false }
            return switch (tab, item) {
            case (.widgets, _): item.category != nil && (!search.isEmpty || isInGroup(item))
            case (.themes, _): item.category == nil
            case let (.installed, .entry(entry)): owned.contains(entry.id)
            case (.installed, .unlisted): true
            case let (.updates, .entry(entry)): hasUpdate(entry)
            default: false
            }
        }
    }

    /// The groups of `items` that have some.
    func groups(_ items: [StoreItem]) -> [StoreGroup] {
        let categories = Set(items.compactMap(\.category))
        return [.everything] + (items.contains(where: isSuggested) ? [.forThisMac] : [])
            + WidgetCategory.allCases.filter(categories.contains).map(StoreGroup.category)
    }

    private func isInGroup(_ item: StoreItem) -> Bool {
        switch group {
        case .everything: true
        case .forThisMac: isSuggested(item)
        case let .category(category): item.category == category
        }
    }

    private func isSuggested(_ item: StoreItem) -> Bool {
        if case let .entry(entry) = item { entry.kind != .theme && suggested.contains(entry.id) } else { false }
    }

    /// Matches an item by its name, description, category, ID or the name of the source it comes from.
    private func matchesSearch(_ item: StoreItem) -> Bool {
        let (id, source): (String, String?) = switch item {
        case let .builtIn(choice): (choice.id, "Built in")
        case let .theme(choice): (choice.manifest.id, "Built in")
        case let .entry(entry): (entry.id, sourceName(entry.sourceID))
        case let .unlisted(manifest): (manifest.id, installedFrom(manifest))
        }
        return [item.name, item.description, item.category?.title ?? "Theme", id, source].compactMap { $0 }
            .joined(separator: " ").localizedCaseInsensitiveContains(search)
    }
}
