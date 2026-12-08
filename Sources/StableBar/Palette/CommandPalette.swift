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
    private(set) var hotkeyConflict: String?
    private(set) var clipboardHotkeyConflict: String?
    private(set) var clipboardDoublePressConflict: String?
    @ObservationIgnored weak var store: BarStore?
    @ObservationIgnored private(set) var configuration = CommandPaletteConfiguration()
    @ObservationIgnored private var actions: [String: @MainActor () -> Void] = [:]
    @ObservationIgnored private var sources: [String: @MainActor () -> [PaletteEntry]] = [:]
    @ObservationIgnored private var panel: CommandPalettePanel?
    @ObservationIgnored private let panelMotion = PanelMotion()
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

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        machine = CommandPaletteStateMachine(recents: defaults.stringArray(forKey: Self.recentsKey) ?? [], enabled: false)
    }

    var isOpen: Bool { machine.mode == .open }
    /// Whether the configuration turned the palette on. Off, nothing opens it, its clipboard history keeps nothing and
    /// it doesn't follow the app in front.
    var isEnabled: Bool { machine.mode != .off }
    /// What the panel says when it lists nothing.
    var emptyMessage: String {
        let query = machine.query
        guard machine.scope == .clipboard else { return query.isEmpty ? "Nothing to show" : "No commands match “\(query)”" }
        if ClipboardHistory.shared.machine.mode == .off { return "Clipboard history is off. Turn it on in Settings › Labs › Command palette." }
        if Autopilot.shared.screenSharing { return "Hidden while your screen is shared" }
        return query.isEmpty ? "Nothing copied yet" : "Nothing you copied matches “\(query)”"
    }

    /// Whether the panel still has the keyboard, as it does until it has faded out.
    var holdsKeyboard: Bool { panel?.isVisible == true }

    func configure(_ configuration: CommandPaletteConfiguration) {
        self.configuration = configuration
        perform(machine.handle(.configure(limit: configuration.limit, enabled: configuration.enabled)))
        ClipboardHistory.shared.configure(configuration.enabled ? configuration.clipboard : ClipboardHistoryConfiguration())
        registerShortcuts()
        followFrontApp(configuration.enabled)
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
    func showSample(_ commands: [PaletteCommand], query: String) {
        machine = CommandPaletteStateMachine()
        _ = machine.handle(.open(.everything))
        _ = machine.handle(.commandsLoaded(commands, finished: true))
        _ = machine.handle(.queryChanged(query))
    }

    func open(_ scope: CommandPaletteStateMachine.Scope = .everything) { perform(machine.handle(.open(scope))) }
    func close() { perform(machine.handle(.close)) }
    func toggle(_ scope: CommandPaletteStateMachine.Scope = .everything) { perform(machine.handle(.toggle(scope))) }
    func setQuery(_ query: String) { perform(machine.handle(.queryChanged(query))) }
    func move(_ rows: Int) { perform(machine.handle(.move(rows))) }
    func submit() { perform(machine.handle(.submit)) }
    func submitPasting() { perform(machine.handle(.submitPasting)) }
    func choose(_ id: String) { perform(machine.handle(.choose(id))) }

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
        let front = NSWorkspace.shared.frontmostApplication
        target = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier
            ? lastApp.flatMap { $0.isTerminated ? nil : $0 }
            : front
        let panel = panel ?? CommandPalettePanel(rootView: CommandPaletteView(palette: self))
        self.panel = panel
        panel.onResignKey = { CommandPalette.shared.close() }
        panel.onMoved = { CommandPalette.shared.moved(to: $0) }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            let targetFrame = PalettePlacement.frame(size: CommandPalettePanel.size, visible: visible, saved: savedPosition)
            panelMotion.show(panel, frame: targetFrame, travel: 10, duration: 0.19, makeKey: true)
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { CommandPalette.shared.handleKey(event) } ? nil : event
        }
    }

    private var savedPosition: CGPoint? {
        guard let saved = defaults.array(forKey: PalettePlacement.key) as? [Double], saved.count == 2 else { return nil }
        return CGPoint(x: saved[0], y: saved[1])
    }

    /// Keeps where the panel was dragged, on the screen it's mostly on, or forgets it and puts the panel back.
    private func moved(to frame: NSRect?) {
        guard let panel else { return }
        guard let frame else {
            defaults.removeObject(forKey: PalettePlacement.key)
            guard let visible = panel.screen?.visibleFrame else { return }
            let home = PalettePlacement.frame(size: CommandPalettePanel.size, visible: visible, saved: nil)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.2
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(home, display: true)
            }
            return
        }
        guard let visible = panel.screen?.visibleFrame else { return }
        let saved = PalettePlacement.saved(frame, visible: visible)
        defaults.set([Double(saved.x), Double(saved.y)], forKey: PalettePlacement.key)
    }

    private func hide() {
        loading?.cancel()
        loading = nil
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
        panel?.onResignKey = nil
        guard let panel else {
            panelHidden()
            return
        }
        panelMotion.hide(panel, travel: 8, duration: 0.14) { orderedOut in
            if orderedOut { CommandPalette.shared.panelHidden() }
        }
    }

    private func panelHidden() {
        perform(machine.handle(.hidden))
    }

    /// Arrows, Return and Escape go to the list, except while an input method holds uncommitted marked text.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard isOpen, event.window === panel else { return false }
        if (panel?.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        let control = event.modifierFlags.contains(.control), command = event.modifierFlags.contains(.command)
        switch event.keyCode {
        case 125: move(1)
        case 126: move(-1)
        case 36 where command, 76 where command: submitPasting()
        case 36, 76: submit()
        case 53: close()
        case 45 where control: move(1)
        case 35 where control: move(-1)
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
        var entries = PaletteSources.immediate(Set(configuration.sources), store: store, target: target)
        if configuration.sources.contains(.reflexes) { entries += sources.values.flatMap { $0() } }
        publish(entries, finished: false)
        let wanted = Set(configuration.sources), target = target, store = store
        loading = Task { [weak self] in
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
/// menus and gets the keyboard back when it closes. Its footer, and its search row outside the field, move it; a double
/// click there puts it back in its first place.
final class CommandPalettePanel: NSPanel {
    static let size = CGSize(width: 640, height: 392)
    /// The heights of the search row and of the footer, which move the panel.
    static let header: CGFloat = 52, footer: CGFloat = 30
    var onResignKey: (() -> Void)?
    /// Called with the panel's frame once a drag moved it, or nil when a double click put it back.
    var onMoved: ((NSRect?) -> Void)?
    private var drag: (mouse: NSPoint, origin: NSPoint)?

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown where movesPanel(at: event.locationInWindow):
            if event.clickCount == 2 {
                onMoved?(nil)
            } else {
                drag = (NSEvent.mouseLocation, frame.origin)
            }
        case .leftMouseDragged where drag != nil:
            let mouse = NSEvent.mouseLocation
            setFrameOrigin(NSPoint(x: drag!.origin.x + mouse.x - drag!.mouse.x, y: drag!.origin.y + mouse.y - drag!.mouse.y))
        case .leftMouseUp where drag != nil:
            if frame.origin != drag!.origin { onMoved?(frame) }
            drag = nil
        default:
            super.sendEvent(event)
        }
    }

    /// The footer, and the search row except its field and the buttons at its end.
    private func movesPanel(at point: NSPoint) -> Bool {
        let height = frame.height
        if point.y <= Self.footer { return true }
        guard point.y >= height - Self.header, point.x < frame.width - 64 else { return false }
        let hit = contentView?.hitTest(contentView?.convert(point, from: nil) ?? point)
        return !(hit is NSText || hit is NSTextField || hit?.superview is NSTextField)
    }

    init(rootView: some View) {
        super.init(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .popUpMenu
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        contentView = NSHostingView(rootView: rootView)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func resignKey() {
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
