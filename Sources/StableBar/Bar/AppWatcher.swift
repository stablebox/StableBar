import AppKit
import Observation

@MainActor @Observable
final class AppWatcher: NSObject {
    weak var store: BarStore?
    var activeApp = NSWorkspace.shared.frontmostApplication
    var activeDisplayID = 1
    /// The app whose menus the macOS menu bar shows, which App menus and the Apple menu follow, and how the bar
    /// hears that it changed: the returned object keeps the observation alive.
    @ObservationIgnored var menuBarApp: () -> NSRunningApplication? = { NSWorkspace.shared.menuBarOwningApplication }
    @ObservationIgnored var observeMenuBarApp: (@escaping @MainActor () -> Void) -> AnyObject = { changed in
        NSWorkspace.shared.observe(\.menuBarOwningApplication) { _, _ in MainActor.assumeIsolated { changed() } }
    }
    private var menuBarAppObservation: AnyObject?
    /// How the bar hears that an app started or quit. macOS posts no notification for a menu bar app, so this watches the
    /// running apps instead, without the helpers that can't have a menu bar item.
    @ObservationIgnored var observeRunningApps: (@escaping @MainActor () -> Void) -> AnyObject = { changed in
        NSWorkspace.shared.observe(\.runningApplications, options: [.old, .new]) { _, change in
            let apps = (change.newValue ?? []) + (change.oldValue ?? [])
            guard apps.contains(where: { $0.activationPolicy != .prohibited }) else { return }
            MainActor.assumeIsolated { changed() }
        }
    }
    private var runningAppsObservation: AnyObject?
    @ObservationIgnored private var menuBarItemsObserver: MenuBarItemsObserver?
    @ObservationIgnored private var focusObserver: MenuBarItemsObserver?
    @ObservationIgnored private var menuBarItemsRead: Task<Void, Never>?
    @ObservationIgnored private var contextRefresh: Task<Void, Never>?
    @ObservationIgnored private var refresh = FrontAppRefreshStateMachine()

