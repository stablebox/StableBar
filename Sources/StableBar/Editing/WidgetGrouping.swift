import Foundation

/// What Settings opens on when the bar asks for it.
enum CustomizationTarget: Equatable {
    case widget(String)
    case group(String)
}

/// Starting, joining, leaving and dissolving widget groups from the menus of Settings and the edit bar. The edits only
/// set widgets' `group` and `autoGroup` and groups' definitions, so a file made this way is one people could write by
/// hand. Each operation returns the edits of one Undo step.
@MainActor
struct WidgetGrouping {
    /// A command for a widget outside any group: join the group beside it, or start one with the widget beside it.
    enum Choice: Hashable {
        case join(String)
        case groupWith(String)

        func title(names: [String: String], groups: [String: WidgetGroupConfiguration]) -> String {
            switch self {
            case let .join(group): "Add to Group “\(WidgetGroupConfiguration.title(of: group, in: groups))”"
            case let .groupWith(id): "Group With “\(names[id] ?? id)”"
            }
        }
    }

    static let symbol = "rectangle.on.rectangle"

    /// The shared configuration's widgets, whose positions a group's members must share.
    let widgets: [WidgetConfiguration]
    let groups: [String: WidgetGroupConfiguration]
    /// Every profile, from any file. A new group ID avoids their group IDs, and a group they name keeps its definition.
    var profiles: [ConfigurationProfile] = []
    /// Every layer's values by path, which show the groups other files assign, even under a `null`.
    var contributions: [String: [ConfigurationContribution]] = [:]
    /// The tokens the layers give, which a `themeMembers` written as a token reference reads.
    var tokens: [String: ConfigurationValue] = [:]
    let defaults: WidgetStyle
    let groupDefaults: WidgetStyle
    let origins: [String: ConfigurationOrigin]
    /// The standardized path of the main configuration file.
    let mainFile: String
    /// The profile Settings is editing; its changes go there.
    let editingProfile: String?
    /// The selected theme's ID and name, and the groups it defines. Joining one of those groups, leaving it or emptying
    /// it is an edit of the theme, since another theme may not have the group.
    let theme: (id: String, name: String, groups: Set<String>)
    /// The main file with the unsaved Settings changes, read only to dissolve a group or edit the theme.
    let mainDocument: () throws -> [String: ConfigurationValue]
    /// The selected theme's files, which tell the `members` it gives a group from those people give it.
    var themeFiles: Set<String> = []
    /// The group IDs of every installed theme, which a new group avoids so that another theme doesn't style it.
    var installedThemeGroups: () -> Set<String> = { [] }
    /// Loads the configuration that edits would make, so an edit that wouldn't load is refused with the reason.
    var trying: ([ConfigurationEdit]) throws -> Void = { _ in }

    /// A new group's definition, whose look Settings then offers to change: a faint backdrop that works in light and dark,
    /// with the corners and padding `groupDefaults` doesn't set, or no style when it gives every group a background.
    static func newGroup(defaults: WidgetStyle, groupDefaults: WidgetStyle) -> ConfigurationValue {
        guard groupDefaults.background == nil else { return .object([:]) }
        var style: [String: ConfigurationValue] = ["background": .string("#8080802e")]
        if groupDefaults.cornerRadius == nil { style["cornerRadius"] = .number(defaults.cornerRadius ?? 14) }
        if groupDefaults.paddingHorizontal == nil { style["paddingHorizontal"] = .number(4) }
        return .object(["style": .object(style)])
    }

    /// The choices for `id` among `listed`, the widgets one screen shows in their order, and `listedGroups`, that screen's
    /// groups: the units on either side of it in its position, except spacers and groups only the screen's own theme has.
    func choices(for id: String, among listed: [WidgetConfiguration], groups listedGroups: [String: WidgetGroupConfiguration]) -> [Choice] {
        guard let widget = listed.first(where: { $0.id == id }), widget.group == nil, widget.content != .spacer else { return [] }
        let units = BarUnit.make(widgets: listed.filter { $0.position == widget.position }, groups: listedGroups)
        guard let index = units.firstIndex(where: { $0.id == "widget:\(id)" }) else { return [] }
        return [index - 1, index + 1].filter(units.indices.contains).map { units[$0] }.compactMap { unit in
            if let group = unit.widgets[0].group { return groups[group] == nil ? nil : .join(group) }
            return unit.isSpacer ? nil : .groupWith(unit.widgets[0].id)
        }
    }

    /// The ID of the group `choice` puts `id` in.
    func group(of choice: Choice) -> String {
        switch choice {
        case let .join(group): group
        case .groupWith: newGroupID()
        }
    }

