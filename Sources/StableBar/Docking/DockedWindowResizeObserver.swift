import AppKit
import ApplicationServices

/// Watches a docked app's window while it's out, through Accessibility, and tells `DockedApps` when it's resized, so
/// the next slide-out keeps the size.
final class DockedWindowResizeObserver: @unchecked Sendable {
    private let observer: AXObserver
    private let window: AXUIElement
    private let started = ContinuousClock.now

    private init(observer: AXObserver, window: AXUIElement) {
        self.observer = observer
        self.window = window
    }

    /// Starts watching the window `DockedWindow.place` moves, or nil when the app has none. It waits on the app.
    static func start(pid: pid_t) -> DockedWindowResizeObserver? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let window = DockedWindow.front(of: app) else { return nil }
        var created: AXObserver?
        guard AXObserverCreate(pid, { _, element, _, _ in
            guard let size = DockedWindow.size(of: element) else { return }
            let window = DockedWindowElement(element: element)
            // The observer's source runs on the main run loop.
            MainActor.assumeIsolated { DockedApps.shared.windowResized(window, to: size) }
        }, &created) == .success, let created,
              AXObserverAddNotification(created, window, kAXResizedNotification as CFString, nil) == .success else { return nil }
        // Common modes, so a resize still reaches StableBar while one of its menus is open.
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .commonModes)
        return DockedWindowResizeObserver(observer: created, window: window)
    }

    /// Whether `element` is the window it watches, rather than another of the app's.
    func watches(_ element: DockedWindowElement) -> Bool { CFEqual(element.element, window) }

    /// Whether the app has had time to settle the size StableBar gave the window, such as to fit its lines of text, so
    /// a resize now is someone's.
    var isSettled: Bool { started.duration(to: .now) > .milliseconds(700) }

    func stop() {
        AXObserverRemoveNotification(observer, window, kAXResizedNotification as CFString)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }
}
