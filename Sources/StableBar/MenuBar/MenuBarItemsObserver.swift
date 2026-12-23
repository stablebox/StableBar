import ApplicationServices

/// Hears that an item came to or left the menu bar that MenuBarAgent draws from macOS 27 on, also when its app was running
/// all along. An item that only changes what it shows says nothing.
@MainActor
final class MenuBarItemsObserver {
    let agent: pid_t
    private let observer: AXObserver
    private let changed: () -> Void

    init?(agent: pid_t, changed: @escaping () -> Void) {
        var observer: AXObserver?
        guard AXObserverCreate(agent, { _, _, _, context in
            MainActor.assumeIsolated { Unmanaged<MenuBarItemsObserver>.fromOpaque(context!).takeUnretainedValue().changed() }
        }, &observer) == .success, let observer else { return nil }
        self.agent = agent
        self.observer = observer
        self.changed = changed
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    /// Asks MenuBarAgent to say when its items change. False without Accessibility access.
    func start() async -> Bool {
        nonisolated(unsafe) let observer = observer, context = Unmanaged.passUnretained(self).toOpaque()
        let agent = agent
        let started = try? await BlockingWork.run {
            let element = AXUIElementCreateApplication(agent)
            AXUIElementSetMessagingTimeout(element, 0.1)
            return [kAXLayoutChangedNotification, kAXUIElementDestroyedNotification].allSatisfy {
                AXObserverAddNotification(observer, element, $0 as CFString, context) == .success
            }
        }
        return started == true
    }

    isolated deinit {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }
}