    /// Joins a group or starts one. A widget kept out of the groups whose members match it that joins the group they'd
    /// put it in goes back in as Rejoin does, instead of being pinned there. `position` names the pill of a group with one
    /// in each position; else the group's own position counts, or the widget's.
    func edits(_ choice: Choice, for id: String, at position: WidgetPosition? = nil) throws -> [ConfigurationEdit] {
        if case let .join(group) = choice, groups[group] == nil {
            throw CommandFailure(message: "This group is no longer available.")
        }
        switch choice {
        case let .join(group):
            if let widget = widget(id), widget.ownGroup == nil, !widget.autoGroup, joinedGroup(of: id, joins: true) == group {
                return try rejoining(id)
            }
            return try joinEdits([id], group: group, position: self.position(ofGroup: group) ?? position ?? self.position(ofWidget: id))
        case let .groupWith(other):
            let group = newGroupID()
            return [ConfigurationEdit(action: .groups, properties: [group: Self.newGroup(defaults: defaults, groupDefaults: groupDefaults)])]
                + (try joinEdits([id, other], group: group, position: self.position(ofWidget: other)))
        }
    }

    /// Puts `id` in `group`, as Add to Group does, in the pill in `position` of a group with one in each position.
    func adding(_ id: String, to group: String, at position: WidgetPosition? = nil) throws -> [ConfigurationEdit] {
        try edits(.join(group), for: id, at: position)
    }

    func canLeave(_ id: String) -> Bool {
        widget(id)?.group != nil && leaveBlocker(id) == nil
    }

    /// Why `id` can't leave the group it's in, if it can't.
    func leaveBlocker(_ id: String) -> String? {
        guard let widget = widget(id) else { return nil }
        if widget.ownGroup != nil, let origin = profileElsewhere(setting: id), let profile = origin.profile {
            return "The profile “\(profile)” in \(URL(filePath: origin.file).lastPathComponent) puts this widget in the group. Change it there."
        }
        let falls = widget.ownGroup == nil ? widget.joinedGroup != nil : joinedGroup(of: id, withoutOwnGroup: true) != nil
        return falls ? autoGroupBlocker(id) : nil
    }

    /// Why Ungroup can't take every widget out of `group`, if it can't.
    func ungroupBlocker(_ group: String) -> String? {
        guard groups[group] != nil else { return "Only this screen's own theme has this group, so it can't be ungrouped here." }
        return widgets.first { $0.ownGroup == group && profileElsewhere(setting: $0.id) != nil }.flatMap { leaveBlocker($0.id) }
    }

    /// Why `id`'s `autoGroup` can't be changed here, if it can't: an active profile of another file sets it or adds the
    /// widget, and that profile merges after anything Settings writes.
    func autoGroupBlocker(_ id: String) -> String? {
        for path in ["widgets.\(id).autoGroup", "widgets.\(id).id"] {
            guard let origin = origins[path], origin.file != mainFile, let profile = origin.profile else { continue }
            let file = URL(filePath: origin.file).lastPathComponent
            return path.hasSuffix(".id") ? "The profile “\(profile)” in \(file) adds this widget, so its groups are set there."
                : "The profile “\(profile)” in \(file) decides whether this widget joins groups by their members. Change it there."
        }
        return nil
    }

    /// Takes `id` out of the group it's in. A widget with its own `group` loses it, in the profile being edited, else in
    /// the main file or the profile of it that sets the group; an edit of the selected theme that sets it is removed when
    /// no layer below sets a group, and a `null` hides a group that a layer below sets. When it would then fall into a
    /// group whose members match it, it gets `autoGroup: false` too. A widget the members took in breaks out. The pill it
    /// leaves keeps its place, with the widget just before it.
    func leaving(_ id: String) throws -> [ConfigurationEdit] {
        guard let widget = widget(id) else { return [] }
        guard let group = widget.ownGroup else { return try breakingOut(id) }
        guard profileElsewhere(setting: id) == nil else { return [] }
        var edits = try ownGroupRemoval(id)
        if let fallen = joinedGroup(of: id, withoutOwnGroup: true) {
            if let blocker = autoGroupBlocker(id) { throw CommandFailure(message: blocker) }
            edits.append(try autoGroupEdit(id, false, group: fallen))
        }
        return edits + keepingPillAnchor(id, in: group)
    }

    /// Keeps `id` out of the group whose members took it in, with `autoGroup: false` where those members come from. The
    /// pill keeps its place, with `id` just before it.
    func breakingOut(_ id: String) throws -> [ConfigurationEdit] {
        guard let widget = widget(id), widget.ownGroup == nil, let group = widget.joinedGroup else { return [] }
        if let blocker = autoGroupBlocker(id) { throw CommandFailure(message: blocker) }
        return [try autoGroupEdit(id, false, group: group)] + keepingPillAnchor(id, in: group)
    }

