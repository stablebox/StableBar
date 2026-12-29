import AppKit
import Observation
import SwiftUI

/// Presence in the normal bar, kept separate from the temporary edit-mode reveal.
struct BarWidgetVisibility {
    enum Reason: String, Equatable {
        case display, output, workspaces, appMenus
    }

    let reasons: [Reason]
    var isHidden: Bool { !reasons.isEmpty }
}

struct BarEditWidget: Identifiable {
    let widget: WidgetConfiguration
    let name: String
    let visibility: BarWidgetVisibility
    let usesPlaceholder: Bool
    var id: String { widget.id }
}

struct BarEditInsertion: Equatable {
    let displayID: Int
    let position: WidgetPosition
    let before: String?
    let index: Int
    let x: CGFloat
}

/// Editing never changes visibility, actions or enabled flags in the configuration.
@MainActor @Observable
final class BarEditing {
    private weak var store: BarStore?
    private(set) var isActive = false
    let dragSession = WidgetDragSession()
    let addPopover: BarEditAddPopover
    var insertion: BarEditInsertion?
    /// `kind` and `file` are the screen and the configuration it was dropped on: before it's saved, the displays can change,
    /// and each screen setup can have a configuration of its own.
    private(set) var dropped: (id: String, target: BarEditInsertion, token: UUID, kind: ScreenKind?, file: URL?)?
    private var pendingDrops: [(ids: [String], target: BarEditInsertion, token: UUID)] = []
    private var slidingIn = false
    var error: String?
    private(set) var errorDisplayID: Int?
    private var queuedEdits = 0
    @ObservationIgnored private(set) var editTask: Task<Void, Never>?
    @ObservationIgnored private(set) lazy var commandDrag = BarCommandDrag(editing: self)
    /// The display whose bar the widget being moved without edit mode came from.
    private var pickedUpOn: Int?
    /// Says why a widget moved without edit mode went back; edit mode shows its errors on its bar.
    @ObservationIgnored var showMoveFailure: (String) -> Void = { reason in
        // Not from the task that saves the move: a modal alert in it would hold up every other task on the main actor.
        RunLoop.main.perform {
            MainActor.assumeIsolated {
                let alert = NSAlert()
                alert.messageText = "Couldn’t move widget"
                alert.informativeText = reason
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        }
    }

    init(store: BarStore, addPopover: BarEditAddPopover = BarEditAddPopover()) {
        self.store = store
        self.addPopover = addPopover
    }

    /// True while setup is open. Its choices are unsaved session edits, which edit mode would save at once and can't
    /// edit, so Edit Bar in Place waits until setup ends, and opening setup ends edit mode.
    var setupIsOpen = false {
        didSet { if setupIsOpen { end() } }
    }

    /// The display whose bar setup's tour covers while its copy of the bar waits on the stage. That bar draws nothing
    /// meanwhile, so each choice redraws only the copy.
    var setupCoversDisplay: Int?
    /// Setup's sample menus, which App menus on the bar show while setup is open and they have none of their own, as
    /// on its stage.
    var setupAppMenus: [String] = []
    /// The coding agents a preview shows in place of this Mac's, as the Store's stage gives them, which decide whether
    /// the Agents widget shows.
    var agentSessionsSample: AgentSessions?

    var menuTitle: String { isActive ? "Finish Editing Bar" : "Edit Bar in Place" }
    var menuIcon: MenuIcon { isActive ? .finishEditing : .editBar }
    var isAvailable: Bool { store?.configuration != nil && !setupIsOpen }
    var allowsWidgetActions: Bool { !isActive }

    func toggle() { if isActive { end() } else { begin() } }

    func begin() {
        guard isAvailable, !isActive, let store else { return }
        clearTheWay(in: store)
        error = nil
        errorDisplayID = nil
        isActive = true
        store.onConfigurationChange?()
    }

    /// Ends what else changes or covers the bar.
    private func clearTheWay(in store: BarStore) {
        store.onEndCustomizationEditing?()
        store.onWindowRequest?(.endThemeTrial)
        store.configurationStore.endThemeTrial()
        store.popup.close()
    }

    func end() {
        guard isActive else { return }
        addPopover.close(focusBar: false)
        if let payload = dragSession.active { dragSession.end(payload) }
        insertion = nil
        dropped = nil
        pendingDrops = []
        isActive = false
        error = nil
        errorDisplayID = nil
        store?.onConfigurationChange?()
    }

    func screensChanged() { addPopover.close(focusBar: false) }

    @discardableResult
    func handleKey(_ keyCode: UInt16, characters: String? = nil, charactersIgnoringModifiers: String? = nil,
                   modifiers: NSEvent.ModifierFlags = []) -> Bool {
        guard isActive else { return false }
        if keyCode == 53, modifiers.isEmpty { end(); return true }
        let letters = [characters, charactersIgnoringModifiers].compactMap { $0?.lowercased() }
        let isZ = letters.contains("z") || (keyCode == 6 && !letters.contains { $0.contains { $0.isASCII && $0.isLetter } })
        guard isZ,
              modifiers == .command || modifiers == [.command, .shift] else { return false }
        if modifiers.contains(.shift) { redo() } else { undo() }
        return true
    }

    var canUndo: Bool { isActive && store?.customizationHistory.canUndo == true }

    func undo() {
        guard isActive, let store else { return }
        perform(on: store.appWatcher.activeDisplayID) { try self.store?.customizationHistory.undo() }
    }

    func redo() {
        guard isActive, let store else { return }
        perform(on: store.appWatcher.activeDisplayID) { try self.store?.customizationHistory.redo() }
    }

    /// `sampleAppMenus` tells whether App menus show sample menus while they have none of their own, as on setup's stage.
    func visibility(of widget: WidgetConfiguration, on display: BarDisplay, sampleAppMenus: Bool = false) -> BarWidgetVisibility {
        guard let store else { return BarWidgetVisibility(reasons: []) }
        let presentation = store.barPresentation.presentations[widget.id]
        // The bar reads this while laying out every widget, so it observes `layout`, never `workspaces`.
        let layout = store.workspaceStore.layout
        var reasons: [BarWidgetVisibility.Reason] = []
        if !(presentation?.display ?? widget.display).includes(display, activeID: layout.focusedMonitor ?? store.appWatcher.activeDisplayID) {
            reasons.append(.display)
        }
        if presentation?.hidden == true { reasons.append(.output) }
        if widget.content == .workspaces && widget.layout == nil && store.workspaceStore.error == nil
            && layout.isEmpty(WorkspaceFilter(monitor: display.id, showEmpty: widget.workspace?.showEmpty == true,
                                              hideApps: (widget.workspace?.hideApps ?? []) + DockedApps.shared.bundleIDs,
                                              hideWorkspaces: widget.workspace?.hideWorkspaces ?? [])) {
            reasons.append(.workspaces)
        }
        // Without menus, App menus draw nothing unless the access warning shows in their place.
        if case .appMenu = widget.content, widget.layout == nil, !sampleAppMenus, store.appMenu.items.isEmpty,
           store.appMenu.isTrusted || store.appMenu.hidesAccessWarning {
            reasons.append(.appMenus)
        }
        return BarWidgetVisibility(reasons: reasons)
    }

    /// Turned-off widgets aren't on the bar, even while editing: removing a package or include
    /// widget turns it off, so it leaves the bar. Settings → Your bar can turn it on again.
    func widgets(on display: BarDisplay, sampleAppMenus: Bool = false) -> [WidgetConfiguration] {
        (store?.configuration?.onScreen(ScreenKind(display)).widgets ?? []).filter { widget in
            widget.enabled && (isActive || !visibility(of: widget, on: display, sampleAppMenus: sampleAppMenus).isHidden)
        }
    }

    /// Each widget's name, by its ID.
    var names: [String: String] {
        guard let store else { return [:] }
        return WidgetDisplayName.names(for: store.configuration?.widgets ?? [], packageNames: store.widgetPackageNames,
                                       providers: store.configuration?.providers ?? [:])
    }

    func entries(on display: BarDisplay) -> [BarEditWidget] {
        guard let store else { return [] }
        let widgets = widgets(on: display)
        let names = names
        return widgets.map { widget in
            let visibility = visibility(of: widget, on: display)
            let transparent = store.barPresentation.presentations[widget.id]?.style(on: ScreenKind(display)).base.opacity == 0
            return BarEditWidget(widget: widget, name: names[widget.id] ?? widget.id, visibility: visibility,
                                 usesPlaceholder: visibility.isHidden || !hasContent(widget) || transparent)
        }
    }

    func hasContent(_ widget: WidgetConfiguration) -> Bool {
        guard let store else { return false }
        let label = store.label(for: widget).overlaid(by: store.barPresentation.presentations[widget.id]?.temporaryFields)
        let output = store.widgetScripts.scripts[widget.id]?.output
        let layout = widget.layout ?? widget.defaultLayout(label, output: output,
                                                           appIcon: widget.content == .activeApp && store.appWatcher.activeApp?.icon != nil,
                                                           providerType: store.configuration?.providerType(of: widget))
        let drawsCells = switch widget.content {
        case .workspaces, .appMenu, .appleMenu, .stableBar, .dropShelf, .later: true
        default: false
        }
        if widget.content == .contextualHUD && widget.layout == nil { return ContextualHUD.shared.strip != nil }
        if widget.content == .agents && widget.layout == nil { return (agentSessionsSample ?? .shared).showsWidget }
        return drawsCells && widget.layout == nil
            || layout.map { BarEditContent.hasContent($0, fields: label.fields, output: output,
                                                      menu: output?.menu ?? widget.menu ?? []) } == true
    }

    func isMoving(_ id: String, on displayID: Int) -> Bool {
        guard let movingID = dragSession.active?.widgetID ?? dropped?.id, let shared = store?.configuration else { return false }
        let widgets = (screenKind(displayID).map(shared.onScreen) ?? shared).widgets
        guard let moving = widgets.first(where: { $0.id == movingID }),
              let widget = widgets.first(where: { $0.id == id }) else { return false }
        return moving.movesWith(widget)
    }

    func opacity(for id: String, on displayID: Int) -> Double { (dragSession.active != nil || slidingIn) && isMoving(id, on: displayID) ? 0 : 1 }

    // MARK: - Moving a widget without edit mode

    /// Whether a widget is being moved on the bar as it is.
    var isMovingInPlace: Bool { !isActive && dragSession.active != nil }

    func canPickUp(_ id: String) -> Bool {
        isAvailable && !isActive && store?.configuration?.widgets.contains { $0.id == id } == true
    }

    /// Starts moving `id` from `displayID`'s bar as it is.
    func pickUp(_ id: String, on displayID: Int) -> WidgetDragSession.Payload? {
        guard canPickUp(id), let store else { return nil }
        clearTheWay(in: store)
        pickedUpOn = displayID
        return dragSession.begin(id)
    }

    /// Ends the move `payload` carries: saves where it was dropped, or leaves the widget where it was.
    func putDown(_ payload: WidgetDragSession.Payload) {
        if dragSession.accepts(payload) {
            dragSession.end(payload)
            insertion = nil
            // The name of the zone it was over.
            store?.popup.close()
        }
        finishDrop()
        pickedUpOn = nil
    }

    /// The widgets that move with `id` on `displayID`'s bar, itself included, and the padding around them in their pill.
    func unit(moving id: String, on displayID: Int) -> (ids: Set<String>, padding: NSEdgeInsets) {
        guard let shared = store?.configuration else { return ([id], NSEdgeInsets()) }
        let display = display(displayID)
        let configuration = display.map { shared.onScreen(ScreenKind($0)) } ?? shared
        guard let widget = configuration.widgets.first(where: { $0.id == id }) else { return ([id], NSEdgeInsets()) }
        let style = widget.group.flatMap { configuration.groups[$0]?.style } ?? WidgetStyle()
        let scale = display.map { configuration.bar.scale(for: $0) } ?? 1
        return (Set(configuration.widgets.filter(widget.movesWith).map(\.id)),
                NSEdgeInsets(top: (style.paddingTop ?? style.paddingVertical ?? 0) * scale,
                             left: (style.paddingLeading ?? style.paddingHorizontal ?? 0) * scale,
                             bottom: (style.paddingBottom ?? style.paddingVertical ?? 0) * scale,
                             right: (style.paddingTrailing ?? style.paddingHorizontal ?? 0) * scale))
    }

    /// Whether a widget moved without edit mode is an image over the bar: from its pick-up until it has settled.
    var isLifting: Bool { !isActive && (dragSession.active != nil || slidingIn) }

    /// Whether `id` leaves a gap on `displayID`'s bar while it's moved without edit mode: where it came from, and on
    /// the bar it's over. The other bars keep showing it until the drop is saved.
    func isLifted(_ id: String, on displayID: Int) -> Bool {
        guard isLifting, displayID == pickedUpOn || displayID == insertion?.displayID else { return false }
        return isMoving(id, on: displayID)
    }

    /// Whether `unit` is the gap on `displayID`'s bar where the moved widget would land.
    func showsGap(for unit: BarUnit, on displayID: Int) -> Bool {
        (previewInsertion.map { $0.displayID == displayID } ?? true) && unit.widgets.allSatisfy { isLifted($0.id, on: displayID) }
    }

    /// The bar's widgets with the one moved without edit mode where it would land, and dropped ones where they landed
    /// until that's saved.
    func arranged(_ widgets: [WidgetConfiguration], on displayID: Int) -> [WidgetConfiguration] {
        guard !isActive, previewInsertion != nil || !pendingDrops.isEmpty, let shared = store?.configuration else { return widgets }
        // With the widgets this display hides, which can be in the moved pill or the one it lands before.
        var arranged = (screenKind(displayID).map(shared.onScreen) ?? shared).widgets
        func place(_ id: String, at target: BarEditInsertion) {
            guard target.displayID == displayID,
                  let moved = try? WidgetPlacement.arrangement(moving: id, to: target.position, before: target.before, widgets: arranged)
            else { return }
            arranged = moved
        }
        for drop in pendingDrops where dragSession.active != nil || drop.token != dropped?.token {
            if let id = drop.ids.first { place(id, at: drop.target) }
        }
        if let previewInsertion, let id = dragSession.active?.widgetID ?? dropped?.id {
            place(id, at: previewInsertion)
        }
        let shown = Set(widgets.map(\.id))
        return arranged.filter { shown.contains($0.id) }
    }

    // MARK: -

    private var previewInsertion: BarEditInsertion? {
        insertion ?? (dragSession.active == nil ? dropped?.target : nil)
    }

    func arranged(_ entries: [BarEditWidget], on displayID: Int, position: WidgetPosition) -> [BarEditWidget] {
        var tray = entries.filter { $0.widget.position == position }
        for drop in pendingDrops where dragSession.active != nil || drop.token != dropped?.token {
            tray.removeAll { drop.ids.contains($0.id) }
            if drop.target.displayID == displayID, drop.target.position == position {
                tray.insert(contentsOf: entries.filter { drop.ids.contains($0.id) },
                            at: tray.firstIndex { $0.id == drop.target.before } ?? tray.endIndex)
            }
        }
        guard let insertion = previewInsertion else { return tray }
        var arranged = tray.filter { !isMoving($0.id, on: displayID) }
        if insertion.displayID == displayID, insertion.position == position {
            arranged.insert(contentsOf: entries.filter { isMoving($0.id, on: displayID) },
                            at: arranged.firstIndex { $0.id == insertion.before } ?? arranged.endIndex)
        }
        return arranged
    }

    /// Groups are one insertion target, even when a member's frame is missing.
    func dropTarget(_ id: String, on displayID: Int, position: WidgetPosition, x: CGFloat,
                    frames: [String: CGRect]) -> BarEditInsertion? {
        guard isActive || isMovingInPlace, let shared = store?.configuration else { return nil }
        let configuration = screenKind(displayID).map(shared.onScreen) ?? shared
        return WidgetPlacement.dropTarget(id, on: displayID, position: position, x: x, frames: frames,
                                          widgets: configuration.widgets, groups: configuration.groups)
    }

    @discardableResult
    func drop(_ payload: WidgetDragSession.Payload, at target: BarEditInsertion) -> Bool {
        guard isActive || isMovingInPlace && isAvailable else { return false }
        return dragSession.drop(payload) { id in
            insertion = target
            dropped = (id, target, payload.token, screenKind(target.displayID), store?.configurationStore.configurationURL)
            slidingIn = true
        }
    }

    func finishDrop() {
        guard let dropped, slidingIn, let store else { return }
        slidingIn = false
        let shared = store.configuration!
        let widgets = (screenKind(dropped.target.displayID).map(shared.onScreen) ?? shared).widgets
        pendingDrops.append((widgets.filter { isMoving($0.id, on: dropped.target.displayID) }.map(\.id), dropped.target, dropped.token))
        enqueue(on: dropped.target.displayID, inPlace: !isActive) {
            defer {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    self.pendingDrops.removeAll { $0.token == dropped.token }
                    if self.dropped?.token == dropped.token {
                        self.dropped = nil
                        if self.dragSession.active == nil { self.insertion = nil }
                    }
                }
            }
            guard let store = self.store else { return }
            guard store.configurationStore.configurationURL == dropped.file else {
                throw CommandFailure(message: "The configuration changed. Try your move again.")
            }
            let edits = try WidgetSetup(store: store).editsMoving(dropped.id, to: dropped.target.position,
                before: dropped.target.before, on: dropped.kind)
            try await store.customizationHistory.moveWidget(dropped.id, edits: edits)
        }
    }

