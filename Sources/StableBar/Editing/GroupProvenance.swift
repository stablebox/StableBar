import Foundation

/// Where each group of the bar comes from and how each widget is in one, so Settings can say whose group it is and offer
/// what fits it: Rejoin for a widget kept out of a group, Keep Across Themes for a theme's group, Resume when the theme's grouping
/// is paused.
struct GroupProvenance: Equatable {
    enum Source: Equatable {
        /// Your configuration defines it: the main file, an included file or a package.
        case user
        /// The selected theme defines it. `customized` when the theme's edits change the group or who is in it.
        case theme(themeID: String, themeName: String, customized: Bool)
        /// A group of the selected theme whose `others` selector takes the widgets no other selector names.
        case themeCatchAll(themeID: String, themeName: String, customized: Bool)
        /// Only the theme of one screen with its own look has it.
        case screenTheme(screen: ScreenKind, themeID: String, themeName: String)
        /// An active profile of another file defines it.
        case profile(name: String, file: String)

        var isTheme: Bool {
            switch self {
            case .theme, .themeCatchAll: true
            default: false
            }
        }
    }

    enum Membership: Equatable {
        case standalone
        /// In one of your groups, by its own `group` or by your `members`.
        case userGroup(String)
        /// In a theme's group by one of its `members`, `rule`.
        case themeRule(group: String, rule: WidgetGroupMember?)
        /// In a theme's group by its `others` selector.
        case themeCatchAll(group: String)
        /// In a theme's group by its own `group`, such as one the theme's edits give it.
        case themePinned(group: String)
        /// Kept out, with `autoGroup: false`, of the group whose `members` would take it in by `rule`.
        case brokenOut(fromGroup: String, rule: WidgetGroupMember?)

        var group: String? {
            switch self {
            case .standalone, .brokenOut: nil
            case let .userGroup(group), let .themeRule(group, _), let .themeCatchAll(group), let .themePinned(group): group
            }
        }
    }

    /// The selected theme's grouping as a whole.
    struct Summary: Equatable {
        /// Whether the theme gives any of its groups `members`.
        var definesMembers = false
        /// Whether `themeMembers: false` pauses them.
        var paused = false
        /// How many values of the theme's edits change grouping: widgets' `group` and `autoGroup`, groups' `members` and
        /// `themeMembers`.
        var customizations = 0
        /// The widgets kept out of each group, in bar order.
        var brokenOut: [String: [String]] = [:]
    }

    let groups: [String: Source]
    let memberships: [String: Membership]
    let summary: Summary
    let groupingChanges: [ThemeEdit]
    /// The inspector includes edits to this group's appearance, which Reset Grouping leaves alone.
    let changesByGroup: [String: [ThemeEdit]]
    /// The groups whose widgets the selected theme's edits change: by the group's `members`, or by the widgets they put in
    /// it or keep out of it. Its look alone doesn't count.
    let regrouped: Set<String>

    /// A catch-all group can appear once in each position on the selected screen.
    func themeGroupCount(in shown: [WidgetConfiguration]) -> Int {
        WidgetPosition.allCases.reduce(0) { count, position in
            let ids = shown.lazy.filter { $0.position == position }.compactMap(\.group)
            return count + Set(ids.filter { groups[$0]?.isTheme == true }).count
        }
    }

