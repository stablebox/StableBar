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
/// chosen. Other features can add commands with `register(source:_:)`.
@MainActor @Observable
final class CommandPalette {
    static var shared = CommandPalette()
    static let recentsKey = "commandPaletteRecents"

    private(set) var machine: CommandPaletteStateMachine
    private(set) var hotkeyConflict: String?
    @ObservationIgnored weak var store: BarStore?
    @ObservationIgnored private(set) var configuration = CommandPaletteConfiguration()
    @ObservationIgnored private var actions: [String: @MainActor () -> Void] = [:]
    @ObservationIgnored private var sources: [String: @MainActor () -> [PaletteEntry]] = [:]
    @ObservationIgnored private var panel: CommandPalettePanel?
    @ObservationIgnored private let panelMotion = PanelMotion()
    @ObservationIgnored private var loading: Task<Void, Never>?
    /// The command chosen, waiting for the panel to be gone so the app in front has the keyboard back.
    @ObservationIgnored private var chosen: (@MainActor () -> Void)?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var keys: Any?
    @ObservationIgnored private let hotKey = PaletteHotKeyRegistration()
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
        machine = CommandPaletteStateMachine(recents: defaults.stringArray(forKey: Self.recentsKey) ?? [])
    }

    var isOpen: Bool { machine.mode == .open }

    func configure(_ configuration: CommandPaletteConfiguration) {
        self.configuration = configuration
        perform(machine.handle(.configure(limit: configuration.limit)))
        registerShortcuts()
    }

    /// Lets go of the shortcut and the double press while Settings records a new shortcut, and takes them back after.
    func pauseShortcuts(_ paused: Bool) {
        guard paused != shortcutsPaused else { return }
        shortcutsPaused = paused
        registerShortcuts()
    }

    private func registerShortcuts() {
        let shortcut = shortcutsPaused ? nil : configuration.hotkey
        let registered = hotKey.register(shortcut) { CommandPalette.shared.toggle() }
        doublePress.watch(shortcutsPaused ? nil : configuration.doublePress) { CommandPalette.shared.toggle() }
        guard !shortcutsPaused else { return }
        if let shortcut, !registered {
            hotkeyConflict = "“\(shortcut.display)” is already in use by another app or macOS."
        } else {
            hotkeyConflict = nil
        }
        if activation == nil {
            noteFront(NSWorkspace.shared.frontmostApplication)
            activation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                                           object: nil, queue: .main) { note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated { CommandPalette.shared.noteFront(app) }
            }
        }
    }

    private func noteFront(_ app: NSRunningApplication?) {
        guard let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        lastApp = app
    }

    /// Adds commands from elsewhere in StableBar, read each time the palette opens.
    func register(source id: String, _ entries: @escaping @MainActor () -> [PaletteEntry]) {
        sources[id] = entries
    }

    func unregister(source id: String) {
        sources[id] = nil
    }

    func open() { perform(machine.handle(.open)) }
    func close() { perform(machine.handle(.close)) }
    func toggle() { perform(machine.handle(.toggle)) }
    func setQuery(_ query: String) { perform(machine.handle(.queryChanged(query))) }
    func move(_ rows: Int) { perform(machine.handle(.move(rows))) }
    func submit() { perform(machine.handle(.submit)) }
    func choose(_ id: String) { perform(machine.handle(.choose(id))) }

    private func perform(_ effects: [CommandPaletteStateMachine.Effect]) {
        for effect in effects {
            switch effect {
            case .show: show()
            case .hide: hide()
            case .loadCommands: load()
            case let .run(command):
                defaults.set(machine.recents, forKey: Self.recentsKey)
                guard let action = actions[command.id] else { continue }
                actions = [:]
                chosen = action
                if panel?.isVisible != true { runChosen() }
            }
        }
    }

    /// Runs the chosen command once the panel is gone. Reopening the palette before then drops it.
    private func runChosen() {
        guard let action = chosen else { return }
        chosen = nil
        // Some apps, such as VS Code, ignore a menu item pressed before their window has the keyboard back.
        running = Task {
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            action()
        }
    }

    private func show() {
        chosen = nil
        running?.cancel()
        running = nil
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
        if let panel {
            panelMotion.hide(panel, travel: 8, duration: 0.14) { orderedOut in
                if orderedOut { CommandPalette.shared.runChosen() }
            }
        }
    }

    /// Arrows, Return and Escape go to the list, except while an input method holds uncommitted marked text.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard isOpen, event.window === panel else { return false }
        if (panel?.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        let control = event.modifierFlags.contains(.control)
        switch event.keyCode {
        case 125: move(1)
        case 126: move(-1)
        case 36, 76: submit()
        case 53: close()
        case 45 where control: move(1)
        case 35 where control: move(-1)
        default: return false
        }
        return true
    }

    private func load() {
        var entries = PaletteSources.immediate(Set(configuration.sources), store: store, target: target)
        entries += sources.values.flatMap { $0() }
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

/// Registers the palette's system-wide shortcut with Carbon, which needs no permission, unlike watching every key.
@MainActor
final class PaletteHotKeyRegistration {
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var registered: HotKeyShortcut?
    private var action: (@MainActor () -> Void)?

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
            InstallEventHandler(GetApplicationEventTarget(), { _, _, data in
                guard let data else { return noErr }
                let registration = Unmanaged<PaletteHotKeyRegistration>.fromOpaque(data).takeUnretainedValue()
                MainActor.assumeIsolated { registration.action?() }
                return noErr
            }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        // "SBCP": StableBar's command palette. Try registering the new binding before letting go of the previous one.
        let id = EventHotKeyID(signature: 0x5342_4350, id: nextID)
        nextID &+= 1
        var candidate: EventHotKeyRef?
        guard RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, id, GetApplicationEventTarget(), 0, &candidate) == noErr else {
            return false
        }
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = candidate
        registered = shortcut
        return true
    }

    private var nextID: UInt32 = 1
}

/// Watches the modifier keys for the palette's double press, in other apps and in StableBar's own windows, so a double
/// press closes the open palette too. macOS passes other apps' keys on only with Accessibility access.
@MainActor
final class PaletteDoublePress {
    private var key: DoublePressKey?
    private var machine = DoublePressStateMachine()
    private var monitors: [Any] = []
    private var action: (@MainActor () -> Void)?

    func watch(_ key: DoublePressKey?, action: @escaping @MainActor () -> Void) {
        self.action = action
        guard key != self.key else { return }
        self.key = key
        machine = DoublePressStateMachine()
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        guard key != nil else { return }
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
        guard let key else { return }
        let event = change.map { key.event(keyCode: $0.keyCode, flags: $0.flags, time: $0.time) } ?? .interrupted
        if machine.handle(event).contains(.trigger) { action?() }
    }
}