    func move(_ id: String, to position: WidgetPosition, before anchor: String? = nil, on displayID: Int? = nil) {
        guard isActive else { return }
        enqueue(on: displayID) {
            guard let store = self.store else { return }
            let edits = try WidgetSetup(store: store).editsMoving(id, to: position, before: anchor, on: self.screenKind(displayID))
            try await store.customizationHistory.moveWidget(id, edits: edits)
        }
    }

    func move(_ id: String, by offset: Int, on displayID: Int? = nil) {
        guard isActive else { return }
        // Step over the turned-off widgets the bar leaves out.
        enqueue(on: displayID) {
            guard let store = self.store else { return }
            let edits = try WidgetSetup(store: store).editsMoving(id, by: offset, on: self.screenKind(displayID), listed: \.enabled)
            try await store.customizationHistory.moveWidget(id, edits: edits)
        }
    }

    func remove(_ id: String, on displayID: Int? = nil) {
        guard isActive else { return }
        perform(on: displayID) {
            guard let store = self.store else { return }
            try WidgetSetup(store: store).remove(id)
        }
    }

    func set(_ id: String, _ properties: [String: ConfigurationValue], on displayID: Int) {
        perform(on: displayID) {
            try self.store?.customizationHistory.change(ConfigurationEdit(action: .set, id: id, properties: properties))
        }
    }

