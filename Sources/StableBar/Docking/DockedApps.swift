import AppKit
import ApplicationServices

/// Runs every `dockedApp` widget's drawer for all of StableBar: it launches the docked app, slides its real window out
/// under the pill through Accessibility, and hides the app again, as each widget's `DockedAppStateMachine` decides.
/// It watches which app is in front, apps quitting and displays changing, and offers the docked apps to the command
/// palette, the drop zone and Autopilot.
@MainActor @Observable
final class DockedApps {
    static var shared = DockedApps()

    /// A docked app as the palette and the command line list it.
    struct Info: Equatable, Sendable {
        let id: String
        let name: String
        let app: String
        let revealed: Bool
    }

    private(set) var machines: [String: DockedAppStateMachine] = [:]
    /// The widgets' labels, by widget ID.
    @ObservationIgnored private var names: [String: String] = [:]
    @ObservationIgnored weak var store: BarStore?
    /// The pills on the bar, which a reveal hangs the window under. A pill on another display can replace one.
    @ObservationIgnored private var anchors: [String: WeakView] = [:]
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var reveals: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var tucks: [String: Task<Void, Never>] = [:]
    /// Last user-facing status/error note for a docked app, such as missing Accessibility access.
    private(set) var lastNotice: String?

    private final class WeakView {
        weak var view: NSView?
        init(_ view: NSView) { self.view = view }
    }

    /// Takes the configuration's docked apps: new ones start tucked, changed ones keep their state, and removed ones
    /// tuck away.
    func configure(_ widgets: [WidgetConfiguration]) {
        var docked: [String: DockedAppSettings] = [:]
        for widget in widgets where widget.enabled {
            guard case let .dockedApp(settings) = widget.content else { continue }
            docked[widget.id] = settings
            names[widget.id] = widget.dockedAppLabel
        }
        for id in machines.keys where docked[id] == nil {
            tuck(id)
            machines[id] = nil
            names[id] = nil
        }
        for (id, settings) in docked {
            if machines[id] == nil {
                machines[id] = DockedAppStateMachine(settings: settings)
            } else {
                send(.configure(settings), to: id)
            }
        }
        watch(!machines.isEmpty)
    }

    func register(anchor: NSView, for id: String) {
        anchors[id] = WeakView(anchor)
    }

    func isRevealed(_ id: String) -> Bool { machines[id]?.isOut == true }

    func isRevealing(_ id: String) -> Bool {
        if case .revealing = machines[id]?.mode { true } else { false }
    }

    /// Slides the app out, or tucks it away when it's out. `anchor` is the pill clicked, if any.
    func toggle(_ id: String, anchor: NSView? = nil) {
        if let anchor { register(anchor: anchor, for: id) }
        guard let placement = placement(for: id) else { return }
        send(.toggle(placement), to: id)
    }

    func reveal(_ id: String) {
        guard let placement = placement(for: id) else { return }
        send(.reveal(placement), to: id)
    }

    func tuck(_ id: String) { send(.tuck, to: id) }

    /// Tucks every docked app away, whatever `autoTuck` says, such as for a screen share.
    func tuckAll() {
        for id in machines.keys { send(.forceTuck, to: id) }
    }

    func listDockedApps() -> [Info] {
        machines.map { id, machine in
            Info(id: id, name: names[id] ?? machine.settings.app, app: machine.settings.app, revealed: machine.isOut)
        }
        .sorted { ($0.name.localizedLowercase, $0.id) < ($1.name.localizedLowercase, $1.id) }
    }

