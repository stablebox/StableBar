import AppKit
import Observation

/// An app menu or submenu on screen, and the row the pointer or the keyboard is on.
@MainActor @Observable
final class OpenAppMenu {
    let entries: [AppMenuEntry]
    var optionHeld = false {
        didSet { if optionHeld != oldValue { rowsChanged() } }
    }
    fileprivate(set) var selected: Int?
    /// The row whose submenu is open.
    fileprivate(set) var opened: Int?
    @ObservationIgnored var rowViews: [Int: NSView] = [:]
    @ObservationIgnored var press: (AppMenuEntry) -> Void = { _ in }
    /// Opens an entry's submenu beside a row, or without an entry, closes the one open beside this menu.
    @ObservationIgnored var openSubmenu: (AXUIElement?, NSView) -> OpenAppMenu? = { _, _ in nil }
    @ObservationIgnored fileprivate var rowsChanged: () -> Void = {}
    @ObservationIgnored fileprivate(set) var send: (AppMenuTrackingStateMachine.Event) -> Void = { _ in }
    /// This menu's place among those open: 0, or a submenu's depth.
    @ObservationIgnored fileprivate(set) var depth = 0

    init(_ entries: [AppMenuEntry]) {
        self.entries = entries
    }

    /// The entries the menu shows: each alternate takes the place of the entry before it while Option is held.
    var rows: [AppMenuEntry] {
        var rows: [AppMenuEntry] = []
        for entry in entries {
            if !entry.isAlternate {
                rows.append(entry)
            } else if optionHeld {
                rows[rows.count - 1] = entry
            }
        }
        return rows
    }

    func place(_ row: Int) -> AppMenuTrackingStateMachine.Place { AppMenuTrackingStateMachine.Place(menu: depth, row: row) }

    /// A menu still on screen while the next one takes its place changes nothing anymore, and lets go of the popup that
    /// shows it, which holds the menu.
    fileprivate func stopTracking() {
        send = { _ in }
        rowsChanged = {}
        press = { _ in }
        openSubmenu = { _, _ in nil }
    }

    fileprivate var trackedRows: [AppMenuTrackingStateMachine.Row] {
        rows.map { AppMenuTrackingStateMachine.Row(title: $0.title, isEnabled: $0.isEnabled, hasSubmenu: $0.hasSubmenu) }
    }

    /// The row under `point`, in screen coordinates.
    func row(at point: NSPoint) -> Int? {
        rowViews.first { _, view in
            // A view that doesn't clip has a visible rectangle larger than itself.
            let shown = view.visibleRect.intersection(view.bounds)
            return view.window.map { $0.convertToScreen(view.convert(shown, to: nil)).contains(point) } == true
        }?.key
    }
}

/// A menu title on the bar, which opens its menu.
final class AppMenuTitleView: NSView {
    var open: () -> Void = {}
}

/// Runs the open app menu as macOS runs its own: the pointer, the arrow keys, typing and a drag from the title all
/// select rows. The keyboard stays with the app in front, so keys come from an event tap, which exists only while a menu
/// is open.
@MainActor
final class AppMenuTracking {
    var isOpen: Bool { !menus.isEmpty }
    /// The titles on every bar.
    let titles = NSHashTable<AppMenuTitleView>.weakObjects()
    /// Starts sending the keys and clicks of every app here; the app sets it, so tests and drawings start none.
    var startTap: (@escaping AppMenuTap.Handler) -> AppMenuTap? = { _ in nil }
    private var machine = AppMenuTrackingStateMachine()
    private var menus: [OpenAppMenu] = [] {
        didSet {
            for menu in oldValue where !menus.contains(where: { $0 === menu }) { menu.stopTracking() }
        }
    }
    private weak var title: NSView?
    private var closeMenu: () -> Void = {}
    private var rest: Task<Void, Never>?
    private var tap: AppMenuTap?
    /// The click that closed the menu stays from the window beneath until its button comes up.
    private var holdsClick = false

    func open(_ menu: OpenAppMenu, under title: NSView, close: @escaping () -> Void) {
        menus = [menu]
        self.title = title
        closeMenu = close
        track(menu)
        stopTap()
        tap = startTap { [weak self] type, event in self?.keeps(type, event) == true }
        send(.opened(menu.trackedRows, pressed: NSEvent.pressedMouseButtons & 1 != 0))
    }

    func close(_ menu: OpenAppMenu) {
        guard menus.first === menu else { return }
        send(.closed)
        menus = []
        if !holdsClick { stopTap() }
    }

    /// The first menu title in `view`, a widget's.
    func firstTitle(in view: NSView) -> AppMenuTitleView? {
        let frame = view.convert(view.bounds, to: nil)
        return titles(in: view.window).first { frame.intersects($0.convert($0.bounds, to: nil)) }
    }

    private func titles(in window: NSWindow?) -> [AppMenuTitleView] {
        titles.allObjects.filter { $0.window != nil && $0.window === window }
            .sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
    }

    private func track(_ menu: OpenAppMenu) {
        menu.depth = menus.count - 1
        menu.send = { [weak self] in self?.send($0) }
        menu.rowsChanged = { [weak self, weak menu] in
            guard let menu else { return }
            self?.send(.changedRows(menu.trackedRows, menu: menu.depth))
        }
    }

    private func send(_ event: AppMenuTrackingStateMachine.Event) {
        // A row can still hear of the pointer while its menu closes.
        if machine.mode == .closed { guard case .opened = event else { return } }
        let effects = machine.handle(event)
        for (menu, tracked) in zip(menus, machine.menus) {
            if menu.selected != tracked.selected { menu.selected = tracked.selected }
            if menu.opened != tracked.opened { menu.opened = tracked.opened }
        }
        for effect in effects { perform(effect) }
    }

