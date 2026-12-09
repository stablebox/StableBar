import AppKit
import ApplicationServices

/// Watches a docked app's window while it's out, through Accessibility, and tells `DockedApps` when it's resized, so
/// the next slide-out keeps the size, and when it closes.
final class DockedWindowObserver: @unchecked Sendable {
    private let observer: AXObserver
    private let window: AXUIElement
    private let started = ContinuousClock.now
    private static let notifications = [kAXResizedNotification, kAXUIElementDestroyedNotification]

    private init(observer: AXObserver, window: AXUIElement) {
        self.observer = observer
        self.window = window
    }

    /// Watches the window `DockedWindow.place` moves, or nil when the app has none. It waits on the app. Its
    /// notifications wait until `attach`, so none comes before its owner holds it.
    static func make(pid: pid_t) -> DockedWindowObserver? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let window = DockedWindow.front(of: app) else { return nil }
        var created: AXObserver?
        guard AXObserverCreate(pid, { _, element, notification, _ in
            let window = DockedWindowElement(element: element)
            let closed = CFEqual(notification, kAXUIElementDestroyedNotification as CFString)
            // The observer's source runs on the main run loop.
            MainActor.assumeIsolated {
                if closed { DockedApps.shared.windowClosed(window) } else { DockedApps.shared.windowResized(window) }
            }
        }, &created) == .success, let created,
              notifications.allSatisfy({ AXObserverAddNotification(created, window, $0 as CFString, nil) == .success }) else { return nil }
        return DockedWindowObserver(observer: created, window: window)
    }

    /// Delivers its notifications on the main run loop, those that came since `make` first.
    @MainActor func attach() {
        // Common modes, so a resize still reaches StableBar while one of its menus is open.
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    /// Whether `element` is the window it watches, rather than another of the app's.
    func watches(_ element: DockedWindowElement) -> Bool { CFEqual(element.element, window) }

    /// Whether the app has had time to settle the size StableBar gave the window, such as to fit its lines of text, so
    /// a resize now is someone's.
    var isSettled: Bool { started.duration(to: .now) > .milliseconds(700) }

    func stop() {
        for notification in Self.notifications { AXObserverRemoveNotification(observer, window, notification as CFString) }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }
}
