import AppKit
import SwiftUI

@main
struct StableBarApp {
    @MainActor static func main() {
        do {
            switch try LaunchCommand(arguments: Array(CommandLine.arguments.dropFirst())) {
            case let .trigger(event, environment):
                DistributedNotificationCenter.default().postNotificationName(
                    Notification.Name(event), object: nil, userInfo: environment, deliverImmediately: true)
            case .reload:
                DistributedNotificationCenter.default().postNotificationName(
                    LaunchCommand.reloadNotification, object: nil, userInfo: nil, deliverImmediately: true)
            case let .validate(url):
                var loader = ConfigurationLoader()
                let configuration = try loader.load(url)
                print("Valid configuration: \(configuration.widgets.count) widgets in \(loader.dependencies.count) files.")
                if let warning = loader.newerVersionWarning { FileHandle.standardError.write(Data("Warning: \(warning)\n".utf8)) }
            case let .control(url, request):
                let result = try RuntimeControl.send(request, url: url)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                print(String(decoding: try encoder.encode(result), as: UTF8.self))
            case let .packages(url, action, source):
                let packages = WidgetPackageStore(directory: url.deletingLastPathComponent().appending(path: "packages"))
                if action == "list" {
                    print(String(decoding: try packageListing(packages), as: UTF8.self))
                } else {
                    try printReview(action == "install" ? packages.install(source!) : packages.inspect(source!))
                }
            case let .installFromStore(url, id, source):
                let packages = WidgetPackageStore(directory: url.deletingLastPathComponent().appending(path: "packages"))
                // Without a configuration file, only the Store is configured.
                let sources = FileManager.default.fileExists(atPath: url.path) ? try PackageSource.configured(at: url) : []
                let client = PackageStoreClient(packages: packages, sources: sources.filter { !$0.isStore })
                Task {
                    do {
                        try printReview(await client.install(id: id, from: source))
                    } catch {
                        FileHandle.standardError.write(Data("\(errorMessage(error))\n".utf8))
                        exit(1)
                    }
                    exit(0)
                }
                dispatchMain()
            case let .buildSource(packages, output, previous, url, name):
                Task {
                    do {
                        let build = try await PackageSourceBuilder(packages: packages, output: output, previous: previous).build()
                        print("Index lists \(build.ids.count) \(build.ids.count == 1 ? "package" : "packages"): \(build.ids.joined(separator: ", ")).")
                        print(build.written.isEmpty ? "No new files for the packages. Upload \(output.path)/index.json."
                              : "Upload these new files and index.json from \(output.path):")
                        for file in build.written { print("  \(file)") }
                        if let url, let name {
                            let id = PackageSource.newID(for: name, taken: [])
                            print("Join link: \(PackageSourceLink(id: id, name: name, url: url).link.absoluteString)")
                        }
                    } catch {
                        FileHandle.standardError.write(Data("\(errorMessage(error))\n".utf8))
                        exit(1)
                    }
                    exit(0)
                }
                dispatchMain()
            case let .renderDocsImages(directory):
                NSApplication.shared.setActivationPolicy(.accessory)
                OffscreenSnapshot.showScrollBars()
                Task {
                    do {
                        try await DocsImages.render(to: directory)
                    } catch {
                        FileHandle.standardError.write(Data("\(errorMessage(error))\n".utf8))
                        exit(1)
                    }
                    exit(0)
                }
                NSApplication.shared.run()
            case let .renderScenes(output, scenes):
                NSApplication.shared.setActivationPolicy(.accessory)
                OffscreenSnapshot.showScrollBars()
                SpringClock.shared.drawsStills = true
                Task {
                    let report = await SceneRenderer.render(scenes, to: output)
                    if report.failures > 0 {
                        FileHandle.standardError.write(Data("\(report.failures) scene(s) failed; see \(output.appending(path: "scenes.json").path)\n".utf8))
                    }
                    exit(report.failures > 0 ? 1 : 0)
                }
                NSApplication.shared.run()
            case let .triage(url, agent, model, notes):
                try Triage.run(configuration: url, agent: agent, model: model, notes: notes)
            case let .triageContext(url):
                print(try Triage.writeContext(configuration: url).path)
            case let .report(url):
                // A bar running with this configuration adds what only it knows; without one, the report says what's missing.
                let live = try? RuntimeControl.send(RuntimeRequest(action: .report), url: url).decoded(BugReport.Live.self)
                Task {
                    print(await BugReport.gather(configuration: url, live: live, barRunning: RuntimeControl.isRunning(url: url),
                                                 path: ProcessInfo.processInfo.environment["PATH"] ?? "").markdown)
                    exit(0)
                }
                dispatchMain()
            case let .uninstall(removesConfiguration, showsMenuBar, confirmed):
                Task {
                    exit(await UninstallCommand.run(removesConfiguration: removesConfiguration, showsMenuBar: showsMenuBar, confirmed: confirmed))
                }
                dispatchMain()
            case let .finishUninstall(bar):
                Task { exit(await UninstallSystem.finish(after: bar)) }
                dispatchMain()
            case .homebrewUninstall:
                exit(HomebrewUninstall.start())
            case let .finishHomebrewUninstall(brew, app, showsMenuBar):
                Task { exit(await HomebrewUninstall.finish(after: brew, app: app, showsMenuBar: showsMenuBar)) }
                // Without brew's process ID, Launch Services opened it and waits for it to check in as an app.
                if brew == nil { NSApplication.shared.run() } else { dispatchMain() }
            case let .finishApplicationMove(plan, bar):
                Task { exit(await ApplicationMoveRelaunch.finish(planURL: plan, parent: bar)) }
                dispatchMain()
            case .version:
                print("StableBar \(MacFacts.version)")
            case .help:
                print(LaunchCommand.usage)
            case let .run(url):
                let app = NSApplication.shared
                let delegate = AppDelegate(configurationURL: url)
                app.delegate = delegate
                app.setActivationPolicy(.accessory)
                withExtendedLifetime(delegate) { app.run() }
            }
        } catch {
            FileHandle.standardError.write(Data("\(errorMessage(error))\n".utf8))
            exit(error is BarNotRunning ? 3 : 1)
        }
    }

