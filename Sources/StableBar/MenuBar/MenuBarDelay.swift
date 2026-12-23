import AppKit
import ApplicationServices

/// Hides or shows the macOS menu bar. It hides only on a macOS that also lets StableBar reveal it on one display,
/// which opening an app menu from the bar needs; without those private calls, the menu bar stays as it is.
func setMenuBarHidden(_ hidden: Bool, canReveal: Bool = PrivateAPI.setMenuBarVisibilityOverride != nil,
                      setAlpha: ((Int32, Double, Double, Float) -> CGError)? = PrivateAPI.setMenuBarInsetAndAlpha) {
    guard !hidden || canReveal, let connection = PrivateAPI.mainConnectionID?(), let setAlpha else { return }
    _ = setAlpha(connection, 0, 1, hidden ? 0 : 1)
}

/// The calls that hide and reveal the macOS menu bar, so that a test can stand in for them.
struct MenuBarVisibility: Sendable {
    /// Milliseconds a click sent to MenuBarAgent takes to reach the item's app and open a menu there, with room to spare.
    static let clickDelivery = 100

    var shows: @Sendable (CGDirectDisplayID) -> Bool = { menuBarShows(on: $0) }
    var setHidden: @Sendable (Bool) -> Void = { setMenuBarHidden($0) }
    var setShown: @Sendable (Bool, CGDirectDisplayID) -> Void = { setMenuBarShown($0, on: $1) }
}

/// Reveals or hides the hidden macOS menu bar on one display. On a macOS without the private call, nothing changes.
func setMenuBarShown(_ shown: Bool, on display: CGDirectDisplayID) {
    guard let connection = PrivateAPI.mainConnectionID?(), let set = PrivateAPI.setMenuBarVisibilityOverride else { return }
    _ = set(connection, display, shown)
}

/// Ends a reveal on every display. macOS keeps one after the process that asked for it is gone, so a StableBar that
/// quit or was killed mid-reveal would leave a menu bar that should hide showing.
func endMenuBarReveals() {
    var displays = [CGDirectDisplayID](repeating: 0, count: 32)
    var count: UInt32 = 0
    guard CGGetActiveDisplayList(UInt32(displays.count), &displays, &count) == .success else { return }
    for display in displays.prefix(Int(count)) { setMenuBarShown(false, on: display) }
}

func menuBarShows(on display: CGDirectDisplayID) -> Bool {
    let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
    return MenuBarStripState(windows: windows, displays: [display: CGDisplayBounds(display)]).showsMenuBar(on: display)
}

struct MenuBarHover {
    /// Points below the top edge where the pointer waits. macOS 27 reveals the menu bar from
    /// anywhere within 4 points of the edge and tracks the pointer down to 5.
    static let holdDepth: CGFloat = 6

    let milliseconds: Double
    let menuBars: [CGRect]
    var hotCorners = TopHotCorners()
    private var state = MenuBarReveal()
    private var hoveredBar: Int?
    var deadline: TimeInterval? { state.deadline }

    init(milliseconds: Double, menuBars: [CGRect]) {
        self.milliseconds = milliseconds
        self.menuBars = menuBars
    }

    mutating func move(_ point: CGPoint, now: TimeInterval, deltaY: Int64 = 0, keys: CGEventFlags = [],
                       push: (Int) -> Bool = { _ in false }) -> CGPoint {
        let index = menuBars.firstIndex { $0.contains(point) }
        if index != hoveredBar {
            _ = state.handle(.leftBar)
            hoveredBar = index
        }
        guard let index else { return point }
        let bar = menuBars[index]
        if hotCorners.contain(point, in: bar, keys: keys) {
            _ = state.handle(.leftEdge)
            return point
        }
        let event: MenuBarReveal.Event
        if point.y > bar.minY + Self.holdDepth { event = .leftEdge }
        else if push(index) { event = .push(at: now, deltaY: deltaY) }
        else { event = .edge(at: now, delay: milliseconds) }
        for effect in state.handle(event) {
            switch effect {
            case .hold: return CGPoint(x: point.x, y: bar.minY + Self.holdDepth)
            case .reveal: return CGPoint(x: point.x, y: bar.minY)
            }
        }
        return point
    }

    mutating func reveal(_ point: CGPoint, now: TimeInterval) -> CGPoint? {
        guard let deadline, now >= deadline else { return nil }
        _ = move(point, now: now)
        guard state.mode == .revealed, let hoveredBar else { return nil }
        return CGPoint(x: point.x, y: menuBars[hoveredBar].minY)
    }