    /// Lets `id` join the groups whose members match it again: removes the `autoGroup: false` of the main file, its
    /// profiles and the selected theme's edits, and sets `true` over one that an included file, a template or a package
    /// sets.
    func rejoining(_ id: String) throws -> [ConfigurationEdit] {
        guard let widget = widget(id), !widget.autoGroup else { return [] }
        if let blocker = autoGroupBlocker(id) { throw CommandFailure(message: blocker) }
        let joining = ConfigurationEdit(action: .set, id: id, properties: ["autoGroup": .bool(true)])
        guard editingProfile == nil else { return [joining] }
        let themeEdits = ThemeEdits(main: try mainDocument(), themeID: theme.id)
        var edits: [ConfigurationEdit] = []
        var below: ConfigurationValue?
        for entry in contributions["widgets.\(id).autoGroup"] ?? [] {
            let origin = entry.origin
            guard origin.file == mainFile, !origin.detail.contains("(template ") else {
                below = entry.settingValue ?? entry.value
                continue
            }
            if isThemeEdits(origin) { continue }
            var edit = origin.detail.contains("(widget override)")
                ? ConfigurationEdit(action: .unset, properties: ["widgetOverrides": .object([id: .object(["autoGroup": .null])])])
                : ConfigurationEdit(action: .unset, id: id, properties: ["autoGroup": .null])
            edit.profile = origin.profile
            if !edits.contains(edit) { edits.append(edit) }
        }
        edits += [themeEdits.removal(of: themeEdits.changes.filter { $0.path == ["widgetOverrides", id, "autoGroup"] })].compactMap { $0 }
        if below == .bool(false) { edits.append(joining) }
        return edits
    }

    /// Takes every widget out of `group`, and removes its definition when only the main file has it and nothing else
    /// there names it. A member that would then fall into another group whose members match it, such as one that takes
    /// others, gets `autoGroup: false` where that group's members come from.
    func dissolving(_ group: String) throws -> [ConfigurationEdit] {
        let own = widgets.filter { $0.ownGroup == group }
        let themeEdits = ThemeEdits(main: try mainDocument(), themeID: theme.id)
        // One removal for every member, so that it deletes the theme's profile once nothing else is left in it. A member
        // that a layer below groups leaves as Leave Group takes it out.
        let themed = Dictionary(uniqueKeysWithValues: own.compactMap { member in
            groupBelowTheme(member.id) == .null ? themeChange(member.id, in: themeEdits).map { (member.id, $0) } : nil
        })
        var edits = try own.filter { themed[$0.id] == nil }.flatMap { try ownGroupRemoval($0.id) }
        edits += [themeEdits.removal(of: Array(themed.values))].compactMap { $0 }
        let former = Set(widgets.filter { $0.group == group }.map(\.id))
        var remaining = groups
        remaining[group] = nil
        let fallen = try WidgetGroupConfiguration.joining(widgets, groups: remaining) { former.contains($0.id) ? nil : $0.ownGroup }
            .filter { former.contains($0.id) && autoGroupBlocker($0.id) == nil }
            .compactMap { widget in try widget.joinedGroup.map { try autoGroupEdit(widget.id, false, group: $0) } }
        if let removal = try definitionRemoval(group, after: edits, members: own) { return edits + [removal] + fallen }
        if groups[group]?.members.isEmpty == false {
            let emptying = ConfigurationEdit(action: .groups, properties: [group: .object(["members": .array([])])])
            edits.append(editingProfile == nil && theme.groups.contains(group) ? try themeEdit(emptying) : emptying)
        }
        return edits + fallen
    }

    /// Pauses the `members` of the selected theme's groups with `themeMembers: false` in its edits, or resumes them.
    /// Resuming removes that edit and keeps the theme's other edits, or sets `true` there when your configuration pauses
    /// them under every theme.
    func settingThemeMembers(_ enabled: Bool) throws -> [ConfigurationEdit] {
        let edit = ConfigurationEdit(action: .themeMembers, properties: ["themeMembers": .bool(enabled)])
        guard editingProfile == nil else { return [edit] }
        guard enabled else { return [try themeEdit(edit)] }
        if pausesThemeMembers(contributions["themeMembers"]?.last(where: { !isThemeEdits($0.origin) })?.value, tokens: tokens) {
            return [try themeEdit(edit)]
        }
        let themeEdits = ThemeEdits(main: try mainDocument(), themeID: theme.id)
        return [themeEdits.removal(of: themeEdits.changes.filter { $0.path == ["themeMembers"] })].compactMap { $0 }
    }

    /// Removes how the selected theme's edits change its grouping, in one edit: its pause, its groups' `members` and the
    /// `group` and `autoGroup` they give widgets. Its other edits, such as colors and fonts, stay. With `group`, only what
    /// changes who is in that group goes: its `members`, the widgets the edits put in it and those they keep out of it.
    func resettingThemeGrouping(group: String? = nil) throws -> [ConfigurationEdit] {
        guard editingProfile == nil else {
            throw CommandFailure(message: "The theme’s grouping is reset for your bar, not a profile. Click Done, then reset it.")
        }
        let themeEdits = ThemeEdits(main: try mainDocument(), themeID: theme.id)
        let changes = themeEdits.changes.filter { change in
            guard Self.changesGrouping(change.path) else { return false }
            guard let group else { return true }
            switch (change.path.first, change.path.last) {
            case ("groups"?, _): return change.path[1] == group
            case ("widgetOverrides"?, "group"?): return change.value == .string(group)
            case ("widgetOverrides"?, "autoGroup"?): return change.value == .bool(false) && joinedGroup(of: change.path[1], joins: true) == group
            default: return false
            }
        }
        return [themeEdits.removal(of: changes)].compactMap { $0 }
    }

