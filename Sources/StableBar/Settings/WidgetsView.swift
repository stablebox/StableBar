import AppKit
import SwiftUI

extension WidgetConfiguration {
    /// Whether `transition` changes anything: workspaces and spacers draw their own views, which
    /// have no text or symbols to transition, unless they have a `layout` or `overlay`.
    var drawsTransitions: Bool {
        !content.drawsOwnView || layout != nil || hoverLayout != nil || overlay != nil
    }
}

extension WidgetContent {
    var drawsOwnView: Bool {
        switch self {
        case .workspaces, .appMenu, .appleMenu, .stableBar, .spacer: true
        default: false
        }
    }

    var symbol: String {
        switch self {
        case .spacer: "arrow.left.and.right"
        case let .provider(name): DataSourceRegistry.builtIn[name]?.symbol ?? "gauge.with.dots.needle.33percent"
        case .workspaces: "rectangle.3.group"
        case .activeApp: "macwindow"
        case .appMenu: "menubar.rectangle"
        case .appleMenu: "apple.logo"
        case .controlCenter: "switch.2"
        case .stableBar: "gearshape"
        case .menuBarItems: "square.grid.2x2"
        case .quickToggles: "slider.horizontal.3"
        case .clock: "clock"
        case .text: "textformat"
        case .script: "terminal"
        case .dockedApp: "menubar.dock.rectangle"
        case .contextualHUD: "rectangle.split.3x1"
        case .dropShelf: "tray"
        case .agents: "sparkles"
        }
    }
}

struct WidgetsView: View {
    @Bindable var editor: ConfigurationEditor
    @State private var setup: WidgetSetup
    @State private var dragSession = WidgetDragSession()
    @State private var drag = GroupDragController()
    @State private var adding: WidgetAddPopoverModel?
    @State private var addingAt: WidgetPosition?
    @State private var sharing: ScreenSetup?
    @State private var scrollPositions: [String: String] = [:]
    @State private var collapsedGroups: Set<String> = []
    /// The widgets ⌘- or ⇧-clicked together, to group them.
    @State private var selection: Set<String> = []
    @State private var optionHeld = false
    @State private var provenanceCache = GroupProvenanceCache()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(editor: ConfigurationEditor) {
        self.editor = editor
        _setup = State(initialValue: WidgetSetup(store: editor.store))
    }