    /// `themeEdits` names the main file's profile of edits of the selected theme; `pausedThemeMembers` the `members`
    /// that `themeMembers: false` took from its groups; `screenThemes` the themes of the screens with a look of their own;
    /// `tokens` those that `members` written as a token reference read.
    init(configuration: Configuration, contributions: [String: [ConfigurationContribution]], mainFile: String,
         theme: (id: String, name: String), themeFiles: Set<String>, themeEdits: String?,
         pausedThemeMembers: [String: ConfigurationValue] = [:], screenThemes: [ScreenKind: (id: String, name: String)] = [:],
         tokens: [String: ConfigurationValue] = [:]) {
        func isThemeEdits(_ origin: ConfigurationOrigin) -> Bool {
            themeEdits != nil && origin.file == mainFile && origin.profile == themeEdits
        }
        func fromTheme(_ origin: ConfigurationOrigin) -> Bool { themeFiles.contains(origin.file) }
        /// The `members` the theme itself gives `group`, whatever pauses or replaces them.
        func themeMembers(of group: String) -> [ConfigurationValue]? {
            let fromThemeFile = contributions["groups.\(group).members"]?.last(where: { fromTheme($0.origin) })
                .map { written in
                    let value = written.settingValue ?? written.value
                    return (try? substituteConfigurationReferences(value, prefix: "@token.", values: tokens)) ?? value
                }
            // While paused, the layers keep only the theme's members below your own, not those of its later profiles.
            guard case let .array(members)? = pausedThemeMembers[group] ?? fromThemeFile else { return nil }
            return members
        }
        func membersFromTheme(_ group: String) -> Bool {
            guard let origin = contributions["groups.\(group).members"]?.last?.origin else { return false }
            return fromTheme(origin) || isThemeEdits(origin)
        }

        let profile = themeEdits.flatMap { name in
            contributions["profiles.\(name).configuration"]?.last { $0.origin.file == mainFile }
        }
        let changes: [ThemeEdit]
        if case let .object(settings)? = profile?.value {
            changes = ThemeEdits.groupChanges(in: settings)
        } else {
            changes = []
        }
        groupingChanges = changes.filter { WidgetGrouping.changesGrouping($0.path) }

        let widgets = configuration.widgets
        let rejoined = WidgetGroupConfiguration.joining(widgets, groups: configuration.groups, joins: { _ in true })
        var memberships: [String: Membership] = [:]
        var brokenOut: [String: [String]] = [:]
        var sources: [String: Source] = [:]
        for (group, _) in configuration.groups {
            let definers = contributions["groups.\(group)"] ?? []
            if definers.contains(where: { fromTheme($0.origin) }) {
                let catchAll = themeMembers(of: group)?.contains { member in
                    if case let .object(keys) = member { keys["others"] == .bool(true) } else { false }
                } == true
                sources[group] = catchAll ? .themeCatchAll(themeID: theme.id, themeName: theme.name, customized: false)
                    : .theme(themeID: theme.id, themeName: theme.name, customized: false)
            } else if let outside = definers.first(where: { $0.origin.profile != nil && $0.origin.file != mainFile }),
                      definers.allSatisfy({ $0.origin.profile != nil && $0.origin.file != mainFile }) {
                sources[group] = .profile(name: outside.origin.profile!, file: outside.origin.file)
            } else {
                sources[group] = .user
            }
        }
        for widget in widgets {
            let membership: Membership
            if let group = widget.ownGroup {
                membership = sources[group]?.isTheme == true ? .themePinned(group: group) : .userGroup(group)
            } else if let group = widget.joinedGroup {
                membership = !membersFromTheme(group) ? .userGroup(group)
                    : widget.joinedRule?.others == true ? .themeCatchAll(group: group) : .themeRule(group: group, rule: widget.joinedRule)
            } else if !widget.autoGroup, let back = rejoined.first(where: { $0.id == widget.id }), let group = back.joinedGroup {
                membership = .brokenOut(fromGroup: group, rule: back.joinedRule)
                brokenOut[group, default: []].append(widget.id)
            } else {
                membership = .standalone
            }
            memberships[widget.id] = membership
        }
        var byGroup: [String: [ThemeEdit]] = [:]
        var regrouped = Set<String>()
        for change in changes {
            let group: String
            switch change.path.first {
            case "groups": group = change.path[1]
            case "widgetOverrides":
                if change.path.last == "group", case let .string(id) = change.value {
                    group = id
                } else if change.path.last == "autoGroup", case let .brokenOut(id, _)? = memberships[change.path[1]] {
                    group = id
                } else { continue }
            default: continue
            }
            byGroup[group, default: []].append(change)
            if WidgetGrouping.changesGrouping(change.path) { regrouped.insert(group) }
        }
        changesByGroup = byGroup
        for group in byGroup.keys {
            switch sources[group] {
            case let .theme(id, name, _)?: sources[group] = .theme(themeID: id, themeName: name, customized: true)
            case let .themeCatchAll(id, name, _)?: sources[group] = .themeCatchAll(themeID: id, themeName: name, customized: true)
            default: break
            }
        }
        for kind in configuration.screensWithOwnLook {
            guard let look = configuration.screenLooks[kind.rawValue] else { continue }
            let screenTheme = screenThemes[kind] ?? (theme.id, theme.name)
            for group in look.groups.keys where sources[group] == nil {
                sources[group] = .screenTheme(screen: kind, themeID: screenTheme.id, themeName: screenTheme.name)
            }
        }
        groups = sources
        self.memberships = memberships
        self.regrouped = regrouped
        summary = Summary(definesMembers: configuration.groups.keys.contains { themeMembers(of: $0)?.isEmpty == false },
                          paused: !configuration.themeMembers, customizations: groupingChanges.count, brokenOut: brokenOut)
    }
}

extension GroupProvenance {
    @MainActor init(store: BarStore) {
        let loader = store.configurationStore.configurationLoader
        let themeID = String(store.configurationStore.selectedThemeKey.prefix { $0 != "/" })
        let themeFiles = Set(loader.packageIDs.filter { $0.value == themeID }.keys)
        let name = themeFiles.first.flatMap { loader.packageNames[$0] } ?? (themeID == "built-in" ? "Built-in" : friendly(themeID))
        let mainFile = store.configurationStore.configurationURL.standardizedFileURL.path
        let themeEdits = store.profiles.first { profile in
            profile.when?.onlyTheme == themeID && store.contributions["profiles.\(profile.name).name"]?.contains { $0.origin.file == mainFile } == true
        }?.name
        var screenThemes: [ScreenKind: (id: String, name: String)] = [:]
        let screens = (try? store.effectiveDocument["screens"]?.decoded([String: [String: ConfigurationValue]].self)) ?? [:]
        for kind in ScreenKind.allCases {
            if let selection = try? screens[kind.rawValue]?["theme"]?.decoded(WidgetPackageSelection.self) {
                screenThemes[kind] = (selection.id, selection.id == "built-in" ? "Built-in" : friendly(selection.id))
            }
        }
        guard let configuration = store.configuration else {
            self.init(groups: [:], memberships: [:], summary: Summary(), regrouped: [])
            return
        }
        self.init(configuration: configuration, contributions: store.contributions, mainFile: mainFile, theme: (themeID, name),
                  themeFiles: themeFiles, themeEdits: themeEdits, pausedThemeMembers: loader.pausedThemeMembers,
                  screenThemes: screenThemes,
                  tokens: (try? store.effectiveDocument["tokens"]?.decoded([String: ConfigurationValue].self)) ?? [:])
    }

    private init(groups: [String: Source], memberships: [String: Membership], summary: Summary, regrouped: Set<String>) {
        self.groups = groups
        self.memberships = memberships
        self.summary = summary
        groupingChanges = []
        changesByGroup = [:]
        self.regrouped = regrouped
    }
}
