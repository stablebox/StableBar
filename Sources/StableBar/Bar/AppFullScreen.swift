import AppKit

/// Steps the bar aside on displays an app in front takes over without a full-screen Space (#1072). macOS reports the
/// menu bar that app hides to every app, so this costs nothing until one does; then one read of the window list tells
/// which displays its windows cover.
@MainActor
final class AppFullScreen {
    private var machine = AppFullScreenStateMachine()
    private let changed: @MainActor () -> Void
    private var presentationOptions: NSKeyValueObservation?
    private var activation: NSObjectProtocol?
    private var reading: Task<Void, Never>?

    /// Displays a window of the app in front covers whole while it hides the menu bar.
    var covered: Set<CGDirectDisplayID> { machine.covered }

    init(changed: @escaping @MainActor () -> Void) {
        self.changed = changed
    }

    func start() {
        guard presentationOptions == nil else { return }
        // AppKit doesn't say which thread reports the change.
        presentationOptions = NSApp.observe(\.currentSystemPresentationOptions) { [weak self] _, _ in
            Task { @MainActor in self?.update() }
        }
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.update() } }
        update()
    }

    /// Reads again what the app in front covers, such as after the displays changed.
    func update() {
        send(.changed(hidesMenuBar: Self.hidesMenuBar(NSApp.currentSystemPresentationOptions)))
    }

    /// Whether the app in front hides the menu bar for itself. macOS reports its own "Automatically hide and show the
    /// menu bar" as `autoHideMenuBar` alone, so that one counts only with the Dock hidden too.
    nonisolated static func hidesMenuBar(_ options: NSApplication.PresentationOptions) -> Bool {
        options.contains(.hideMenuBar) || options.contains(.autoHideMenuBar) && !options.isDisjoint(with: [.hideDock, .autoHideDock])
    }

    /// The displays the bars step aside on: those covered, unless their bar shows on full-screen apps.
    nonisolated static func barsAside(covered: Set<CGDirectDisplayID>, showsOnFullScreen: (CGDirectDisplayID) -> Bool) -> Set<CGDirectDisplayID> {
        covered.filter { !showsOnFullScreen($0) }
    }

    /// The displays, in window-list coordinates, that a visible window of `frontApp` covers whole.
    nonisolated static func coveredDisplays(windows: [[String: Any]], frontApp: pid_t?,
                                            displays: [CGDirectDisplayID: CGRect]) -> Set<CGDirectDisplayID> {
        guard let frontApp, frontApp != ProcessInfo.processInfo.processIdentifier else { return [] }
        var covered: Set<CGDirectDisplayID> = []
        for window in windows {
            guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == frontApp,
                  ((window[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1) >= 0,
                  ((window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0,
                  let bounds = (window[kCGWindowBounds as String] as! CFDictionary?).flatMap({ CGRect(dictionaryRepresentation: $0) })
            else { continue }
            for (id, display) in displays where bounds.insetBy(dx: -1, dy: -1).contains(display) { covered.insert(id) }
        }
        return covered
    }

    private func send(_ event: AppFullScreenStateMachine.Event) {
        for effect in machine.handle(event) {
            switch effect {
            case let .read(after: delay): read(after: delay)
            case .cancelRead:
                reading?.cancel()
                reading = nil
            case .cover: changed()
            }
        }
    }

    private func read(after delay: TimeInterval) {
        reading = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay), tolerance: .seconds(delay / 10)) }
            guard !Task.isCancelled else { return }
            let frontApp = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let displays = Dictionary(uniqueKeysWithValues: NSScreen.screens.compactMap { screen in
                (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { number in
                    (number.uint32Value, CGDisplayBounds(number.uint32Value))
                }
            })
            let covered = (try? await BlockingWork.run { () -> Set<CGDirectDisplayID> in
                let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                return Self.coveredDisplays(windows: windows as? [[String: Any]] ?? [], frontApp: frontApp, displays: displays)
            }) ?? []
            guard !Task.isCancelled else { return }
            self?.send(.read(covered))
        }
    }
}
