import SwiftUI

enum GroupTab: CaseIterable {
    case members, style, behavior

    var title: String {
        switch self {
        case .members: "Members"
        case .style: "Style"
        case .behavior: "Behavior"
        }
    }
}

/// One group on one screen as its page in Settings shows it: whose it is, its widgets and the rules that bring them in.
@MainActor
struct GroupStudio {
    let editor: ConfigurationEditor
    let group: String
    let screen: ScreenKind
    let names: [String: String]
    let provenance: GroupProvenance

    var store: BarStore { editor.store }
    var look: Configuration? { store.configuration?.onScreen(screen) }
    var groups: [String: WidgetGroupConfiguration] { look?.groups ?? [:] }
    var definition: WidgetGroupConfiguration? { groups[group] }
    var title: String { WidgetGroupConfiguration.title(of: group, in: groups) }
    var source: GroupProvenance.Source? { provenance.groups[group] }
    var origin: GroupOrigin { GroupOrigin(source) }
    /// Whether the shared configuration has the group, so Settings can change it; a screen's own theme may have one it doesn't.
    var editable: Bool { store.configuration?.groups[group] != nil }

    /// The group's widgets this screen shows, in bar order.
    var members: [WidgetConfiguration] {
        let displays = NSScreen.screens.map(BarDisplay.init)
        return (look?.widgets ?? []).filter {
            $0.enabled && $0.group == group && screen.shows($0.display, among: displays, activeID: store.appWatcher.activeDisplayID)
        }
    }

    /// The pill's look, as the bar draws it.
    var style: WidgetStyle {
        let members = members
        return BarUnit.make(widgets: members, groups: groups).first?.style ?? definition?.style ?? WidgetStyle()
    }

    var themeName: String? { origin.themeName }

    /// Whether the selected theme's edits change who is in the group, which its Reset takes back.
    var regrouped: Bool { provenance.regrouped.contains(group) }

    /// The theme colors of this screen's look, which the presets' swatches use.
    var tokens: [String: ConfigurationValue] {
        let document = store.screenDocuments[screen.rawValue] ?? store.effectiveDocument
        return (try? document["tokens"]?.decoded([String: ConfigurationValue].self)) ?? [:]
    }

    /// The style the group's page gave the pill, as written in the main file, the selected theme's edits or the profile
    /// being edited. Reset takes it back; what the theme and `groupDefaults` give the group stays.
    var ownStyle: [String: ConfigurationValue] {
        let written = (store.contributions["groups.\(group).style"] ?? []).filter { isOwn($0.origin) }
            .reduce(ConfigurationValue.object([:])) { ($1.settingValue ?? $1.value).overriding($0) }
        guard case let .object(style) = written else { return [:] }
        return style
    }

    /// The look Reset gives the pill: the group's style from the theme and other files, over `groupDefaults`.
    var themeDefaultStyle: WidgetStyle {
        guard !ownStyle.isEmpty else { return style }
        let written = (store.contributions["groups.\(group).style"] ?? []).filter { !isOwn($0.origin) }
            .reduce(ConfigurationValue.object([:])) { ($1.settingValue ?? $1.value).overriding($0) }
        let resolved = (try? substituteConfigurationReferences(written, prefix: "@token.", values: tokens)) ?? written
        return ((try? resolved.decoded(WidgetStyle.self)) ?? WidgetStyle()).inheriting(look?.groupDefaults ?? WidgetStyle())
    }

    private func isOwn(_ origin: ConfigurationOrigin) -> Bool {
        guard origin.file == store.configurationStore.configurationURL.standardizedFileURL.path else { return false }
        guard let profile = origin.profile else { return true }
        let themeID = String(store.configurationStore.selectedThemeKey.prefix { $0 != "/" })
        return profile == store.customizationHistory.editingProfile
            || store.profiles.contains { $0.name == profile && $0.when?.onlyTheme == themeID }
    }

    var originLine: String {
        switch source {
        case .user?, nil: "Every theme"
        case let .theme(_, name, _)?: "\(name) theme"
        case let .themeCatchAll(_, name, _)?: "\(name) theme · Catch-all"
        case let .screenTheme(screen, _, name)?: "\(screen.name)’s theme, \(name)"
        case let .profile(name, _)?: "Profile: \(name)"
        }
    }

    func name(_ id: String) -> String { names[id] ?? id }
}

