import AppKit
import Carbon
import SwiftUI

/// What a palette source offers: a command and what running it does.
struct PaletteEntry {
    let command: PaletteCommand
    let run: @MainActor () -> Void
}

/// Runs the command palette for all of StableBar: it opens the panel from its shortcut, the command line, the StableBar
/// menu or the HUD, gathers the commands of its sources, has `CommandPaletteStateMachine` search them and runs the one
/// chosen. Autopilot adds its reflexes with `register(source:_:)`.
@MainActor @Observable
final class CommandPalette {
    static var shared = CommandPalette()
    static let recentsKey = "commandPaletteRecents"

    private(set) var machine: CommandPaletteStateMachine
    let motion: PaletteMotion
    private(set) var hotkeyConflict: String?
    private(set) var clipboardHotkeyConflict: String?
    private(set) var clipboardDoublePressConflict: String?
    /// The bar theme's popup style on the screen the palette last opened on.
    private(set) var look = PaletteLook()
    @ObservationIgnored private var lookScreen = ScreenKind.laptop
    @ObservationIgnored weak var store: BarStore?
    @ObservationIgnored private(set) var configuration = CommandPaletteConfiguration()
    @ObservationIgnored private var actions: [String: @MainActor () -> Void] = [:]
    @ObservationIgnored private var sources: [String: @MainActor () -> [PaletteEntry]] = [:]
    @ObservationIgnored private var panel: CommandPalettePanel?
    @ObservationIgnored private var pendingSnapshot: PaletteDepartingSnapshot?
    @ObservationIgnored private var loading: Task<Void, Never>?
    /// The entries last listed, so the clipboard history's commands can change without reading the rest again.
    @ObservationIgnored private var published: [PaletteEntry] = []
    @ObservationIgnored private var launchDelay: Task<Void, Never>?
    @ObservationIgnored private var keys: Any?
    @ObservationIgnored private let hotKey = PaletteHotKeyRegistration(id: 1)
    @ObservationIgnored private let clipboardHotKey = PaletteHotKeyRegistration(id: 2)
    @ObservationIgnored let doublePress = PaletteDoublePress()
    /// Whether Settings is recording a shortcut, which the palette's own shortcuts would otherwise take.
    @ObservationIgnored private var shortcutsPaused = false
    /// The app in front when the palette opened, whose menus it lists.
    @ObservationIgnored private(set) var target: NSRunningApplication?
    /// The last app other than StableBar in front, whose menus the palette lists when it opens from StableBar's own
    /// windows, such as Settings.
    @ObservationIgnored private var lastApp: NSRunningApplication?
    @ObservationIgnored private var activation: NSObjectProtocol?
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, clock: SpringClock = .shared) {
        self.defaults = defaults
        motion = PaletteMotion(clock: clock)
        machine = CommandPaletteStateMachine(recents: defaults.stringArray(forKey: Self.recentsKey) ?? [], enabled: false)
    }

    var isOpen: Bool { machine.mode == .open }
    /// Whether the configuration turned the palette on. Off, nothing opens it, its clipboard history keeps nothing and
    /// it doesn't follow the app in front.
    var isEnabled: Bool { machine.mode != .off }
    /// What the panel says when it lists nothing.
    /// What the panel says when `scope` lists nothing for `query`; a closing panel passes its snapshot's.
    func emptyMessage(scope: CommandPaletteStateMachine.Scope, query: String) -> String {
        guard scope == .clipboard else { return query.isEmpty ? "Nothing to show" : "No commands match “\(query)”" }
        if ClipboardHistory.shared.machine.mode == .off { return "Clipboard history is off. Turn it on in Settings › Labs › Command palette." }
        if Autopilot.shared.screenSharing { return "Hidden while your screen is shared" }
        return query.isEmpty ? "Nothing copied yet" : "Nothing you copied matches “\(query)”"
    }

    /// Whether the panel still has the keyboard, as it does until it has faded out.
    var holdsKeyboard: Bool { panel?.isVisible == true }

    func configure(_ configuration: CommandPaletteConfiguration) {
        self.configuration = configuration
        // Turning the palette off clears its list before the hide runs, so keep what it showed for the fade-out.
        if isOpen && !configuration.enabled { pendingSnapshot = snapshot(chosenID: nil) }
        perform(machine.handle(.configure(limit: configuration.limit, enabled: configuration.enabled)))
        followTheme()
        ClipboardHistory.shared.configure(configuration.enabled ? configuration.clipboard : ClipboardHistoryConfiguration())
        registerShortcuts()
        followFrontApp(configuration.enabled)
        // Reads the installed apps ahead, so the first opening lists them at once.
        if configuration.enabled && configuration.sources.contains(.apps) { Task { await InstalledApps.shared.refresh() } }
    }

    /// The bar's mode on the palette's screen, whose `mode` states restyle it; the panel follows it while open.
    var mode: ModePresentation { store?.barPresentation.modePresentation(on: lookScreen) ?? ModePresentation() }

    /// Wears the bar theme's popup style on `screen`, or on the screen it last opened on.
    func followTheme(on screen: NSScreen? = nil) {
        if let screen { lookScreen = ScreenKind(BarDisplay(screen: screen)) }
        guard store != nil else { return }
        look = PaletteLook(store?.configuration, on: lookScreen, mode: mode)
        panel?.appearance = look.windowAppearance
    }

    private func followFrontApp(_ follows: Bool) {
        guard follows else {
            if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
            activation = nil
            lastApp = nil
            return
        }
        if activation == nil {
            let previous = Self.previousApp(front: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                                            windowOwners: Self.windowOwners())
            lastApp = previous.flatMap(NSRunningApplication.init(processIdentifier:))
            activation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                                           object: nil, queue: .main) { note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated { CommandPalette.shared.noteFront(app) }
            }
        }
    }

    /// Lets go of the shortcut and the double press while Settings records a new shortcut, and takes them back after.
    func pauseShortcuts(_ paused: Bool) {
        guard paused != shortcutsPaused else { return }
        shortcutsPaused = paused
        registerShortcuts()
    }

    private func registerShortcuts() {
        let listens = isEnabled && !shortcutsPaused
        let clipboard = configuration.clipboard.enabled ? configuration.clipboard : ClipboardHistoryConfiguration()
        let shortcut = listens ? configuration.hotkey : nil
        let clipboardShortcut = listens ? clipboard.hotkey : nil
        let registered = hotKey.register(shortcut) { CommandPalette.shared.toggle() }
        let clipboardRegistered = clipboardHotKey.register(clipboardShortcut) { CommandPalette.shared.toggle(.clipboard) }
        doublePress.watch(listens ? [configuration.doublePress.map { ($0, .everything) },
                                     configuration.clipboardDoublePress.map { ($0, .clipboard) }].compactMap { $0 } : [])
        guard !shortcutsPaused else { return }
        hotkeyConflict = conflict(shortcut, registered)
        clipboardHotkeyConflict = conflict(clipboardShortcut, clipboardRegistered)
        clipboardDoublePressConflict = isEnabled && clipboard.doublePress != nil && configuration.clipboardDoublePress == nil
            ? configuration.doublePress.map { "\($0.title) pressed twice already opens the palette." } : nil
    }

    private func conflict(_ shortcut: HotKeyShortcut?, _ registered: Bool) -> String? {
        guard let shortcut, !registered else { return nil }
        return "“\(shortcut.display)” is already in use by another app or macOS."
    }

    private func noteFront(_ app: NSRunningApplication?) {
        guard let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        lastApp = app
    }

    /// The app whose menus the palette lists from StableBar's own windows, when it starts following the app in front:
    /// the app in front, or while StableBar is, such as after turning the palette on in Settings, the owner of the
    /// frontmost window that isn't StableBar's. `windowOwners` lists the owners of the windows on screen, front first.
    static func previousApp(front: pid_t?, windowOwners: @autoclosure () -> [pid_t],
                            ours: pid_t = ProcessInfo.processInfo.processIdentifier) -> pid_t? {
        guard front == ours else { return front }
        return windowOwners().first { $0 != ours }
    }

    /// The owners of the ordinary windows on screen, front first.
    private static func windowOwners() -> [pid_t] {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.filter { $0[kCGWindowLayer as String] as? Int == 0 }.compactMap { $0[kCGWindowOwnerPID as String] as? pid_t }
    }

    /// Adds commands from elsewhere in StableBar, such as Autopilot's reflexes, read each time the palette opens.
    func register(source id: String, _ entries: @escaping @MainActor () -> [PaletteEntry]) {
        sources[id] = entries
    }

    func unregister(source id: String) {
        sources[id] = nil
    }

    /// Lists the clipboard history again while the palette is open, after it changed on its own, such as when the screen
    /// is shared or a copy expires, so neither scope shows copies or a count it no longer should. Everything only swaps
    /// the history's commands, keeping the menus it read and the command selected.
    func reloadClipboard() {
        guard isOpen else { return }
        guard machine.scope == .everything else { return load() }
        publish(published, finished: !machine.isLoading)
    }

    /// Lists `commands` searched for `query` without opening the panel or running anything, for a scene drawn offscreen.
    func showSample(_ commands: [PaletteCommand], query: String, look: PaletteLook = PaletteLook()) {
        self.look = look
        machine = CommandPaletteStateMachine()
        _ = machine.handle(.open(.everything))
        _ = machine.handle(.commandsLoaded(commands, finished: true))
        _ = machine.handle(.queryChanged(query))
        motion.settleOpen()
        motion.selection.move(to: machine.selection, rowCount: machine.results.count, userDriven: false)
    }

    func open(_ scope: CommandPaletteStateMachine.Scope = .everything) {
        let wasOpen = isOpen
        let previousScope = machine.scope
        perform(machine.handle(.open(scope)))
        if wasOpen && isOpen && machine.scope != previousScope {
            motion.flipScope(toClipboard: machine.scope == .clipboard)
        }
    }

    func close() {
        if isOpen { pendingSnapshot = snapshot(chosenID: nil) }
        perform(machine.handle(.close))
    }

    func toggle(_ scope: CommandPaletteStateMachine.Scope = .everything) {
        let wasOpen = isOpen
        let previousScope = machine.scope
        if wasOpen && scope == previousScope {
            pendingSnapshot = snapshot(chosenID: nil)
        }
        perform(machine.handle(.toggle(scope)))
        if wasOpen && isOpen && machine.scope != previousScope {
            motion.flipScope(toClipboard: machine.scope == .clipboard)
        }
    }

    func setQuery(_ query: String) {
        guard isOpen, query != machine.query else { return }
        perform(machine.handle(.queryChanged(query)))
        motion.selection.move(to: machine.selection, rowCount: machine.results.count, userDriven: false)
    }

    func move(_ rows: Int) {
        guard isOpen else { return }
        let count = machine.results.count
        guard count > 0 else { return }
        if count == 1 && machine.selection == 0 {
            motion.selection.bumpBoundary(down: rows > 0)
            return
        }
        let previous = machine.selection
        perform(machine.handle(.move(rows)))
        let wrapped = (rows > 0 && previous == count - 1 && machine.selection == 0)
            || (rows < 0 && previous == 0 && machine.selection == count - 1)
        motion.selection.move(to: machine.selection, rowCount: count, userDriven: true, wrapped: wrapped)
    }

    /// The rows Page Up and Page Down move: those that fit in the list, less one kept in view.
    static let pageRows = max(1, Int((PaletteCardLayout.maxHeight - PaletteCardLayout.headerHeight - PaletteCardLayout.footerHeight
                                      - 2 * PaletteCardLayout.listVerticalPadding)
                                     / (PaletteCardLayout.rowHeight + PaletteCardLayout.rowSpacing)) - 1)

    /// Moves the selection by `rows` without wrapping, as Page Up, Page Down, Home and End do; at an end it pushes back.
    func page(_ rows: Int) {
        guard isOpen, !machine.results.isEmpty else { return }
        let previous = machine.selection
        perform(machine.handle(.page(rows)))
        guard machine.selection != previous else {
            motion.selection.bumpBoundary(down: rows > 0)
            return
        }
        motion.selection.move(to: machine.selection, rowCount: machine.results.count, userDriven: true)
    }

    /// Moves the selection sled directly to `index` as the pointer presses or scrubs across rows.
    func selectFromPointer(_ index: Int) {
        guard isOpen, machine.results.indices.contains(index) else { return }
        let previous = machine.selection
        perform(machine.handle(.select(index)))
        guard machine.selection != previous else { return }
        motion.selection.move(to: machine.selection, rowCount: machine.results.count, userDriven: true)
    }

    func submit() { submit(pasting: false) }
    func submitPasting() { submit(pasting: true) }

    private func submit(pasting: Bool) {
        guard isOpen else { return }
        guard let selected = machine.selected, selected.isEnabled else {
            motion.refuse()
            return
        }
        pendingSnapshot = snapshot(chosenID: selected.id)
        motion.selection.triggerCommit()
        perform(machine.handle(pasting ? .submitPasting : .submit))
    }

    func choose(_ id: String) {
        guard isOpen else { return }
        if let command = machine.results.first(where: { $0.command.id == id })?.command, !command.isEnabled {
            motion.refuse()
            return
        }
        pendingSnapshot = snapshot(chosenID: id)
        motion.selection.triggerCommit()
        perform(machine.handle(.choose(id)))
    }

    private func snapshot(chosenID: String?) -> PaletteDepartingSnapshot {
        PaletteDepartingSnapshot(scope: machine.scope, query: machine.query, results: machine.results,
                                 selection: machine.selection, chosenID: chosenID)
    }

    private func perform(_ effects: [CommandPaletteStateMachine.Effect]) {
        for effect in effects {
            switch effect {
            case .show: show()
            case .hide: hide()
            case .loadCommands: load()
            case let .copy(answer): ClipboardHistory.shared.put(answer.value, pasting: false)
            case let .paste(answer): ClipboardHistory.shared.put(answer.value, pasting: true)
            case let .run(command):
                defaults.set(machine.recents, forKey: Self.recentsKey)
                guard let action = actions[command.id] else { continue }
                actions = [:]
                action()
            case .startLaunchDelay:
                // Some apps, such as VS Code, ignore a menu item pressed before their window has the keyboard back.
                launchDelay = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(60))
                    guard !Task.isCancelled, let self else { return }
                    perform(machine.handle(.launchDelayEnded))
                }
            }
        }
    }

    private func show() {
        launchDelay?.cancel()
        launchDelay = nil
        pendingSnapshot = nil
        let front = NSWorkspace.shared.frontmostApplication
        target = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier
            ? lastApp.flatMap { $0.isTerminated ? nil : $0 }
            : front
        let panel = panel ?? CommandPalettePanel(rootView: CommandPaletteView(palette: self))
        self.panel = panel
        panel.motion = motion
        panel.onResignKey = { [weak self] in self?.close() }
        panel.onClickOutside = { [weak self] in self?.close() }
        panel.onResetPosition = { [weak self] in self?.resetPosition() }

        motion.onPositionUpdate = { [weak panel] cardOrigin in
            guard let panel else { return }
            let cardFrame = CGRect(origin: cardOrigin, size: CommandPalettePanel.size)
            panel.setFrameOrigin(PaletteCardLayout.windowFrame(for: cardFrame).origin)
        }
        motion.onPositionSettle = { [weak self, weak panel] cardOrigin in
            guard let self, let panel, let visible = panel.screen?.visibleFrame else { return }
            let cardFrame = CGRect(origin: cardOrigin, size: CommandPalettePanel.size)
            let saved = PalettePlacement.saved(cardFrame, visible: visible)
            self.defaults.set([Double(saved.x), Double(saved.y)], forKey: PalettePlacement.key)
        }
        motion.onHidden = { [weak self, weak panel] in
            panel?.orderOut(nil)
            self?.panelHidden()
        }

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        followTheme(on: screen)
        if let screen {
            let visible = screen.visibleFrame
            let targetFrame = PalettePlacement.frame(size: CommandPalettePanel.size, visible: visible, saved: savedPosition)
            let barFrame = store?.barPanel(BarDisplay(screen: screen).id)?.frame
            let fromBottom = barFrame.map { $0.midY < screen.frame.midY } ?? false
            panel.setFrame(PaletteCardLayout.windowFrame(for: targetFrame), display: true)
            motion.show(cardFrame: targetFrame, visible: visible, fromBottom: fromBottom)
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.handleKey(event) ?? false } ? nil : event
        }
    }

    private var savedPosition: CGPoint? {
        guard let saved = defaults.array(forKey: PalettePlacement.key) as? [Double], saved.count == 2 else { return nil }
        return CGPoint(x: saved[0], y: saved[1])
    }

    /// Forgets the saved drag location and boomerangs the panel back to its home placement on springs.
    private func resetPosition() {
        defaults.removeObject(forKey: PalettePlacement.key)
        guard let panel, let visible = panel.screen?.visibleFrame else { return }
        let home = PalettePlacement.frame(size: CommandPalettePanel.size, visible: visible, saved: nil)
        motion.springHome(to: home.origin, visible: visible)
    }

    private func hide() {
        loading?.cancel()
        loading = nil
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
        panel?.onResignKey = nil
        panel?.onClickOutside = nil
        let snapshot = pendingSnapshot
        pendingSnapshot = nil
        guard let panel, panel.isVisible else {
            panelHidden()
            return
        }
        let forCommand: Bool = if case .closing = machine.mode { true } else { false }
        motion.hide(forCommand: forCommand, snapshot: snapshot)
    }

    private func panelHidden() {
        perform(machine.handle(.hidden))
    }

    /// Arrows, Page Up and Down, Home and End, Return and Escape go to the list, except while an input method holds
    /// uncommitted marked text. ⌘↑ and ⌘↓ go to the first and last result.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard isOpen, event.window === panel else { return false }
        if (panel?.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        let control = event.modifierFlags.contains(.control), command = event.modifierFlags.contains(.command)
        switch event.keyCode {
        case 125 where command, 119:
            motion.keyPulse(.nav)
            page(.max)
        case 126 where command, 115:
            motion.keyPulse(.nav)
            page(.min)
        case 121:
            motion.keyPulse(.nav)
            page(Self.pageRows)
        case 116:
            motion.keyPulse(.nav)
            page(-Self.pageRows)
        case 125:
            motion.keyPulse(.nav)
            move(1)
        case 126:
            motion.keyPulse(.nav)
            move(-1)
        case 36 where command, 76 where command:
            motion.keyPulse(.submit)
            submitPasting()
        case 36, 76:
            motion.keyPulse(.submit)
            submit()
        case 53:
            motion.keyPulse(.escape)
            close()
        case 45 where control:
            motion.keyPulse(.nav)
            move(1)
        case 35 where control:
            motion.keyPulse(.nav)
            move(-1)
        default: return false
        }
        return true
    }

    private func load() {
        loading?.cancel()
        loading = nil
        guard machine.scope == .everything else {
            publish(PaletteSources.clipboard(), finished: true)
            return
        }
        let wanted = Set(configuration.sources), target = target, store = store
        var entries = immediateEntries(wanted)
        publish(entries, finished: false)
        loading = Task { [weak self] in
            if wanted.contains(.apps), await InstalledApps.shared.refresh() {
                guard !Task.isCancelled, let self else { return }
                entries = immediateEntries(wanted)
                let done = !wanted.contains(.menus) && !wanted.contains(.menuBarItems)
                publish(entries, finished: done)
                if done { return }
            }
            var more: [PaletteEntry] = []
            if wanted.contains(.menus), let target {
                more += await PaletteSources.menus(of: target)
                // The app's menus show as soon as they're read, without waiting for every app's menu bar items.
                guard !Task.isCancelled else { return }
                self?.publish(entries + more, finished: !wanted.contains(.menuBarItems))
            }
            if wanted.contains(.menuBarItems), let store { more += await PaletteSources.menuBarItems(store: store) }
            guard !Task.isCancelled, let self else { return }
            publish(entries + more, finished: true)
        }
    }

    private func immediateEntries(_ wanted: Set<CommandPaletteConfiguration.Source>) -> [PaletteEntry] {
        var entries = PaletteSources.immediate(wanted, store: store, target: target)
        if wanted.contains(.reflexes) { entries += sources.values.flatMap { $0() } }
        return entries
    }

    private func publish(_ entries: [PaletteEntry], finished: Bool) {
        // The history's commands as they are now, since a load still reading menus took them when it started; StableBar's
        // own commands, which they belong to, list them, and none are left once those aren't listed.
        let lists = configuration.sources.contains(.stableBar) && store != nil
        let entries = machine.scope == .everything
            ? PaletteSources.replacingClipboardCommands(in: entries, with: lists ? PaletteSources.clipboardCommands() : []) : entries
        // Only everything is kept, which holds no copy: the clipboard scope's rows carry whole copies, which go when cleared.
        published = machine.scope == .everything ? entries : []
        var seen = Set<String>()
        let unique = entries.filter { seen.insert($0.command.id).inserted }
        actions = Dictionary(unique.map { ($0.command.id, $0.run) }) { first, _ in first }
        perform(machine.handle(.commandsLoaded(unique.map(\.command), finished: finished)))
        motion.selection.move(to: machine.selection, rowCount: machine.results.count, userDriven: false)
    }
}