    /// Opens `urls`, such as files dropped on the bar, in the docked app, and slides it out.
    func openURLs(_ urls: [URL], inDockedApp id: String) {
        guard let settings = machines[id]?.settings, let appURL = Self.applicationURL(settings), !urls.isEmpty else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: configuration) { _, _ in
            Task { @MainActor in DockedApps.shared.reveal(id) }
        }
    }

    // MARK: Placing the window

    /// Where the app's window goes now: under its pill when it's on the bar, otherwise under the bar of the display
    /// with the pointer.
    private func placement(for id: String) -> DockedAppPlacement? {
        guard let settings = machines[id]?.settings else { return nil }
        let pill = anchors[id]?.view.flatMap { view -> (CGRect, NSWindow)? in
            guard let window = view.window, window.isVisible else { return nil }
            return (window.convertToScreen(view.convert(view.bounds, to: nil)), window)
        }
        let mouse = NSEvent.mouseLocation
        guard let screen = pill?.1.screen ?? NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main,
              let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
        let bar = pill?.1.frame ?? store?.barPanel(Int(display))?.frame
        let visible = screen.visibleFrame
        let edge: DockedAppLayout.Edge = if let bar, bar.midY < screen.frame.midY { .above(bar.maxY) }
            else { .below(min(bar?.minY ?? visible.maxY, visible.maxY)) }
        return DockedAppPlacement(display: Int(display),
                                  frame: DockedAppLayout.frame(for: settings, pill: pill?.0, edge: edge, visible: visible))
    }

    private func send(_ event: DockedAppStateMachine.Event, to id: String) {
        guard var machine = machines[id] else { return }
        let previousPlacement = machine.placement
        let effects = machine.handle(event)
        machines[id] = machine
        for effect in effects {
            switch effect {
            case let .reveal(placement):
                tucks[id]?.cancel()
                tucks[id] = nil
                reveals[id]?.cancel()
                let settings = machine.settings
                let bar = anchors[id]?.view?.window
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                let atBottom = bar.map { b in
                    (b.screen.map { b.frame.midY < $0.frame.midY }) ?? false
                } ?? false
                let screen = NSScreen.screens.firstIndex {
                    ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID).map(Int.init) == placement.display
                }
                reveals[id] = Task { [weak self] in
                    let result = await Self.reveal(settings, at: placement, screen: screen, atBottom: atBottom, reduceMotion: reduceMotion)
                    guard !Task.isCancelled else { return }
                    self?.reveals[id] = nil
                    if !result.succeeded, let reason = result.failureReason {
                        self?.lastNotice = reason
                        FeedbackToast.shared.show(reason, detail: result.failureDetail, symbol: "hand.raised.fill",
                                                  tone: .warning, duration: 3.0, bar: bar)
                    } else if result.succeeded {
                        self?.lastNotice = nil
                    }
                    self?.send(.revealFinished(succeeded: result.succeeded), to: id)
                }
            case let .tuck(targetSettings, immediate):
                reveals[id]?.cancel()
                reveals[id] = nil
                tucks[id]?.cancel()
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                let placement = previousPlacement
                let bar = anchors[id]?.view?.window
                let atBottom = bar.map { b in
                    (b.screen.map { b.frame.midY < $0.frame.midY }) ?? false
                } ?? false
                if immediate || reduceMotion {
                    Self.running(targetSettings)?.hide()
                    send(.tuckFinished, to: id)
                } else {
                    let app = Self.running(targetSettings)
                    let mainHeight = NSScreen.screens.first?.frame.height ?? 0
                    tucks[id] = Task { [weak self] in
                        if let app, let placement {
                            let axFrame = DockedAppLayout.accessibilityFrame(placement.frame, mainHeight: mainHeight)
                            await Self.glide(pid: app.processIdentifier, x: axFrame.minX, from: axFrame.minY,
                                             to: axFrame.minY + (atBottom ? Self.slide : -Self.slide), duration: 0.16) { $0 * $0 * $0 }
                        }
                        guard !Task.isCancelled else { return }
                        app?.hide()
                        self?.tucks[id] = nil
                        self?.send(.tuckFinished, to: id)
                    }
                }
            }
        }
    }

    private struct RevealResult: Sendable {
        let succeeded: Bool
        var failureReason: String?
        var failureDetail: String?
    }

    /// Launches the app if it isn't running, glides its front window smoothly to `placement` using ease-in-out cubic,
    /// and brings it forward. If canceled mid-flight or if Accessibility cannot place the window, the app is hidden so
    /// it never leaks onto screen.
    private static func reveal(_ settings: DockedAppSettings, at placement: DockedAppPlacement, screen: Int?, atBottom: Bool,
                               reduceMotion: Bool) async -> RevealResult {
        let trusted = AXIsProcessTrusted()
        guard trusted else {
            return RevealResult(succeeded: false, failureReason: "Allow Accessibility to dock apps",
                                failureDetail: "Privacy & Security › Accessibility")
        }
        let wasRunning = running(settings) != nil
        guard let app = await launch(settings) else {
            return RevealResult(succeeded: false, failureReason: "Couldn’t open app", failureDetail: settings.app)
        }
        if Task.isCancelled {
            if !wasRunning { app.hide() }
            return RevealResult(succeeded: false)
        }
        let pid = app.processIdentifier
        // AeroSpace lets go of the window before Accessibility moves it; after 20 attempts the reveal goes on without it.
        var handedOver = screen == nil
        if !handedOver, let screen {
            let title = try? await BlockingWork.run { DockedWindow.title(pid: pid) }
            handedOver = await AeroSpaceDocking.isReady(pid: pid, title: title ?? nil, screen: screen)
        }
        app.unhide()
        let targetFrame = DockedAppLayout.accessibilityFrame(placement.frame, mainHeight: NSScreen.screens.first?.frame.height ?? 0)
        // A freshly launched app opens its window a moment later.
        for attempt in 0..<30 {
            if Task.isCancelled {
                app.hide()
                return RevealResult(succeeded: false)
            }
            if !handedOver, let screen {
                handedOver = await handOver(pid: pid, screen: screen) || attempt >= 20
            }
            guard handedOver else {
                try? await Task.sleep(for: .milliseconds(100))
                continue
            }
            let startOffset: CGFloat = reduceMotion ? 0 : (atBottom ? slide : -slide)
            let initialFrame = CGRect(x: targetFrame.minX, y: targetFrame.minY + startOffset,
                                      width: targetFrame.width, height: targetFrame.height)
            let placed = (try? await BlockingWork.run { DockedWindow.place(pid: pid, frame: initialFrame) }) ?? false
            if Task.isCancelled {
                app.hide()
                return RevealResult(succeeded: false)
            }
            if placed {
                // Bringing the app forward keeps it busy for a few hundred milliseconds, during which it answers no
                // Accessibility move: it would freeze the slide's first frame.
                if !reduceMotion {
                    await glide(pid: pid, x: targetFrame.minX, from: initialFrame.minY, to: targetFrame.minY, duration: 0.22) {
                        1 - pow(1 - $0, 3)
                    }
                }
                if Task.isCancelled {
                    app.hide()
                    return RevealResult(succeeded: false)
                }
                app.activate()
                return RevealResult(succeeded: true)
            }
            if attempt == 5, let url = applicationURL(settings) {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = false
                _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        app.hide()
        return RevealResult(succeeded: false, failureReason: "Couldn’t position window",
                            failureDetail: "Open a standard window in the app first")
    }

    /// How far the window slides in from the bar and back. Tucking ends where the next reveal starts, so the window
    /// unhides where its slide begins.
    private static let slide: CGFloat = 22

    /// Asks AeroSpace to let go of the window a few times in quick succession, since it notices the app unhide a
    /// moment later. False while the app has no window AeroSpace knows.
    private static func handOver(pid: pid_t, screen: Int) async -> Bool {
        for _ in 0..<8 {
            let title = try? await BlockingWork.run { DockedWindow.title(pid: pid) }
            if await AeroSpaceDocking.prepare(pid: pid, title: title ?? nil, screen: screen) == .ready { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return false
    }

    /// Slides the window's top edge from `start` to `end`, in Accessibility's coordinates, over `duration` seconds
    /// along `curve`. Each frame goes where the time says rather than one step further, so a slow frame shortens the
    /// slide instead of stretching it, at the display's refresh rate.
    private static func glide(pid: pid_t, x: CGFloat, from start: CGFloat, to end: CGFloat, duration: Double,
                              curve: (Double) -> Double) async {
        let frame = 1 / Double(max(NSScreen.main?.maximumFramesPerSecond ?? 60, 60))
        let clock = ContinuousClock()
        let began = clock.now
        var progress = 0.0
        while progress < 1, !Task.isCancelled {
            let elapsed = began.duration(to: clock.now)
            progress = min(Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18, duration) / duration
            let origin = CGPoint(x: x, y: (start + (end - start) * CGFloat(curve(progress))).rounded())
            _ = try? await BlockingWork.run { DockedWindow.move(pid: pid, to: origin) }
            if progress < 1 { try? await Task.sleep(for: .seconds(frame)) }
        }
    }

    private static func launch(_ settings: DockedAppSettings) async -> NSRunningApplication? {
        if let running = running(settings) { return running }
        guard let url = applicationURL(settings) else { return nil }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        return try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    nonisolated static func running(_ settings: DockedAppSettings) -> NSRunningApplication? {
        if settings.isPath {
            let path = URL(filePath: (settings.app as NSString).expandingTildeInPath).standardizedFileURL
            return NSWorkspace.shared.runningApplications.first { $0.bundleURL?.standardizedFileURL == path }
        }
        return NSRunningApplication.runningApplications(withBundleIdentifier: settings.app).first
    }

    nonisolated static func applicationURL(_ settings: DockedAppSettings) -> URL? {
        if settings.isPath {
            let url = URL(filePath: (settings.app as NSString).expandingTildeInPath)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: settings.app)
    }

    /// The app's icon, or a generic one while it isn't installed.
    nonisolated static func icon(_ settings: DockedAppSettings) -> NSImage {
        running(settings)?.icon ?? applicationURL(settings).map { NSWorkspace.shared.icon(forFile: $0.path) }
            ?? NSWorkspace.shared.icon(for: .application)
    }

    // MARK: Watching

    private func watch(_ watches: Bool) {
        guard watches == observers.isEmpty else { return }
        guard watches else {
            for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
            observers = []
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
            return
        }
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = app?.processIdentifier
            MainActor.assumeIsolated { DockedApps.shared.activated(pid) }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = app?.bundleIdentifier
            let url = app?.bundleURL
            MainActor.assumeIsolated { DockedApps.shared.terminated(bundleID: bundleID, url: url) }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                                                queue: .main) { _ in
            MainActor.assumeIsolated { DockedApps.shared.displaysChanged() }
        })
        // Escape reaches the docked app, which is in front, so only a monitor of every app's keys hears it.
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53 else { return }
            MainActor.assumeIsolated { DockedApps.shared.escapePressed() }
        }
    }

    private func activated(_ pid: pid_t?) {
        for (id, machine) in machines where machine.isOut {
            let docked = Self.running(machine.settings)?.processIdentifier
            // StableBar's own windows, such as a popup, don't take the docked app away.
            let own = pid == ProcessInfo.processInfo.processIdentifier
            send(.appActivated(isDockedApp: own || (docked != nil && docked == pid)), to: id)
        }
    }

    private func terminated(bundleID: String?, url: URL?) {
        for (id, machine) in machines {
            let settings = machine.settings
            let matches = settings.isPath
                ? url?.standardizedFileURL == URL(filePath: (settings.app as NSString).expandingTildeInPath).standardizedFileURL
                : bundleID == settings.app
            if matches { send(.appTerminated, to: id) }
        }
    }

    private func displaysChanged() {
        let displays = Set(NSScreen.screens.compactMap { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID).map(Int.init)
        })
        for id in machines.keys { send(.displaysChanged(displays), to: id) }
    }

    private func escapePressed() {
        for (id, machine) in machines where machine.isOut {
            guard let docked = Self.running(machine.settings), docked.isActive else { continue }
            send(.escape, to: id)
        }
    }
}