    func select(_ id: String) {
        guard isActive, let store, store.configuration?.widgets.contains(where: { $0.id == id }) == true else { return }
        store.onWindowRequest?(.customizeItem(.widget(id)))
    }

    func group(_ id: String, _ choice: WidgetGrouping.Choice, on displayID: Int) {
        guard isActive else { return }
        perform(on: displayID) {
            guard let store = self.store else { return }
            try store.customizationHistory.change(WidgetGrouping(store: store).edits(choice, for: id))
        }
    }

    func leaveGroup(_ id: String, on displayID: Int) {
        guard isActive else { return }
        perform(on: displayID) {
            guard let store = self.store else { return }
            try store.customizationHistory.change(WidgetGrouping(store: store).leaving(id))
        }
    }

    func editGroup(_ group: String) {
        guard isActive, let store, store.configuration?.groups[group] != nil else { return }
        store.onWindowRequest?(.customizeItem(.group(group)))
    }

    private func screenKind(_ displayID: Int?) -> ScreenKind? {
        display(displayID).map(ScreenKind.init)
    }

    private func display(_ displayID: Int?) -> BarDisplay? {
        NSScreen.screens.map(BarDisplay.init).first { $0.id == displayID }
    }

    private func perform(on displayID: Int?, _ action: @escaping () throws -> Void) {
        if editTask != nil {
            enqueue(on: displayID) { try action() }
            return
        }
        store?.onEndCustomizationEditing?()
        do { try action(); error = nil; errorDisplayID = nil }
        catch { report(error, on: displayID) }
    }