/// Where the palette opens: where it was last left, kept as the place of its top center on the screen, so it opens at the
/// same place on a screen of another size; otherwise centered, near the top.
enum PalettePlacement {
    static let key = "commandPalettePosition"

    static func frame(size: CGSize, visible: CGRect, saved: CGPoint?) -> CGRect {
        let midX = saved.map { visible.minX + $0.x * visible.width } ?? visible.midX
        let top = saved.map { visible.maxY - $0.y * visible.height } ?? visible.maxY - visible.height * 0.18
        let x = min(max(midX - size.width / 2, visible.minX), visible.maxX - size.width)
        let y = min(max(top - size.height, visible.minY), visible.maxY - size.height)
        return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    /// `frame`'s top center as fractions of `visible`, its screen's visible area.
    static func saved(_ frame: CGRect, visible: CGRect) -> CGPoint {
        CGPoint(x: (frame.midX - visible.minX) / visible.width, y: (visible.maxY - frame.maxY) / visible.height)
    }
}

/// The palette's window: it takes the keyboard without bringing StableBar to the front, so the app in front keeps its
/// menus and gets the keyboard back when it closes. Its footer, and its search row outside the field, pick it up to
/// carry or throw with momentum; a double click there boomerangs it back home.
final class CommandPalettePanel: NSPanel {
    static let size = CGSize(width: PaletteCardLayout.width, height: PaletteCardLayout.maxHeight)
    /// The heights of the search row and of the footer, which move the panel.
    static let header: CGFloat = PaletteCardLayout.headerHeight, footer: CGFloat = PaletteCardLayout.footerHeight
    weak var motion: PaletteMotion?
    var onResignKey: (() -> Void)?
    var onClickOutside: (() -> Void)?
    var onResetPosition: (() -> Void)?
    private var draggingPanel = false
    private var pushedCursor = false