struct GroupInspectorHeader: View {
    @Bindable var editor: ConfigurationEditor
    let studio: GroupStudio

    var body: some View {
        let members = studio.members
        let changes = studio.provenance.changesByGroup[studio.group] ?? []
        let blocker = WidgetGrouping(store: editor.store).ungroupBlocker(studio.group)
        HStack(spacing: 10) {
            Image(systemName: "folder")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 36, height: 36)
                .background(SettingsPalette.control, in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                if studio.editable {
                    GroupNameField(placeholder: friendly(studio.group), name: studio.definition?.name ?? "",
                                   focusRequested: $editor.renameGroupRequested, inline: true) { editor.renameGroup(studio.group, to: $0) }
                } else {
                    Text(studio.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                }
                HStack(spacing: 6) {
                    Text(studio.originLine).lineLimit(1).help(studio.origin.explanation)
                    Text("·").accessibilityHidden(true)
                    Text(members.count == 1 ? "1 widget" : "\(members.count) widgets")
                        .fixedSize()
                        .help(members.isEmpty ? "No widgets on this screen" : members.map { studio.name($0.id) }.joined(separator: ", "))
                    if !changes.isEmpty {
                        Text("·").accessibilityHidden(true)
                        GroupChangesButton(label: "View changes", title: "Changes to \(studio.title)", changes: changes,
                                           store: editor.store, names: studio.names, groups: studio.groups,
                                           memberships: studio.provenance.memberships)
                            .id(studio.group)
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Ungroup") { editor.ungroup(studio.group) }
                .controlSize(.small)
                .disabled(blocker != nil)
                .help(blocker ?? "Take every widget out of this group. They stay where they are on the bar.")
        }
    }
}

/// The page of a group in Settings: its members and rules, its look, and where it sits.
struct GroupInspectorPanel: View {
    @Bindable var editor: ConfigurationEditor
    let studio: GroupStudio

    private var store: BarStore { editor.store }

    var body: some View {
        if case let .screenTheme(screen, _, name)? = studio.source {
            SettingsCallout(systemImage: "display",
                            text: Text("Only \(screen.phrase)’s theme, \(name), has this group, so it changes in Appearance for that screen.")) {
                Button("Open \(screen.name) in Appearance…") { openAppearance(screen) }
                    .controlSize(.small)
            }
            .padding(.bottom, 12)
        }
        switch editor.groupTab {
        case .members: GroupMembersTab(editor: editor, studio: studio)
        case .style: GroupStyleTab(editor: editor, studio: studio)
        case .behavior: GroupBehaviorTab(editor: editor, studio: studio)
        }
    }

    private func openAppearance(_ screen: ScreenKind) {
        editor.appearanceScreen = screen
        editor.appearanceTab = .groups
        editor.section = .appearance
    }
}

// MARK: - Members

private struct GroupMembersTab: View {
    @Bindable var editor: ConfigurationEditor
    let studio: GroupStudio

    private var store: BarStore { editor.store }

    var body: some View {
        let members = studio.members
        let grouping = WidgetGrouping(store: store)
        if studio.origin.isTheme, let theme = studio.themeName {
            SettingsCallout(systemImage: "sparkle", text: Text(studio.regrouped
                ? "\(theme) groups these widgets by its rules, with your changes. Keep Across Themes copies it to your bar, so every theme shows it."
                : "\(theme) groups these widgets by its rules. Keep Across Themes copies it to your bar, so every theme shows it.")) {
                HStack(spacing: 6) {
                    if studio.regrouped {
                        Button("Reset") { editor.resetThemeGrouping(group: studio.group) }
                            .help("Take back your changes to which widgets \(theme) puts in \(studio.title). Its other pills stay as they are.")
                    }
                    Button("Keep Across Themes") { editor.adopt(studio.group) }
                        .help("Copy this group into your configuration, so it stays under every theme")
                }
                .controlSize(.small)
            }
            .padding(.bottom, 12)
        }
        if studio.editable {
            rules(members)
        }
        SettingsGroup("Widgets in this pill") {
            ForEach(Array(members.enumerated()), id: \.element.id) { index, member in
                memberRow(member, index: index, count: members.count, grouping: grouping)
            }
            if members.isEmpty {
                LabeledContent {} label: { Text("No widget of this group shows on this screen.").foregroundStyle(.secondary) }
            }
            if studio.editable {
                LabeledContent { addWidgetMenu(members) } label: {
                    Text("Widgets join at the end of the pill").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        let kept = (studio.provenance.summary.brokenOut[studio.group] ?? []).compactMap { id in studio.look?.widgets.first { $0.id == id } }
        if !kept.isEmpty {
            SettingsGroup("Broken out", detail: studio.themeName.map { "Excluded from \($0)’s \(studio.title)" } ?? "Excluded from \(studio.title)") {
                ForEach(kept) { widget in
                    LabeledContent {
                        Button { editor.rejoin(widget.id) } label: { Label("Rejoin", systemImage: "arrow.uturn.backward") }
                            .controlSize(.small)
                            .help("Let \(studio.name(widget.id)) join \(studio.title) again")
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: widget.content.symbol).frame(width: 22).foregroundStyle(.secondary)
                            Text(studio.name(widget.id)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    // MARK: Rules

    @ViewBuilder private func rules(_ members: [WidgetConfiguration]) -> some View {
        let selectors = studio.definition?.members ?? []
        SettingsGroup("Auto-include rules", detail: "Widgets that match a rule join this pill on their own.") {
            LabeledContent { addRuleMenu(selectors) } label: {
            if selectors.isEmpty {
                Text("No rules: only the widgets you put in it are in this pill.").foregroundStyle(.secondary)
            } else {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(Array(selectors.enumerated()), id: \.offset) { index, selector in
                        RuleChip(title: selector.title(names: studio.names),
                                 count: members.filter { $0.joinedRule == selector }.count,
                                 catchAll: selector.others) {
                            var remaining = selectors
                            remaining.remove(at: index)
                            editor.updateMembers(of: studio.group, to: remaining)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            }
        }
    }

    private func addRuleMenu(_ selectors: [WidgetGroupMember]) -> some View {
        Menu {
            Menu("By widget type") {
                ForEach(Self.types, id: \.type) { entry in
                    Button(entry.name) { add(WidgetGroupMember(type: entry.type, role: nil, id: nil), to: selectors) }
                        .disabled(selectors.contains { $0.type == entry.type && $0.role == nil && $0.id == nil })
                }
            }
            Menu("By presentation role") {
                ForEach(PresentationRole.allCases, id: \.rawValue) { role in
                    Button(friendly(role.rawValue)) { add(WidgetGroupMember(type: nil, role: role, id: nil), to: selectors) }
                        .disabled(selectors.contains { $0.role == role && $0.type == nil && $0.id == nil })
                }
            }
            Menu("By specific widget") {
                ForEach((studio.look?.widgets ?? []).filter { $0.content != .spacer }) { widget in
                    Button(studio.name(widget.id)) { add(WidgetGroupMember(type: nil, role: nil, id: widget.id), to: selectors) }
                        .disabled(selectors.contains { $0.id == widget.id })
                }
            }
            Divider()
            Button("All other widgets") { add(WidgetGroupMember(type: nil, role: nil, id: nil, others: true), to: selectors) }
                .disabled(selectors.contains(where: \.others) || studio.groups.contains { $0.key != studio.group && $0.value.takesOthers })
        } label: {
            Label("Add rule", systemImage: "plus")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .controlSize(.small)
    }

    private func add(_ selector: WidgetGroupMember, to selectors: [WidgetGroupMember]) {
        editor.updateMembers(of: studio.group, to: selectors + [selector])
    }

    /// The built-in widget types a rule can name, by their names in the widget catalog.
    private static let types: [(type: String, name: String)] = {
        var seen = Set<String>()
        return WidgetAddCatalog.builtIns.compactMap { choice in
            guard case let .string(name)? = choice.properties?["type"], let type = WidgetConfiguration.typeName(name),
                  seen.insert(type).inserted else { return nil }
            return (type, choice.name)
        }
    }()

    // MARK: Widgets

    private func memberRow(_ member: WidgetConfiguration, index: Int, count: Int, grouping: WidgetGrouping) -> some View {
        let membership = studio.provenance.memberships[member.id]
        let breaksOut = member.ownGroup == nil
        let blocker = grouping.leaveBlocker(member.id)
        return LabeledContent {
            HStack(spacing: 6) {
                Button { editor.moveInGroup(member.id, by: -1, on: studio.screen) } label: { Image(systemName: "chevron.up") }
                    .disabled(index == 0)
                    .help("Move left in the pill")
                    .accessibilityLabel("Move left")
                Button { editor.moveInGroup(member.id, by: 1, on: studio.screen) } label: { Image(systemName: "chevron.down") }
                    .disabled(index == count - 1)
                    .help("Move right in the pill")
                    .accessibilityLabel("Move right")
                Button(breaksOut ? "Break Out" : "Leave") { editor.leaveGroup(member.id) }
                    .buttonStyle(.bordered)
                    .disabled(blocker != nil || !studio.editable)
                    .help(blocker ?? (breaksOut ? "Keep this widget out of \(studio.title); its rule no longer takes it in"
                                                : "Take this widget out of \(studio.title)"))
            }
            .controlSize(.small)
            .buttonStyle(.borderless)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: member.content.symbol)
                    .font(.system(size: 12))
                    .frame(width: 22, height: 22)
                    .background(SettingsPalette.control, in: RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 1) {
                    Text(studio.name(member.id)).lineLimit(1)
                    Text(membership?.caption ?? (member.ownGroup != nil ? "added by you"
                                                 : member.joinedRule.map { "auto · \($0.code)" } ?? "joined by a rule"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    private func addWidgetMenu(_ members: [WidgetConfiguration]) -> some View {
        let position = members.first?.position
        let candidates = (studio.look?.widgets ?? []).filter { widget in
            widget.enabled && widget.content != .spacer && widget.group != studio.group
        }
        return Menu {
            ForEach(WidgetPlacement.destinations, id: \.self) { from in
                let section = candidates.filter { $0.position == from }
                if !section.isEmpty {
                    Section(from.title) {
                        ForEach(section) { widget in
                            let moves = position.map { $0 != from && studio.definition?.hasPillPerPosition != true } ?? false
                            Button(moves ? "\(studio.name(widget.id)) (moves from \(from.title))" : studio.name(widget.id)) {
                                editor.joinAndPlace(widget.id, group: studio.group, before: nil, on: studio.screen)
                            }
                        }
                    }
                }
            }
        } label: {
            Label("Add widget…", systemImage: "plus")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .controlSize(.small)
        .disabled(candidates.isEmpty)
    }
}

/// A rule of a group's `members`, with how many widgets it brings in and a button to remove it.
private struct RuleChip: View {
    let title: String
    let count: Int
    let catchAll: Bool
    let remove: () -> Void
    @State private var hovering = false

    var body: some View {
        let matching = count > 0
        HStack(spacing: 5) {
            Text(title).lineLimit(1).foregroundStyle(matching ? .primary : .secondary)
            Text("· \(count)")
                .fontWeight(matching ? .semibold : .medium)
                .foregroundStyle(matching ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
                .monospacedDigit()
            Button(action: remove) {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).frame(width: 14, height: 14).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(hovering ? .primary : .secondary)
            .help("Remove this rule")
            .accessibilityLabel("Remove the rule \(title)")
        }
        .font(.system(size: 11.5, weight: .medium))
        .padding(.leading, 9)
        .padding(.trailing, 4)
        .frame(height: 22)
        .background(SettingsPalette.control, in: Capsule())
        .background(Color.accentColor.opacity(matching ? 0.1 : 0), in: Capsule())
        .overlay {
            Capsule().pixelBorder(hovering ? Color.accentColor.opacity(0.6) : matching ? Color.accentColor.opacity(0.35) : SettingsPalette.groupBorder,
                                  style: StrokeStyle(lineWidth: 1, dash: catchAll ? [3, 2] : []))
        }
        .opacity(!matching && !hovering ? 0.75 : 1)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .accessibilityElement(children: .combine)
        .help(count == 0 ? "No widget on this screen matches this rule" : count == 1 ? "1 widget matches this rule" : "\(count) widgets match this rule")
    }
}

// MARK: - Style

/// A look for a pill in one click. A `null` takes back what the theme or an earlier choice set, so each preset sets the
/// text color too.
struct GroupStylePreset: Identifiable {
    let id: String
    let name: String
    let properties: [String: ConfigurationValue]

    /// Theme tiles, then the presets, fill two rows of four.
    static let all: [GroupStylePreset] = [
        .init(id: "soft", name: "Soft Pill", properties: [
            "background": .string("#8080802e"), "foreground": .null, "borderWidth": .number(0), "cornerRadius": .number(14),
            "flare": .null, "paddingHorizontal": .number(6), "paddingVertical": .number(2)]),
        .init(id: "glass", name: "Liquid Glass", properties: [
            "background": .string("#ffffff24"), "foreground": .null, "borderColor": .string("#ffffff45"), "borderWidth": .number(1),
            "cornerRadius": .number(13), "flare": .null, "paddingHorizontal": .number(6)]),
        .init(id: "solid", name: "Solid Capsule", properties: [
            "background": .object(["light": .string("#ffffff"), "dark": .string("#1c1c1e")]), "foreground": .null,
            "borderColor": .object(["light": .string("#0000001a"), "dark": .string("#ffffff1f")]), "borderWidth": .number(1),
            "cornerRadius": .number(14), "flare": .null, "paddingHorizontal": .number(8)]),
        .init(id: "outlined", name: "Outlined", properties: [
            "background": .string("#00000000"), "foreground": .null, "borderColor": .string("#80808066"), "borderWidth": .number(1),
            "cornerRadius": .number(12), "flare": .null, "paddingHorizontal": .number(6)]),
        .init(id: "accent", name: "Accent", properties: [
            "background": .string("@token.accent"), "foreground": .string("@token.accentText"), "borderWidth": .number(0),
            "cornerRadius": .number(14), "flare": .null, "paddingHorizontal": .number(8)]),
        .init(id: "flare", name: "Notch Flare", properties: [
            "background": .string("#000000"), "foreground": .string("#ffffff"), "borderWidth": .number(0), "cornerRadius": .number(10),
            "flare": .number(8), "paddingHorizontal": .number(8)]),
        .init(id: "invisible", name: "Invisible", properties: [
            "background": .string("#00000000"), "foreground": .null, "borderWidth": .number(0), "flare": .null,
            "paddingHorizontal": .number(0), "paddingVertical": .number(0)]),
    ]

    /// Plain colors for the theme colors a theme doesn't define, which a configuration can't name.
    private static let tokenFallbacks: [String: ConfigurationValue] = ["@token.accent": .string("#0a84ff"), "@token.accentText": .string("#ffffff")]

    /// The properties the preset writes under a theme with `tokens`.
    func properties(tokens: [String: ConfigurationValue]) -> [String: ConfigurationValue] {
        properties.mapValues { value in
            guard case let .string(reference) = value, reference.hasPrefix("@token."),
                  tokens[String(reference.dropFirst("@token.".count))] == nil else { return value }
            return Self.tokenFallbacks[reference] ?? value
        }
    }

    /// The preset's look over `base`, for its swatch.
    func style(over base: WidgetStyle, tokens: [String: ConfigurationValue] = [:]) -> WidgetStyle {
        guard case var .object(values) = base.configurationValue else { return base }
        for (key, value) in resolved(tokens) { values[key] = value == .null ? nil : value }
        return (try? ConfigurationValue.object(values).decoded(WidgetStyle.self)) ?? base
    }

    /// Whether `own`, the style the group's page gave the pill, is this look.
    func matches(_ own: [String: ConfigurationValue], tokens: [String: ConfigurationValue] = [:]) -> Bool {
        let own = own.mapValues { (try? substituteConfigurationReferences($0, prefix: "@token.", values: tokens)) ?? $0 }
        return resolved(tokens).allSatisfy { key, value in
            value == .null ? own[key] == nil || own[key] == .null : Self.same(own[key], value)
        }
    }

    private func resolved(_ tokens: [String: ConfigurationValue]) -> [String: ConfigurationValue] {
        properties(tokens: tokens).mapValues { (try? substituteConfigurationReferences($0, prefix: "@token.", values: tokens)) ?? $0 }
    }

    private static func same(_ value: ConfigurationValue?, _ other: ConfigurationValue) -> Bool {
        switch (value, other) {
        case let (.number(a)?, .number(b)): return abs(a - b) < 0.001
        // An unset border width or padding draws as 0.
        case (nil, .number(0)): return true
        case let (value?, other):
            // `#000000`, `#000000ff` and a light and dark pair of the same color are one color.
            if let color = try? value.decoded(HexColor.self), let otherColor = try? other.decoded(HexColor.self) { return color == otherColor }
            return value == other
        default: return false
        }
    }
}

private struct GroupStyleTab: View {
    @Bindable var editor: ConfigurationEditor
    let studio: GroupStudio

    private var store: BarStore { editor.store }

    var body: some View {
        let group = studio.group
        let values: [String: ConfigurationValue] = if case let .object(properties)? = studio.definition?.style.configurationValue { properties } else { [:] }
        GroupAnatomy(store: store, studio: studio)
            .padding(.bottom, 14)
        if studio.editable {
            let own = studio.ownStyle
            let tokens = studio.tokens
            SettingsGroup("Presets", reset: own.isEmpty ? nil : { resetStyle() }) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                    PresetTile(name: "Theme Default", style: studio.themeDefaultStyle, glass: glass, selected: own.isEmpty,
                               hint: own.isEmpty ? "This pill has the look the theme and Groups in Appearance give it"
                                   : "Take back the look you gave this pill") { if !own.isEmpty { resetStyle() } }
                    ForEach(GroupStylePreset.all) { preset in
                        PresetTile(name: preset.name, style: preset.style(over: studio.style, tokens: tokens), glass: glass,
                                   selected: !own.isEmpty && preset.matches(own, tokens: tokens),
                                   hint: "Give this pill the \(preset.name) look") { apply(preset, tokens: tokens) }
                    }
                }
                .padding(10)
            }
            let style = StyleFields(store: store, path: "groups.\(group).style", defaultsPath: "groupDefaults", values: values,
                                    set: { editor.changeLook(ConfigurationEdit(action: .groups, properties: [group: .object(["style": .object($0)])])) },
                                    unset: { editor.changeLook(ConfigurationEdit(action: .unset, properties: ["groups": .object([group: .object(["style": .object($0)])])])) })
            GroupsLookSection(editor: editor, style: style, flared: studio.definition?.style.flare != nil,
                              spacing: studio.look?.bar.spacing ?? 0, title: "Style")
        }
    }

    private var glass: GlassSettings { studio.look?.bar.glass ?? GlassSettings() }

    private func apply(_ preset: GroupStylePreset, tokens: [String: ConfigurationValue]) {
        editor.changeLook(ConfigurationEdit(action: .groups, properties: [studio.group: .object(["style": .object(preset.properties(tokens: tokens))])]))
    }

    private func resetStyle() {
        editor.changeLook(ConfigurationEdit(action: .unset, properties: ["groups": .object([studio.group: .object(["style": .null])])]))
    }
}

/// A preset's swatch and name, as a button.
private struct PresetTile: View {
    let name: String
    let style: WidgetStyle
    let glass: GlassSettings
    let selected: Bool
    let hint: String
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var dashColor: Color {
        if let foreground = style.foreground { return foreground.color.opacity(0.85) }
        if let fill = style.background?.firstColor {
            let rgba = colorScheme == .dark ? fill.dark : fill.light
            if Double(rgba & 0xff) / 255 > 0.45, luminance(rgba) > 0.45 { return .black.opacity(0.45) }
        }
        return .white.opacity(0.85)
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    // The slate of the sample bar, so light, dark and clear pills all show.
                    LinearGradient(colors: [Color(red: 0.45, green: 0.5, blue: 0.58), Color(red: 0.34, green: 0.38, blue: 0.46)],
                                   startPoint: .top, endPoint: .bottom)
                    MiniPillSwatch(style: style, glass: glass, width: 60, height: 22)
                        .overlay {
                            HStack(spacing: 4) {
                                ForEach(0..<2, id: \.self) { _ in Capsule().fill(dashColor).frame(width: 16, height: 5) }
                            }
                        }
                }
                .frame(height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                Text(name).font(.system(size: 11, weight: selected ? .semibold : .regular)).lineLimit(1)
            }
            .padding(6)
            .background(selected ? Color.accentColor.opacity(0.12) : hovering ? SettingsPalette.control : .clear, in: RoundedRectangle(cornerRadius: 9))
            .overlay {
                RoundedRectangle(cornerRadius: 9).pixelBorder(selected ? Color.accentColor : SettingsPalette.groupBorder, width: selected ? 1.5 : 1)
            }
            .scaleEffect(hovering && !reduceMotion ? 1.02 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.18), value: hovering)
        .help(hint)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The pill with its real widgets, enlarged over the sample wallpaper, and the numbers that shape it.
private struct GroupAnatomy: View {
    let store: BarStore
    let studio: GroupStudio

    var body: some View {
        let style = studio.style
        VStack(spacing: 0) {
            ZStack {
                SampleWallpaper()
                if let look = studio.look, let unit = BarUnit.make(widgets: studio.members, groups: studio.groups).first {
                    BarUnitView(unit: unit, config: look, store: store, display: studio.screen.display.id)
                        .fixedSize()
                        .frame(height: look.bar.height)
                        .scaleEffect(1.25)
                        .environment(\.barPreview, true)
                        .environment(\.screenKind, studio.screen)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                } else {
                    Text("No widget of this group shows on this screen.").font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(height: 84)
            .frame(maxWidth: .infinity)
            .clipped()
            Text(readout(style))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 24)
                .background(SettingsPalette.group)
                .overlay(alignment: .top) { Rectangle().fill(SettingsPalette.groupBorder).frame(height: 1) }
                .accessibilityLabel(readout(style))
        }
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).pixelBorder(SettingsPalette.groupBorder))
    }

    private func readout(_ style: WidgetStyle) -> String {
        func number(_ value: Double?) -> String { value.map { $0.formatted(.number.precision(.fractionLength(0...1))) } ?? "0" }
        var parts = ["corners \(number(style.cornerRadius))",
                     "padding \(number(style.paddingHorizontal)) × \(number(style.paddingVertical))"]
        if let width = style.borderWidth, width > 0 { parts.append("border \(number(width)) pt") }
        if let flare = style.flare { parts.append("flare \(number(flare))") }
        if let spacing = style.spacing { parts.append("spacing \(number(spacing))") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Behavior

private struct GroupBehaviorTab: View {
    @Bindable var editor: ConfigurationEditor
    let studio: GroupStudio

    private var store: BarStore { editor.store }

    var body: some View {
        let members = studio.members
        let unit = BarUnit.make(widgets: members, groups: studio.groups).first
        SettingsGroup("Placement") {
            if studio.definition?.hasPillPerPosition == true {
                SettingRow(title: "Position", hint: "This group draws a pill in each position its widgets are in. Move its widgets to move them.") {}
            } else if let first = members.first {
                SettingRow(title: "Position", hint: "Or drag the pill’s handle on the bar above") {
                    SettingsSegments(selection: Binding(get: { first.position }, set: { position in
                        guard position != first.position else { return }
                        do { try WidgetSetup(store: store).move(first.id, to: position, on: studio.screen) }
                        catch { editor.error = errorMessage(error) }
                    }), options: WidgetPlacement.destinations.map { ($0, $0.title) }, stretches: false)
                        .fixedSize()
                        .disabled(!studio.editable)
                }
            }
            if let unit {
                SettingRow(title: "When the bar is full",
                           hint: !unit.canOverflow ? "The pill stays on the bar, since one of its widgets sets overflow to never."
                               : unit.priority == 0 ? "The pill moves behind ⋯ as one, with the other widgets of priority 0."
                               : "The pill moves behind ⋯ as one, with its highest widget priority, \(unit.priority): lower ones go first.") {}
            }
        }
        SettingsGroup("Scope") {
            switch studio.source {
            case .user?, nil:
                SettingRow(title: "Every theme", hint: "Your group shows under whichever theme you choose; each theme can give it its own look.") {}
            case .theme?, .themeCatchAll?:
                SettingRow(title: "Only under \(studio.themeName ?? "this theme")",
                           hint: "Another theme may group these widgets differently. Keep Across Themes copies it to your bar, so every theme shows it.") {
                    Button("Keep Across Themes") { editor.adopt(studio.group) }.controlSize(.small)
                }
            case let .screenTheme(screen, _, name)?:
                SettingRow(title: "Only on \(screen.phrase)", hint: "\(name), the theme of \(screen.phrase), defines it.") {}
            case let .profile(name, file)?:
                SettingRow(title: "Only with the profile “\(name)”", hint: "\(URL(filePath: file).lastPathComponent) defines it.") {}
            }
        }
        let blocker = WidgetGrouping(store: store).ungroupBlocker(studio.group)
        SettingsGroup("Ungroup") {
            SettingRow(title: "Take every widget out", hint: blocker ?? (studio.origin.isTheme
                ? "Its widgets stay where they are. \(studio.themeName ?? "The theme") then leaves them out of this pill."
                : "Its widgets stay where they are on the bar.")) {
                Button("Ungroup") { editor.ungroup(studio.group) }
                    .controlSize(.small)
                    .disabled(blocker != nil)
            }
        }
    }
}