    /// Whether the value at `path` of a theme's edits changes who is in its groups.
    nonisolated static func changesGrouping(_ path: [String]) -> Bool {
        switch path.first {
        case "themeMembers": path.count == 1
        case "groups": path.count == 3 && path[2] == "members"
        case "widgetOverrides": path.count == 3 && widgetGroupingKeys.contains(path[2])
        default: false
        }
    }

    /// Makes the selected theme's `group` one of your own groups, which stays when another theme is chosen. See
    /// `adoptingAllThemeGroups()`; the theme's group gets an empty `members` list in its edits.
    func adopting(group: String) throws -> [ConfigurationEdit] {
        try adopting([group], pausingTheme: false)
    }

    /// Makes every group of the selected theme that holds widgets one of your own. Each becomes a group of the main file,
    /// under an ID no group of a theme or profile has, with the theme group's name and its widgets set to it, one group
    /// for each position of a group that has a pill in each. Its look, theme colors and all, stays an edit of the
    /// selected theme, and the theme's members pause there with `themeMembers: false`.
    func adoptingAllThemeGroups() throws -> [ConfigurationEdit] {
        try adopting(theme.groups.filter { group in widgets.contains { $0.group == group } }.sorted(), pausingTheme: true)
    }

    /// Replaces the `members` of `group`: an edit of the selected theme for one of its groups, else the main file's.
    /// Types take their current names, and a selector with no keys is left out.
    func updatingMembers(of group: String, to selectors: [WidgetGroupMember]) throws -> [ConfigurationEdit] {
        guard groups[group] != nil else { throw CommandFailure(message: "This group is no longer available.") }
        var members: [ConfigurationValue] = []
        for selector in selectors {
            // A selector that takes others still matches only the widgets its other keys name.
            var keys: [String: ConfigurationValue] = selector.others ? ["others": .bool(true)] : [:]
            if let type = selector.type {
                guard let name = WidgetConfiguration.typeName(type) else { throw CommandFailure(message: "Unknown widget type: \(type).") }
                keys["type"] = .string(name)
            }
            if let role = selector.role { keys["role"] = .string(role.rawValue) }
            if let id = selector.id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty { keys["id"] = .string(id) }
            if !keys.isEmpty, !members.contains(.object(keys)) { members.append(.object(keys)) }
        }
        let edit = ConfigurationEdit(action: .groups, properties: [group: .object(["members": .array(members)])])
        return try validated([editingProfile == nil && theme.groups.contains(group) ? try themeEdit(edit) : edit])
    }

    /// Starts a group of `ids`, in `position` or the first one's, side by side where the first of them is.
    func creatingGroup(with ids: [String], at position: WidgetPosition? = nil) throws -> [ConfigurationEdit] {
        let listed = widgets.filter { ids.contains($0.id) && $0.content != .spacer }
        guard let first = listed.first else { throw CommandFailure(message: "These widgets are no longer available.") }
        return try startingGroup(of: listed.map(\.id), at: position ?? first.position)
    }

    /// Starts a group of `other` and `id`, as dropping one widget on another does: `id` goes just after `other`.
    func fusing(_ id: String, with other: String) throws -> [ConfigurationEdit] {
        guard id != other, widget(id) != nil, let target = widget(other) else {
            throw CommandFailure(message: "This widget is no longer available.")
        }
        return try startingGroup(of: [other, id], at: target.position)
    }

    /// Puts the widgets of `source` in `target`, just after its last member in their position, and removes `source`'s
    /// definition when only the main file has it. Of a group with a pill in each position, only the pill in `from` moves,
    /// and into one, the pill in `position`. `members` names the widgets of the pill dragged on a screen with its own
    /// layout, where they can stand elsewhere than in the shared one.
    func merging(_ source: String, from: WidgetPosition? = nil, into target: String, at position: WidgetPosition? = nil,
                 members: [String]? = nil) throws -> [ConfigurationEdit] {
        guard source != target, let origin = groups[source], let destination = groups[target] else {
            throw CommandFailure(message: "This group is no longer available.")
        }
        let moving = members.map { ids in widgets.filter { ids.contains($0.id) } }
            ?? widgets.filter { $0.group == source && (!origin.hasPillPerPosition || from == nil || $0.position == from) }
        guard let first = moving.first else { return [] }
        if let blocked = moving.lazy.compactMap({ leaveBlockerOfOwnGroup($0.id) }).first { throw CommandFailure(message: blocked) }
        let position = destination.hasPillPerPosition ? position ?? first.position : self.position(ofGroup: target) ?? position ?? first.position
        var edits = try joinEdits(moving.map(\.id), group: target, position: position)
        if let last = widgets.last(where: { $0.group == target && $0.position == position }), editingProfile == nil {
            edits += WidgetPlacement.placing(moving.map(\.id), after: last.id, widgets: widgets)
        }
        // A group with members still takes in the widgets they match, so it stays.
        if origin.members.isEmpty, let removal = try definitionRemoval(source, after: edits, members: moving.filter { $0.ownGroup == source }) {
            edits.append(removal)
        }
        return try validated(edits)
    }

    // MARK: - Helpers

    private func widget(_ id: String) -> WidgetConfiguration? {
        widgets.first { $0.id == id }
    }