    /// Lets the transparent overshoot padding extend past screen edges while `PaletteDragBounds` constrains the visible
    /// card itself with rubber-band resistance.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            let card = visibleCardRect
            let grabHalo = card.insetBy(dx: -8, dy: -8)
            guard grabHalo.contains(event.locationInWindow) else {
                onClickOutside?()
                return
            }
            if movesPanel(at: event.locationInWindow, in: card) {
                if event.clickCount == 2 {
                    onResetPosition?()
                } else if let context = dragScreenContext {
                    draggingPanel = true
                    let grabOffsetX = Double(event.locationInWindow.x - card.midX)
                    motion?.beginDrag(mouse: NSEvent.mouseLocation,
                                      cardOrigin: PaletteCardLayout.cardFrame(for: frame).origin,
                                      visible: context.visible,
                                      openEdges: context.openEdges,
                                      grabOffsetX: grabOffsetX)
                    pushClosedHand()
                }
            } else {
                super.sendEvent(event)
            }
        case .rightMouseDown:
            guard visibleCardRect.insetBy(dx: -8, dy: -8).contains(event.locationInWindow) else {
                onClickOutside?()
                return
            }
            super.sendEvent(event)
        case .leftMouseDragged where draggingPanel:
            if let context = dragScreenContext {
                motion?.drag(mouse: NSEvent.mouseLocation, visible: context.visible, openEdges: context.openEdges)
            }
        case .leftMouseUp where draggingPanel:
            draggingPanel = false
            popClosedHand()
            if let visible = settleVisibleFrame {
                motion?.endDrag(visible: visible)
            }
        default:
            super.sendEvent(event)
        }
    }

    private var visibleCardRect: CGRect { PaletteCardLayout.cardRectInWindow }

    private var dragScreenContext: (visible: CGRect, openEdges: PaletteOpenEdges)? {
        let screens = NSScreen.screens
        let mouse = NSEvent.mouseLocation
        guard let active = screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? screen ?? NSScreen.main else {
            return nil
        }
        return (active.visibleFrame, PaletteOpenEdges.of(active.frame, among: screens.map(\.frame)))
    }

    /// The screen where the card's center currently sits, so a cross-monitor drag settles onto the display it moved to.
    private var settleVisibleFrame: CGRect? {
        let card = PaletteCardLayout.cardFrame(for: frame)
        let center = CGPoint(x: card.midX, y: card.midY)
        return NSScreen.screens.first { $0.frame.contains(center) }?.visibleFrame
            ?? dragScreenContext?.visible
    }

    /// The footer, the forgiving halo just outside the card rim, and the search row except its field and trailing buttons.
    private func movesPanel(at point: NSPoint, in card: CGRect) -> Bool {
        if !card.contains(point) { return true }
        let localX = point.x - card.minX
        let localY = point.y - card.minY
        if localY <= Self.footer { return true }
        guard localY >= card.height - Self.header, localX < card.width - 64 else { return false }
        let hit = contentView?.hitTest(contentView?.convert(point, from: nil) ?? point)
        return !(hit is NSText || hit is NSTextField || hit?.superview is NSTextField)
    }

    private func pushClosedHand() {
        guard !pushedCursor else { return }
        pushedCursor = true
        NSCursor.closedHand.push()
    }

    private func popClosedHand() {
        guard pushedCursor else { return }
        pushedCursor = false
        NSCursor.pop()
    }

    init(rootView: some View) {
        super.init(contentRect: NSRect(origin: .zero, size: PaletteCardLayout.panelSize),
                   styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .popUpMenu
        backgroundColor = .clear
        isOpaque = false
        // Drawn inside SwiftUI so the shadow lifts and softens smoothly with drag and height morphs.
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        contentView = NSHostingView(rootView: rootView)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func resignKey() {
        if draggingPanel {
            draggingPanel = false
            popClosedHand()
            motion?.cancelDrag()
        }
        super.resignKey()
        onResignKey?()
    }
}

/// Registers one of the palette's system-wide shortcuts with Carbon, which needs no permission, unlike watching every key.
/// Each registration hears every shortcut StableBar registers and answers only its own, known by `id`.
@MainActor
final class PaletteHotKeyRegistration {
    private let id: UInt32
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var registered: HotKeyShortcut?
    private var action: (@MainActor () -> Void)?

    init(id: UInt32) {
        self.id = id
    }

    /// Registers `shortcut` without discarding a working previous binding if the new one conflicts with another app.
    @discardableResult
    func register(_ shortcut: HotKeyShortcut?, action: @escaping @MainActor () -> Void) -> Bool {
        self.action = action
        guard shortcut != registered else { return true }
        guard let shortcut else {
            if let hotKey { UnregisterEventHotKey(hotKey) }
            hotKey = nil
            registered = nil
            return true
        }
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, data in
                guard let data, let event else { return OSStatus(eventNotHandledErr) }
                var pressed = EventHotKeyID()
                guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                        MemoryLayout<EventHotKeyID>.size, nil, &pressed) == noErr else { return OSStatus(eventNotHandledErr) }
                let registration = Unmanaged<PaletteHotKeyRegistration>.fromOpaque(data).takeUnretainedValue()
                return MainActor.assumeIsolated {
                    guard pressed.signature == PaletteHotKeyRegistration.signature, pressed.id == registration.id else { return OSStatus(eventNotHandledErr) }
                    registration.action?()
                    return noErr
                }
            }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        // Try registering the new binding before letting go of the previous one.
        let id = EventHotKeyID(signature: Self.signature, id: id)
        var candidate: EventHotKeyRef?
        guard RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, id, GetApplicationEventTarget(), 0, &candidate) == noErr else {
            return false
        }
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = candidate
        registered = shortcut
        return true
    }

    /// "SBCP": StableBar's command palette.
    private nonisolated static let signature: OSType = 0x5342_4350
}