    /// Edits still waiting when edit mode ends are dropped, unless they're `inPlace`, from outside it.
    private func enqueue(on displayID: Int?, inPlace: Bool = false, _ action: @escaping () async throws -> Void) {
        let previous = editTask
        queuedEdits += 1
        editTask = Task { [store] in
            await previous?.value
            defer {
                queuedEdits -= 1
                if queuedEdits == 0 { editTask = nil }
            }
            guard isActive || inPlace else { return }
            store?.onEndCustomizationEditing?()
            do { try await action(); error = nil; errorDisplayID = nil }
            catch { if isActive { report(error, on: displayID) } else { showMoveFailure(errorMessage(error)) } }
        }
    }

    func report(_ error: Error, on displayID: Int?) {
        self.error = errorMessage(error)
        errorDisplayID = displayID
    }
}

private enum BarEditContent {
    static func hasContent(_ block: PopupBlock, fields: [String: String], output: ScriptOutput?, menu: [WidgetMenuItem]) -> Bool {
        if block.isHidden(fields: fields, values: output?.values ?? [:]) { return false }
        switch block.content {
        case let .row(children), let .column(children):
            return children.contains { hasContent($0, fields: fields, output: output, menu: menu) }
        case let .text(text): return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case let .field(name): return fields[name] == nil || fields[name]?.isEmpty == false
        case let .symbol(name, source): return !(source.flatMap { fields[$0] } ?? name).isEmpty
        case let .image(path, source, _, _): return !(source.flatMap { fields[$0] } ?? path).isEmpty
        case let .list(source, row, _):
            return output?.lists?[source]?.contains { hasContent(row, fields: $0, output: output, menu: menu) } == true
        case .menu: return !menu.isEmpty
        default: return true
        }
    }
}