    /// The group whose members `id` would join if it had no own group, or if its `autoGroup` were `true`.
    private func joinedGroup(of id: String, withoutOwnGroup: Bool = false, joins: Bool? = nil) -> String? {
        WidgetGroupConfiguration.joining(widgets, groups: groups, ownGroup: { withoutOwnGroup && $0.id == id ? nil : $0.ownGroup },
                                         joins: { $0.id == id ? joins ?? $0.autoGroup : $0.autoGroup })
            .first { $0.id == id }?.joinedGroup
    }

    private func leaveBlockerOfOwnGroup(_ id: String) -> String? {
        guard let origin = profileElsewhere(setting: id), let profile = origin.profile else { return nil }
        return "The profile “\(profile)” in \(URL(filePath: origin.file).lastPathComponent) puts this widget in its group. Change it there."
    }

    /// The edits that take away `id`'s own group, as Leave Group did before it also kept widgets out of members.
    private func ownGroupRemoval(_ id: String) throws -> [ConfigurationEdit] {
        guard widget(id)?.ownGroup != nil, profileElsewhere(setting: id) == nil else { return [] }
        var document = try mainDocument()
        let themeEdits = ThemeEdits(main: document, themeID: theme.id)
        if let change = themeChange(id, in: themeEdits), groupBelowTheme(id) == .null { return [themeEdits.removal(of: [change])!] }
        let layer = self.layer(setting: id)
        if let layer {
            let profiles = try document["profiles"]?.decoded([[String: ConfigurationValue]].self) ?? []
            document = try profiles.first { $0["name"] == .string(layer) }?["configuration"]?.decoded([String: ConfigurationValue].self) ?? [:]
        }
        let definition = try document["widgets"]?.decoded([[String: ConfigurationValue]].self).first { $0["id"] == .string(id) }
        let override = try document["widgetOverrides"]?.decoded([String: [String: ConfigurationValue]].self)[id]
        var edits: [ConfigurationEdit] = []
        if let definition {
            if override?["group"] != nil {
                edits.append(ConfigurationEdit(action: .unset, properties: ["widgetOverrides": .object([id: .object(["group": .null])])]))
            }
            if definition["template"] != nil {
                edits.append(ConfigurationEdit(action: .set, id: id, properties: ["group": .null]))
            } else if definition["group"] != nil {
                edits.append(ConfigurationEdit(action: .unset, id: id, properties: ["group": .null]))
            }
        } else {
            edits.append(ConfigurationEdit(action: .set, id: id, properties: ["group": .null]))
        }
        return edits.map { edit in
            var edit = edit
            edit.profile = layer
            return edit
        }
    }

    /// The removal of `group`'s definition once `edits` take its `members` out of it, when only the main file defines and
    /// names it.
    private func definitionRemoval(_ group: String, after edits: [ConfigurationEdit], members own: [WidgetConfiguration]) throws -> ConfigurationEdit? {
        let definition = origins.filter { $0.key == "groups.\(group)" || $0.key.hasPrefix("groups.\(group).") }.values
        let namedElsewhere = contributions.contains { path, entries in
            path.hasSuffix(".group") && entries.contains { $0.origin.file != mainFile && $0.value == .string(group) }
        }
        let removable = editingProfile == nil && !definition.isEmpty && !namedElsewhere
            && definition.allSatisfy { $0.file == mainFile && $0.profile == nil }
            && own.allSatisfy { origins["widgets.\($0.id).group"].map { $0.file == mainFile && $0.profile == nil } == true }
        guard removable else { return nil }
        var document = try mainDocument()
        // A member defined elsewhere, such as in an included file, may still name the group under its `null`.
        let defined = try document["widgets"]?.decoded([[String: ConfigurationValue]].self).map { $0["id"] } ?? []
        guard own.allSatisfy({ defined.contains(.string($0.id)) }) else { return nil }
        var ids = widgets.map(\.id)
        for edit in edits where edit.profile == nil { document = try edit.applying(to: document, widgetIDs: &ids) }
        document["groups"] = nil
        guard !names(group, in: .object(document)), !profiles.contains(where: { names(group, in: .object($0.configuration)) }) else { return nil }
        return ConfigurationEdit(action: .unset, properties: ["groups": .object([group: .null])])
    }

    /// Sets `id`'s `autoGroup` where `group`'s members come from: in the selected theme's edits for the theme's members,
    /// else in the main file. A widget that a profile of the main file adds keeps it in its definition there, since an
    /// override would name a widget that's gone once the profile is off.
    private func autoGroupEdit(_ id: String, _ joins: Bool, group: String) throws -> ConfigurationEdit {
        let edit = ConfigurationEdit(action: .set, id: id, properties: ["autoGroup": .bool(joins)])
        let addedByProfile = origins["widgets.\(id).id"].map { $0.file == mainFile && $0.profile != nil } == true
        guard editingProfile == nil, !addedByProfile, themeOwnsMembers(of: group) else { return edit }
        return try themeEdit(edit)
    }

    /// Whether `group`'s `members` come from the selected theme, in its files or in the main file's edits of it.
    private func themeOwnsMembers(of group: String) -> Bool {
        guard let origin = contributions["groups.\(group).members"]?.last?.origin else { return theme.groups.contains(group) }
        return themeFiles.contains(origin.file) || isThemeEdits(origin)
    }

