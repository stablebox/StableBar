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
    @ObservationIgnored private var contextRefresh: Task<Void, Never>?
    /// The front app's name for a refresh that a permission prompt put off until the app comes back.
    @ObservationIgnored private var refreshAfterPrompt: String?

    func start() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(updateActiveApp), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        // The menus follow the menu bar rather than the front app: macOS hands the menu bar over a moment after it
        // announces an activation, and keeps it on the previous app while an agent without one is in front (#443).
        menuBarAppObservation = observeMenuBarApp { [weak self] in self?.readAppMenu() }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refreshAppMenu), name: name, object: nil)
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(readLaunchedAppMenuBarItems), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(readMenuBarItems), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(refreshAppMenu), name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
    }

    /// The apps macOS shows its permission prompts from: System Audio Recording's and Location's.
    static let permissionPrompts: Set = ["com.apple.UserNotificationCenter", "com.apple.CoreLocationAgent"]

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
        if returning, let name = refreshAfterPrompt { scheduleRefresh(announcing: name) }
        guard !returning else { return }
        if let screen = NSScreen.main { activeDisplayID = BarDisplay(screen: screen).id }
        store.popup.close()
        scheduleRefresh(announcing: activeApp?.localizedName ?? "Desktop")
    }

    /// Refreshes the context for the front app `name` once no docked app is moving, in place of any refresh waiting.
    private func scheduleRefresh(announcing name: String) {
        contextRefresh?.cancel()
        contextRefresh = nil
        refreshAfterPrompt = nil
        if DockedApps.shared.isMoving {
            contextRefresh = Self.whenStill(moving: { DockedApps.shared.isMoving }) { [weak self] in self?.refreshContext(announcing: name) }
        } else {
            refreshContext(announcing: name)
        }
    }

    /// Lets the profiles follow the front app, then tells scripts about it, so a script its profile turns on hears it
    /// too. The profiles read the app in front, so while a permission prompt is, this waits for the app to come back.
    private func refreshContext(announcing name: String) {
        guard let store else { return }
        if let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier, Self.permissionPrompts.contains(id) {
            refreshAfterPrompt = name
            return
        }
        refreshAfterPrompt = nil
        store.configurationStore.refreshContext()
        store.widgetScripts.send(.frontApp, ["INFO": name])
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
        readAppMenu()
    }

    @objc func readMenuBarItems() {
        guard let store, store.configuration?.widgets.contains(where: { $0.enabled && $0.drawsMenuBarItems }) == true else { return }
        Task { _ = await store.appMenu.readMenuBarItems(requestingAccess: false) }
    }

    @objc private func readLaunchedAppMenuBarItems() {
        Task {
            for delay in [1, 5] {
                try? await Task.sleep(for: .seconds(delay))
                readMenuBarItems()
            }
        }
    }

    func stop() {
        contextRefresh?.cancel()
        contextRefresh = nil
        menuBarAppObservation = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
    }
}