    func start() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(updateActiveApp), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        // The menus follow the menu bar rather than the front app: macOS hands the menu bar over a moment after it
        // announces an activation, and keeps it on the previous app while an agent without one is in front (#443).
        menuBarAppObservation = observeMenuBarApp { [weak self] in self?.readAppMenu() }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refreshAppMenu), name: name, object: nil)
        }
        runningAppsObservation = observeRunningApps { [weak self] in self?.readMenuBarItemsOnceSettled() }
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(refreshAppMenu), name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
    }

    /// The apps macOS shows its permission prompts from: System Audio Recording, Location and administrator approval.
    static let permissionPrompts: Set = ["com.apple.UserNotificationCenter", "com.apple.CoreLocationAgent", "com.apple.SecurityAgent"]

    /// Whether the pointer is over a permission prompt. The Location prompt takes a click before its app comes to the
    /// front, so the window under the pointer tells, not the front app.
    static func pointerIsOnPermissionPrompt() -> Bool {
        let window = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
        let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window)) as? [[String: Any]] ?? []
        guard let owner = info.first?[kCGWindowOwnerPID as String] as? pid_t,
              let id = NSRunningApplication(processIdentifier: owner)?.bundleIdentifier else { return false }
        return permissionPrompts.contains(id)
    }

    /// The active app while a permission prompt is in front of it.
    private var behindPrompt: NSRunningApplication?

    @objc private func updateActiveApp() {
        guard let store else { return }
        let front = NSWorkspace.shared.frontmostApplication
        // A permission prompt in front of the app, and the app coming back after it, leave the active app and an open
        // popup as they were, such as the Sound details that asked for the permission.
        if let id = front?.bundleIdentifier, Self.permissionPrompts.contains(id) {
            behindPrompt = activeApp
            return
        }
        let returning = behindPrompt != nil && front == behindPrompt
        behindPrompt = nil
        activeApp = front
        guard !returning else { return send(.returned(moving: DockedApps.shared.isMoving)) }
        if let screen = NSScreen.main { activeDisplayID = BarDisplay(screen: screen).id }
        watchMenuBarFocus()
        if NSScreen.screens.count > 1 { store.appMenu.refreshLiveItems() }
        store.popup.close()
        send(.activated(activeApp?.localizedName ?? "Desktop", moving: DockedApps.shared.isMoving))
    }

    private func send(_ event: FrontAppRefreshStateMachine.Event) {
        for effect in refresh.handle(event) {
            switch effect {
            case .wait:
                contextRefresh = Self.whenStill(moving: { DockedApps.shared.isMoving }) { [weak self] in
                    let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                    self?.send(.settled(prompt: front.map(Self.permissionPrompts.contains) == true))
                }
            case .cancelWait:
                contextRefresh?.cancel()
                contextRefresh = nil
            case let .refresh(name):
                // After the profiles follow the front app, so a script that its profile turns on hears it too.
                store?.configurationStore.refreshContext()
                store?.widgetScripts.send(.frontApp, ["INFO": name])
            }
        }
    }

    /// Runs `work` once `moving` turns false, checking it `polls` times at most, `interval` apart, and not when
    /// cancelled. Profiles that follow the front app reload the configuration on the main thread, which holds a docked
    /// app's window wherever it is mid-slide, so the reload waits for docked apps to stop moving.
    static func whenStill(moving: @escaping @MainActor () -> Bool, polls: Int = 30, interval: Duration = .milliseconds(50),
                          then work: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        Task { @MainActor in
            var checks = 1
            while moving(), checks < polls {
                try? await Task.sleep(for: interval)
                if Task.isCancelled { return }
                checks += 1
            }
            guard !Task.isCancelled else { return }
            work()
        }
    }

    func readAppMenu() {
        guard let store else { return }
        let shown = store.configuration?.widgets.contains { widget in
            switch widget.content {
            case .appMenu, .appleMenu(click: .menu): widget.enabled
            default: false
            }
        } == true
        store.appMenu.read(shown ? menuBarApp() : nil)
    }

    @objc private func refreshAppMenu() {
        activeApp = NSWorkspace.shared.frontmostApplication
        watchMenuBarFocus()
        readAppMenu()
    }

    /// A window in the same app can move the active menu bar to another display.
    func watchMenuBarFocus() {
        guard NSScreen.screens.count > 1, let store, store.configuration?.liveMenuBarItems.isEmpty == false,
              let front = NSWorkspace.shared.frontmostApplication, front.activationPolicy == .regular,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            focusObserver = nil
            return
        }
        let pid = front.processIdentifier
        guard focusObserver?.agent != pid else { return }
        focusObserver = nil
        guard let observer = MenuBarItemsObserver(agent: pid, changed: { [weak self] in
            guard self?.focusObserver?.agent == pid else { return }
            self?.store?.appMenu.refreshLiveItems()
        }) else { return }
        focusObserver = observer
        Task { [weak self] in
            if await !observer.start(notifications: [kAXFocusedWindowChangedNotification]),
               self?.focusObserver === observer { self?.focusObserver = nil }
        }
    }

    func readMenuBarItems() {
        watchMenuBarFocus()
        guard let store, let configuration = store.configuration,
              ([configuration] + configuration.screenLooks.values).contains(where: { look in
                  look.widgets.contains { $0.enabled && $0.drawsMenuBarItems }
              }) else { return }
        Task { _ = await store.appMenu.readMenuBarItems(requestingAccess: false) }
        let agent = NSRunningApplication.runningApplications(withBundleIdentifier: menuBarAgentID).first?.processIdentifier
        guard let agent, agent != menuBarItemsObserver?.agent,
              let observer = MenuBarItemsObserver(agent: agent, changed: { [weak self] in self?.readMenuBarItemsOnceSettled() })
        else { return }
        menuBarItemsObserver = observer
        Task { if await !observer.start(), menuBarItemsObserver === observer { menuBarItemsObserver = nil } }
    }

    /// Reads the items again after apps started or quit, or items came or went: once a burst of them is over, then twice
    /// more for an app that adds its item late.
    private func readMenuBarItemsOnceSettled() {
        menuBarItemsRead?.cancel()
        menuBarItemsRead = Task {
            for delay in [0.25, 1, 5] {
                guard (try? await Task.sleep(for: .seconds(delay))) != nil else { return }
                readMenuBarItems()
            }
        }
    }

    func stop() {
        contextRefresh?.cancel()
        contextRefresh = nil
        refresh = FrontAppRefreshStateMachine()
        menuBarAppObservation = nil
        runningAppsObservation = nil
        menuBarItemsObserver = nil
        focusObserver = nil
        menuBarItemsRead?.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
    }
}