    /// Whether `origin` is the main file's profile of edits of the selected theme.
    private func isThemeEdits(_ origin: ConfigurationOrigin) -> Bool {
        guard origin.file == mainFile, let name = origin.profile else { return false }
        return profiles.contains { $0.name == name && $0.when?.onlyTheme == theme.id }
    }

    private func keepingPillAnchor(_ id: String, in group: String) -> [ConfigurationEdit] {
        // A profile keeps the bar's order, so a profile's edits leave it.
        editingProfile == nil ? WidgetPlacement.keepingPillAnchor(leaving: id, group: group, widgets: widgets, groups: groups) : []
    }

    /// Puts `ids` in `group`, taking them out of the groups they're in. Joining the selected theme's group is an edit of
    /// the theme; joining one of your own sets it in the main file, over the layers there that put a widget elsewhere,
    /// since the theme's edits and the main file's profiles merge after it.
    private func joinEdits(_ ids: [String], group: String, position: WidgetPosition?) throws -> [ConfigurationEdit] {
        for id in ids where widget(id)?.ownGroup.map({ $0 != group }) == true {
            if let blocked = leaveBlockerOfOwnGroup(id) { throw CommandFailure(message: blocked) }
        }
        guard editingProfile == nil else { return ids.map { joining($0, group: group, position: position) } }
        guard theme.groups.contains(group) else {
            return try themeGroupRemoval(ids) + ids.flatMap { id in
                try mainGroupRemoval(id, hidingBelow: false) + [joining(id, group: group, position: position)]
            }
        }
        return try ids.flatMap { id in
            // The position stays in the main file, where moving the group later moves every member.
            var edits = [try themeEdit(ConfigurationEdit(action: .set, id: id, properties: ["group": .string(group)]))]
            if let position, position != self.position(ofWidget: id) {
                // Under another theme the widget would stay in its own group, which no longer shares its position.
                edits = try mainGroupRemoval(id, hidingBelow: true) + edits
                edits.append(ConfigurationEdit(action: .set, id: id, properties: ["position": .string(position.rawValue)]))
            }
            return edits
        }
    }

    /// Removes the selected theme's edits that put `ids` in its groups, in one edit, so that it deletes the theme's
    /// profile once nothing else is left in it.
    private func themeGroupRemoval(_ ids: [String]) throws -> [ConfigurationEdit] {
        let themeEdits = ThemeEdits(main: try mainDocument(), themeID: theme.id)
        let pinned = themeEdits.changes.filter { change in ids.contains { change.path == ["widgetOverrides", $0, "group"] } }
        return [themeEdits.removal(of: pinned)].compactMap { $0 }
    }

    /// Takes away the group that the main file and its profiles other than the theme's edits give `id`, and with
    /// `hidingBelow`, hides one that an included file, a template or a package gives it.
    private func mainGroupRemoval(_ id: String, hidingBelow: Bool) throws -> [ConfigurationEdit] {
        var edits: [ConfigurationEdit] = []
        var below = ConfigurationValue.null
        for entry in contributions["widgets.\(id).group"] ?? [] {
            let origin = entry.origin
            guard origin.file == mainFile, !origin.detail.contains("(template ") else {
                below = entry.settingValue ?? entry.value
                continue
            }
            if isThemeEdits(origin) { continue }
            var edit = origin.detail.contains("(widget override)")
                ? ConfigurationEdit(action: .unset, properties: ["widgetOverrides": .object([id: .object(["group": .null])])])
                : ConfigurationEdit(action: .unset, id: id, properties: ["group": .null])
            edit.profile = origin.profile
            if !edits.contains(edit) { edits.append(edit) }
        }
        if hidingBelow, below != .null { edits.append(ConfigurationEdit(action: .set, id: id, properties: ["group": .null])) }
        return edits
    }

    private func startingGroup(of ids: [String], at position: WidgetPosition) throws -> [ConfigurationEdit] {
        if let blocked = ids.lazy.compactMap(leaveBlockerOfOwnGroup).first { throw CommandFailure(message: blocked) }
        let group = newGroupID()
        var edits = [ConfigurationEdit(action: .groups, properties: [group: Self.newGroup(defaults: defaults, groupDefaults: groupDefaults)])]
        edits += try joinEdits(ids, group: group, position: position)
        if editingProfile == nil, ids.count > 1 {
            edits += WidgetPlacement.placing(Array(ids.dropFirst()), after: ids[0], widgets: widgets)
        }
        return try validated(edits)
    }

