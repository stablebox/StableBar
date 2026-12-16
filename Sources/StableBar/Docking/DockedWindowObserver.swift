import AppKit
import ApplicationServices

/// Watches a docked app's window while it's out, through Accessibility, and tells `DockedApps` when it's resized,
/// moved, minimized or closed.
final class DockedWindowObserver: @unchecked Sendable {
    private let observer: AXObserver
    private let window: AXUIElement
    private let registered: [String]
    private let started = ContinuousClock.now
    @MainActor private var stopped = false
    private static let notifications = [
        kAXResizedNotification,
        kAXMovedNotification,
        kAXWindowMiniaturizedNotification,
        kAXUIElementDestroyedNotification,
    ]

    private init(observer: AXObserver, window: AXUIElement, registered: [String]) {
        self.observer = observer
        self.window = window
        self.registered = registered
    }

    /// Watches `target` (or the window `DockedWindow.place` would move when nil). Returns nil when the app has none or
    /// refuses every notification. Notifications wait until `attach`, so none comes before its owner holds it.
    static func make(pid: pid_t, window target: DockedWindowElement? = nil) -> DockedWindowObserver? {
        let window: AXUIElement
        if let target {
            window = target.element
        } else {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.5)
            guard let front = DockedWindow.front(of: app) else { return nil }
            window = front
        }
        var created: AXObserver?
        guard AXObserverCreate(pid, { _, element, notification, _ in
            let window = DockedWindowElement(element: element)
            let name = notification as String
            // The observer's source runs on the main run loop.
            MainActor.assumeIsolated {
                switch name {
                case kAXUIElementDestroyedNotification: DockedApps.shared.windowClosed(window)
                case kAXWindowMiniaturizedNotification: DockedApps.shared.windowMinimized(window)
                case kAXMovedNotification: DockedApps.shared.windowMoved(window)
                default: DockedApps.shared.windowResized(window)
                }
            }
        }, &created) == .success, let created else { return nil }
        let registered = notifications.filter { name in
            let status = AXObserverAddNotification(created, window, name as CFString, nil)
            return status == .success || status == .notificationAlreadyRegistered
        }
        guard !registered.isEmpty else { return nil }
        return DockedWindowObserver(observer: created, window: window, registered: registered)
    }

    /// Delivers its notifications on the main run loop, those that came since `make` first.
    @MainActor func attach() {
        // Common modes, so notifications still reach StableBar while one of its menus is open.
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    /// Whether `element` is the window it watches, rather than another of the app's.
    func watches(_ element: DockedWindowElement) -> Bool { CFEqual(element.element, window) }

    /// The exact window element this observer watches.
    var watchedWindow: DockedWindowElement { DockedWindowElement(element: window) }

    /// Whether the app has had time to settle the frame StableBar gave the window, such as to fit its lines of text,
    /// so a resize now is someone's.
    var isSettled: Bool { remainingSettle == .zero }

    /// How long remains in the post-reveal settle window, so moves within it can reconcile once settled instead of
    /// being dropped.
    var remainingSettle: Duration {
        let elapsed = started.duration(to: .now)
        let settle = Duration.milliseconds(700)
        return elapsed >= settle ? .zero : settle - elapsed
    }

    /// Detaches immediately on the main run loop and unregisters notifications off the main actor so an unresponsive
    /// app cannot stall tucking.
    @MainActor func stop() {
        guard !stopped else { return }
        stopped = true
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        Task.detached(priority: .utility) {
            _ = try? await BlockingWork.run {
                for notification in self.registered {
                    AXObserverRemoveNotification(self.observer, self.window, notification as CFString)
                }
            }
        }
    }
}
