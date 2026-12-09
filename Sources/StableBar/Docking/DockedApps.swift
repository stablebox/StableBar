import AppKit
import ApplicationServices
import os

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
    @ObservationIgnored weak var store: BarStore?
    /// The apps' icons on the bar, which a reveal hangs the window under. An icon on another display can replace one.
    @ObservationIgnored private var anchors: [String: WeakView] = [:]
    @ObservationIgnored private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var reveals: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var tucks: [String: Task<Void, Never>] = [:]
    /// The windows out, watched for a resize, by entry ID.
    @ObservationIgnored private var resizeObservers: [String: DockedWindowObserver] = [:]
    /// The resize observers starting, each with its own token, so only the latest start for a window takes effect.
    @ObservationIgnored private var startingResizeObservers: [String: UUID] = [:]
    /// The sizes waiting to be kept, by entry ID.
    @ObservationIgnored private var sizeSaves: [String: SizeSave] = [:]
    /// A toggle or reveal waiting for a size to be kept, by entry ID, which a tuck or another click drops.
    @ObservationIgnored private var waitingRequests: [String: UUID] = [:]
    /// Moving tucked windows back to where they were out, by entry ID.
    @ObservationIgnored private var homings: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var broughtBack = BroughtBackStateMachine()
    /// Last user-facing status/error note for a docked app, such as missing Accessibility access.
    private(set) var lastNotice: String?

    private final class WeakView {
        weak var view: NSView?
        init(_ view: NSView) { self.view = view }
    }

    init() {}

    /// Docked apps as a scene draws them, watching nothing: those whose `app` is in `open` are open and those in
    /// `revealed` are out, while those in `revealing` are still coming out.
    init(sample widgets: [WidgetConfiguration], open: Set<String>, revealed: Set<String>, revealing: Set<String> = []) {
        for (id, entry) in Self.docked(widgets) {
            var machine = DockedAppStateMachine(settings: entry.settings)
            names[id] = entry.name
            // A scene can name an app docked by its path by its bundle ID.
            let app = Set([entry.settings.app] + [Self.bundleID(entry.settings)].compactMap { $0 })
            if !app.isDisjoint(with: revealed.union(revealing)) {
                _ = machine.handle(.reveal(DockedAppPlacement(display: 0, frame: .zero)))
                if app.isDisjoint(with: revealing) { _ = machine.handle(.revealFinished(succeeded: true)) }
            }
            if !app.isDisjoint(with: open.union(revealed)) { openApps.insert(entry.settings.app) }
            machines[id] = machine
        }
        bundleIDs = Self.bundleIDs(Self.docked(widgets).values.map(\.settings))
    }

    /// The ID of an app in a `dockedApp` widget, as the command line and the palette name it.
    nonisolated static func entryID(station: String, app: String) -> String { "\(station)/\(app)" }

    /// The configuration's docked apps by ID, with their names.
    private static func docked(_ widgets: [WidgetConfiguration]) -> [String: (settings: DockedAppSettings, name: String)] {
        var docked: [String: (settings: DockedAppSettings, name: String)] = [:]
        for widget in widgets where widget.enabled {
            guard case let .dockedApp(apps) = widget.content else { continue }
            for settings in apps { docked[entryID(station: widget.id, app: settings.app)] = (settings, name(settings)) }
        }
        return docked
    }

    /// Takes the configuration's docked apps: new ones start tucked, changed ones keep their state, and removed ones
    /// hide at once, since a screen share's `tuckAll` can no longer reach them.
    func configure(_ widgets: [WidgetConfiguration]) {
        var docked: [String: DockedAppSettings] = [:]
        for (id, entry) in Self.docked(widgets) {
            docked[id] = entry.settings
            names[id] = entry.name
        }
        for id in machines.keys where docked[id] == nil {
            waitingRequests[id] = nil
            send(.forceTuck, to: id)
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
        refreshOpenApps()
    }

    private static func bundleIDs(_ apps: [DockedAppSettings]) -> [String] {
        Set(apps.compactMap(bundleID)).sorted()
    }

    private struct AppMetadataCache: @unchecked Sendable {
        var icons: [String: NSImage] = [:]
        var names: [String: String] = [:]
        var bundleIDs: [String: String] = [:]
        /// Where each app was found, checked before a cached value is used.
        var urls: [String: URL] = [:]

        mutating func remember(_ url: URL?, for app: String) {
            guard let url else { return }
            // Everything goes at once, so no icon or name outlives the place that tells whether its app is still there.
            if urls.count >= 128 { self = AppMetadataCache() }
            urls[app] = url
        }

        mutating func forget(_ app: String) {
            icons[app] = nil
            names[app] = nil
            bundleIDs[app] = nil
            urls[app] = nil
        }
    }

    private nonisolated static let metadataCache = OSAllocatedUnfairLock(initialState: AppMetadataCache())

    /// Forgets what's cached about an app once nothing is where it was found, so it falls back as an uninstalled app
    /// does. A file check, unlike asking Launch Services or reading the bundle again.
    private nonisolated static func forgetIfGone(_ settings: DockedAppSettings) {
        guard let url = metadataCache.withLock({ $0.urls[settings.app] }), !FileManager.default.fileExists(atPath: url.path) else { return }
        metadataCache.withLock { $0.forget(settings.app) }
    }

    /// The app's bundle ID, read from the app when it's docked by path.
    nonisolated static func bundleID(_ settings: DockedAppSettings) -> String? {
        guard settings.isPath else { return settings.app }
        forgetIfGone(settings)
        if let cached = metadataCache.withLock({ $0.bundleIDs[settings.app] }) { return cached }
        // An app that isn't installed yet isn't cached, so it gets its bundle ID once it is.
        let url = applicationURL(settings)
        guard let id = url.flatMap({ Bundle(url: $0)?.bundleIdentifier }) else { return nil }
        metadataCache.withLock { cache in
            if cache.bundleIDs.count >= 128 { cache.bundleIDs.removeAll(keepingCapacity: true) }
            cache.bundleIDs[settings.app] = id
            cache.remember(url, for: settings.app)
        }
        return id
    }

    func isOpen(_ settings: DockedAppSettings) -> Bool { openApps.contains(settings.app) }

    private func refreshOpenApps() {
        let open = Set(machines.values.map(\.settings).filter { Self.running($0) != nil }.map(\.app))
        if open != openApps {
            openApps = open
            // An app that launched or quit may have been installed, updated or replaced meanwhile.
            Self.metadataCache.withLock { $0 = AppMetadataCache() }
        }
        // An app docked by its path has a bundle ID only once it's installed.
        let ids = Self.bundleIDs(machines.values.map(\.settings))
        if ids != bundleIDs { bundleIDs = ids }
    }

    func register(anchor: NSView, for id: String) {
        anchors[id] = WeakView(anchor)
    }

    func isRevealed(_ id: String) -> Bool { machines[id]?.isOut == true }

    /// Whether the app `pid` is out in any station.
    private func showsApp(_ pid: pid_t) -> Bool {
        machines.values.contains { $0.isOut && Self.running($0.settings)?.processIdentifier == pid }
    }

    /// Marks the stations other than `id` that show the app `pid`, out or sliding back, as tucked: one process has one
    /// window to show, which another station took. Returns their resizes, kept first.
    @discardableResult
    private func letGo(of pid: pid_t, except id: String? = nil) -> [Task<Void, Never>] {
        var sizesKept: [Task<Void, Never>] = []
        for (other, machine) in machines where other != id && Self.running(machine.settings)?.processIdentifier == pid {
            // A reveal still waiting there, even while that station is tucked, would take the window back.
            waitingRequests[other] = nil
            guard machine.mode != .tucked else { continue }
            if let pending = sizeSaves[other] { sizesKept.append(saveSize(of: pending.window, for: other, after: .zero)) }
            reveals.removeValue(forKey: other)?.cancel()
            tucks.removeValue(forKey: other)?.cancel()
            send(.shownElsewhere, to: other)
        }
        return sizesKept
    }

    /// Hides `app`, such as one just docked in a station, which every station showing it lets go of.
    func hide(_ app: NSRunningApplication) {
        letGo(of: app.processIdentifier)
        app.hide()
    }

    func isRevealing(_ id: String) -> Bool {
        if case .revealing = machines[id]?.mode { true } else { false }
    }

    /// Whether a docked app's window slides or waits to come forward.
    var isMoving: Bool {
        reveals.values.contains { !$0.isCancelled } || tucks.values.contains { !$0.isCancelled }
    }

    /// Slides the app out, or tucks it away when it's out. `anchor` is the icon clicked, if any.
    func toggle(_ id: String, anchor: NSView? = nil) {
        if let anchor { register(anchor: anchor, for: id) }
        // A second click while the first waits takes it back.
        if waitingRequests.removeValue(forKey: id) != nil { return }
        afterSizeSave(of: id) { [weak self] in
            guard let self, let placement = self.placement(for: id) else { return }
            self.send(.toggle(placement), to: id)
        }
    }

    func reveal(_ id: String) {
        afterSizeSave(of: id) { [weak self] in
            guard let self, let placement = self.placement(for: id) else { return }
            self.send(.reveal(placement), to: id)
        }
    }

    /// Runs `work` once the size that `id`'s window, tucked, was resized to is saved, so the window comes back out at
    /// that size.
    private func afterSizeSave(of id: String, _ work: @escaping @MainActor () -> Void) {
        waitingRequests[id] = nil
        guard machines[id]?.isOut == false, sizeSaves[id] != nil else { return work() }
        let request = UUID()
        waitingRequests[id] = request
        Task { @MainActor [weak self] in
            // A save asked again, such as at once, replaces the one waited for.
            while let pending = self?.sizeSaves[id]?.task, !pending.isCancelled { await pending.value }
            guard let self, self.waitingRequests[id] == request else { return }
            self.waitingRequests[id] = nil
            work()
        }
    }

    func tuck(_ id: String) {
        waitingRequests[id] = nil
        send(.tuck, to: id)
    }

    /// Tucks every docked app away, whatever `autoTuck` says, such as for a screen share.
    func tuckAll() {
        waitingRequests.removeAll()
        for id in machines.keys { send(.forceTuck, to: id) }
    }

    func listDockedApps() -> [Info] {
        machines.map { id, machine in
            Info(id: id, name: names[id] ?? machine.settings.app, app: machine.settings.app, revealed: machine.isOut)
        }
        .sorted { ($0.name.localizedLowercase, $0.id) < ($1.name.localizedLowercase, $1.id) }
    }

    /// Opens `urls`, such as files dropped on the bar, in the docked app, and slides it out.
    /// Opens `urls` in the docked app and slides it out, or throws when the app is gone or macOS won't open them.
    func openURLs(_ urls: [URL], inDockedApp id: String) async throws {
        guard let settings = machines[id]?.settings, let appURL = Self.applicationURL(settings) else {
            throw CommandFailure(message: "The docked app isn't on this Mac.")
        }
        guard !urls.isEmpty else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: configuration) { _, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
        reveal(id)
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
        let bar = icon?.1.frame ?? store?.barPanel(BarDisplay(screen: screen).id)?.frame
        let visible = screen.visibleFrame
        let edge: DockedAppLayout.Edge = if let bar, bar.midY < screen.frame.midY { .above(max(bar.maxY, visible.minY)) }
            else { .below(min(bar?.minY ?? visible.maxY, visible.maxY)) }
        return DockedAppPlacement(display: Int(display),
                                  frame: DockedAppLayout.frame(for: settings, icon: icon?.0, edge: edge, visible: visible))
    }

    private func send(_ event: DockedAppStateMachine.Event, to id: String) {
        guard var machine = machines[id] else { return }
        let previousPlacement = machine.placement
        let effects = machine.handle(event)
        // Each write redraws every view that reads the docked apps, at once, even with nothing changed.
        if machine != machines[id] { machines[id] = machine }
        for effect in effects {
            switch effect {
            case let .reveal(placement):
                let tucking = tucks.removeValue(forKey: id)
                tucking?.cancel()
                let homing = homings.removeValue(forKey: id)
                homing?.cancel()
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
                let mainHeight = NSScreen.screens.first?.frame.height ?? 0
                let frame = Self.frameDuration
                // Another station showing the same process lets go of its window, after keeping its resize, which is
                // read before this reveal sizes the window for its own.
                let pid = Self.running(settings)?.processIdentifier
                let takesOver = pid.map { pid in
                    machines.contains { $0.key != id && $0.value.mode != .tucked && Self.running($0.value.settings)?.processIdentifier == pid }
                } ?? false
                let sizesKept = pid.map { letGo(of: $0, except: id) } ?? []
                for (other, machine) in machines where other != id && machine.isOvertaken(by: placement) { send(.tuck, to: other) }
                let swaps = machines.contains { $0.key != id && $0.value.givesWay(to: placement) }
                reveals[id] = Task { [weak self, takesOver] in
                    for kept in sizesKept { await kept.value }
                    // A move the tuck already asked for could land after the reveal places the window.
                    await tucking?.value
                    await homing?.value
                    let result = await Self.reveal(settings, at: placement, screen: screen, atBottom: atBottom,
                                                   slides: !reduceMotion && !swaps, mainHeight: mainHeight, frame: frame)
                    guard !Task.isCancelled else {
                        // A reveal started since then shows the same app, here or in another station, so it isn't
                        // hidden from under it.
                        if let shown = result.shown, self?.showsApp(shown) != true {
                            NSRunningApplication(processIdentifier: shown)?.hide()
                        }
                        return
                    }
                    self?.reveals[id] = nil
                    if !result.succeeded, let reason = result.failureReason {
                        self?.lastNotice = reason
                        FeedbackToast.shared.show(reason, detail: result.failureDetail, symbol: "hand.raised.fill",
                                                  tone: .warning, duration: 3.0, bar: bar)
                    } else if result.succeeded {
                        self?.lastNotice = nil
                    }
                    self?.send(.revealFinished(succeeded: result.succeeded), to: id)
                    self?.othersGiveWay(to: id)
                    // The station that showed the app let go of it, so the app hides rather than stay out with no
                    // station to tuck it.
                    if !result.succeeded, takesOver, let app = Self.running(settings), self?.showsApp(app.processIdentifier) != true {
                        app.hide()
                    }
                }
            case let .tuck(targetSettings, immediate):
                // A resize still settling is kept now, or a reveal soon after would put back the size saved before it.
                if let pending = sizeSaves[id] { saveSize(of: pending.window, for: id, after: .zero) }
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
                    let frame = Self.frameDuration
                    tucks[id] = Task { [weak self] in
                        var slid: (window: DockedWindowElement, home: CGPoint)?
                        if let app, let placement,
                           let window = (try? await BlockingWork.run { DockedWindow.front(pid: app.processIdentifier) }) ?? nil {
                            let home = DockedAppLayout.accessibilityFrame(placement.frame, mainHeight: mainHeight).origin
                            // From where the window is, such as partway out when a reveal is canceled, so it never jumps.
                            let start = (try? await BlockingWork.run { DockedWindow.origin(of: window) }) ?? nil ?? home
                            await Self.glide(window, x: start.x, from: start.y, to: start.y + (atBottom ? Self.slide : -Self.slide),
                                             duration: 0.16, frame: frame) { $0 * $0 * $0 }
                            slid = (window, home)
                        }
                        guard !Task.isCancelled else { return }
                        app?.hide()
                        self?.tucks[id] = nil
                        self?.send(.tuckFinished, to: id)
                        if let app, let slid { self?.moveHome(id, slid.window, to: slid.home, pid: app.processIdentifier) }
                    }
                }
            }
        }
        // Only a window at rest is watched, since a reveal resizes it too.
        if case .revealed = machine.mode { observeSize(id, pid: Self.running(machine.settings)?.processIdentifier) }
        else { stopObservingSize(id) }
    }

    /// Tucks the other docked apps still out once `id` is out, except stations showing the same app. Tucking them when
    /// macOS reports `id`'s app in front misses one that comes back to the front meanwhile.
    private func othersGiveWay(to id: String) {
        guard let machine = machines[id], case let .revealed(placement) = machine.mode else { return }
        let app = Self.running(machine.settings)
        let giving = machines.filter { other, out in
            var tucks = out
            return other != id && !tucks.handle(.anotherCameOut(placement)).isEmpty
                && Self.running(out.settings)?.processIdentifier != app?.processIdentifier
        }
        // Hiding the app in front brings Finder forward, which would tuck `id` in turn.
        if giving.values.contains(where: { Self.running($0.settings)?.isActive == true }) { app?.activate() }
        for other in giving.keys { send(.anotherCameOut(placement), to: other) }
    }

    /// Moves the window of `id`, once its app's hiding takes it off the screen, back to where it was out, so an app
    /// brought back another way, such as with ⌘Tab, doesn't show it slid partly behind the bar. A reveal cancels it and
    /// moves the window to its slide's start.
    private func moveHome(_ id: String, _ window: DockedWindowElement, to origin: CGPoint, pid: pid_t) {
        homings[id]?.cancel()
        homings[id] = Task {
            guard await Self.leavesScreen(pid: pid), !Task.isCancelled else { return }
            _ = try? await BlockingWork.run { DockedWindow.move(window, to: origin) }
        }
    }

    // MARK: Keeping a resize

    /// Watches the window of `id`, out now, so a resize outlasts it.
    private func observeSize(_ id: String, pid: pid_t?) {
        guard let pid, resizeObservers[id] == nil, startingResizeObservers[id] == nil else { return }
        let start = UUID()
        startingResizeObservers[id] = start
        Task { [weak self] in
            let observer = try? await BlockingWork.run { DockedWindowObserver.make(pid: pid) } ?? nil
            guard let self, self.startingResizeObservers[id] == start else {
                observer?.stop()
                return
            }
            self.startingResizeObservers[id] = nil
            guard case .revealed = self.machines[id]?.mode, let observer else {
                observer?.stop()
                return
            }
            self.resizeObservers[id] = observer
            observer.attach()
        }
    }

    private func stopObservingSize(_ id: String) {
        startingResizeObservers[id] = nil
        resizeObservers.removeValue(forKey: id)?.stop()
    }

    /// Keeps the size a docked app's window was resized to, as its `width` and `height`, once the resize settles.
    func windowResized(_ window: DockedWindowElement) {
        for (id, observer) in resizeObservers where observer.watches(window) && observer.isSettled {
            saveSize(of: window, for: id, after: .milliseconds(800))
        }
    }

    /// A size waiting to be kept: the window it reads, and where the station's apps came from when it was resized.
    private struct SizeSave {
        let window: DockedWindowElement
        let layer: DockStationEdits.Layer?
        let task: Task<Void, Never>
    }

    /// Keeps the size of `window`, out for `id`, once `delay` passes without another resize.
    @discardableResult
    private func saveSize(of window: DockedWindowElement, for id: String, after delay: Duration) -> Task<Void, Never> {
        let layer = if let pending = sizeSaves[id] { pending.layer } else { station(of: id).flatMap { station in
            store.flatMap { DockStationEdits.layer(of: station.id, in: $0) }
        } }
        sizeSaves[id]?.task.cancel()
        let task = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            // Asking the app waits on it, so the size is read off the main thread.
            let size = try? await BlockingWork.run { DockedWindow.size(of: window.element) } ?? nil
            guard !Task.isCancelled, let self else { return }
            self.sizeSaves[id] = nil
            if let size { self.save(size, of: id, layer: layer) }
        }
        sizeSaves[id] = SizeSave(window: window, layer: layer, task: task)
        return task
    }

    /// The station holding `id`, with its apps as they apply now.
    private func station(of id: String) -> (id: String, apps: [DockedAppSettings], settings: DockedAppSettings)? {
        for widget in store?.configuration?.widgets ?? [] {
            guard let apps = widget.dockedApps,
                  let settings = apps.first(where: { Self.entryID(station: widget.id, app: $0.app) == id }) else { continue }
            return (widget.id, apps, settings)
        }
        return nil
    }

    /// Saves `size` where the station's apps came from when the window was resized, `layer`.
    func save(_ size: CGSize, of id: String, layer: DockStationEdits.Layer?) {
        guard let store else { return }
        do {
            // The resize belongs to the profile that set the apps then, not to one that came on since.
            guard let station = station(of: id), DockStationEdits.layer(of: station.id, in: store) == layer else {
                throw CommandFailure(message: "The station’s apps changed while the window was resized.")
            }
            guard let resized = DockStationEdits.resizing(station.settings.app, to: size, in: station.apps) else { return }
            try DockStationEdits.save(resized, of: station.id, in: store)
        } catch {
            lastNotice = errorMessage(error)
            FeedbackToast.shared.show("Couldn’t keep the window’s size", detail: errorMessage(error),
                                      symbol: "exclamationmark.triangle.fill", tone: .warning)
        }
    }

    private struct RevealResult: Sendable {
        let succeeded: Bool
        var failureReason: String?
        var failureDetail: String?
        /// The app a canceled reveal leaves showing, for its owner to hide.
        var shown: pid_t?
    }

    /// Kept off the main actor, so a profile reload that the app coming forward starts doesn't stop the glide.
    nonisolated private static func reveal(_ settings: DockedAppSettings, at placement: DockedAppPlacement, screen: Int?,
                                           atBottom: Bool, slides: Bool, mainHeight: CGFloat, frame: Double) async -> RevealResult {
        let trusted = AXIsProcessTrusted()
        guard trusted else {
            return RevealResult(succeeded: false, failureReason: "Allow Accessibility to dock apps",
                                failureDetail: "Privacy & Security › Accessibility")
        }
        let wasRunning = running(settings) != nil
        guard let app = await launch(settings) else {
            return RevealResult(succeeded: false, failureReason: "Couldn’t open app", failureDetail: settings.app)
        }
        if Task.isCancelled { return RevealResult(succeeded: false, shown: wasRunning ? nil : app.processIdentifier) }
        let pid = app.processIdentifier
        // A running app whose windows are all closed opens one only when asked, as a click on its Dock icon does. macOS
        // shows the new window opening, where it was docked, so it doesn't slide in as well.
        let windows = (try? await BlockingWork.run { DockedWindow.windowCount(pid: pid) }) ?? nil
        let reopens = wasRunning && windows == 0
        let slides = slides && !reopens
        // AeroSpace lets go of the window before Accessibility moves it; after 20 attempts the reveal goes on without it.
        var handedOver = screen == nil
        if !handedOver, let screen {
            let title = try? await BlockingWork.run { DockedWindow.title(pid: pid) }
            handedOver = await AeroSpaceDocking.isReady(pid: pid, title: title ?? nil, screen: screen)
        }
        let targetFrame = DockedAppLayout.accessibilityFrame(placement.frame, mainHeight: mainHeight)
        let startOffset: CGFloat = slides ? (atBottom ? slide : -slide) : 0
        let initialFrame = CGRect(x: targetFrame.minX, y: targetFrame.minY + startOffset,
                                  width: targetFrame.width, height: targetFrame.height)
        // AeroSpace lets go of a window only once its app shows. Otherwise the app stays hidden until it comes forward.
        if !handedOver {
            // A tucked window waits where it was out, so it moves to the slide's start before it shows there.
            if await MainActor.run(body: { app.isHidden }), !Task.isCancelled {
                _ = try? await BlockingWork.run { DockedWindow.place(pid: pid, frame: initialFrame) }
            }
            await unlessCanceled { _ = app.unhide() }
        }
        if reopens, !Task.isCancelled { await reopen(settings) }
        // A freshly launched app opens its window a moment later.
        for attempt in 0..<30 {
            if Task.isCancelled { return RevealResult(succeeded: false, shown: pid) }
            if !handedOver, let screen {
                handedOver = await handOver(pid: pid, screen: screen) || attempt >= 20
                // AeroSpace's commands end early once the reveal is canceled, and the window must not move after that.
                if Task.isCancelled { return RevealResult(succeeded: false, shown: pid) }
            }
            guard handedOver else {
                // AeroSpace waits for a window that an app without one opens only when asked.
                if attempt == 5, !reopens { await reopen(settings) }
                try? await Task.sleep(for: .milliseconds(100))
                continue
            }
            let placed = (try? await BlockingWork.run { DockedWindow.place(pid: pid, frame: initialFrame) }) ?? nil
            // Whatever canceled the reveal, a tuck or another reveal, takes the window from here.
            if Task.isCancelled { return RevealResult(succeeded: false) }
            if let window = placed {
                // A window unhidden before its app is in front shows behind the front app's windows, and a raise can't
                // lift it past them, so the hidden app comes forward with its window already where the slide starts.
                await unlessCanceled { _ = app.activate() }
                if await !showsWindow(pid: pid) { await unlessCanceled { _ = app.unhide() } }
                _ = try? await BlockingWork.run { DockedWindow.raise(window) }
                if slides {
                    let arrived = await glide(window, x: targetFrame.minX, from: initialFrame.minY, to: targetFrame.minY,
                                              duration: 0.22, frame: frame) {
                        1 - pow(1 - $0, 3)
                    }
                    // A window that won't take its last step is asked again with time to answer, then hidden.
                    let end = targetFrame.origin
                    if !arrived, !Task.isCancelled,
                       (try? await BlockingWork.run { DockedWindow.move(window, to: end, timeout: 1) }) != true {
                        await unlessCanceled { _ = app.hide() }
                        return RevealResult(succeeded: false, failureReason: "Couldn’t position window")
                    }
                }
                return RevealResult(succeeded: !Task.isCancelled)
            }
            // A hidden app without a window opens one only once it shows.
            if attempt == 0 { await unlessCanceled { _ = app.unhide() } }
            if attempt == 5, !reopens { await reopen(settings) }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if Task.isCancelled { return RevealResult(succeeded: false, shown: pid) }
        await unlessCanceled { _ = app.hide() }
        return RevealResult(succeeded: false, failureReason: "Couldn’t position window",
                            failureDetail: "Open a standard window in the app first")
    }

    /// Runs `work` on the main actor unless the reveal is canceled. A tuck cancels the reveal and hides the app there
    /// too, so it can't come between the check and `work`, and a canceled reveal never shows the app again.
    nonisolated private static func unlessCanceled(_ work: @MainActor @Sendable () -> Void) async {
        await MainActor.run { if !Task.isCancelled { work() } }
    }

    /// Asks a running app without a window to open one, as a click on its Dock icon does.
    nonisolated private static func reopen(_ settings: DockedAppSettings) async {
        guard let url = applicationURL(settings) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    /// How far the window slides in from the bar and back.
    nonisolated private static let slide: CGFloat = 22

    /// One frame at the main display's refresh rate, at least 60 a second.
    private static var frameDuration: Double { 1 / Double(max(NSScreen.main?.maximumFramesPerSecond ?? 60, 60)) }

    /// Whether the app shows a window within about a second, over `area` when given, in Accessibility's coordinates.
    /// An app coming forward can stay busy for a few hundred milliseconds before it shows its windows, well after macOS
    /// reports it active and unhidden.
    nonisolated private static func showsWindow(pid: pid_t, over area: CGRect? = nil) async -> Bool {
        for _ in 0..<100 where !Task.isCancelled {
            let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] ?? []
            if showsWindow(of: pid, over: area, in: windows) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    /// Whether the app's windows on the screen leave it within about a second, as hiding it takes effect.
    nonisolated private static func leavesScreen(pid: pid_t) async -> Bool {
        let shown = (try? await BlockingWork.run { () -> [CGWindowID] in
            let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] ?? []
            return windows.compactMap { window in
                guard window[kCGWindowOwnerPID as String] as? pid_t == pid, window[kCGWindowLayer as String] as? Int == 0
                else { return nil }
                return window[kCGWindowNumber as String] as? CGWindowID
            }
        }) ?? []
        guard !shown.isEmpty else { return true }
        // Only the app's own windows are looked up again, rather than every window on the screen.
        for _ in 0..<50 where !Task.isCancelled {
            let gone = (try? await BlockingWork.run {
                var ids = shown.map { UnsafeRawPointer(bitPattern: UInt($0)) }
                guard let list = CFArrayCreate(nil, &ids, ids.count, nil) else { return true }
                let described = CGWindowListCreateDescriptionFromArray(list) as? [[String: Any]] ?? []
                return !described.contains { $0[kCGWindowIsOnscreen as String] as? Bool == true }
            }) ?? true
            if gone { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    /// Whether `windows`, as `CGWindowListCopyWindowInfo` lists them, hold a visible ordinary window of the app `pid`
    /// over `area`, or anywhere without one.
    nonisolated static func showsWindow(of pid: pid_t, over area: CGRect?, in windows: [[String: Any]]) -> Bool {
        windows.contains { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid, window[kCGWindowLayer as String] as? Int == 0,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { return false }
            guard let area else { return true }
            guard let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return false }
            return frame.intersects(area)
        }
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
    /// along `curve`, one step every `frame` seconds. Each frame goes where the time says rather than one step further,
    /// so a slow frame shortens the slide instead of stretching it. A stall, such as an app busy coming forward, counts
    /// as one frame: the slide pauses instead of jumping to its end. True once the window took its last step.
    @discardableResult
    nonisolated private static func glide(_ window: DockedWindowElement, x: CGFloat, from start: CGFloat, to end: CGFloat,
                                          duration: Double, frame: Double, curve: @Sendable (Double) -> Double) async -> Bool {
        let clock = ContinuousClock()
        var last = clock.now
        var played = 0.0
        var arrived = false
        while played < duration, !Task.isCancelled {
            let now = clock.now
            let elapsed = last.duration(to: now)
            let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            played = min(played + (seconds > 0.05 ? frame : seconds), duration)
            last = now
            let origin = CGPoint(x: x, y: (start + (end - start) * CGFloat(curve(played / duration))).rounded())
            let moved = (try? await BlockingWork.run { DockedWindow.move(window, to: origin) }) == true
            arrived = played >= duration && moved
            if played < duration { try? await Task.sleep(for: .seconds(frame)) }
        }
        return arrived
    }

    private static func launch(_ settings: DockedAppSettings) async -> NSRunningApplication? {
        if let running = running(settings) { return running }
        guard let url = applicationURL(settings) else { return nil }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        return try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    /// The app running now: one that just quit can still be listed as it goes.
    nonisolated static func running(_ settings: DockedAppSettings) -> NSRunningApplication? {
        if settings.isPath {
            let path = URL(filePath: (settings.app as NSString).expandingTildeInPath).standardizedFileURL
            return NSWorkspace.shared.runningApplications.first { !$0.isTerminated && $0.bundleURL?.standardizedFileURL == path }
        }
        return NSRunningApplication.runningApplications(withBundleIdentifier: settings.app).first { !$0.isTerminated }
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
        forgetIfGone(settings)
        if let cached = metadataCache.withLock({ $0.icons[settings.app] }) { return cached }
        let url = applicationURL(settings)
        guard let image = running(settings)?.icon ?? url.map({ NSWorkspace.shared.icon(forFile: $0.path) }) else {
            return NSWorkspace.shared.icon(for: .application)
        }
        metadataCache.withLock { cache in
            if cache.icons.count >= 128 { cache.icons.removeAll(keepingCapacity: true) }
            cache.icons[settings.app] = image
            cache.remember(url, for: settings.app)
        }
        return image
    }

    // MARK: Watching

    private func watch(_ watches: Bool) {
        guard watches == observers.isEmpty else { return }
        guard watches else {
            for observer in observers { observer.center.removeObserver(observer.token) }
            observers = []
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
            return
        }
        let center = NSWorkspace.shared.notificationCenter
        observers.append((center, center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = app?.processIdentifier
            MainActor.assumeIsolated { DockedApps.shared.activated(pid) }
        }))
        observers.append((center, center.addObserver(forName: NSWorkspace.didUnhideApplicationNotification, object: nil, queue: .main) { note in
            guard let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier else { return }
            MainActor.assumeIsolated { DockedApps.shared.bringingBack(.unhid(pid, now: .now)) }
        }))
        observers.append((center, center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = app?.bundleIdentifier
            let url = app?.bundleURL
            MainActor.assumeIsolated {
                DockedApps.shared.terminated(bundleID: bundleID, url: url)
                DockedApps.shared.refreshOpenApps()
            }
        }))
        observers.append((center, center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DockedApps.shared.refreshOpenApps() }
        }))
        observers.append((.default, NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                           object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DockedApps.shared.displaysChanged() }
        }))
        // Escape reaches the docked app, which is in front, so only a monitor of every app's keys hears it.
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53 else { return }
            MainActor.assumeIsolated { DockedApps.shared.escapePressed() }
        }
    }

    private func activated(_ pid: pid_t?) {
        let stations = machines.values.filter { pid != nil && Self.running($0.settings)?.processIdentifier == pid }
        bringingBack(.activated(pid, tucked: !stations.isEmpty && !stations.contains(where: \.isOut), now: .now))
        let incoming = machines.first { _, machine in
            guard case .revealing = machine.mode else { return false }
            return Self.running(machine.settings)?.processIdentifier == pid
        }
        for (id, machine) in machines where machine.isOut {
            if let pid, let incoming, let placement = incoming.value.placement, machine.givesWay(to: placement) {
                swapOut(id, for: pid, from: incoming.key, at: placement)
                continue
            }
            let docked = Self.running(machine.settings)?.processIdentifier
            // The app coming back to the front stays out, at least until the other app is out: a swap waiting to hide
            // it is called off.
            if docked != nil, docked == pid, case .revealed = machine.mode { tucks.removeValue(forKey: id)?.cancel() }
            // StableBar's own windows, such as a popup, don't take the docked app away.
            let own = pid == ProcessInfo.processInfo.processIdentifier
            send(.appActivated(isDockedApp: own || (docked != nil && docked == pid)), to: id)
        }
    }

    /// Hands `event` to `broughtBack` and hides again the docked app it names, unless a station shows that app.
    private func bringingBack(_ event: BroughtBackStateMachine.Event) {
        for case let .keepHidden(pid) in broughtBack.handle(event) {
            let stations = machines.filter { Self.running($0.value.settings)?.processIdentifier == pid }
            guard !stations.values.contains(where: \.isOut), let id = stations.keys.first else { continue }
            send(.broughtBack, to: id)
        }
    }

    /// Notes that the window of a docked app out closed, after which macOS may bring back the app used before it.
    func windowClosed(_ window: DockedWindowElement) {
        let closed = resizeObservers.filter { $0.value.watches(window) }
        guard !closed.isEmpty else { return }
        // Dropped, so the next event sent while the app is still out watches the window it opens next. This runs in
        // the observer's own callback, so it stops once the callback returns.
        for id in closed.keys { resizeObservers[id] = nil }
        let pid = closed.keys.lazy.compactMap { self.machines[$0].flatMap { Self.running($0.settings)?.processIdentifier } }.first
        // macOS brings back the app before it about 20 ms after the window closes, too soon to wait for the app to
        // answer, so the count of windows left only calls it off afterwards.
        bringingBack(.outWentAway(now: .now))
        Task { [weak self] in
            for observer in closed.values { observer.stop() }
            guard let pid else { return }
            let left = (try? await BlockingWork.run { DockedWindow.windowCount(pid: pid, besides: window) }) ?? nil
            if let left, left > 0 { self?.bringingBack(.outStayed) }
        }
    }

    /// Hides `id` as soon as the docked app `pid` of the station `incoming`, coming out at `placement`, shows its
    /// window over `id`'s, so one window replaces the other without the desktop showing between them. `id` coming back
    /// to the front meanwhile cancels it, until the incoming app is out and `othersGiveWay` tucks it. With nothing over
    /// its window, `id` slides back as it would for any other app.
    private func swapOut(_ id: String, for pid: pid_t, from incoming: String, at placement: DockedAppPlacement) {
        tucks[id]?.cancel()
        guard let spot = machines[id]?.placement else { return }
        let area = DockedAppLayout.accessibilityFrame(spot.frame, mainHeight: NSScreen.screens.first?.frame.height ?? 0)
        tucks[id] = Task { [weak self] in
            let covered = await Self.showsWindow(pid: pid, over: area)
            guard !Task.isCancelled, let self else { return }
            self.tucks[id] = nil
            guard self.machines[id]?.givesWay(to: placement) == true else { return }
            // A reload may have tucked the incoming app while its window was looked for.
            self.send(covered && self.machines[incoming]?.isOut == true ? .forceTuck : .tuck, to: id)
        }
    }

    private func terminated(bundleID: String?, url: URL?) {
        for (id, machine) in machines {
            let settings = machine.settings
            let matches = settings.isPath
                ? url?.standardizedFileURL == URL(filePath: (settings.app as NSString).expandingTildeInPath).standardizedFileURL
                : bundleID == settings.app
            guard matches else { continue }
            if machine.isOut { bringingBack(.outWentAway(now: .now)) }
            // A reveal still under way would open the app again.
            reveals.removeValue(forKey: id)?.cancel()
            send(.appTerminated, to: id)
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

/// An app's window that Accessibility moves, kept from one call to the next so a reveal raises and slides the window it
/// placed, whichever of the app's windows comes to the front meanwhile.
struct DockedWindowElement: @unchecked Sendable {
    let element: AXUIElement
}

/// Moves an app's front window through Accessibility, off the main actor, since a busy app answers slowly.
enum DockedWindow {
    /// Moves the app's focused or first standard window to `frame`, in Accessibility's coordinates, and returns it. Nil
    /// when the app has no window yet or doesn't let it move; the app may keep a size of its own.
    static func place(pid: pid_t, frame: CGRect) -> DockedWindowElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        guard let window = front(of: app) else { return nil }
        // Raising and unhiding leave a minimized window in the Dock.
        if isMinimized(window) { AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
        var size = frame.size
        var origin = frame.origin
        guard let sizeValue = AXValueCreate(.cgSize, &size), let originValue = AXValueCreate(.cgPoint, &origin) else { return nil }
        // Moving first keeps a window that grows from overflowing the screen it lands on.
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, originValue)
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
        guard AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, originValue) == .success else { return nil }
        return DockedWindowElement(element: window)
    }

    /// Puts `window` above the app's other windows and makes it the app's main one. Raising a hidden app's window shows
    /// it behind the app in front, so this waits until the app has come forward.
    static func raise(_ window: DockedWindowElement) {
        AXUIElementSetMessagingTimeout(window.element, 0.25)
        AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(window.element, kAXMainAttribute as CFString, kCFBooleanTrue)
    }

    /// The window `place` would move now, such as to tuck it away.
    static func front(pid: pid_t) -> DockedWindowElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        return front(of: app).map(DockedWindowElement.init)
    }

    /// The window's top left corner, in Accessibility's coordinates.
    static func origin(of window: DockedWindowElement) -> CGPoint? {
        var value: CFTypeRef?
        var origin = CGPoint.zero
        guard AXUIElementCopyAttributeValue(window.element, kAXPositionAttribute as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetValue(value as! AXValue, .cgPoint, &origin) else { return nil }
        return origin
    }

    /// The title of the window `place` moves.
    static func title(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let window = front(of: app) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    /// How many windows the app has that `place` could move, minimized ones too, other than `closed`, which it may still
    /// list as it goes; nil when it doesn't answer.
    static func windowCount(pid: pid_t, besides closed: DockedWindowElement? = nil) -> Int? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        return windows(of: app)?.filter { window in closed.map { !CFEqual($0.element, window) } ?? true }.count
    }

    /// The window `place` moves: the focused one, else one that isn't minimized.
    static func front(of app: AXUIElement) -> AXUIElement? {
        if let focused = focusedWindow(of: app) { return focused }
        let windows = windows(of: app) ?? []
        return windows.first { !isMinimized($0) } ?? windows.first
    }

    private static func isMinimized(_ window: AXUIElement) -> Bool {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &value) == .success && value as? Bool == true
    }

    static func size(of window: AXUIElement) -> CGSize? {
        // A window coming back out waits for its size.
        AXUIElementSetMessagingTimeout(window, 0.5)
        var value: CFTypeRef?
        var size = CGSize.zero
        guard AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetValue(value as! AXValue, .cgSize, &size) else { return nil }
        return size
    }

    /// Whether the app took the move.
    @discardableResult
    static func move(_ window: DockedWindowElement, to origin: CGPoint, timeout: Float = 0.25) -> Bool {
        AXUIElementSetMessagingTimeout(window.element, timeout)
        var point = origin
        guard let value = AXValueCreate(.cgPoint, &point) else { return false }
        return AXUIElementSetAttributeValue(window.element, kAXPositionAttribute as CFString, value) == .success
    }

    private static func focusedWindow(of app: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let window = value as! AXUIElement
        return isStandard(window) ? window : nil
    }

    /// Nil when the app doesn't answer.
    private static func windows(of app: AXUIElement) -> [AXUIElement]? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return nil }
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
        forgetIfGone(settings)
        if let cached = metadataCache.withLock({ $0.names[settings.app] }) { return cached }
        guard let url = applicationURL(settings) else { return settings.app.split(separator: ".").last.map(String.init) ?? settings.app }
        let resolved = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        metadataCache.withLock { cache in
            if cache.names.count >= 128 { cache.names.removeAll(keepingCapacity: true) }
            cache.names[settings.app] = resolved
            cache.remember(url, for: settings.app)
        }
        return resolved
    }
}