    private func adopting(_ adopted: [String], pausingTheme: Bool) throws -> [ConfigurationEdit] {
        guard editingProfile == nil else {
            throw CommandFailure(message: "Your own groups belong to your bar, not a profile. Click Done to make the theme’s groups yours.")
        }
        guard !adopted.isEmpty else { return [] }
        for group in adopted where groups[group] == nil || !theme.groups.contains(group) {
            throw CommandFailure(message: "Only the selected theme’s groups can be made yours.")
        }
        let document = try mainDocument()
        let themeEdits = ThemeEdits(main: document, themeID: theme.id)
        var taken = takenGroupIDs()
        var definitions: [String: ConfigurationValue] = [:]
        var styles: [String: ConfigurationValue] = [:]
        var edits: [ConfigurationEdit] = []
        var settings: [ConfigurationEdit] = []
        for group in adopted {
            let members = widgets.filter { $0.group == group }
            if let blocked = members.lazy.compactMap({ leaveBlockerOfOwnGroup($0.id) }).first { throw CommandFailure(message: blocked) }
            var positions: [WidgetPosition] = []
            for member in members where !positions.contains(member.position) { positions.append(member.position) }
            let parts: [[WidgetPosition]] = groups[group]!.hasPillPerPosition ? positions.map { [$0] } : [positions]
            let title = WidgetGroupConfiguration.title(of: group, in: groups)
            for part in parts where !part.isEmpty {
                let id = freeGroupID(avoiding: &taken)
                definitions[id] = .object(["name": .string(parts.count > 1 ? "\(title) (\(friendly(part[0].rawValue)))" : title)])
                if let style = writtenStyle(of: group) { styles[id] = .object(["style": style]) }
                for member in members where part.contains(member.position) {
                    settings += try settingGroup(member.id, to: id, in: document)
                }
            }
        }
        // The theme's edits that put a widget in an adopted group would put it back.
        let stale = themeEdits.changes.filter { change in
            change.path.count == 3 && change.path[0] == "widgetOverrides" && change.path[2] == "group"
                && adopted.contains { change.value == .string($0) }
        }
        edits += [themeEdits.removal(of: stale)].compactMap { $0 }
        edits.append(ConfigurationEdit(action: .groups, properties: definitions))
        edits += settings
        if !styles.isEmpty { edits.append(try themeEdit(ConfigurationEdit(action: .groups, properties: styles))) }
        if pausingTheme {
            edits.append(try themeEdit(ConfigurationEdit(action: .themeMembers, properties: ["themeMembers": .bool(false)])))
        } else {
            let emptied = adopted.filter { groups[$0]?.members.isEmpty == false }
            if !emptied.isEmpty {
                edits.append(try themeEdit(ConfigurationEdit(action: .groups, properties: Dictionary(uniqueKeysWithValues: emptied.map {
                    ($0, ConfigurationValue.object(["members": .array([])]))
                }))))
            }
        }
        return try validated(edits)
    }

    /// The edits that give `id` its own `group` in the main file, over an override there and the main file's profile
    /// that sets one.
    private func settingGroup(_ id: String, to group: String, in document: [String: ConfigurationValue]) throws -> [ConfigurationEdit] {
        var edits: [ConfigurationEdit] = []
        let definedHere = try document["widgets"]?.decoded([[String: ConfigurationValue]].self).contains { $0["id"] == .string(id) } == true
        let overrides = try document["widgetOverrides"]?.decoded([String: [String: ConfigurationValue]].self) ?? [:]
        if definedHere, overrides[id]?["group"] != nil {
            edits.append(ConfigurationEdit(action: .unset, properties: ["widgetOverrides": .object([id: .object(["group": .null])])]))
        }
        var edit = ConfigurationEdit(action: .set, id: id, properties: ["group": .string(group)])
        edits.append(edit)
        if let origin = origins["widgets.\(id).group"], origin.file == mainFile, let profile = origin.profile, !isThemeEdits(origin) {
            edit.profile = profile
            edits.append(edit)
        }
        return edits
    }

    /// The style a group's layers give it, as written, theme colors and all.
    private func writtenStyle(of group: String) -> ConfigurationValue? {
        let style = (contributions["groups.\(group).style"] ?? []).reduce(ConfigurationValue.object([:])) { style, entry in
            (entry.settingValue ?? entry.value).overriding(style)
        }
        return style == .object([:]) || style == .null ? nil : style
    }

    private func validated(_ edits: [ConfigurationEdit]) throws -> [ConfigurationEdit] {
        try trying(edits.map { edit in
            var edit = edit
            if let editingProfile, ![.profile, .profiles, .packageSource].contains(edit.action) { edit.profile = editingProfile }
            return edit
        })
        return edits
    }

    /// The origin of `id`'s group when an active profile of another file sets it: the profile merges after anything
    /// Settings can write, so no edit here takes the widget out.
    private func profileElsewhere(setting id: String) -> ConfigurationOrigin? {
        origins["widgets.\(id).group"].flatMap { $0.profile != nil && $0.file != mainFile ? $0 : nil }
    }

    /// The group that a layer below the selected theme's edit gives `id`, `null` when none does.
    private func groupBelowTheme(_ id: String) -> ConfigurationValue {
        contributions["widgets.\(id).group"]?.dropLast().last?.value ?? .null
    }

    /// The main file's layer that sets `id`'s group: the profile being edited, else the main file or one of its profiles.
    private func layer(setting id: String) -> String? {
        let origin = origins["widgets.\(id).group"]
        return editingProfile ?? (origin?.file == mainFile ? origin?.profile : nil)
    }