/// Moves an app's front window through Accessibility, off the main actor, since a busy app answers slowly.
private enum DockedWindow {
    /// Moves the app's focused or first standard window to `frame`, in Accessibility's coordinates, and raises it.
    /// False when the app has no window yet or doesn't let it move.
    static func place(pid: pid_t, frame: CGRect) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        guard let window = focusedWindow(of: app) ?? windows(of: app).first else { return false }
        var size = frame.size
        var origin = frame.origin
        guard let sizeValue = AXValueCreate(.cgSize, &size), let originValue = AXValueCreate(.cgPoint, &origin) else { return false }
        // Moving first keeps a window that grows from overflowing the screen it lands on.
        let moved = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, originValue)
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, originValue)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        return moved == .success
    }

    /// The title of the window `place` moves.
    static func title(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let window = focusedWindow(of: app) ?? windows(of: app).first else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    static func move(pid: pid_t, to origin: CGPoint) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let window = focusedWindow(of: app) ?? windows(of: app).first else { return }
        var point = origin
        guard let value = AXValueCreate(.cgPoint, &point) else { return }
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
    }

    private static func focusedWindow(of app: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let window = value as! AXUIElement
        return isStandard(window) ? window : nil
    }

    private static func windows(of app: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return [] }
        return windows.filter(isStandard)
    }

    private static func isStandard(_ window: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXSubroleAttribute as CFString, &value) == .success, let subrole = value as? String
        else { return true }
        return subrole == kAXStandardWindowSubrole as String
    }
}

extension WidgetConfiguration {
    /// A docked app's settings, or nil for another widget.
    var dockedApp: DockedAppSettings? {
        guard case let .dockedApp(settings) = content else { return nil }
        return settings
    }

    /// What a docked app's pill says: its own text, or the app's name.
    var dockedAppLabel: String {
        guard let settings = dockedApp else { return "" }
        if let text = settings.label, !text.isEmpty { return text }
        if let url = DockedApps.applicationURL(settings) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return settings.app.split(separator: ".").last.map(String.init) ?? settings.app
    }
}