    private func perform(_ effect: AppMenuTrackingStateMachine.Effect) {
        switch effect {
        case let .waitForRest(place):
            rest?.cancel()
            rest = Task {
                guard (try? await Task.sleep(for: .milliseconds(200))) != nil else { return }
                send(.rested(place))
            }
        case .cancelRest: rest?.cancel()
        case let .openSubmenu(place, selectsFirst):
            menus.removeSubrange((place.menu + 1)...)
            let menu = menus[place.menu]
            guard let submenu = menu.openSubmenu(menu.rows[place.row].element, menu.rowViews[place.row]!) else { return }
            menus.append(submenu)
            track(submenu)
            send(.openedSubmenu(submenu.trackedRows, selectsFirst: selectsFirst))
        case let .closeSubmenus(menu):
            menus.removeSubrange((menu + 1)...)
            _ = menus[menu].openSubmenu(nil, menus[menu].rowViews.values.first!)
        case let .choose(place):
            let menu = menus[place.menu]
            menu.press(menu.rows[place.row])
        case .close: closeMenu()
        case let .step(offset):
            let titles = titles(in: title?.window)
            guard titles.count > 1, let index = titles.firstIndex(where: { $0 === title }) else { return }
            titles[(index + offset + titles.count) % titles.count].open()
        case let .scroll(place):
            let row = menus[place.menu].rowViews[place.row]
            row?.scrollToVisible(row!.bounds)
        }
    }

    private func stopTap() {
        tap?.stop()
        tap = nil
        holdsClick = false
    }

    // MARK: - Keys and clicks

    /// Whether the menu keeps `event` from the app it was for.
    private func keeps(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .keyDown:
            guard !menus.isEmpty, event.flags.isDisjoint(with: [.maskCommand, .maskControl]) else { return false }
            if let key = event.menuKey {
                send(.key(key))
                return true
            }
            guard let text = event.typedText else { return false }
            send(.typed(text, at: ProcessInfo.processInfo.systemUptime))
            return true
        case .leftMouseDown, .rightMouseDown:
            // macOS turned the tap off before it heard the button of the last click come up.
            guard !menus.isEmpty else {
                stopTap()
                return false
            }
            if isBarOrPopup(at: event.unflippedLocation) {
                if let place = place(at: event.unflippedLocation) { send(.pressed(place)) }
                return false
            }
            guard !AppWatcher.pointerIsOnPermissionPrompt() else { return false }
            holdsClick = true
            closeMenu()
            return true
        case .leftMouseDragged:
            guard case .pressed = machine.mode else { return holdsClick }
            // The tap hears of a move before `NSEvent.mouseLocation` does.
            let pointer = event.unflippedLocation
            if let title, let next = titles(in: title.window).first(where: { $0 !== title && $0.screenFrame.contains(pointer) }) {
                next.open()
            } else {
                send(.dragged(place(at: pointer)))
            }
            return false
        case .leftMouseUp, .rightMouseUp:
            if holdsClick {
                stopTap()
                return true
            }
            // Rows can move under a still pointer while the menu opens.
            send(.dragged(place(at: event.unflippedLocation)))
            send(.released(outside: !isBarOrPopup(at: event.unflippedLocation)))
            return false
        default:
            return false
        }
    }

    private func place(at point: NSPoint) -> AppMenuTrackingStateMachine.Place? {
        for menu in menus.reversed() { if let row = menu.row(at: point) { return menu.place(row) } }
        return nil
    }

    private func isBarOrPopup(at point: NSPoint) -> Bool {
        let window = NSApp.window(withWindowNumber: NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0))
        return window is BarPanel || window is PopupPanel
    }
}

private extension AppMenuTitleView {
    var screenFrame: NSRect { window!.convertToScreen(convert(bounds, to: nil)) }
}

private extension CGEvent {
    var menuKey: AppMenuTrackingStateMachine.Key? {
        switch getIntegerValueField(.keyboardEventKeycode) {
        case 126: .up
        case 125: .down
        case 123: .left
        case 124: .right
        case 48: flags.contains(.maskShift) ? .up : .down
        case 36, 49, 76: .choose
        case 53: .cancel
        default: nil
        }
    }

    /// The characters a key types, or nil for one that types none, such as F5.
    var typedText: String? {
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        keyboardGetUnicodeString(maxStringLength: characters.count, actualStringLength: &length, unicodeString: &characters)
        let text = String(utf16CodeUnits: characters, count: length)
        guard let first = text.unicodeScalars.first, ![.control, .privateUse].contains(first.properties.generalCategory) else { return nil }
        return text
    }
}

/// An event tap for the keys and clicks of every app, which can keep one from the app it's for. When it answers too
/// slowly, macOS turns it off and passes the events on, so it's turned back on once StableBar answers again.
@MainActor
final class AppMenuTap {
    typealias Handler = (CGEventType, CGEvent) -> Bool

    private let handler: Handler
    private var port: CFMachPort?

    init?(_ handler: @escaping Handler) {
        self.handler = handler
        let events: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseUp]
        port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: events.reduce(0) { $0 | 1 << $1.rawValue },
            callback: { _, type, event, context in
                let keeps = MainActor.assumeIsolated {
                    let tap = Unmanaged<AppMenuTap>.fromOpaque(context!).takeUnretainedValue()
                    if type == .tapDisabledByTimeout, let port = tap.port { CGEvent.tapEnable(tap: port, enable: true) }
                    return tap.handler(type, event)
                }
                return keeps ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let port else { return nil }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    func stop() {
        guard let port else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        CFMachPortInvalidate(port)
        self.port = nil
    }
}