    /// The edit of the selected theme that puts `id` in its group, when the group comes from that edit.
    private func themeChange(_ id: String, in themeEdits: ThemeEdits) -> ThemeEdit? {
        guard editingProfile == nil, let layer = self.layer(setting: id), layer == themeEdits.profile else { return nil }
        return themeEdits.changes.first { $0.path == ["widgetOverrides", id, "group"] }
    }

    /// `edit` as an edit of the selected theme, in the main file's profile of its edits, created on the first one.
    private func themeEdit(_ edit: ConfigurationEdit) throws -> ConfigurationEdit {
        var edit = edit
        edit.profile = ThemeEdits(main: try mainDocument(), themeID: theme.id).profileName(theme: theme.name)
        edit.profileConditions = ["theme": .string(theme.id)]
        return edit
    }

    private func joining(_ id: String, group: String, position: WidgetPosition?) -> ConfigurationEdit {
        var properties: [String: ConfigurationValue] = ["group": .string(group)]
        if let position, position != self.position(ofWidget: id) { properties["position"] = .string(position.rawValue) }
        return ConfigurationEdit(action: .set, id: id, properties: properties)
    }

    private func position(ofWidget id: String) -> WidgetPosition? {
        widgets.first { $0.id == id }?.position
    }

    /// Where the group's own members sit in the shared configuration, which the members it gains must share. A group
    /// with a pill in each position has none, so a widget joins the one beside it.
    private func position(ofGroup group: String) -> WidgetPosition? {
        guard !groups[group]!.hasPillPerPosition else { return nil }
        return widgets.first { $0.ownGroup == group }?.position ?? widgets.first { $0.group == group }?.position
    }

    /// The group IDs a new group avoids: the bar's, its profiles' and every installed theme's.
    private func takenGroupIDs() -> Set<String> {
        Set(groups.keys).union(installedThemeGroups()).union(profiles.flatMap { profile in
            (try? profile.configuration["groups"]?.decoded([String: ConfigurationValue].self).keys).map(Array.init) ?? []
        })
    }

    private func newGroupID() -> String {
        var taken = takenGroupIDs()
        return freeGroupID(avoiding: &taken)
    }

    private func freeGroupID(avoiding taken: inout Set<String>) -> String {
        var id = "group"
        var number = 2
        while taken.contains(id) {
            id = "group-\(number)"
            number += 1
        }
        taken.insert(id)
        return id
    }

    private func names(_ group: String, in value: ConfigurationValue) -> Bool {
        switch value {
        case let .object(object): object["group"] == .string(group) || object.values.contains { names(group, in: $0) }
        case let .array(array): array.contains { names(group, in: $0) }
        default: false
        }
    }
}

extension WidgetGrouping {
    init(store: BarStore) {
        let configuration = store.configuration
        let loader = store.configurationStore.configurationLoader
        let themeID = String(store.configurationStore.selectedThemeKey.prefix { $0 != "/" })
        let themeFiles = Set(loader.packageIDs.filter { $0.value == themeID }.keys)
        let themeGroups = configuration?.groups.keys.filter { group in
            store.contributions["groups.\(group)"]?.contains { themeFiles.contains($0.origin.file) } == true
        } ?? []
        self.init(widgets: configuration?.widgets ?? [], groups: configuration?.groups ?? [:],
                  profiles: store.profiles,
                  contributions: store.contributions,
                  tokens: (try? store.effectiveDocument["tokens"]?.decoded([String: ConfigurationValue].self)) ?? [:],
                  defaults: configuration?.defaults ?? WidgetStyle(), groupDefaults: configuration?.groupDefaults ?? WidgetStyle(),
                  origins: store.origins,
                  mainFile: store.configurationStore.configurationURL.standardizedFileURL.path,
                  editingProfile: store.customizationHistory.editingProfile,
                  theme: (themeID, themeFiles.first.flatMap { loader.packageNames[$0] } ?? themeID, Set(themeGroups)),
                  mainDocument: { [weak store] in try store?.configurationStore.editedMainDocument(replaying: store?.configurationStore.customizationEdits) ?? [:] },
                  themeFiles: themeFiles,
                  installedThemeGroups: { [weak store] in
                      guard let store else { return [] }
                      return installedThemeGroupIDs(packages: store.packageStoreClient.packages.directory,
                                                    themesDirectory: store.configurationStore.themesDirectory)
                  },
                  trying: { [weak store] edits in _ = try store?.configurationStore.configurationTrying(edits) })
    }
}

/// The group IDs every installed theme defines, in its file or its profiles.
func installedThemeGroupIDs(packages: URL, themesDirectory: URL?) -> Set<String> {
    var ids = Set<String>()
    for choice in ThemeCatalog(packages: packages, themesDirectory: themesDirectory).choices {
        var loader = ConfigurationLoader()
        guard let document = try? loader.readPackage(at: choice.directory, manifest: choice.manifest, settings: [:]).values else { continue }
        let profiles = (try? document["profiles"]?.decoded([ConfigurationProfile].self)) ?? []
        for groups in [document["groups"]] + profiles.map({ $0.configuration["groups"] }) {
            if case let .object(groups)? = groups { ids.formUnion(groups.keys) }
        }
    }
    return ids
}
