import AppKit

@MainActor
final class BarHover: NSObject {
    private weak var panel: BarPanel?
    private var machine: BarHoverStateMachine
    private let fade = Spring(0, role: .close, fades: true)
    private var timer: Timer?
    private var tap: CFMachPort?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private static let movement: CGEventMask = 1 << CGEventType.mouseMoved.rawValue | 1 << CGEventType.leftMouseDragged.rawValue
        | 1 << CGEventType.leftMouseUp.rawValue
    var isOnActiveSpace: Bool { panel?.isOnActiveSpace == true }

    init(panel: BarPanel, target: BarHoverStateMachine.Target) {
        self.panel = panel
        machine = BarHoverStateMachine(target: target)
        super.init()
        fade.onUpdate = { [weak self] in
            guard let self, let panel = self.panel else { return }
            panel.alphaValue = fade.value
            panel.decorationPanel?.alphaValue = fade.value
            panel.flow?.window.alphaValue = fade.value
        }
        panel.ignoresMouseEvents = true
        fade.jump(0)
        // While StableBar has a global mouse-moved monitor, open menus stop following the pointer, its own and those
        // it opens in other apps. A listening tap doesn't, but without permission to listen it sees no events.
        if CGPreflightListenEventAccess() {
            tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly, eventsOfInterest: Self.movement,
                callback: { _, type, event, context in
                    MainActor.assumeIsolated {
                        let hover = Unmanaged<BarHover>.fromOpaque(context!).takeUnretainedValue()
                        if type == .tapDisabledByTimeout, let tap = hover.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                        hover.send(.moved(NSEvent.mouseLocation))
                    }
                    return Unmanaged.passUnretained(event)
                }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        }
        if let tap {
            CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
        } else {
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: NSEvent.EventTypeMask(rawValue: Self.movement)) { [weak self] event in
                MainActor.assumeIsolated { self?.send(.moved(NSEvent.mouseLocation)) }
                return event
            }
            watchOtherApps()
        }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(menuOpened), name: NSMenu.didBeginTrackingNotification, object: nil)
        center.addObserver(self, selector: #selector(menuClosed), name: NSMenu.didEndTrackingNotification, object: nil)
    }

    func update(_ target: BarHoverStateMachine.Target) {
        machine.target = target
        send(.moved(NSEvent.mouseLocation))
    }

    func stop() {
        timer?.invalidate()
        if let tap { CFMachPortInvalidate(tap) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        NotificationCenter.default.removeObserver(self)
        panel?.ignoresMouseEvents = false
        fade.jump(1)
    }

    @objc private func menuOpened() {
        if let panel, !panel.ignoresMouseEvents, panel.frame.contains(NSEvent.mouseLocation) { hold(.menu, true) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        globalMonitor = nil
    }

    @objc private func menuClosed() {
        if tap == nil, globalMonitor == nil { watchOtherApps() }
        hold(.menu, false)
    }

    private func watchOtherApps() {
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: NSEvent.EventTypeMask(rawValue: Self.movement)) { [weak self] _ in
            MainActor.assumeIsolated { self?.send(.moved(NSEvent.mouseLocation)) }
        }
    }

    func hold(_ reason: BarHoverStateMachine.Hold, _ active: Bool) {
        send(.hold(reason, active, at: NSEvent.mouseLocation))
    }

    private func send(_ event: BarHoverStateMachine.Event) {
        for effect in machine.handle(event) {
            switch effect {
            case let .wait(delay):
                let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated { self?.send(.elapsed(NSEvent.mouseLocation)) }
                }
                self.timer = timer
                RunLoop.main.add(timer, forMode: .common)
            case .cancelWait: timer?.invalidate()
            case .reveal, .hide:
                panel?.ignoresMouseEvents = effect == .hide
                fade.to(effect == .reveal ? 1 : 0)
            }
        }
    }
}