    private var store: BarStore { editor.store }
    private var widgets: [WidgetConfiguration] { store.configuration?.onScreen(screen).widgets ?? [] }
    private var groups: [String: WidgetGroupConfiguration] { store.configuration?.onScreen(screen).groups ?? [:] }
    private var kinds: [ScreenKind] { ScreenKind.allCases.filter { store.configurationStore.screenSetup?.kinds.contains($0) == true } }
    private var screen: ScreenKind { kinds.contains(editor.barScreen) ? editor.barScreen : kinds.first ?? editor.barScreen }
    private var selectedWidget: String? { editor.barItem == .widget ? editor.selectedID : nil }
    private var selectedGroup: String? { editor.barItem == .group ? editor.selectedGroup : nil }
    /// X-Ray shows while its button is on, or while ⌥ is held with value sources showing.
    private var showsXRay: Bool { editor.xray || (editor.showsValueSources && optionHeld) }
    private var springy: Animation { reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.78) }

    var body: some View {
        let names = WidgetDisplayName.names(for: widgets, packageNames: store.widgetPackageNames, providers: store.configuration?.providers ?? [:])
        let provenance = provenanceCache.provenance(of: store)
        let displays = NSScreen.screens.map(BarDisplay.init)
        let shown = widgets.filter { $0.enabled && screen.shows($0.display, among: displays, activeID: store.appWatcher.activeDisplayID) }
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                ScreenBand(editor: editor, kinds: kinds, screen: screen) { sharing = $0 }
                    .padding(.top, 12)
                    .padding(.bottom, 2)
                stageToolbar(names, shown: shown, provenance: provenance)
                BarPreview(store: store, kind: screen, names: names, selection: selection, selected: selectedWidget, selectedGroup: selectedGroup,
                           provenance: provenance, xray: showsXRay, session: dragSession, drag: drag, click: click,
                           rename: { editor.startRenaming($0) }, subject: subject, perform: perform,
                           groupSelection: groupSelection, clearSelection: { selection = [] })
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
            .background(SettingsPalette.stage)
            .animation(springy, value: provenance.summary)
            HStack(spacing: 0) {
                list(names, shown: shown, provenance: provenance)
                    .frame(width: 248)
                    .background(SettingsPalette.sidebar)
                Divider()
                BarInspector(editor: editor, screen: screen, kinds: kinds, names: names, provenance: provenance, source: source,
                             useSharedBar: { sharing = $0 }, remove: remove, scrollPositions: $scrollPositions)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay(alignment: .top) { Divider() }
        }
        .background {
            Button("Group Selected Widgets") { groupSelection() }
                .keyboardShortcut("g", modifiers: .command)
                .hidden()
            Button("Ungroup") { if let selectedGroup { editor.ungroup(selectedGroup) } }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .hidden()
        }
        .modifier(OptionKeyWatch(held: $optionHeld))
        .task { await setup.load() }
        .onChange(of: editor.searchTarget, initial: true) { showSearchTarget() }
        .onChange(of: dragSession.active) { if dragSession.active == nil { drag.cancel() } }
        .onChange(of: widgets.map(\.id)) {
            let ids = Set(widgets.map(\.id))
            if !selection.isSubset(of: ids) { selection.formIntersection(ids) }
        }
        .onChange(of: editor.barItem) { if editor.barItem != .widget, !selection.isEmpty { selection = [] } }
        .confirmationDialog("Use the shared bar for \(sharing?.title.lowercased() ?? "")?", isPresented: Binding(
            get: { sharing != nil }, set: { if !$0 { sharing = nil } }), presenting: sharing) { setup in
            Button("Use Shared Bar") {
                do { try store.configurationStore.useSharedBar(for: setup) }
                catch { editor.error = errorMessage(error) }
            }
        } message: { _ in
            Text("Its own bar moves to the Trash.")
        }
    }

    // MARK: - Stage

    private func stageToolbar(_ names: [String: String], shown: [WidgetConfiguration], provenance: GroupProvenance) -> some View {
        let themed = editor.editingProfile == nil && (provenance.summary.definesMembers || provenance.summary.paused)
        return HStack(spacing: 8) {
            if themed {
                ThemeGroupingToolbar(editor: editor, provenance: provenance, names: names, groups: groups,
                                     count: provenance.themeGroupCount(in: shown))
                    .transition(.opacity)
            }
            if showsXRay {
                StageLegend().fixedSize()
            } else if selection.count >= 2 {
                Text("\(selection.count) selected · ⌘G to group")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if !themed {
                Text("Drag widgets together to group them. ⌘-click to select several.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            GroupingHelpButton()
            Toggle(isOn: $editor.xray.animation(.easeOut(duration: 0.15))) {
                Label("X-Ray", systemImage: "viewfinder")
            }
            .toggleStyle(.button)
            .help(editor.showsValueSources ? "Show where each pill comes from and why each widget is in it. Hold ⌥ to peek."
                  : "Show where each pill comes from and why each widget is in it")
            newGroupControl(names)
        }
        .controlSize(.small)
    }

    /// New Group groups the selected widgets, or the selected widget, or asks which widget to start with.
    @ViewBuilder private func newGroupControl(_ names: [String: String]) -> some View {
        let ids = groupCandidates
        if ids.isEmpty {
            Menu {
                let standalone = widgets.filter { $0.group == nil && $0.content != .spacer && $0.enabled }
                ForEach(WidgetPlacement.destinations, id: \.self) { position in
                    let section = standalone.filter { $0.position == position }
                    if !section.isEmpty {
                        Section(position.title) {
                            ForEach(section) { widget in
                                Button(names[widget.id] ?? widget.id) { editor.createGroup(with: [widget.id]) }
                            }
                        }
                    }
                }
            } label: {
                Label("New Group", systemImage: "plus.rectangle.on.rectangle")
            }
            .fixedSize()
            .help("Start a group with a widget, then drag others onto it")
        } else {
            Button { groupSelection() } label: { Label("New Group", systemImage: "plus.rectangle.on.rectangle") }
                .help(ids.count > 1 ? "Group the \(ids.count) selected widgets (⌘G)" : "Start a group with the selected widget (⌘G)")
        }
    }

    /// What New Group and ⌘G group: the widgets picked together, or the selected widget outside any group, in bar order.
    private var groupCandidates: [String] {
        let picked = selection.count >= 2 ? selection : Set([selectedWidget].compactMap { $0 })
        return widgets.filter { picked.contains($0.id) && $0.content != .spacer && (picked.count > 1 || $0.group == nil) }.map(\.id)
    }

    private func groupSelection() {
        let ids = groupCandidates
        guard !ids.isEmpty else { return }
        editor.createGroup(with: ids)
        if editor.error == nil { selection = [] }
    }

    private func click(_ click: BarStageClick) {
        switch click {
        case let .widget(id, extending): select(id, extending: extending)
        case let .group(group): selectGroup(group)
        case .bar:
            selection = []
            select(.bar)
        }
    }

    private func subject(_ payload: WidgetDragSession.Payload) -> GroupDragStateMachine.Subject? {
        GroupDragStateMachine.Subject(payload, widgets: widgets)
    }

    private func perform(_ action: GroupDragStateMachine.DropAction, _ subject: GroupDragStateMachine.Subject) {
        editor.finishEditing()
        withAnimation(springy) { editor.perform(action, subject: subject, on: screen) }
    }

    // MARK: - List

    private func list(_ names: [String: String], shown: [WidgetConfiguration], provenance: GroupProvenance) -> some View {
        let hidden = widgets.filter { widget in !shown.contains { $0.id == widget.id } }
        let positions = WidgetPlacement.positions(widgets: widgets, hasNotchedDisplay: NSScreen.screens.contains { $0.auxiliaryTopLeftArea != nil })
        let changed = profileWidgets
        let grouping = WidgetGrouping(store: store)
        return VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ListRow(selected: editor.barItem == .bar) { _ in
                            WidgetRowLabel(symbol: "display.2", name: "Screens", subtitle: "Shared or per-screen bar", selected: editor.barItem == .bar)
                        }
                        .onTapGesture { select(.bar) }
                        .accessibilityAddTraits(.isButton)
                        ForEach(positions, id: \.self) { position in
                            let section = shown.filter { $0.position == position }
                            HStack(alignment: .bottom, spacing: 0) {
                                ListTitle(position.title)
                                Spacer(minLength: 0)
                                Button { openAdd(at: position) } label: {
                                    Image(systemName: "plus").font(.system(size: 11, weight: .medium)).frame(width: 20, height: 20).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .help("Add a widget to \(position.title)")
                                .accessibilityLabel("Add a widget to \(position.title)")
                                .popover(isPresented: addPopover(shown: addingAt == position), arrowEdge: .trailing) { addPopoverContent }
                            }
                            ForEach(BarUnit.make(widgets: section, groups: groups)) { unit in
                                if let group = unit.widgets[0].group {
                                    groupCard(group, unit: unit, position: position, listed: shown, names: names, provenance: provenance,
                                              grouping: grouping, changed: changed)
                                } else {
                                    widgetRow(unit.widgets[0], name: names[unit.widgets[0].id] ?? unit.widgets[0].id, position: position,
                                              listed: shown, changed: changed.contains(unit.widgets[0].id), names: names, grouping: grouping)
                                }
                            }
                            WidgetDragRow(session: dragSession, widgetID: nil, name: "", insertionKey: dropKey(position),
                                          select: { if section.isEmpty { openAdd(at: position) } },
                                          drop: { payload, _ in drop(payload, on: .end(position), onto: false) }) {
                                Text(section.isEmpty ? "Add or drop widgets here" : "")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                                    .padding(.horizontal, 8)
                                    .frame(maxWidth: .infinity, minHeight: section.isEmpty ? 26 : 6, alignment: .leading)
                                    .overlay {
                                        if section.isEmpty {
                                            RoundedRectangle(cornerRadius: 7).pixelBorder(SettingsPalette.groupBorder, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                        }
                                    }
                                    .padding(.vertical, section.isEmpty ? 2 : 0)
                            }
                            .overlay(alignment: .top) { insertionLine(dropKey(position)) }
                            .accessibilityHidden(!section.isEmpty)
                        }
                        if !hidden.isEmpty {
                            ListTitle("Not on this screen · \(hidden.count)")
                            ForEach(hidden) { widget in
                                let selected = selectedWidget == widget.id
                                let name = names[widget.id] ?? widget.id
                                let subtitle = store.screensTitle(for: widget)
                                ListRow(selected: selected, dimmed: true,
                                        eye: ("eye.slash", "Show on this screen", { editor.setWidget(widget, shown: true, on: screen) })) { _ in
                                    WidgetRowLabel(symbol: widget.content.symbol, name: name, subtitle: subtitle,
                                                   selected: selected, dimmed: true, changed: changed.contains(widget.id), lineLimit: 2)
                                        .help("\(name) — \(subtitle)")
                                }
                                .onTapGesture { select(widget.id, extending: false) }
                                .contextMenu { screensAndRemove(widget) }
                                .accessibilityElement(children: .combine)
                                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
                    .padding(.bottom, 10)
                    .animation(springy, value: collapsedGroups)
                }
                .onChange(of: selectedWidget, initial: true) {
                    guard let selectedWidget else { return }
                    if let group = widgets.first(where: { $0.id == selectedWidget })?.group, collapsedGroups.remove(group) != nil {
                        // The widget's row exists only once the expanded group draws.
                        DispatchQueue.main.async { proxy.scrollTo(selectedWidget) }
                    } else {
                        proxy.scrollTo(selectedWidget)
                    }
                }
                .onChange(of: selectedGroup, initial: true) {
                    if let selectedGroup, let unit = BarUnit.make(widgets: shown, groups: groups)
                        .first(where: { $0.widgets[0].group == selectedGroup }) {
                        proxy.scrollTo(unit.id)
                    }
                }
            }
            Divider()
            footer(names)
                .background {
                    Button("Move up") { if let selectedWidget { moveBy(-1, id: selectedWidget, listed: shown) } }
                        .keyboardShortcut(.upArrow, modifiers: [.option, .command])
                        .hidden()
                    Button("Move down") { if let selectedWidget { moveBy(1, id: selectedWidget, listed: shown) } }
                        .keyboardShortcut(.downArrow, modifiers: [.option, .command])
                        .hidden()
                }
        }
    }

    private func footer(_ names: [String: String]) -> some View {
        HStack(spacing: 6) {
            Button { openAdd() } label: { Label("Add widget", systemImage: "plus") }
                .fixedSize()
                .popover(isPresented: addPopover(shown: addingAt == nil), arrowEdge: .top) { addPopoverContent }
            let candidates = groupCandidates
            Group {
                if selection.count >= 2 {
                    Button { groupSelection() } label: { Label("Group", systemImage: "plus.rectangle.on.rectangle") }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button { groupSelection() } label: { Label("Group", systemImage: "plus.rectangle.on.rectangle") }
                }
            }
            .fixedSize()
            .disabled(candidates.isEmpty)
            .help(candidates.isEmpty ? "Select a widget outside any group, or ⌘-click several, to group them"
                  : candidates.count > 1 ? "Group the \(candidates.count) selected widgets (⌘G)" : "Start a group with the selected widget (⌘G)")
            Spacer(minLength: 0)
            let removing = widgets.first { $0.id == selectedWidget }
            Button { if let removing { remove(removing.id) } } label: {
                Image(systemName: "minus").frame(width: 14)
            }
            .disabled(removing.map { !editor.canRemove($0) } ?? true)
            .help(removing.map(removeHelp) ?? "Select a widget to remove it")
            .accessibilityLabel("Remove")
        }
        .padding(8)
    }

    // MARK: - Group cards

    private func groupCard(_ group: String, unit: BarUnit, position: WidgetPosition, listed: [WidgetConfiguration], names: [String: String],
                           provenance: GroupProvenance, grouping: WidgetGrouping, changed: Set<String>) -> some View {
        let origin = GroupOrigin(provenance.groups[group])
        let selected = selectedGroup == group
        let collapsed = collapsedGroups.contains(group)
        let first = unit.widgets[0]
        let title = WidgetGroupConfiguration.title(of: group, in: groups)
        let key = dropKey(position, before: first.id)
        let targeted = dragSession.insertion == WidgetDragRowView.ontoKey(key)
        let ghosts = (provenance.summary.brokenOut[group] ?? []).compactMap { id in
            listed.first { $0.id == id && $0.position == position }
        }
        let editable = grouping.groups[group] != nil
        let shape = RoundedRectangle(cornerRadius: 10)
        return VStack(alignment: .leading, spacing: 0) {
            WidgetDragRow(session: dragSession, widgetID: first.id, groupID: group, name: title, insertionKey: key,
                          select: { selectGroup(group) },
                          acceptsOnto: { payload in payload.groupID.map { $0 != group } ?? (widgets.first { $0.id == payload.widgetID }?.group != group) },
                          drop: { payload, onto in drop(payload, on: .group(group, position: position, first: first.id), onto: onto) },
                          doubleClick: editable ? { editor.startRenaming(group) } : nil) {
                GroupCardHeader(title: title, collapsedCount: collapsed ? unit.widgets.count : nil, origin: origin,
                                selected: selected, targeted: targeted)
            }
            .help("\(title) — \(origin.explanation)")
            .overlay(alignment: .leading) {
                Button { toggle(group) } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(collapsed ? 0 : 90))
                        .frame(width: 22, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
                .help(collapsed ? "Show the group's widgets" : "Hide the group's widgets")
                .accessibilityHidden(true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(title) group, \(origin.explanation)")
            .accessibilityValue(unit.widgets.count == 1 ? "1 widget" : "\(unit.widgets.count) widgets")
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { selectGroup(group) }
            .accessibilityAction(named: Text(collapsed ? "Show widgets" : "Hide widgets")) { toggle(group) }
            .accessibilityAction(named: Text("Move up")) { moveBy(-1, id: first.id, listed: listed) }
            .accessibilityAction(named: Text("Move down")) { moveBy(1, id: first.id, listed: listed) }
            .contextMenu { groupMenu(group, first: first, listed: listed, grouping: grouping, provenance: provenance) }
            if !collapsed {
                VStack(spacing: 0) {
                    Divider().padding(.horizontal, 7).padding(.bottom, 3)
                    ForEach(unit.widgets) { widget in
                        memberRow(widget, group: group, title: title, name: names[widget.id] ?? widget.id, position: position, listed: listed,
                                  changed: changed.contains(widget.id), names: names, provenance: provenance, grouping: grouping)
                    }
                    ForEach(ghosts) { widget in
                        ghostRow(widget, group: group, title: title, name: names[widget.id] ?? widget.id)
                    }
                }
                .padding(.top, 1)
                .transition(.opacity)
            }
        }
        .padding(3)
        .background(SettingsPalette.group, in: shape)
        .overlay {
            shape.pixelBorder(targeted || selected ? Color.accentColor : SettingsPalette.groupBorder,
                              width: targeted || selected ? 1.5 : 0.5)
        }
        .shadow(color: Color.accentColor.opacity(targeted ? 0.35 : 0), radius: 6)
        .scaleEffect(targeted && !reduceMotion ? 1.015 : 1)
        .animation(springy, value: targeted)
        .overlay(alignment: .top) { insertionLine(key).offset(y: -2) }
        .padding(.vertical, 3)
        .id(unit.id)
    }

    @ViewBuilder private func groupMenu(_ group: String, first: WidgetConfiguration, listed: [WidgetConfiguration], grouping: WidgetGrouping,
                                        provenance: GroupProvenance) -> some View {
        Button("Move up") { moveBy(-1, id: first.id, listed: listed) }
        Button("Move down") { moveBy(1, id: first.id, listed: listed) }
        Menu("Move to") {
            ForEach(WidgetPlacement.destinations, id: \.self) { target in
                Button(target.title) { move(first.id, to: target) }
            }
        }
        Divider()
        Button("Rename…") { editor.startRenaming(group) }
            .disabled(grouping.groups[group] == nil)
        if provenance.groups[group]?.isTheme == true {
            Button("Keep Across Themes") { editor.adopt(group) }
        }
        Button("Ungroup") { editor.ungroup(group) }
            .disabled(grouping.ungroupBlocker(group) != nil)
    }

    private func memberRow(_ widget: WidgetConfiguration, group: String, title: String, name: String, position: WidgetPosition,
                           listed: [WidgetConfiguration], changed: Bool, names: [String: String], provenance: GroupProvenance,
                           grouping: WidgetGrouping) -> some View {
        let selected = selectedWidget == widget.id
        let picked = selection.contains(widget.id)
        let membership = provenance.memberships[widget.id]
        let subtitle = membership?.caption ?? store.screensTitle(for: widget)
        let detail = changed ? "\(subtitle) · Changed by this profile" : subtitle
        let key = "member:" + position.rawValue + "/" + widget.id
        let breaksOut = widget.ownGroup == nil
        let blocker = grouping.leaveBlocker(widget.id)
        return ListRow(selected: selected, picked: picked, pinned: membership == .themePinned(group: group),
                       eye: ("eye", "Hide on this screen", { editor.setWidget(widget, shown: false, on: screen) })) { hovering in
            HStack(spacing: 0) {
                WidgetDragRow(session: dragSession, widgetID: widget.id, name: name, insertionKey: key,
                              select: { select(widget.id) },
                              drop: { payload, _ in drop(payload, on: .member(widget.id, group: group, position: position), onto: false) }) {
                    WidgetRowLabel(symbol: widget.content.symbol, name: name, subtitle: subtitle, selected: selected,
                                   showsGrip: hovering, changed: changed, lineLimit: 2, compact: true)
                }
                .help("\(name) — \(detail)")
                .accessibilityElement(children: .combine)
                .accessibilityLabel(name)
                .accessibilityValue(detail)
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { select(widget.id, extending: false) }
                .accessibilityAction(named: Text(breaksOut ? "Break out of \(title)" : "Leave \(title)")) { editor.leaveGroup(widget.id) }
                .accessibilityAction(named: Text("Move up")) { editor.moveInGroup(widget.id, by: -1, on: screen) }
                .accessibilityAction(named: Text("Move down")) { editor.moveInGroup(widget.id, by: 1, on: screen) }
                Button { withAnimation(springy) { editor.leaveGroup(widget.id) } } label: {
                    Image(systemName: breaksOut ? "arrow.up.right" : "rectangle.portrait.and.arrow.right")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(selected ? .white : .secondary)
                .opacity(hovering ? 0.85 : 0)
                .disabled(blocker != nil)
                .help(blocker ?? (breaksOut ? "Break out of \(title)" : "Leave \(title)"))
                .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .top) { insertionLine(key) }
        .id(widget.id)
        .contextMenu {
            Button("Move up in \(title)") { editor.moveInGroup(widget.id, by: -1, on: screen) }
            Button("Move down in \(title)") { editor.moveInGroup(widget.id, by: 1, on: screen) }
            Divider()
            Button("Edit Group “\(title)”") { selectGroup(group) }
            Button(breaksOut ? "Break Out of Group" : "Leave Group") { editor.leaveGroup(widget.id) }
                .disabled(!grouping.canLeave(widget.id))
            Divider()
            screensAndRemove(widget)
        }
    }

    /// A widget kept out of the group whose rule would take it, with Rejoin.
    private func ghostRow(_ widget: WidgetConfiguration, group: String, title: String, name: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7)
        return HStack(spacing: 8) {
            Image(systemName: widget.content.symbol)
                .font(.system(size: 11))
                .frame(width: 22, height: 20)
                .opacity(0.5)
            Text("\(name) · broken out")
                .font(.system(size: 11.5))
                .italic()
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button { withAnimation(springy) { editor.rejoin(widget.id) } } label: {
                Image(systemName: "arrow.uturn.backward").font(.system(size: 10.5, weight: .semibold)).frame(width: 22, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .help("Rejoin \(title)")
            .accessibilityLabel("Rejoin \(title)")
        }
        .padding(.leading, 22)
        .padding(.trailing, 6)
        .frame(height: 28)
        .background(SettingsPalette.control.opacity(0.6), in: shape)
        .overlay(shape.pixelBorder(SettingsPalette.groupBorder, style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
        .contentShape(shape)
        .onTapGesture { select(widget.id, extending: false) }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: Text("Rejoin \(title)")) { editor.rejoin(widget.id) }
    }

    /// Collapsing the group of the selected widget selects the group, so selecting the widget again expands it.
    private func toggle(_ group: String) {
        guard collapsedGroups.remove(group) == nil else { return }
        collapsedGroups.insert(group)
        if widgets.first(where: { $0.id == selectedWidget })?.group == group { editor.showGroup(group, on: screen) }
    }

    private func widgetRow(_ widget: WidgetConfiguration, name: String, position: WidgetPosition, listed: [WidgetConfiguration], changed: Bool,
                           names: [String: String], grouping: WidgetGrouping) -> some View {
        let selected = selectedWidget == widget.id
        let picked = selection.contains(widget.id)
        let subtitle = store.screensTitle(for: widget)
        let key = dropKey(position, before: widget.id)
        let fusing = dragSession.insertion == WidgetDragRowView.ontoKey(key)
        return ListRow(selected: selected, picked: picked, eye: ("eye", "Hide on this screen", { editor.setWidget(widget, shown: false, on: screen) })) { hovering in
            WidgetDragRow(session: dragSession, widgetID: widget.id, name: name, insertionKey: key,
                          select: { select(widget.id) },
                          acceptsOnto: { payload in payload.groupID == nil && payload.widgetID != widget.id && widget.content != .spacer },
                          drop: { payload, onto in drop(payload, on: .standalone(widget.id, position: position), onto: onto) }) {
                WidgetRowLabel(symbol: widget.content.symbol, name: name, subtitle: subtitle, selected: selected,
                               showsGrip: hovering, changed: changed, lineLimit: 2)
            }
            .help("\(name) — \(subtitle)")
            .accessibilityElement(children: .combine)
            .accessibilityLabel(name)
            .accessibilityValue(subtitle)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { select(widget.id, extending: false) }
            .accessibilityAction(named: Text("Move up")) { moveBy(-1, id: widget.id, listed: listed) }
            .accessibilityAction(named: Text("Move down")) { moveBy(1, id: widget.id, listed: listed) }
        }
        .overlay {
            // Dropping a widget on the middle of this one starts a group of the two.
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.accentColor.opacity(fusing ? 0.1 : 0))
                .overlay(RoundedRectangle(cornerRadius: 8).pixelBorder(Color.accentColor.opacity(fusing ? 1 : 0), width: 2))
                .overlay(alignment: .trailing) {
                    Text("+ Group")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .frame(height: 16)
                        .background(Color.accentColor, in: Capsule())
                        .padding(.trailing, 28)
                        .opacity(fusing ? 1 : 0)
                        .scaleEffect(fusing || reduceMotion ? 1 : 0.8)
                }
                .padding(-1)
                .allowsHitTesting(false)
                .animation(springy, value: fusing)
        }
        .overlay(alignment: .top) { insertionLine(key) }
        .id(widget.id)
        .contextMenu {
            Button("Move up") { moveBy(-1, id: widget.id, listed: listed) }
            Button("Move down") { moveBy(1, id: widget.id, listed: listed) }
            Menu("Move to") {
                ForEach(WidgetPlacement.destinations, id: \.self) { target in
                    Button(target.title) { move(widget.id, to: target) }
                }
            }
            Divider()
            let choices = grouping.choices(for: widget.id, among: listed, groups: groups)
            ForEach(choices, id: \.self) { choice in
                Button(choice.title(names: names, groups: groups)) { editor.group(widget.id, choice) }
            }
            if !choices.isEmpty { Divider() }
            screensAndRemove(widget)
        }
    }

    private func insertionLine(_ key: String) -> some View {
        Capsule().fill(Color.accentColor).frame(height: 2).opacity(dragSession.insertion == key ? 1 : 0).allowsHitTesting(false)
    }

    @ViewBuilder private func screensAndRemove(_ widget: WidgetConfiguration) -> some View {
        Menu("Shows on") {
            WidgetScreensMenu(store: store, widget: widget, screen: screen) { editor.set($0, for: widget.id) }
        }
        Divider()
        Button("Remove from bar", role: .destructive) { remove(widget.id) }
            .disabled(!editor.canRemove(widget))
    }

    private func removeHelp(_ widget: WidgetConfiguration) -> String {
        guard !editor.canRemove(widget), let origin = store.origins["widgets.\(widget.id).id"] else { return "Remove the selected widget from this bar" }
        return "Defined in \(store.sourceText(origin)). Remove it there, or choose Hidden everywhere."
    }

    private var addPopoverContent: some View {
        adding.map { WidgetAddPopoverView(model: $0, store: store, showsTitle: false) }
    }

    private func addPopover(shown: Bool) -> Binding<Bool> {
        Binding(get: { adding != nil && shown }, set: { if !$0 { adding?.cancel(); adding = nil } })
    }

    private var profileWidgets: Set<String> {
        guard let name = editor.editingProfile, let profile = store.profiles.first(where: { $0.name == name }),
              case let .object(overrides)? = profile.configuration["widgetOverrides"] else { return [] }
        return Set(overrides.keys)
    }

    private func source(_ widget: WidgetConfiguration) -> PackageOrigin {
        if store.builtInWidgetIDs.contains(widget.id) { return .builtIn }
        guard let id = store.widgetPackageIDs[widget.id] else { return .builtIn }
        return setup.choices.contains { $0.package?.id == id && $0.package?.sourceID == PackageSource.storeID } ? .listed : .installed
    }

    // MARK: - Actions

    private func select(_ item: BarItem) {
        editor.finishEditing()
        editor.barItem = item
    }

    /// Selects a widget; with ⌘ or ⇧ held, adds it to the widgets picked together or takes it out.
    private func select(_ id: String, extending: Bool = !NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty) {
        guard extending else {
            if !selection.isEmpty { selection = [] }
            editor.showWidget(id)
            return
        }
        var picked = selection
        if picked.isEmpty, let current = selectedWidget, current != id { picked.insert(current) }
        if picked.remove(id) == nil { picked.insert(id) }
        selection = picked
        if picked.contains(id) { editor.showWidget(id) } else if let other = widgets.first(where: { picked.contains($0.id) }) { editor.showWidget(other.id) }
    }

    private func selectGroup(_ group: String) {
        if !selection.isEmpty { selection = [] }
        editor.showGroup(group, on: screen)
    }

    private func drop(_ payload: WidgetDragSession.Payload, on row: ListDrop.Row, onto: Bool) {
        guard let subject = subject(payload), let action = ListDrop.action(for: subject, on: row, onto: onto) else { return }
        perform(action, subject)
    }

    private func openAdd(at group: WidgetPosition? = nil) {
        let position = group ?? WidgetPlacement.destination(selectedID: selectedWidget, widgets: widgets)
        addingAt = group
        let existingIDs = Set(widgets.map(\.id))
        adding = WidgetAddPopoverModel(setup: setup, position: position, before: nil, kinds: kinds) { id in
            for widget in widgets where !existingIDs.contains(widget.id) {
                editor.set(["display": adding!.display], for: widget.id)
            }
            select(id, extending: false)
            adding = nil
        }
    }

    private func remove(_ id: String) {
        editor.finishEditing()
        do { try setup.remove(id) }
        catch { editor.error = errorMessage(error) }
    }

    private func move(_ id: String, to position: WidgetPosition, before anchor: String? = nil) {
        do { try setup.move(id, to: position, before: anchor, on: screen) }
        catch { editor.error = errorMessage(error) }
    }

    private func moveBy(_ offset: Int, id: String, listed: [WidgetConfiguration]) {
        do { try setup.move(id, by: offset, on: screen) { widget in listed.contains { $0.id == widget.id } } }
        catch { editor.error = errorMessage(error) }
    }

    private func dropKey(_ position: WidgetPosition, before anchor: String? = nil) -> String {
        let target = widgets.first { $0.id == anchor }
        let first = target.flatMap { target in
            widgets.first(where: target.movesWith)?.id
        }
        return position.rawValue + "/" + (first ?? "")
    }

    private func showSearchTarget() {
        guard let target = editor.searchTarget.flatMap(SettingsSearchResult.init(rawValue:)) else { return }
        var scroll = "top"
        switch target {
        case .screenSetups:
            select(.bar)
            scroll = "These screens"
        case .widgetContent, .widgetStyle, .widgetBehavior:
            if let id = editor.selectedID ?? widgets.first?.id { select(id, extending: false) }
            editor.widgetTab = target == .widgetContent ? .content : target == .widgetStyle ? .style : .behavior
        case .addWidget: openAdd()
        default: return
        }
        switch editor.barItem {
        case .bar: scrollPositions["bar"] = scroll
        case .widget:
            if let id = editor.selectedID { scrollPositions["widget/\(id)/\(editor.widgetTab)"] = scroll }
        case .group:
            if let group = editor.selectedGroup { scrollPositions["group/\(group)/\(editor.groupTab)"] = scroll }
        }
        editor.searchTarget = nil
    }
}

private struct GroupCardHeader: View {
    let title: String
    let collapsedCount: Int?
    let origin: GroupOrigin
    let selected: Bool
    let targeted: Bool

    var body: some View {
        HStack(spacing: 7) {
            Text(title).font(.system(size: 13, weight: .semibold))
            if let collapsedCount {
                Text("\(collapsedCount)").monospacedDigit().fixedSize()
            }
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                if let symbol = origin.sidebarSymbol { Image(systemName: symbol) }
                Text(origin.label)
            }
            .foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.9)) : AnyShapeStyle(.secondary))
        }
        .font(.system(size: 11, weight: .medium))
        .lineLimit(1)
        .foregroundStyle(selected ? .white : .primary)
        .padding(.leading, 23)
        .padding(.trailing, 6)
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        .background(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(targeted ? Color.accentColor.opacity(0.12) : .clear),
                    in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
    }
}

/// The provenance of the bar's groups, read again only when the configuration changes rather than on every redraw of a
/// drag or a hover.
@MainActor private final class GroupProvenanceCache {
    private struct Inputs: Equatable {
        let document: [String: ConfigurationValue]
        let contributions: [String: [ConfigurationContribution]]
        let profiles: [ConfigurationProfile]
        let theme: String
        let file: URL
    }

    private var inputs: Inputs?
    private var cached: GroupProvenance?

    func provenance(of store: BarStore) -> GroupProvenance {
        let inputs = Inputs(document: store.effectiveDocument, contributions: store.contributions, profiles: store.profiles,
                            theme: store.configurationStore.selectedThemeKey, file: store.configurationStore.configurationURL)
        if let cached, inputs == self.inputs { return cached }
        let provenance = GroupProvenance(store: store)
        self.inputs = inputs
        cached = provenance
        return provenance
    }
}

/// Follows ⌥, which shows X-Ray while value sources show.
private struct OptionKeyWatch: ViewModifier {
    @Binding var held: Bool
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.onModifierKeysChanged(mask: .option) { _, keys in held = keys.contains(.option) }
        } else {
            content
                .onAppear {
                    monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
                        held = event.modifierFlags.contains(.option)
                        return event
                    }
                }
                .onDisappear {
                    if let monitor { NSEvent.removeMonitor(monitor) }
                    monitor = nil
                    held = false
                }
        }
    }
}

/// A section's title in a Settings list.
struct ListTitle: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 6)
            .padding(.top, 10)
            .padding(.bottom, 4)
    }
}

