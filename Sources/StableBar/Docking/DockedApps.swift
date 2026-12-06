import AppKit
import ApplicationServices

/// Runs the drawer of every app in a `dockedApp` widget, for all of StableBar: it launches the docked app, slides its
/// real window out under its icon through Accessibility, and hides the app again, as each app's
/// `DockedAppStateMachine` decides.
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
    /// The docked apps that are open, by their `app`, so the widget dims those that aren't.
    private(set) var openApps: Set<String> = []
    /// The docked apps' bundle IDs, which the workspace widgets leave out, since a docked app lives in its station.
    private(set) var bundleIDs: [String] = []
    /// The apps' names, by entry ID.
    @ObservationIgnored private var names: [String: String] = [:]
    /// How each app's widget plays a switch to it, by entry ID.
    @ObservationIgnored private var morphs: [String: DockedAppMorph] = [:]
    @ObservationIgnored weak var store: BarStore?
    /// The apps' icons on the bar, which a reveal hangs the window under. An icon on another display can replace one.
    @ObservationIgnored private var anchors: [String: WeakView] = [:]
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var reveals: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var tucks: [String: Task<Void, Never>] = [:]
    /// The windows out, watched for a resize, by entry ID.
    @ObservationIgnored private var resizeObservers: [String: DockedWindowResizeObserver] = [:]
    @ObservationIgnored private var startingResizeObservers: Set<String> = []
    @ObservationIgnored private var sizeSaves: [String: Task<Void, Never>] = [:]
    /// The morph from one docked app's window to another's, while one runs.
    @ObservationIgnored private var switcher = DockedAppSwitchStateMachine()
    @ObservationIgnored private var switchRun: DockedAppSwitchRun?
    /// Last user-facing status/error note for a docked app, such as missing Accessibility access.
    private(set) var lastNotice: String?

    private final class WeakView {
        weak var view: NSView?
        init(_ view: NSView) { self.view = view }
    }

    init() {}

    /// Docked apps as a scene draws them, watching nothing: those whose `app` is in `open` are open and those in
    /// `revealed` are out.
    init(sample widgets: [WidgetConfiguration], open: Set<String>, revealed: Set<String>) {
        for (id, entry) in Self.docked(widgets) {
            var machine = DockedAppStateMachine(settings: entry.settings)
            names[id] = entry.name
            if revealed.contains(entry.settings.app) {
                _ = machine.handle(.reveal(DockedAppPlacement(display: 0, frame: .zero)))
                _ = machine.handle(.revealFinished(succeeded: true))
            }
            machines[id] = machine
        }
        openApps = open.union(revealed)
        bundleIDs = Self.bundleIDs(Self.docked(widgets).values.map(\.settings))
    }

    /// The ID of an app in a `dockedApp` widget, as the command line and the palette name it.
    nonisolated static func entryID(station: String, app: String) -> String { "\(station)/\(app)" }

    /// The configuration's docked apps by ID, with their names and how their widget morphs a switch to them.
    private static func docked(_ widgets: [WidgetConfiguration]) -> [String: (settings: DockedAppSettings, name: String, morph: DockedAppMorph)] {
        var docked: [String: (settings: DockedAppSettings, name: String, morph: DockedAppMorph)] = [:]
        for widget in widgets where widget.enabled {
            guard case let .dockedApp(apps, morph) = widget.content else { continue }
            for settings in apps { docked[entryID(station: widget.id, app: settings.app)] = (settings, name(settings), morph) }
        }
        return docked
    }

    /// Takes the configuration's docked apps: new ones start tucked, changed ones keep their state, and removed ones
    /// tuck away.
    func configure(_ widgets: [WidgetConfiguration]) {
        var docked: [String: DockedAppSettings] = [:]
        for (id, entry) in Self.docked(widgets) {
            docked[id] = entry.settings
            names[id] = entry.name
            morphs[id] = entry.morph
        }
        for id in machines.keys where docked[id] == nil {
            if switcher.apps.contains(id) { sendSwitch(.cancel) }
            tuck(id)
            machines[id] = nil
            names[id] = nil
            morphs[id] = nil
        }
        for (id, settings) in docked {
            if machines[id] == nil {
                machines[id] = DockedAppStateMachine(settings: settings)
            } else {
                send(.configure(settings), to: id)
            }
        }
        watch(!machines.isEmpty)
        refreshOpenApps()
        let ids = Self.bundleIDs(Array(docked.values))
        if ids != bundleIDs { bundleIDs = ids }
    }

    private static func bundleIDs(_ apps: [DockedAppSettings]) -> [String] {
        Set(apps.compactMap(bundleID)).sorted()
    }

    /// The app's bundle ID, read from the app when it's docked by path.
    nonisolated static func bundleID(_ settings: DockedAppSettings) -> String? {
        settings.isPath ? applicationURL(settings).flatMap { Bundle(url: $0)?.bundleIdentifier } : settings.app
    }

    func isOpen(_ settings: DockedAppSettings) -> Bool { openApps.contains(settings.app) }

    /// How the widget holding the app `id` plays a switch to it.
    func morph(of id: String) -> DockedAppMorph { morphs[id] ?? .frame }

    private func refreshOpenApps() {
        // An app that just quit can still be listed as it goes.
        let open = Set(machines.values.map(\.settings).filter { Self.running($0)?.isTerminated == false }.map(\.app))
        if open != openApps { openApps = open }
    }

    func register(anchor: NSView, for id: String) {
        anchors[id] = WeakView(anchor)
    }

    func isRevealed(_ id: String) -> Bool { machines[id]?.isOut == true }

    func isRevealing(_ id: String) -> Bool {
        if case .revealing = machines[id]?.mode { true } else { false }
    }

    /// Slides the app out, or tucks it away when it's out. `anchor` is the icon clicked, if any.
    func toggle(_ id: String, anchor: NSView? = nil) {
        if let anchor { register(anchor: anchor, for: id) }
        guard let placement = placement(for: id) else { return }
        if beginsSwitch(to: id, at: placement) { return }
        send(.toggle(placement), to: id)
    }

    func reveal(_ id: String) {
        guard let placement = placement(for: id) else { return }
        if beginsSwitch(to: id, at: placement) { return }
        send(.reveal(placement), to: id)
    }

    func tuck(_ id: String) { send(.tuck, to: id) }

    /// Tucks every docked app away, whatever `autoTuck` says, such as for a screen share.
    func tuckAll() {
        sendSwitch(.cancel)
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

    /// Where the app's window goes now: under its icon when it's on the bar, otherwise under the bar of the display
    /// with the pointer.
    private func placement(for id: String) -> DockedAppPlacement? {
        guard let settings = machines[id]?.settings else { return nil }
        let icon = anchors[id]?.view.flatMap { view -> (CGRect, NSWindow)? in
            guard let window = view.window, window.isVisible else { return nil }
            return (window.convertToScreen(view.convert(view.bounds, to: nil)), window)
        }
        let mouse = NSEvent.mouseLocation
        guard let screen = icon?.1.screen ?? NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main,
              let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
        let bar = icon?.1.frame ?? store?.barPanel(Int(display))?.frame
        let visible = screen.visibleFrame
        let edge: DockedAppLayout.Edge = if let bar, bar.midY < screen.frame.midY { .above(bar.maxY) }
            else { .below(min(bar?.minY ?? visible.maxY, visible.maxY)) }
        return DockedAppPlacement(display: Int(display),
                                  frame: DockedAppLayout.frame(for: settings, icon: icon?.0, edge: edge, visible: visible))
    }

    private func send(_ event: DockedAppStateMachine.Event, to id: String) {
        guard var machine = machines[id] else { return }
        let previousPlacement = machine.placement
        let effects = machine.handle(event)
        machines[id] = machine
        for effect in effects {
            guard switcher.steered.contains(id) else {
                perform(effect, for: id, from: previousPlacement)
                continue
            }
            // A switch moves its apps' windows, so their reveals and tucks steer it instead.
            switch effect {
            case .reveal: sendSwitch(.reveal(id))
            case .tuck(_, immediate: false): sendSwitch(.tuck(id))
            case .tuck(_, immediate: true): sendSwitch(.cancel)
            }
        }
        // Only a window at rest is watched, since a reveal resizes it too.
        guard let machine = machines[id] else { return }
        if case .revealed = machine.mode { observeSize(id, pid: Self.running(machine.settings)?.processIdentifier) }
        else { stopObservingSize(id) }
    }

    private func perform(_ effect: DockedAppStateMachine.Effect, for id: String, from previousPlacement: DockedAppPlacement?) {
        switch effect {
        case let .reveal(placement):
            tucks[id]?.cancel()
            tucks[id] = nil
            reveals[id]?.cancel()
            guard let settings = machines[id]?.settings else { return }
            let bar = anchors[id]?.view?.window
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let atBottom = bar.map { b in
                (b.screen.map { b.frame.midY < $0.frame.midY }) ?? false
            } ?? false
            let screen = Self.screenIndex(of: placement.display)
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
            stopObservingSize(id)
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

    /// The index in `NSScreen.screens` of the display with the ID `display`.
    private static func screenIndex(of display: Int) -> Int? {
        NSScreen.screens.firstIndex {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID).map(Int.init) == display
        }
    }

    // MARK: Switching

    /// Starts a morph from the docked app whose window is out to `id`'s, when there's one to switch from. A reveal of
    /// an app outside a running switch ends that switch first, and one of any other app cuts a landing short.
    private func beginsSwitch(to id: String, at placement: DockedAppPlacement) -> Bool {
        sendSwitch(.overtaken(by: id))
        if !switcher.apps.isEmpty, !switcher.apps.contains(id) { sendSwitch(.cancel) }
        guard switcher.apps.isEmpty, let target = machines[id], !target.isOut, let targetApp = Self.running(target.settings)
        else { return false }
        let candidates = machines.map { key, machine in
            DockedAppSwitchStateMachine.Candidate(id: key, mode: machine.mode, autoTuck: machine.settings.autoTuck,
                                                  isActive: Self.running(machine.settings)?.isActive == true)
        }
        guard let from = DockedAppSwitchStateMachine.source(for: id, at: placement, targetRunning: true, among: candidates),
              let source = machines[from], let fromPlacement = source.placement, let fromApp = Self.running(source.settings)
        else { return false }
        for key in [from, id] {
            reveals.removeValue(forKey: key)?.cancel()
            tucks.removeValue(forKey: key)?.cancel()
        }
        let bar = anchors[id]?.view?.window
        let atBottom = bar.flatMap { b in b.screen.map { b.frame.midY < $0.frame.midY } } ?? false
        switchRun = DockedAppSwitchRun(from: from, to: id, pids: [from: fromApp.processIdentifier, id: targetApp.processIdentifier],
                                       placements: [from: fromPlacement, id: placement], atBottom: atBottom,
                                       reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        send(.handOff, to: from)
        send(.takeOver(placement), to: id)
        sendSwitch(.start(from: from, to: id))
        return true
    }

    private func sendSwitch(_ event: DockedAppSwitchStateMachine.Event) {
        for effect in switcher.handle(event) {
            guard let run = switchRun else { return }
            switch effect {
            case .prepare: prepareSwitch(run)
            case let .begin(_, _, path): beginSwitch(run, path: path)
            case let .aim(id):
                run.aim(at: id)
                if let id { send(.handOff, to: id == run.from ? run.to : run.from) }
                // Toward the bar the pictures fade out, so the windows under them go first: the new one once it has
                // come forward, since hiding it sooner races the step bringing it forward, and the first one unless
                // it's still in front, where hiding it would bring another app forward.
                else if run.path == .picture {
                    if run.cameForward { Self.app(run.to, in: run)?.hide() }
                    else if let fromApp = Self.app(run.from, in: run), !fromApp.isActive { fromApp.hide() }
                }
            case let .finish(shown, hidden, path): finishSwitch(run, shown: shown, hidden: hidden, path: path)
            case .fallBack: fallBack(run)
            case let .clear(ids, _): clearSwitch(run, ids: ids)
            case let .handOff(id): send(.handOff, to: id)
            case let .interrupt(shown):
                // The landing, cancelled, still hands its apps over without the switch.
                run.overlay?.close()
                switchRun = nil
                if let shown { reveals.removeValue(forKey: shown)?.cancel() }
            }
        }
    }

    /// Finds where the window that's out really is, places the new app's hidden window where the morph starts and, for
    /// pictures, captures both windows.
    private func prepareSwitch(_ run: DockedAppSwitchRun) {
        guard let fromPID = run.pids[run.from], let toPID = run.pids[run.to] else { return }
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        let screen = run.placements[run.to].flatMap { Self.screenIndex(of: $0.display) }
        let pictures = DockedAppSwitchPath.choose(morph: morph(of: run.to), capturesAllowed: CGPreflightScreenCaptureAccess()) == .picture
        // Flipping between Accessibility's coordinates and AppKit's is the same in both directions.
        func flipped(_ frame: CGRect) -> CGRect { DockedAppLayout.accessibilityFrame(frame, mainHeight: mainHeight) }
        func place(at frame: CGRect?) async -> Bool {
            guard let frame = frame.map(flipped) else { return false }
            return (try? await BlockingWork.run { DockedWindow.place(pid: toPID, frame: frame) }) ?? false
        }
        func placedFrame() async -> CGRect? { ((try? await BlockingWork.run { DockedWindow.frame(pid: toPID) }) ?? nil).map(flipped) }
        func fits(in cover: CGRect) async -> Bool {
            var asked = cover
            for _ in 0..<2 {
                guard await place(at: asked), let placed = await placedFrame() else { return false }
                if cover.insetBy(dx: -2, dy: -2).contains(placed) { return true }
                asked = DockedAppSwitchPath.refit(cover, placed: placed)
            }
            return false
        }
        run.motion = Task { [weak self] in
            if let frame = (try? await BlockingWork.run { DockedWindow.frame(pid: fromPID) }) ?? nil { run.frames[run.from] = flipped(frame) }
            // AeroSpace lays a window it hasn't let go of back into its tile, so such a switch plays as a plain reveal.
            if let screen {
                let title = try? await BlockingWork.run { DockedWindow.title(pid: toPID) }
                guard await AeroSpaceDocking.isReady(pid: toPID, title: title ?? nil, screen: screen) else {
                    if !Task.isCancelled, self?.switchRun === run { self?.sendSwitch(.prepared(nil)) }
                    return
                }
            }
            var path: DockedAppSwitchStateMachine.Path?
            if pictures, await place(at: run.frames[run.to]) {
                // An app can round the size it's given, as Terminal does to whole lines.
                if let frame = await placedFrame() { run.frames[run.to] = frame }
                async let from = DockedWindowPicture.capture(pid: fromPID, frame: flipped(run.frames[run.from] ?? .zero))
                async let to = DockedWindowPicture.capture(pid: toPID, frame: flipped(run.frames[run.to] ?? .zero))
                let captured = await (from, to)
                // The new window waits under the pictures where the shape always covers it, and only when it fits there.
                if let from = captured.0, let to = captured.1, let fromFrame = run.frames[run.from], let toFrame = run.frames[run.to],
                   let cover = DockedAppSwitchPath.cover(from: fromFrame, to: toFrame), await fits(in: cover) {
                    run.pictures = (from, to)
                    path = .picture
                }
            }
            if path == nil, await place(at: run.frames[run.reduceMotion ? run.to : run.from]) { path = .frame }
            guard !Task.isCancelled, let self, self.switchRun === run else { return }
            self.sendSwitch(.prepared(path))
        }
    }

    private func beginSwitch(_ run: DockedAppSwitchRun, path: DockedAppSwitchStateMachine.Path) {
        run.path = path
        run.begin()
        guard let fromApp = Self.app(run.from, in: run), let toApp = Self.app(run.to, in: run) else {
            sendSwitch(.cancel)
            return
        }
        if path == .picture {
            guard let pictures = run.pictures, let from = run.frames[run.from], let to = run.frames[run.to],
                  let display = run.placements[run.to]?.display, let screen = Self.screenIndex(of: display).map({ NSScreen.screens[$0] })
            else {
                sendSwitch(.cancel)
                return
            }
            let overlay = DockedAppMorphOverlay(from: pictures.from, to: pictures.to, bounds: from.union(to).insetBy(dx: -40, dy: -40),
                                                screen: screen)
            run.overlay = overlay
            overlay.apply(fromFrame: from, toFrame: run.reduceMotion ? to : from, fade: 0, opacity: 1)
            overlay.show()
            run.motion = Task { [weak self] in
                // The window server shows a new window on its next frame, so the pictures cover the first window before
                // the new one comes forward under them. Hiding the first app once the new one is in front brings no
                // other app forward, which StableBar taking the front can't promise.
                try? await Task.sleep(for: .milliseconds(20))
                guard !Task.isCancelled, let self, self.switchRun === run else { return }
                if self.switcher.target == run.to {
                    await Self.bringForward(toApp)
                    guard !Task.isCancelled, self.switchRun === run else { return }
                    run.cameForward = true
                }
                // Turned back already, the first app stays: macOS can take a second to bring forward an app it just hid.
                let target = self.switcher.target
                if target != run.from { fromApp.hide() }
                if target == nil { toApp.hide() }
                await self.animate(run)
            }
            return
        }
        run.motion = Task { [weak self] in
            // The new window comes forward exactly over the one that's out before that one hides, so nothing shows
            // between them. Toward the bar already, both windows just go.
            if self?.switcher.target != nil { await Self.bringForward(toApp) }
            guard !Task.isCancelled, let self, self.switchRun === run else { return }
            let target = self.switcher.target
            if target != run.from { fromApp.hide() }
            if run.reduceMotion || target == nil { self.sendSwitch(.settled) } else { await self.animate(run) }
        }
    }

    /// Steps the switch's shape at the display's refresh rate until it settles, moving the pictures or the new window
    /// along it.
    private func animate(_ run: DockedAppSwitchRun) async {
        let frame = 1 / Double(max(NSScreen.main?.maximumFramesPerSecond ?? 60, 60))
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        let clock = ContinuousClock()
        var last = clock.now
        while !Task.isCancelled, switchRun === run {
            let now = clock.now
            run.step(by: SpringValue.stepDuration(elapsed: Self.seconds(last.duration(to: now)), frame: frame))
            last = now
            if run.path == .picture {
                let shape = run.shape.frame
                // Under Reduce Motion the pictures stay where their windows are.
                run.overlay?.apply(fromFrame: run.reduceMotion ? run.frames[run.from] ?? shape : shape,
                                   toFrame: run.reduceMotion ? run.frames[run.to] ?? shape : shape,
                                   fade: run.fade.value, opacity: run.opacity.value)
            } else if let pid = run.pids[run.to] {
                let shape = run.shape.frame
                let target = DockedAppLayout.accessibilityFrame(CGRect(x: shape.minX.rounded(), y: shape.minY.rounded(),
                                                                       width: shape.width.rounded(), height: shape.height.rounded()),
                                                                mainHeight: mainHeight)
                _ = try? await BlockingWork.run { DockedWindow.place(pid: pid, frame: target, timeout: 0.25) }
            }
            guard !Task.isCancelled, switchRun === run else { return }
            if run.isSettled {
                sendSwitch(.settled)
                return
            }
            try? await Task.sleep(for: .seconds(frame))
        }
    }

    private func finishSwitch(_ run: DockedAppSwitchRun, shown: String?, hidden: [String], path: DockedAppSwitchStateMachine.Path?) {
        run.motion?.cancel()
        guard path != nil else {
            // Nothing moved yet, so the window that was out is still on screen.
            switchRun = nil
            if shown == nil, let settings = machines[run.from]?.settings {
                perform(.tuck(settings, immediate: false), for: run.from, from: run.placements[run.from])
                land(nil, shown: nil, hidden: hidden.filter { $0 != run.from })
            } else {
                land(nil, shown: shown, hidden: hidden)
            }
            return
        }
        if path == .picture {
            landPictures(run, shown: shown, hidden: hidden)
            return
        }
        guard shown == run.from, let fromApp = Self.app(run.from, in: run) else {
            hide(hidden, of: run)
            land(run, shown: shown, hidden: hidden)
            return
        }
        // Turned back: the first app comes forward over the new window, which sits on the first one's frame.
        reveals[run.from] = Task { [weak self] in
            await Self.bringForward(fromApp)
            guard let self else { return }
            if !Task.isCancelled { self.reveals[run.from] = nil }
            self.hide(hidden, of: run)
            self.land(run, shown: shown, hidden: hidden)
        }
    }

    /// Brings the app the pictures landed on forward under them, at its own frame, then fades them out onto its window.
    private func landPictures(_ run: DockedAppSwitchRun, shown: String?, hidden: [String]) {
        let overlay = run.overlay
        guard let shown, let app = Self.app(shown, in: run) else {
            overlay?.close()
            hide(hidden, of: run)
            land(run, shown: nil, hidden: hidden)
            return
        }
        let frame = run.frames[shown].map { DockedAppLayout.accessibilityFrame($0, mainHeight: NSScreen.screens.first?.frame.height ?? 0) }
        reveals[shown] = Task { [weak self] in
            await Self.bringForward(app)
            // A busy app in front can hold the next one back after macOS reports it active.
            _ = await Self.comesInFront(pid: app.processIdentifier)
            guard let self else { return }
            if shown == run.to, let frame, self.isRevealing(shown) {
                let pid = app.processIdentifier
                _ = try? await BlockingWork.run { DockedWindow.place(pid: pid, frame: frame) }
            }
            self.hide(hidden, of: run)
            await overlay?.fadeOut(over: 0.1)
            overlay?.close()
            if !Task.isCancelled { self.reveals[shown] = nil }
            self.land(run, shown: shown, hidden: hidden)
        }
    }

    /// Reveals the new app and tucks the first as if there were no switch.
    private func fallBack(_ run: DockedAppSwitchRun) {
        run.motion?.cancel()
        switchRun = nil
        if let placement = run.placements[run.to] { perform(.reveal(placement), for: run.to, from: nil) }
        if let settings = machines[run.from]?.settings {
            perform(.tuck(settings, immediate: false), for: run.from, from: run.placements[run.from])
        }
    }

    private func clearSwitch(_ run: DockedAppSwitchRun, ids: [String]) {
        run.motion?.cancel()
        run.overlay?.close()
        switchRun = nil
        for id in ids {
            reveals.removeValue(forKey: id)?.cancel()
            Self.app(id, in: run)?.hide()
            send(.handOff, to: id)
            send(.tuckFinished, to: id)
        }
    }

    /// Hides the switch's apps that weren't revealed again while it landed.
    private func hide(_ ids: [String], of run: DockedAppSwitchRun) {
        for id in ids where machines[id]?.isOut != true { Self.app(id, in: run)?.hide() }
    }

    /// Tells each app's machine where the switch left it, and ends the switch that `run` landed. An app revealed again
    /// meanwhile is left to its reveal, and when a reveal or another app cut the landing short, the app landed on goes
    /// on as if that app had come forward once it was out.
    private func land(_ run: DockedAppSwitchRun?, shown: String?, hidden: [String]) {
        let overtaken = run != nil && switchRun !== run
        if let run, switchRun === run {
            switchRun = nil
            sendSwitch(.landed)
        }
        if let shown {
            send(.revealFinished(succeeded: true), to: shown)
            if overtaken { send(.appActivated(isDockedApp: false), to: shown) }
        }
        for id in hidden where machines[id]?.isOut != true {
            send(.handOff, to: id)
            send(.tuckFinished, to: id)
        }
    }

    private static func app(_ id: String, in run: DockedAppSwitchRun) -> NSRunningApplication? {
        run.pids[id].flatMap(NSRunningApplication.init(processIdentifier:))
    }

    // MARK: Keeping a resize

    /// Watches the window of `id`, out now, so a resize outlasts it.
    private func observeSize(_ id: String, pid: pid_t?) {
        guard let pid, resizeObservers[id] == nil, startingResizeObservers.insert(id).inserted else { return }
        Task { [weak self] in
            let observer = try? await BlockingWork.run { DockedWindowResizeObserver.start(pid: pid) }
            guard let self, self.startingResizeObservers.remove(id) != nil, case .revealed = self.machines[id]?.mode,
                  let observer = observer ?? nil else {
                (observer ?? nil)?.stop()
                return
            }
            self.resizeObservers[id] = observer
        }
    }

    private func stopObservingSize(_ id: String) {
        startingResizeObservers.remove(id)
        resizeObservers.removeValue(forKey: id)?.stop()
    }

    /// Keeps the size a docked app's window was resized to, as its `width` and `height`, once the resize settles.
    func windowResized(pid: pid_t, to size: CGSize) {
        for (id, observer) in resizeObservers where observer.pid == pid && observer.isSettled {
            sizeSaves[id]?.cancel()
            sizeSaves[id] = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(800))
                guard !Task.isCancelled, let self else { return }
                self.sizeSaves[id] = nil
                self.save(size, of: id)
            }
        }
    }

    private func save(_ size: CGSize, of id: String) {
        guard let store, let widgets = store.configuration?.widgets else { return }
        for widget in widgets {
            guard let apps = widget.dockedApps,
                  let settings = apps.first(where: { Self.entryID(station: widget.id, app: $0.app) == id }) else { continue }
            guard let resized = DockStationEdits.resizing(settings.app, to: size, in: apps) else { return }
            do {
                try store.customizationHistory.change(DockStationEdits.edit(station: widget.id, apps: resized))
            } catch {
                FileHandle.standardError.write(Data("Couldn’t keep the size of \(settings.app): \(errorMessage(error))\n".utf8))
            }
            return
        }
    }

    private struct RevealResult: Sendable {
        let succeeded: Bool
        var failureReason: String?
        var failureDetail: String?
    }

    /// Launches the app if it isn't running, moves its front window to where the slide starts, brings the app forward
    /// and glides the window to `placement`. If canceled mid-flight or if Accessibility cannot place the window, the app
    /// is hidden so it never leaks onto screen.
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
        // AeroSpace lets go of a window only once its app shows. Otherwise the app stays hidden until it comes forward.
        if !handedOver { app.unhide() }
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
                await bringForward(app)
                if !reduceMotion {
                    await glide(pid: pid, x: targetFrame.minX, from: initialFrame.minY, to: targetFrame.minY, duration: 0.22) {
                        1 - pow(1 - $0, 3)
                    }
                }
                if Task.isCancelled {
                    app.hide()
                    return RevealResult(succeeded: false)
                }
                return RevealResult(succeeded: true)
            }
            // A hidden app without a window opens one only once it shows.
            if attempt == 0 { app.unhide() }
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
    static let slide: CGFloat = 22

    /// Brings a hidden app forward with its window where it was placed. A window unhidden before its app is in front
    /// shows behind the front app's windows, and a raise can't lift it past them, so the app comes forward first.
    private static func bringForward(_ app: NSRunningApplication) async {
        let pid = app.processIdentifier
        app.activate()
        let cameForward = await showsWindow(pid: pid)
        if !cameForward, !Task.isCancelled { app.unhide() }
        guard !Task.isCancelled, DockedWindow.raises(cameForward: cameForward, hidden: app.isHidden) else { return }
        _ = try? await BlockingWork.run { DockedWindow.raise(pid: pid) }
    }

    /// Whether the app shows a window within about a second. An app coming forward can stay busy for a few hundred
    /// milliseconds before it shows its windows, well after macOS reports it active and unhidden.
    private static func showsWindow(pid: pid_t) async -> Bool {
        for _ in 0..<100 where !Task.isCancelled {
            let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] ?? []
            if windows.contains(where: { $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0 }) {
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    /// Whether the app's window comes in front of every other app's within about a second.
    private static func comesInFront(pid: pid_t) async -> Bool {
        for _ in 0..<100 where !Task.isCancelled {
            let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] ?? []
            if DockedWindow.frontOwner(in: windows) == pid { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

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
    /// along `curve`, at the display's refresh rate. Each frame goes where the time says rather than one step further,
    /// so a slow frame shortens the slide instead of stretching it. A stall, such as an app busy coming forward, counts
    /// as one frame: the slide pauses instead of jumping to its end.
    private static func glide(pid: pid_t, x: CGFloat, from start: CGFloat, to end: CGFloat, duration: Double,
                              curve: (Double) -> Double) async {
        let frame = 1 / Double(max(NSScreen.main?.maximumFramesPerSecond ?? 60, 60))
        let clock = ContinuousClock()
        var last = clock.now
        var played = 0.0
        while played < duration, !Task.isCancelled {
            let now = clock.now
            played = min(played + SpringValue.stepDuration(elapsed: seconds(last.duration(to: now)), frame: frame), duration)
            last = now
            let origin = CGPoint(x: x, y: (start + (end - start) * CGFloat(curve(played / duration))).rounded())
            _ = try? await BlockingWork.run { DockedWindow.move(pid: pid, to: origin) }
            if played < duration { try? await Task.sleep(for: .seconds(frame)) }
        }
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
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
            MainActor.assumeIsolated {
                DockedApps.shared.terminated(bundleID: bundleID, url: url)
                DockedApps.shared.refreshOpenApps()
            }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DockedApps.shared.refreshOpenApps() }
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
        // StableBar's own windows, such as a popup, don't take the docked app away.
        let own = pid == ProcessInfo.processInfo.processIdentifier
        // Another app coming forward during a switch takes away the app it heads for, as it would once that app is out,
        // and cuts a landing short.
        if let run = switchRun, !own, let pid, !run.pids.values.contains(pid) {
            sendSwitch(.anotherAppCameForward(tucks: switcher.target.flatMap { machines[$0]?.settings.autoTuck } ?? false))
        }
        for (id, machine) in machines where machine.isOut {
            let docked = Self.running(machine.settings)?.processIdentifier
            send(.appActivated(isDockedApp: own || (docked != nil && docked == pid)), to: id)
        }
    }

    private func terminated(bundleID: String?, url: URL?) {
        for (id, machine) in machines {
            let settings = machine.settings
            let matches = settings.isPath
                ? url?.standardizedFileURL == URL(filePath: (settings.app as NSString).expandingTildeInPath).standardizedFileURL
                : bundleID == settings.app
            guard matches else { continue }
            if switcher.apps.contains(id) { sendSwitch(.cancel) }
            send(.appTerminated, to: id)
        }
    }

    private func displaysChanged() {
        sendSwitch(.cancel)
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
enum DockedWindow {
    /// Whether to raise the window of an app brought forward: always once it was unhidden, else unless a hide came
    /// meanwhile, since raising a hidden app's window shows it while macOS still counts the app hidden.
    static func raises(cameForward: Bool, hidden: Bool) -> Bool { !cameForward || !hidden }

    /// The app whose ordinary window is in front, from the window server's list of windows on screen, front first.
    static func frontOwner(in windows: [[String: Any]]) -> pid_t? {
        windows.first { $0[kCGWindowLayer as String] as? Int == 0 }?[kCGWindowOwnerPID as String] as? pid_t
    }

    /// Moves the app's focused or first standard window to `frame`, in Accessibility's coordinates. False when the app
    /// has no window yet or doesn't let it move.
    static func place(pid: pid_t, frame: CGRect, timeout: Float = 1) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        guard let window = focusedWindow(of: app) ?? windows(of: app).first else { return false }
        var size = frame.size
        var origin = frame.origin
        guard let sizeValue = AXValueCreate(.cgSize, &size), let originValue = AXValueCreate(.cgPoint, &origin) else { return false }
        // Moving first keeps a window that grows from overflowing the screen it lands on.
        let moved = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, originValue)
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, originValue)
        return moved == .success
    }

    /// Puts the window `place` moves above the app's other windows and makes it the app's main one. Raising a hidden
    /// app's window shows it behind the app in front, so this waits until the app has come forward.
    static func raise(pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let window = front(of: app) else { return }
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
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

    /// The window `place` moves.
    static func front(of app: AXUIElement) -> AXUIElement? {
        focusedWindow(of: app) ?? windows(of: app).first
    }

    /// The frame of the window `place` moves, in Accessibility's coordinates.
    static func frame(pid: pid_t) -> CGRect? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var value: CFTypeRef?
        var origin = CGPoint.zero
        guard let window = front(of: app), let size = size(of: window),
              AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetValue(value as! AXValue, .cgPoint, &origin) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    static func size(of window: AXUIElement) -> CGSize? {
        var value: CFTypeRef?
        var size = CGSize.zero
        guard AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetValue(value as! AXValue, .cgSize, &size) else { return nil }
        return size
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

    /// A hidden app's windows all report themselves as dialogs, so a dialog with a minimize button counts too: alerts
    /// and panels have none.
    private static func isStandard(_ window: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXSubroleAttribute as CFString, &value) == .success, let subrole = value as? String
        else { return true }
        if subrole == kAXStandardWindowSubrole as String { return true }
        var button: CFTypeRef?
        return subrole == kAXDialogSubrole as String
            && AXUIElementCopyAttributeValue(window, kAXMinimizeButtonAttribute as CFString, &button) == .success && button != nil
    }
}

extension DockedApps {
    /// The app's name, or the end of its bundle ID while it isn't installed.
    nonisolated static func name(_ settings: DockedAppSettings) -> String {
        if let url = applicationURL(settings) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return settings.app.split(separator: ".").last.map(String.init) ?? settings.app
    }
}