/// Watches the modifier keys for the palette's double presses, one for each scope, in other apps and in StableBar's own
/// windows, so a double press closes the open palette too. macOS passes other apps' keys on only with Accessibility
/// access.
@MainActor
final class PaletteDoublePress {
    private var keys: [(key: DoublePressKey, scope: CommandPaletteStateMachine.Scope)] = []
    private var machines: [DoublePressStateMachine] = []
    private var monitors: [Any] = []

    func watch(_ keys: [(DoublePressKey, CommandPaletteStateMachine.Scope)]) {
        guard keys.map(\.0) != self.keys.map(\.key) || keys.map(\.1) != self.keys.map(\.scope) else { return }
        self.keys = keys.map { (key: $0.0, scope: $0.1) }
        machines = keys.map { _ in DoublePressStateMachine() }
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        guard !keys.isEmpty else { return }
        let types: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: types, handler: { event in
            let change = PaletteDoublePress.change(event)
            MainActor.assumeIsolated { CommandPalette.shared.doublePress.handle(change) }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: types, handler: { event in
            let change = PaletteDoublePress.change(event)
            MainActor.assumeIsolated { CommandPalette.shared.doublePress.handle(change) }
            return event
        }) { monitors.append(local) }
    }

    /// A change of the modifier keys as its key code, flags and time, or nil for another key or a click. Only a key
    /// event has a key code.
    private nonisolated static func change(_ event: NSEvent) -> (keyCode: Int, flags: UInt, time: TimeInterval)? {
        event.type == .flagsChanged ? (Int(event.keyCode), UInt(event.modifierFlags.rawValue), event.timestamp) : nil
    }

    private func handle(_ change: (keyCode: Int, flags: UInt, time: TimeInterval)?) {
        for (index, watched) in keys.enumerated() {
            let event = change.map { watched.key.event(keyCode: $0.keyCode, flags: $0.flags, time: $0.time) } ?? .interrupted
            if machines[index].handle(event).contains(.trigger) { CommandPalette.shared.toggle(watched.scope) }
        }
    }
}