struct ListRow<Content: View>: View {
    let selected: Bool
    /// One of several widgets picked together with ⌘ or ⇧, to group them.
    var picked = false
    var pinned = false
    var dimmed = false
    var eye: (symbol: String, help: String, action: () -> Void)?
    @ViewBuilder let content: (Bool) -> Content
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
            content(hovering)
            if let eye {
                Button(action: eye.action) {
                    Image(systemName: eye.symbol)
                        .font(.system(size: 13))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(selected ? .white : .primary)
                .opacity(hovering || dimmed ? 0.8 : 0)
                .overlay {
                    if pinned && !hovering {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(selected ? .white : .secondary)
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                    }
                }
                .help(eye.help)
                .accessibilityLabel(eye.help)
            }
        }
        .padding(.trailing, 6)
        .background(selected ? AnyShapeStyle(Color.accentColor)
                    : AnyShapeStyle(picked ? Color.accentColor.opacity(0.18) : hovering ? SettingsPalette.control : .clear),
                    in: RoundedRectangle(cornerRadius: 7))
        .overlay {
            if picked && !selected { RoundedRectangle(cornerRadius: 7).pixelBorder(Color.accentColor.opacity(0.6)) }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: selected)
    }
}

struct WidgetRowLabel: View {
    var symbol: String?
    var text: String?
    let name: String
    let subtitle: String
    let selected: Bool
    var dimmed = false
    var showsGrip = false
    var changed = false
    var lineLimit = 1
    var compact = false