    private static func printReview(_ inspection: WidgetPackageInspection) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try encoder.encode(inspection.manifest), as: UTF8.self))
        let missing = inspection.manifest.missingTools(path: shellEnvironment.withLock { $0["PATH", default: ""] })
        if !missing.isEmpty { print("Not found on PATH: \(missing.joined(separator: ", "))") }
        switch inspection.manifest.kind {
        case .theme?: break
        case .widgets?: print("This package contains no commands.")
        case nil:
            print("Commands to review before enabling:")
            for command in inspection.commands { print(command) }
        }
    }
}

extension NSWindow.CollectionBehavior {
    /// The bar's, and that of the panels opening from it: on every Space, and on full-screen Spaces only with
    /// `bar.showOnFullScreen`.
    static func bar(showOnFullScreen: Bool) -> Self {
        [.canJoinAllSpaces, .stationary, .ignoresCycle, showOnFullScreen ? .fullScreenAuxiliary : .fullScreenNone]
    }
}

@MainActor
class BarPanel: NSPanel, Observable {
    var barGeometry: BarGeometry?
    var isEditingBar = false {
        didSet {
            guard oldValue, !isEditingBar, isKeyWindow else { return }
            releaseKeyboard()
        }
    }
    /// From `StableBar --focus` until Escape or another window takes the keyboard: the arrow keys move between widgets.
    /// The bar's view follows it, so that only then can its widgets take focus.
    private(set) var focusesWidgets: Bool {
        get {
            observations.access(self, keyPath: \.focusesWidgets)
            return widgetsFocused
        }
        set {
            observations.withMutation(of: self, keyPath: \.focusesWidgets) { widgetsFocused = newValue }
        }
    }
    private var widgetsFocused = false
    private let observations = ObservationRegistrar()
    private(set) var decorationPanel: PassiveBarPanel?
    /// The workspace cell under the current drag, which the bar takes on its cells' behalf.
    weak var workspaceDropTarget: WorkspaceWindowDropTargetView?

    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: style, backing: backing, defer: flag)
        registerForDraggedTypes([WorkspaceWindowDragSourceView.pasteboardType] + DropZone.pasteboardTypes)
    }

    var drawingFrame: CGRect {
        guard barGeometry?.outsideExtent ?? 0 > 0 else { return frame }
        let height = barGeometry?.panelHeight ?? frame.height
        let y = barGeometry?.position == .bottom ? frame.minY : frame.maxY - height
        return CGRect(x: frame.minX, y: y, width: frame.width, height: height)
    }

    override var canBecomeKey: Bool { isEditingBar || focusesWidgets }
    override var canBecomeMain: Bool { false }
    @objc var hasKeyAppearance: Bool { true }

    func focusWidgets() {
        focusesWidgets = true
        makeKeyAndOrderFront(nil)
    }

    override func resignKey() {
        super.resignKey()
        focusesWidgets = false
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53, focusesWidgets { releaseKeyboard() } else { super.sendEvent(event) }
    }

    /// Ordering out releases a nonactivating panel's keyboard grab and restores
    /// the previous app's focus. Ordering front again does not make it key.
    private func releaseKeyboard() {
        let wasVisible = isVisible
        orderOut(nil)
        if wasVisible { orderFrontRegardless() }
    }

    override var level: NSWindow.Level {
        didSet { decorationPanel?.level = level }
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    /// Decorations live in a separate native window that always ignores mouse events. The
    /// original bar panel keeps its strip-sized hit bounds and its existing background menu.
    func setDecorations(_ content: AnyView?) {
        guard let content else {
            if let decorationPanel { removeChildWindow(decorationPanel); decorationPanel.close() }
            decorationPanel = nil
            return
        }
        let panel: PassiveBarPanel
        if let existing = decorationPanel {
            panel = existing
            (panel.contentView as? NSHostingView<AnyView>)?.rootView = content
        } else {
            panel = PassiveBarPanel(contentRect: drawingFrame, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.animationBehavior = .none
            panel.ignoresMouseEvents = true
            panel.setAccessibilityElement(false)
            panel.level = level
            panel.collectionBehavior = collectionBehavior
            let host = NSHostingView(rootView: content)
            host.sizingOptions = []
            host.setAccessibilityElement(false)
            panel.contentView = host
            decorationPanel = panel
        }
        if panel.frame != drawingFrame { panel.setFrame(drawingFrame, display: false) }
        if isVisible && panel.parent !== self { addChildWindow(panel, ordered: .above) }
    }

    override func orderFrontRegardless() {
        super.orderFrontRegardless()
        if let decorationPanel, decorationPanel.parent !== self { addChildWindow(decorationPanel, ordered: .above) }
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(frameRect, display: flag)
        if let decorationPanel, decorationPanel.frame != drawingFrame { decorationPanel.setFrame(drawingFrame, display: flag) }
    }

    override func close() {
        setDecorations(nil)
        super.close()
    }

}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let store: BarStore
    private let applicationMoveResume = ApplicationMoveLaunchResume()
    private lazy var setup = SetupWindow(launchResume: applicationMoveResume)
    private lazy var customization = CustomizationWindow(launchResume: applicationMoveResume)
    private let themeTrial = ThemeTrialPanel()
    private let editingControls = BarEditControls()
    private let editingKeyboard = BarEditingKeyboard()
    private let menuBarStrip = MenuBarStrip()
    private var control: RuntimeControl?
    private var systemContext: SystemContext?
    private var panels: [CGDirectDisplayID: BarPanel] = [:]
    private var hoverState = BarHoverStateMachine()
    private var hoverTargets: [(target: BarHoverStateMachine.Target, display: BarDisplay, uuid: UUID?, selection: BarHoverSelection)] = []
    private var hoverTask: Task<Void, Never>?
    private var hidesBar = false {
        didSet { updatePanels() }
    }
    private var statusItem: NSStatusItem!
    let quitHistory: QuitHistory

    convenience init(configurationURL: URL) {
        self.init(store: BarStore(configurationURL: configurationURL), quitHistory: .standard)
    }

    /// `quitHistory` defaults to none so a test that quits a delegate leaves the Mac's quit history alone.
    init(store: BarStore, panels: [CGDirectDisplayID: BarPanel] = [:], quitHistory: QuitHistory = .none) {
        self.store = store
        self.panels = panels
        self.quitHistory = quitHistory
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        QuitLog.logLaunch(history: quitHistory)
        // Read the small defaults record before the menu or runtime control can open either window.
        store.configurationStore.prepareScreenSetup(ScreenSetup(NSScreen.screens.map(BarDisplay.init)))
        applicationMoveResume.load(for: store)
        MenuBarAutoHide.forgetIfShown()
        if !AudioMixer.shared.state.settings.isEmpty { AudioMixer.shared.start() }
        endMenuBarReveals()
        NSApp.mainMenu = EditMenu.make()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(named: "StatusBarIconTemplate")
        statusItem.button?.image?.accessibilityDescription = "StableBar"
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        if let window = statusItem.button?.window { MenuBarAppearance.shared.watch(window) }
        store.onConfigurationChange = { [weak self] in
            guard let self else { return }
            updatePanels()
            systemContext?.watch(store.profiles.filter(\.enabled))
            AudioMixer.shared.configure(store.configuration?.audio ?? AudioConfiguration())
            FeedbackToast.shared.store = store
            DockedApps.shared.store = store
            DockedApps.shared.configure(store.configuration?.widgets ?? [])
            DockStation.shared.store = store
            DockStation.shared.configure(store.configuration?.widgets ?? [])
            CommandPalette.shared.store = store
            CommandPalette.shared.configure(store.configuration?.commandPalette ?? CommandPaletteConfiguration())
            DropZone.shared.store = store
            DropZone.shared.configure(store.configuration?.dropZone ?? DropZoneConfiguration())
            ContextualHUD.shared.store = store
            ContextualHUD.shared.configure(store.configuration?.contextualHUD ?? ContextualHUDConfiguration(),
                                           active: store.configuration?.widgets.contains { $0.enabled && $0.content == .contextualHUD } == true)
            Autopilot.shared.store = store
            Autopilot.shared.configure(store.configuration?.autopilot ?? AutopilotConfiguration(),
                                       audio: store.configuration?.audio ?? AudioConfiguration())
        }
        store.onWindowRequest = { [weak self] request in
            switch request {
            case .customize: self?.showCustomization()
            case .showCrashes: self?.showCrashes()
            case .customizePackages:
                guard let self else { return }
                customization.show(store: store, section: .packages)
            case let .customizeItem(target):
                guard let self else { return }
                switch target {
                case let .widget(id): customization.show(store: store, widgetID: id)
                case let .group(group): customization.show(store: store, groupID: group)
                }
            case let .tryThemes(displayID):
                let screens = NSScreen.screens
                guard screens.indices.contains(displayID - 1) else { return }
                self?.showThemeTrial(on: screens[displayID - 1])
            case .endThemeTrial: self?.themeTrial.cancel()
            case let .setBarHidden(hidden): self?.hidesBar = hidden
            }
        }
        store.barPanel = { [weak self] displayID in
            self?.panels.values.first { $0.screen.map(BarDisplay.init)?.id == displayID }
        }
        do {
            let control = RuntimeControl { [weak self, store] request in
                switch request.action {
                case .hide: self?.hidesBar = true
                case .show: self?.hidesBar = false
                case .toggle: self?.hidesBar.toggle()
                default: break
                }
                return try store.handle(request)
            }
            try control.start(url: store.configurationStore.sharedConfigurationURL)
            self.control = control
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            QuitLog.quit(.controlTaken)
            return
        }
        if Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil {
            let update = AppUpdate()
            do {
                try update.start()
                store.update = update
            } catch {
                FileHandle.standardError.write(Data("\(errorMessage(error))\n".utf8))
            }
        }
        Task {
            let environment = Task {
                let variables = try await readLoginShellEnvironment()
                shellEnvironment.withLock { $0 = variables }
                NotificationCenter.default.post(name: loginShellEnvironmentLoaded, object: nil)
            }
            // A profile can take much longer to read right after login, so the bar starts after 10 seconds
            // at most, and what started with the app's own environment runs again once the shell's arrives.
            let loaded = await environment.finishes(within: .seconds(10))
            store.start(on: ScreenSetup(NSScreen.screens.map(BarDisplay.init)))
            if !loaded {
                Task { [store] in
                    if (try? await environment.value) != nil { store.loginShellEnvironmentLoaded() }
                }
            }
            systemContext = SystemContext(sharesReads: true) { [store] in store.configurationStore.refreshContext() }
            systemContext!.start()
            systemContext!.watch(store.profiles.filter(\.enabled))
            if let kind = applicationMoveResume.pendingKind {
                switch kind {
                case .setup: openSetup(reopened: false)
                case .settings: customization.show(store: store, section: .general)
                }
            } else if !applicationMoveResume.wasResuming, SetupProgress.opensAtLaunch(in: .standard) { openSetup(reopened: false) }
            await store.crashReports.refresh()
            if appIsInApplications() {
                Task.detached { await ApplicationMover.cleanUpPreviousCopies(using: ApplicationMoveSystem()) }
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(sleeping),
                                                          name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(woke),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(screensSlept),
                                                          name: NSWorkspace.screensDidSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(screensWoke),
                                                          name: NSWorkspace.screensDidWakeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(sessionResigned),
                                                          name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(sessionBecameActive),
                                                          name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(screenLocked),
                                                            name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(screenUnlocked),
                                                            name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
    }

    @objc private func screensChanged() {
        store.barEditing.screensChanged()
        themeTrial.cancel()
        store.popup.close()
        store.widgetScripts.retainDisplays(Set(NSScreen.screens.map { BarDisplay(screen: $0).id }))
        store.configurationStore.showScreenSetup(ScreenSetup(NSScreen.screens.map(BarDisplay.init)))
        store.configurationStore.refreshContext()
        updatePanels()
        store.workspaceStore.refreshForDisplayChange()
    }

    @objc private func sleeping() {
        setPaused(true, because: .systemAsleep)
        store.windowClearance.stop()
        store.menuBarDelay.stop()
        menuBarStrip.stop()
    }

    @objc private func woke() {
        setPaused(false, because: .systemAsleep)
        screensChanged()
        store.widgetScripts.send(.wake)
    }

    @objc private func screensSlept() { setPaused(true, because: .displaysAsleep) }
    @objc private func screensWoke() { setPaused(false, because: .displaysAsleep) }
    @objc private func screenLocked() { setPaused(true, because: .screenLocked) }
    @objc private func screenUnlocked() { setPaused(false, because: .screenLocked) }
    @objc private func sessionResigned() { setPaused(true, because: .sessionInactive) }
    @objc private func sessionBecameActive() { setPaused(false, because: .sessionInactive) }

    private func setPaused(_ paused: Bool, because reason: PauseReason) {
        store.widgetScripts.setPaused(paused, because: reason)
        updateHoverTask()
    }

    private func updateHoverTask() {
        guard !hoverTargets.isEmpty, store.widgetScripts.pauses.isEmpty else {
            hoverTask?.cancel()
            hoverTask = nil
            return
        }
        guard hoverTask == nil else { return }
        hoverTask = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                if self?.sampleHover() == true { self?.updatePanels() }
                try? await Task.sleep(for: .milliseconds(80), tolerance: .milliseconds(20))
            }
        }
    }

    private func sampleHover() -> Bool {
        guard !hoverTargets.isEmpty else {
            return hoverState.sample(.zero, targets: [], held: [])
        }
        let activeID = store.workspaceStore.workspaces.first(where: \.isFocused)?.monitor ?? store.appWatcher.activeDisplayID
        let targets = hoverTargets.filter { $0.selection.includes($0.display, uuid: $0.uuid, activeID: activeID) }.map(\.target)
        let held = Set(targets.compactMap { target -> UInt32? in
            guard let panel = panels[target.id] else { return nil }
            let themeTrialIsOpen = themeTrial.panel.map { $0.screen == panel.screen } == true
            return panel.isKeyWindow || store.popup.isOpen(from: panel) || themeTrialIsOpen ? target.id : nil
        })
        return hoverState.sample(NSEvent.mouseLocation, targets: targets, held: held)
    }

    func clearanceDisplay(frame: CGRect, visibleFrame: CGRect, display: BarDisplay, desktopTop: CGFloat) -> WindowClearanceDisplay? {
        guard let configuration = store.configurationStore.clearanceConfiguration else { return nil }
        return WindowClearanceDisplay(frame: frame, visibleFrame: visibleFrame, configuration: configuration,
                                      display: display, desktopTop: desktopTop)
    }

    private func updatePanels() {
        if !store.barEditing.isActive { editingControls.close() }
        guard let config = store.configuration else { return }
        store.popup.close { $0.hasEarlierSpaceBehavior(in: config) }
        let hidden = hidesBar || config.bar.hidden
        let screens = NSScreen.screens
        var clearanceDisplays: [WindowClearanceDisplay] = []
        var visibleFrames: [CGDirectDisplayID: CGRect] = [:]
        let ids = screens.map { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value }
        let layouts = zip(screens, ids).map { screen, id in
            let display = BarDisplay(screen: screen)
            let bar = config.bar(on: ScreenKind(display))
            let geometry = config.barGeometry(for: display)
            let frame = bar.frame(height: geometry.inputHeight, on: screen.frame, menuBar: screen.menuBarHeight)
            return (screen: screen, id: id, display: display, bar: bar, geometry: geometry, frame: frame)
        }
        hoverTargets = hidden || store.barEditing.isActive ? [] : layouts.compactMap { layout in
            let selection = layout.bar.revealOnHover
            let uuid = if case .displays = selection { layout.screen.displayUUID } else { UUID?.none }
            guard selection.includes(layout.display, uuid: uuid, activeID: layout.display.id) else { return nil }
            let target = BarHoverStateMachine.Target(id: layout.id, screen: layout.screen.frame, bar: layout.frame,
                                                     opensUpward: layout.bar.position == .bottom)
            return (target, layout.display, uuid, selection)
        }
        _ = sampleHover()
        updateHoverTask()
        let visible = layouts.filter { !hidden && !hoverState.hides($0.id) }
        let visibleIDs = Set(visible.map(\.id))
        if hidden { store.popup.close() }
        if hidden || !Set(panels.keys).isSubset(of: visibleIDs) {
            store.widgetScripts.retainDisplays(Set(visible.map { $0.display.id }))
        }
        for (id, panel) in panels where !visibleIDs.contains(id) {
            panel.close()
            panels.removeValue(forKey: id)
        }
        var replaced: [(old: BarPanel, new: BarPanel)] = []
        for (screen, id, display, bar, geometry, frame) in visible {
            let behavior = NSWindow.CollectionBehavior.bar(showOnFullScreen: bar.showOnFullScreen)
            // A window joins or leaves the full-screen Space on screen only when it's created, so a new behavior needs a new panel.
            var retired: BarPanel?
            // Whether the retired panel had the keyboard, and whether it was moving between widgets.
            var keyboard: (had: Bool, focusesWidgets: Bool) = (false, false)
            if let existing = panels[id], existing.collectionBehavior != behavior {
                keyboard = (existing.isKeyWindow, existing.focusesWidgets)
                existing.close()
                panels.removeValue(forKey: id)
                retired = existing
            }
            let panel: BarPanel
            if let existing = panels[id] {
                panel = existing
            } else {
                panel = BarPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
                panel.title = "StableBar"
                panel.isOpaque = false
                panel.backgroundColor = .clear
                panel.hasShadow = false
                panel.hidesOnDeactivate = false
                panel.isReleasedWhenClosed = false
                panel.animationBehavior = .none
                panel.autorecalculatesKeyViewLoop = true
                panel.level = .floating
                panel.collectionBehavior = behavior
                panel.contentView = NSHostingView(rootView: BarView(store: store, display: display, nativeDecorations: true))
                panels[id] = panel
                if let retired { replaced.append((retired, panel)) }
            }
            let host = panel.contentView as! NSHostingView<BarView>
            host.sizingOptions = []
            host.rootView = BarView(store: store, display: display, nativeDecorations: true)
            let wasEditing = panel.isEditingBar
            panel.isEditingBar = store.barEditing.isActive
            if panel.isEditingBar { panel.setDecorations(nil) }
            panel.barGeometry = geometry
            if wasEditing && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = bar.animation.duration
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.animator().setFrame(frame, display: true)
                }
            } else {
                panel.setFrame(frame, display: true)
            }
            panel.orderFrontRegardless()
            if keyboard.focusesWidgets {
                panel.focusWidgets()
            } else if keyboard.had, panel.isEditingBar {
                panel.makeKeyAndOrderFront(nil)
                panel.selectNextKeyView(nil)
            }
            visibleFrames[id] = screen.visibleFrame
            if !hoverState.managed.contains(id),
               let clearance = clearanceDisplay(frame: screen.frame, visibleFrame: screen.visibleFrame,
                                                display: display, desktopTop: screens[0].frame.maxY) {
                clearanceDisplays.append(clearance)
            }
        }
        menuBarStrip.update(panels: panels)
        editingControls.update(store: store, bars: panels, visibleFrames: visibleFrames)
        store.windowClearance.update(windows: !clearanceDisplays.isEmpty && store.configurationStore.clearanceConfiguration?.bar.keepWindowsClear == true,
                                     notifications: !clearanceDisplays.isEmpty && store.configurationStore.clearanceConfiguration?.bar.keepNotificationsClear == true,
                                     displays: clearanceDisplays)
        store.menuBarDelay.update(milliseconds: config.bar.menuBarRevealDelay, menuBars: screens.map {
            CGRect(x: $0.frame.minX, y: screens[0].frame.maxY - $0.frame.maxY, width: $0.frame.width,
                   height: max(NSStatusBar.system.thickness, $0.safeAreaInsets.top))
        })
        store.appMenu.hidesMenuBar = config.bar.hideMenuBar
        if store.barEditing.isActive {
            if editingKeyboard.start(store: store) {
                let screen = screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
                if let screen {
                    let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value
                    panels[id]?.makeKeyAndOrderFront(nil)
                    panels[id]?.selectNextKeyView(nil)
                }
            }
        } else { editingKeyboard.stop() }
        for (old, new) in replaced { themeTrial.barReplaced(old, by: new) }
        themeTrial.reposition()
    }

    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: "StableBar", action: nil, keyEquivalent: "").image = MenuIcon.heading
        menu.addItem(.separator())
        if !panels.isEmpty {
            if store.barEditing.isAvailable {
                addItem(store.barEditing.menuTitle, icon: store.barEditing.menuIcon, action: #selector(editBar), to: menu)
            }
            addItem("Try Themes…", icon: .themes, action: #selector(tryThemes), to: menu)
            addItem("Get Widgets…", icon: .store, action: #selector(getWidgets), to: menu)
            if CommandPalette.shared.isEnabled {
                addItem("Command Palette…", icon: .palette, action: #selector(openPalette), to: menu)
            }
        }
        addItem(hidesBar ? "Show Bar" : "Hide Bar", icon: hidesBar ? .showBar : .hideBar, action: #selector(toggleBar), to: menu)
        menu.addItem(.separator())
        addItem("Getting Started…", icon: .setup, action: #selector(showSetup), to: menu)
        addItem("Help…", icon: .help, action: #selector(showHelp), to: menu)
        if !panels.isEmpty { addItem("Share My Bar…", icon: .share, action: #selector(shareBar), to: menu) }
        addItem("Send Feedback…", icon: .feedback, action: #selector(showFeedback), to: menu)
        if let update = store.update {
            addItem("Check for Updates…", icon: .updates, action: #selector(AppUpdate.checkForUpdates), to: menu).target = update
        }
        let error = store.configurationError ?? store.workspaceStore.error ?? store.configurationWarning
        let note = store.crashReports.note
        if error != nil || note != nil { menu.addItem(.separator()) }
        if let error { addItem(Self.menuTitle(error: error), icon: .problem, action: #selector(showStatus), to: menu) }
        if let note { addItem(note, icon: .problem, action: #selector(showCrashes), to: menu) }
        Task { await store.crashReports.refresh() }
        menu.addItem(.separator())
        addItem("Settings…", icon: .settings, action: #selector(showCustomization), to: menu)
        addItem("Quit StableBar", icon: .quit, action: #selector(quit), to: menu)
    }

    @discardableResult
    private func addItem(_ title: String, icon: MenuIcon, action: Selector, to menu: NSMenu) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        item.image = icon.image
        return item
    }

    /// Keeps an error's line near the width of the menus' other lines; Settings › Help › Status shows all of it.
    static func menuTitle(error: String) -> String {
        error.count > 32 ? String(error.prefix(32)) + "…" : error
    }

    @objc private func showCustomization() { customization.show(store: store) }
    @objc private func showCrashes() { customization.showCrashes(store: store) }
    @objc func showFeedback() { customization.showFeedback(store: store) }
    @objc private func showHelp() { customization.show(store: store, section: .help) }
    @objc func showStatus() { customization.showStatus(store: store) }
    @objc func getWidgets() {
        customization.editor?.selectedPackageID = nil
        customization.show(store: store)
        customization.editor?.showSetting(.store)
    }
    @objc private func editBar() { store.barEditing.toggle() }
    @objc private func openPalette() { CommandPalette.shared.open() }
    @objc private func toggleBar() { hidesBar.toggle() }
    @objc private func tryThemes() {
        if let screen = barScreenUnderPointer() { showThemeTrial(on: screen) }
    }
    @objc private func shareBar() {
        if let screen = barScreenUnderPointer() { barShare.show(store: store, screen: screen) }
    }

    /// The screen with a bar under the pointer, or else the main screen or the first with a bar.
    private func barScreenUnderPointer() -> NSScreen? {
        let screens = NSScreen.screens
        let barIndices = screens.indices.filter { index in
            let id = (screens[index].deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value
            return panels[id] != nil
        }
        return ThemeTrialPlacement.screenIndex(at: NSEvent.mouseLocation, frames: screens.map(\.frame),
                                               mainIndex: screens.firstIndex { $0 === NSScreen.main },
                                               barIndices: barIndices).map { screens[$0] }
    }

    private func showThemeTrial(on screen: NSScreen) {
        let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value
        guard let bar = panels[id] else { return }
        themeTrial.show(store: store, bar: bar, screen: screen)
    }

    @objc func showSetup() { openSetup(reopened: true) }

    private func openSetup(reopened: Bool) {
        setup.show(store: store, reopened: reopened, editBar: { [weak self] in self?.store.barEditing.begin() })
    }
    @objc private func quit() { QuitLog.quit(.menu) }

    /// `stablebar://add-source` opens Settings › Store with the Add source form filled in, and `stablebar://package`
    /// opens it on a package; nothing is added until the user confirms.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let section = store.receive(urls) else { return }
        customization.show(store: store, section: section)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !store.widgetScripts.inspectorOpen, barShare.window != nil { barShare.bringBack() } else { showCustomization() }
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        store.barEditing.end()
        themeTrial.cancel()
        store.configurationStore.flushCustomization()
        DropShelfStore.shared.clear()
        QuitLog.recordQuit(pauses: store.widgetScripts.pauses, history: quitHistory)
        if Autopilot.shared.stopBeforeQuitting(done: { sender.reply(toApplicationShouldTerminate: true) }) { return .terminateLater }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.update?.stop()
        hoverTask?.cancel()
        editingKeyboard.stop()
        editingControls.close()
        themeTrial.cancel()
        control?.stop()
        systemContext?.stop()
        store.stop()
        store.appMenu.hidesMenuBar = false
        endMenuBarReveals()
        QuickToggles.existing?.keepAwake.turnOff()
        QuickToggles.existing?.displays.restore()
    }
}
