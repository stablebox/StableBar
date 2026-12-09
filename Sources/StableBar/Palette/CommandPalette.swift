import Accessibility
import AppKit
import Carbon
import SwiftUI

/// What a palette source offers: a command and what running it does, or, for a switch, what setting it does.
struct PaletteEntry {
    let command: PaletteCommand
    let run: @MainActor () -> Void
    /// Sets a switch, whose command has `isOn`, to the state given, while the palette stays open; its work, if any,
    /// ends with why it failed, or nil.
    var flip: (@MainActor (Bool) -> Task<String?, Never>?)?

    init(command: PaletteCommand, flip: (@MainActor (Bool) -> Task<String?, Never>?)? = nil, run: @escaping @MainActor () -> Void) {
        self.command = command
        self.flip = flip
        self.run = run
    }

    /// Runs `work` at once, as a switch's flip that ends with why it failed, or nil once it worked.
    @MainActor static func attempt(_ work: () throws -> Void) -> Task<String?, Never>? {
        do {
            try work()
            return nil
        } catch {
            let message = (error as? CommandFailure)?.message ?? error.localizedDescription
            return Task { message }
        }
    }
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
    @ObservationIgnored private var lookDisplay: BarDisplay?
    @ObservationIgnored weak var store: BarStore?
    @ObservationIgnored private(set) var configuration = CommandPaletteConfiguration()
    @ObservationIgnored private var actions: [String: @MainActor () -> Void] = [:]
    @ObservationIgnored private var flips: [String: @MainActor (Bool) -> Task<String?, Never>?] = [:]
    @ObservationIgnored private var sources: [String: @MainActor () -> [PaletteEntry]] = [:]
    @ObservationIgnored private var panel: CommandPalettePanel?
    @ObservationIgnored private var pendingSnapshot: PaletteDepartingSnapshot?
    /// The way the last arrow pushed, so an arm's end pushes the cross back that way.
    @ObservationIgnored private var push: (x: Double, y: Double)?
    /// The summary VoiceOver says once typing or a late source settles.
    @ObservationIgnored private var announcement: Task<Void, Never>?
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
        send(.configure(limit: configuration.limit, enabled: configuration.enabled))
        followTheme()
        ClipboardHistory.shared.configure(configuration.enabled ? configuration.clipboard : ClipboardHistoryConfiguration())
        registerShortcuts()
        followFrontApp(configuration.enabled)
        // Reads the installed apps ahead, so the first opening lists them at once.
        if configuration.enabled && configuration.sources.contains(.apps) { Task { await InstalledApps.shared.refresh() } }
    }

    /// The bar's mode on the palette's screen, whose `mode` states restyle it; the panel follows it while open.
    var mode: ModePresentation { store?.barPresentation.modePresentation(on: lookScreen) ?? ModePresentation() }

    /// Wears the bar theme's popup style on `screen`, or on the screen it last opened on, and its light or dark: the
    /// theme's, or with `followsWallpaper` that of the bar on that screen.
    func followTheme(on screen: NSScreen? = nil) {
        if let screen {
            let display = BarDisplay(screen: screen)
            lookDisplay = display
            lookScreen = ScreenKind(display)
        }
        guard let store else { return }
        look = PaletteLook(store.configuration, on: lookScreen, mode: mode)
        let follows = store.configuration?.bar(on: lookScreen).followsWallpaper == true
        panel?.appearance = look.windowAppearance
            ?? (follows ? lookDisplay.flatMap { store.barPanel($0.id)?.appearance } : nil)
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
    }

    func open(_ scope: CommandPaletteStateMachine.Scope = .everything) { send(.open(scope)) }
    func close() { send(.close) }
    func toggle(_ scope: CommandPaletteStateMachine.Scope = .everything) { send(.toggle(scope)) }

    func setQuery(_ query: String) {
        guard isOpen, query != machine.query else { return }
        send(.queryChanged(query))
    }

    func move(_ rows: Int) { send(.move(rows)) }

    /// The rows Page Up and Page Down move in an arm: about those a side arm shows, less one kept in view.
    static let pageRows = 5

    /// Moves the selection by `rows` without wrapping, as Page Up, Page Down, Home and End do; at an end it pushes back.
    func page(_ rows: Int) {
        guard isOpen, !machine.results.isEmpty else { return }
        let previous = machine.selection
        send(.page(rows))
        if machine.selection == previous { motion.pushBack(x: 0, y: rows > 0 ? 1 : -1) }
    }

    func submit() { send(.submit) }
    func submitPasting() { send(.submitPasting) }
    func choose(_ id: String) { send(.choose(id)) }
    func flip(_ id: String) { send(.flip(id)) }
    func focus(_ axis: CommandPaletteStateMachine.Axis) { send(.focus(axis)) }
    /// Copies the answer's choice at `index`, or the world clock's time there.
    func copyAnswer(_ index: Int) { send(.copyAnswer(index)) }

    /// The world clock's places now, as the north arm shows them.
    static func clockPlaces(at date: Date = .now) -> [PaletteWorldClock.Place] {
        PaletteWorldClock.places(here: .autoupdatingCurrent, at: date)
    }

    /// Hands `event` to the state machine, keeps what the panel showed for its way out when it closes, gives the motion
    /// its cue, tells VoiceOver what changed and performs the effects.
    private func send(_ event: CommandPaletteStateMachine.Event) {
        let before = machine
        let effects = machine.handle(event)
        var chosen: String?
        if case let .closing(command) = machine.mode { chosen = command.id }
        if effects.contains(where: { if case .copy = $0 { true } else { false } }) { chosen = PaletteAnswer.commandID }
        if effects.contains(.hide) {
            pendingSnapshot = Self.snapshot(of: before, chosenID: chosen)
            if chosen != nil { motion.selection.triggerCommit() }
        }
        if before.mode == .open, isOpen {
            if before.scope != machine.scope { motion.flipScope(toClipboard: machine.scope == .clipboard) }
            switch event {
            case .move, .page, .arrow, .cycle, .focus:
                if before.axis != machine.axis || before.selection != machine.selection || before.chip != machine.chip { motion.detent() }
            default:
                break
            }
        }
        announce(event, before: before)
        perform(effects)
    }

    private static func snapshot(of machine: CommandPaletteStateMachine, chosenID: String?) -> PaletteDepartingSnapshot {
        PaletteDepartingSnapshot(scope: machine.scope, query: machine.query, results: machine.results,
                                 selection: machine.selection, chosenID: chosenID, machine: machine)
    }

    /// Says what changed with VoiceOver, since the arrows move the focus while the search field keeps the keyboard. A
    /// summary of the results waits for typing or the sources to pause.
    private func announce(_ event: CommandPaletteStateMachine.Event, before: CommandPaletteStateMachine) {
        guard NSWorkspace.shared.isVoiceOverEnabled, machine != before else { return }
        switch event {
        case .open, .queryChanged, .commandsLoaded:
            announcement?.cancel()
            announcement = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, isOpen else { return }
                AccessibilityNotification.Announcement(PaletteAnnouncement.summary(machine)).post()
            }
        default:
            let now = Date.now
            let clocks = Self.clockPlaces(at: now).map { "\($0.name), \(PaletteWorldClock.time($0, at: now))" }
            if let message = PaletteAnnouncement.change(from: before, to: machine, clocks: clocks) {
                AccessibilityNotification.Announcement(message).post()
            }
        }
    }

    private func perform(_ effects: [CommandPaletteStateMachine.Effect]) {
        for effect in effects {
            switch effect {
            case .show: show()
            case .hide: hide()
            case .loadCommands: load()
            case let .copy(answer): ClipboardHistory.shared.put(answer.value, pasting: false)
            case let .paste(answer): ClipboardHistory.shared.put(answer.value, pasting: true)
            case let .copyClock(index):
                let now = Date.now
                let places = Self.clockPlaces(at: now)
                guard places.indices.contains(index) else { continue }
                ClipboardHistory.shared.put(PaletteWorldClock.time(places[index], at: now), pasting: false)
            case let .run(command):
                defaults.set(machine.recents, forKey: Self.recentsKey)
                guard let action = actions[command.id] else { continue }
                actions = [:]
                flips = [:]
                action()
            case let .flip(id, on, generation):
                defaults.set(machine.recents, forKey: Self.recentsKey)
                let title = machine.commands.first { $0.id == id }?.title ?? "Switch"
                motion.click()
                guard let work = flips[id]?(on) else {
                    send(.flipSucceeded(id, generation: generation))
                    continue
                }
                Task { [weak self] in
                    let failure = await work.value
                    guard let self else { return }
                    guard let failure else {
                        send(.flipSucceeded(id, generation: generation))
                        return
                    }
                    // Once the palette is gone, its row can't say why, so a toast does. A newer flip supersedes this one.
                    if isOpen, machine.flipGeneration[id] == generation {
                        send(.flipFailed(id, failure, generation: generation))
                    } else if !isOpen || machine.flipGeneration[id] == nil {
                        FeedbackToast.shared.show(title, detail: failure, symbol: "exclamationmark.triangle.fill", tone: .warning)
                    }
                }
            case .edge:
                // An arm's end pushes the cross back the way the arrow went; a dimmed command shakes it off.
                if let push { motion.pushBack(x: push.x, y: push.y) } else { motion.refuse() }
            case .startLaunchDelay:
                // Some apps, such as VS Code, ignore a menu item pressed before their window has the keyboard back.
                launchDelay = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(60))
                    guard !Task.isCancelled, let self else { return }
                    send(.launchDelayEnded)
                }
            }
        }
        panel?.hubOffset = CruciformLayout.yieldOffset(toward: motion.feel.reduced ? nil : Self.arm(machine.axis, scope: machine.scope))
    }

    /// The arm the field gives way from, none while the focus is at rest or in the clipboard history's own scope.
    static func arm(_ axis: CommandPaletteStateMachine.Axis, scope: CommandPaletteStateMachine.Scope) -> CruciformLayout.Arm? {
        scope == .everything ? axis.arm : nil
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
        send(.clocksChanged(Self.clockPlaces().count))
        panel.motion = motion
        panel.onResignKey = { [weak self] in self?.close() }
        panel.onClickOutside = { [weak self] in self?.close() }
        panel.onResetPosition = { [weak self] in self?.resetPosition() }

        motion.onPositionUpdate = { [weak self, weak panel] cardOrigin in
            guard let self, let panel else { return }
            panel.setFrameOrigin(PaletteCardLayout.windowFrame(for: CGRect(origin: cardOrigin, size: motion.cardSize)).origin)
        }
        motion.onPositionSettle = { [weak self, weak panel] cardOrigin in
            guard let self, let panel, let visible = panel.screen?.visibleFrame else { return }
            let saved = PalettePlacement.saved(CGRect(origin: cardOrigin, size: motion.cardSize), visible: visible)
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
            let size = PalettePlacement.size(CruciformLayout.panel, visible: visible)
            let targetFrame = PalettePlacement.frame(size: size, visible: visible, saved: savedPosition)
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

    /// Forgets the saved drag location and boomerangs the panel back to the middle of the screen on springs.
    private func resetPosition() {
        defaults.removeObject(forKey: PalettePlacement.key)
        guard let panel, let visible = panel.screen?.visibleFrame else { return }
        let home = PalettePlacement.frame(size: motion.cardSize, visible: visible, saved: nil)
        motion.springHome(to: home.origin, visible: visible)
    }

    private func hide() {
        loading?.cancel()
        loading = nil
        announcement?.cancel()
        announcement = nil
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
        send(.hidden)
    }

    /// Arrows, Tab, Page Up and Down, Home and End, Return, Escape and Space on a switch go to the arms, except while an
    /// input method holds uncommitted marked text; ← and → move the field's caret until it's at the end they point to.
    /// ⌘↑ and ⌘↓ go to the first and last result, ⌘Return pastes an answer.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard isOpen, event.window === panel else { return false }
        let field = panel?.firstResponder as? NSTextView
        if field?.hasMarkedText() == true { return false }
        let control = event.modifierFlags.contains(.control), command = event.modifierFlags.contains(.command)
        switch event.keyCode {
        case 125 where command, 119: page(.max)
        case 126 where command, 115: page(.min)
        case 121: page(Self.pageRows)
        case 116: page(-Self.pageRows)
        case 36 where command, 76 where command: submitPasting()
        case 36, 76: submit()
        case 53: send(.escape)
        case 48: send(.cycle(event.modifierFlags.contains(.shift) ? -1 : 1))
        // In an arm, Space presses the result in focus rather than typing into the field, which would bring the focus
        // back to it.
        case 49 where machine.axis != machine.home && !control:
            if let selected = machine.selected, selected.isOn != nil, machine.axis != .north { flip(selected.id) } else { submit() }
        case 123, 124, 125, 126:
            let direction: CommandPaletteStateMachine.Direction = switch event.keyCode {
            case 123: .left
            case 124: .right
            case 125: .down
            default: .up
            }
            let range = field?.selectedRange() ?? NSRange(location: 0, length: 0)
            let length = (field?.string as NSString?)?.length ?? 0
            let start = range.location == 0 && range.length == 0, end = range.location + range.length == length && range.length == 0
            // In right-to-left text, ← moves toward the text's end.
            let writing = field?.baseWritingDirection ?? .natural
            let rightToLeft = writing == .rightToLeft || (writing == .natural && NSApp.userInterfaceLayoutDirection == .rightToLeft)
            let caret = CommandPaletteStateMachine.Caret(atStart: rightToLeft ? end : start, atEnd: rightToLeft ? start : end)
            guard machine.takes(direction, caret: caret) else { return false }
            push = switch direction {
            case .left: (-1, 0)
            case .right: (1, 0)
            case .up: (0, -1)
            case .down: (0, 1)
            }
            send(.arrow(direction, caret: caret))
            push = nil
        default:
            // ⌃N and ⌃P, by the letter typed, so they follow the keyboard's layout.
            switch control ? event.charactersIgnoringModifiers?.lowercased() : nil {
            case "n": move(1)
            case "p": move(-1)
            default: return false
            }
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
        var entries = machine.scope == .everything
            ? PaletteSources.replacingClipboardCommands(in: entries, with: lists ? PaletteSources.clipboardCommands() : []) : entries
        // Only everything is kept, without its copies: they carry whole texts and images, which go when cleared, so the
        // west arm reads the history again each time.
        if machine.scope == .everything {
            entries = entries.filter { $0.command.kind != .clipboard }
            published = entries
            entries += PaletteSources.memory()
        } else {
            published = []
        }
        var seen = Set<String>()
        let unique = entries.filter { seen.insert($0.command.id).inserted }
        actions = Dictionary(unique.map { ($0.command.id, $0.run) }) { first, _ in first }
        flips = Dictionary(unique.compactMap { entry in entry.flip.map { (entry.command.id, $0) } }) { first, _ in first }
        send(.commandsLoaded(unique.map(\.command), finished: finished))
    }
}

/// Where the palette opens: where it was last left, kept as the place of its top center on the screen, so it opens at the
/// same place on a screen of another size; otherwise in the middle of the screen.
enum PalettePlacement {
    static let key = "commandPalettePosition"

    /// `size`, made no bigger than the screen's visible area.
    static func size(_ size: CGSize, visible: CGRect) -> CGSize {
        CGSize(width: min(size.width, visible.width.rounded(.down)), height: min(size.height, visible.height.rounded(.down)))
    }

    static func frame(size: CGSize, visible: CGRect, saved: CGPoint?) -> CGRect {
        let midX = saved.map { visible.minX + $0.x * visible.width } ?? visible.midX
        let top = saved.map { visible.maxY - $0.y * visible.height } ?? visible.midY + size.height / 2
        let x = min(max(midX - size.width / 2, visible.minX), visible.maxX - size.width)
        let y = min(max(top - size.height, visible.minY), visible.maxY - size.height)
        return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    /// `frame`'s top center as fractions of `visible`, its screen's visible area.
    static func saved(_ frame: CGRect, visible: CGRect) -> CGPoint {
        CGPoint(x: (frame.midX - visible.minX) / visible.width, y: (visible.maxY - frame.maxY) / visible.height)
    }
}

/// The palette's window: a clear, frameless panel the size of the whole cross, padded for its motion, where only the
/// search field and the arms draw; a click on the clear space between them closes the palette. It takes the keyboard
/// without bringing StableBar to the front, so the app in front keeps its menus and gets the keyboard back when it
/// closes. The search field's frame outside the text picks it up to carry or throw with momentum; a double click there
/// boomerangs it back to the middle of the screen.
final class CommandPalettePanel: NSPanel {
    static let size = CruciformLayout.panel
    weak var motion: PaletteMotion?
    var onResignKey: (() -> Void)?
    var onClickOutside: (() -> Void)?
    var onResetPosition: (() -> Void)?
    /// How far the search field has given way from the arm in focus, with y growing downward as in SwiftUI.
    var hubOffset = CGSize.zero
    private var draggingPanel = false
    private var pushedCursor = false
    /// Whether the pointer shows the open hand over the field's edge.
    private var grabbable = false

    /// Lets the transparent overshoot padding extend past screen edges while `PaletteDragBounds` constrains the visible
    /// card itself with rubber-band resistance.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            let card = visibleCardRect
            guard card.contains(event.locationInWindow) else {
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
            guard visibleCardRect.contains(event.locationInWindow) else {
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
            updateCursor(at: event.locationInWindow)
        case .mouseMoved:
            super.sendEvent(event)
            updateCursor(at: event.locationInWindow)
        default:
            super.sendEvent(event)
        }
    }

    private var visibleCardRect: CGRect { PaletteCardLayout.cardRect(inWindowOf: frame.size) }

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

    private func updateCursor(at point: NSPoint) {
        guard !draggingPanel else { return }
        let over = movesPanel(at: point, in: visibleCardRect)
        if over {
            NSCursor.openHand.set()
        } else if grabbable {
            NSCursor.arrow.set()
        }
        grabbable = over
    }

    /// The search field's frame, where it has given way to, except its text and the buttons at its end.
    private func movesPanel(at point: NSPoint, in card: CGRect) -> Bool {
        let hub = CruciformLayout.hubFrame(in: card.size)
            .offsetBy(dx: card.minX + hubOffset.width, dy: card.minY - hubOffset.height)
        guard hub.insetBy(dx: -4, dy: -4).contains(point), point.x < hub.maxX - CruciformLayout.hubTrailing else { return false }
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
        // Each arm draws its own shadow; the window's would outline the whole clear cross.
        hasShadow = false
        // The clear space between the arms takes clicks, which close the palette as a click outside a menu does,
        // rather than passing them to the app behind wherever nothing is drawn.
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let hosting = NSHostingView(rootView: rootView)
        // The panel sets its size for the screen, which the cross fills, rather than taking the view's.
        hosting.sizingOptions = []
        contentView = hosting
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