    mutating func cancel() {
        _ = state.handle(.leftBar)
        hoveredBar = nil
    }
}

/// The keys to hold for each top corner that runs an action from **System Settings → Desktop & Dock → Hot Corners**, once
/// the pointer is all the way in it. Nil for a corner without an action.
struct TopHotCorners {
    var left: CGEventFlags?
    var right: CGEventFlags?

    /// Reads them from the Dock's settings, where 1 stands for no action. The keys aren't documented.
    static func read(from dock: UserDefaults) -> TopHotCorners {
        func keys(_ corner: String) -> CGEventFlags? {
            guard dock.integer(forKey: "wvous-\(corner)-corner") > 1 else { return nil }
            return CGEventFlags(rawValue: UInt64(dock.integer(forKey: "wvous-\(corner)-modifier")))
        }
        return TopHotCorners(left: keys("tl"), right: keys("tr"))
    }

    func contain(_ point: CGPoint, in bar: CGRect, keys: CGEventFlags) -> Bool {
        let depth = MenuBarHover.holdDepth
        guard point.y <= bar.minY + depth else { return false }
        let needed = point.x <= bar.minX + depth ? left : point.x >= bar.maxX - depth ? right : nil
        return needed.map(keys.isSuperset) == true
    }
}

@MainActor
final class MenuBarDelay {
    private let dock = UserDefaults(suiteName: "com.apple.dock")!
    private var hover = MenuBarHover(milliseconds: 0, menuBars: [])
    private var pushBars: [Int: BarHover] = [:]
    private var tap: CFMachPort?
    private var revealTimer: Timer?
    private var permissionTimer: Timer?
    var onAccessChange: (() -> Void)?
    var isActive: Bool { tap != nil }
    var needsPush: Bool { !pushBars.isEmpty }

    func update(milliseconds: Double, menuBars: [CGRect], pushBars: [Int: BarHover]) {
        if hover.milliseconds != milliseconds || hover.menuBars != menuBars || self.pushBars != pushBars {
            cancelReveal()
            hover = MenuBarHover(milliseconds: milliseconds, menuBars: menuBars)
            self.pushBars = pushBars
        }
        guard milliseconds > 0 || needsPush else { stop(); return }
        if permissionTimer == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshAccess() }
            }
            timer.tolerance = 0.25
            permissionTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        refreshAccess()
    }

    private func refreshAccess() {
        let wasActive = isActive
        defer { if wasActive != isActive && needsPush { onAccessChange?() } }
        guard AXIsProcessTrusted(), MenuBarAutoHide.isOn() else {
            removeTap()
            return
        }
        hover.hotCorners = .read(from: dock)
        guard tap == nil else { return }
        tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: 1 << CGEventType.mouseMoved.rawValue,
            callback: { _, type, event, context in
                MainActor.assumeIsolated {
                    let delay = Unmanaged<MenuBarDelay>.fromOpaque(context!).takeUnretainedValue()
                    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                        delay.removeTap()
                    } else {
                        delay.move(event)
                    }
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func move(_ event: CGEvent) {
        let previous = hover.deadline
        let point = event.location
        let destination = hover.move(point, now: ProcessInfo.processInfo.systemUptime,
                                     deltaY: event.getIntegerValueField(.mouseEventDeltaY), keys: event.flags) { index in
            pushBars[index]?.isOnActiveSpace == true
        }
        if destination != point { event.location = destination }
        if previous != hover.deadline {
            revealTimer?.invalidate()
            revealTimer = nil
            if let deadline = hover.deadline {
                let timer = Timer(timeInterval: max(0, deadline - ProcessInfo.processInfo.systemUptime), repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated { self?.reveal() }
                }
                revealTimer = timer
                RunLoop.main.add(timer, forMode: .common)
            }
        }
    }

    private func reveal() {
        guard let point = hover.reveal(CGEvent(source: nil)!.location, now: ProcessInfo.processInfo.systemUptime) else { return }
        let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)!
        event.post(tap: .cghidEventTap)
    }

    private func cancelReveal() {
        revealTimer?.invalidate()
        revealTimer = nil
        hover.cancel()
    }

    private func removeTap() {
        cancelReveal()
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        tap = nil
    }

    func stop() {
        permissionTimer?.invalidate()
        permissionTimer = nil
        removeTap()
    }
}