    var body: some View {
        let iconSize: CGFloat = compact ? 22 : 24
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.7)) : AnyShapeStyle(.tertiary))
                .frame(width: 8)
                .opacity(showsGrip ? 1 : 0)
            Group {
                if let symbol { Image(systemName: symbol).font(.system(size: 12)) } else { Text(text ?? "").font(.system(size: 11.5, weight: .semibold)) }
            }
            .frame(width: iconSize, height: iconSize)
            .background(selected ? AnyShapeStyle(.white.opacity(0.2)) : AnyShapeStyle(SettingsPalette.control), in: RoundedRectangle(cornerRadius: 6))
            .opacity(dimmed ? 0.5 : 1)
            VStack(alignment: .leading, spacing: 0) {
                Text(name).fontWeight(.medium).opacity(dimmed ? 0.5 : 1)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(selected ? AnyShapeStyle(.white.opacity(0.88)) : AnyShapeStyle(.secondary))
            }
            .lineLimit(lineLimit)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if changed {
                Circle().fill(SettingsPalette.profile).frame(width: 6, height: 6).help("Changed by this profile")
            }
        }
        .foregroundStyle(selected ? .white : .primary)
        .padding(.leading, 6)
        .padding(.vertical, compact ? 2 : 4)
        .frame(maxWidth: .infinity, minHeight: compact ? 30 : 34, alignment: .leading)
        .contentShape(Rectangle())
    }
}
