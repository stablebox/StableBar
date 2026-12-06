import AppKit
import Carbon.HIToolbox

/// Keeps the clipboard history for the palette: it checks the clipboard twice a second while the history is on, has
/// `ClipboardHistoryStateMachine` decide what to keep, forgets everything when the screen locks or the Mac sleeps, and
/// pastes the entry chosen into the app in front.
@MainActor @Observable
final class ClipboardHistory {
    static var shared = ClipboardHistory()

    private(set) var machine = ClipboardHistoryStateMachine()
    @ObservationIgnored private var polling: Task<Void, Never>?
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var lastChange = -1
    /// The change StableBar made itself by putting an entry back, which isn't a new copy.
    @ObservationIgnored private var ownChange: Int?

    var entries: [ClipboardHistoryStateMachine.Entry] { machine.entries }

    func configure(_ configuration: ClipboardHistoryConfiguration) { perform(machine.handle(.configure(configuration))) }
    func clear() { perform(machine.handle(.clear)) }
    func expire() { perform(machine.handle(.expire(.now))) }
    func paste(_ id: Int) { perform(machine.handle(.choose(id, at: .now))) }

    /// What macOS lets StableBar do with other apps' copies.
    static var access: ClipboardHistoryStateMachine.Access {
        guard #available(macOS 15.4, *) else { return .allowed }
        switch NSPasteboard.general.accessBehavior {
        case .ask: return .asks
        case .alwaysDeny: return .denied
        default: return .allowed
        }
    }

    static let privacyPane = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard")!

    private func perform(_ effects: [ClipboardHistoryStateMachine.Effect]) {
        for effect in effects {
            switch effect {
            case .watch(true): start()
            case .watch(false): stop()
            case .read: perform(machine.handle(.read(NSPasteboard.general.string(forType: .string), at: .now)))
            case .askForAccess:
                FeedbackToast.shared.show("Allow StableBar to read what you copy", detail: "Privacy & Security › Paste from Other Apps",
                                          symbol: "doc.on.clipboard", tone: .warning)
            case let .paste(text): paste(text)
            }
        }
    }

    private func start() {
        // The first check takes what's on the clipboard already.
        lastChange = -1
        polling = Task { [weak self] in
            while !Task.isCancelled {
                self?.check()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        let forget: @Sendable (Notification) -> Void = { _ in MainActor.assumeIsolated { ClipboardHistory.shared.clear() } }
        let workspace = NSWorkspace.shared.notificationCenter
        observers = [
            (DistributedNotificationCenter.default(), DistributedNotificationCenter.default()
                .addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main, using: forget)),
            (workspace, workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main, using: forget)),
            (workspace, workspace.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main, using: forget)),
        ]
    }

    private func stop() {
        polling?.cancel()
        polling = nil
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
    }

    private func check() {
        let pasteboard = NSPasteboard.general
        let change = pasteboard.changeCount
        guard change != lastChange else { return }
        lastChange = change
        guard change != ownChange else { return }
        let front = NSWorkspace.shared.frontmostApplication
        let access = Self.access
        // Nothing but the change count is touched while macOS would ask before each read.
        let types = access == .allowed ? pasteboard.types?.map(\.rawValue) ?? [] : []
        perform(machine.handle(.changed(.init(types: types, app: front?.bundleIdentifier, appName: front?.localizedName,
                                              secureInput: IsSecureEventInputEnabled(), access: access))))
    }

    /// Puts `text` on the clipboard and presses ⌘V in the app in front once the palette has let go of the keyboard. Without
    /// Accessibility access, which posting keys needs, it's only copied.
    private func paste(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        ownChange = pasteboard.changeCount
        guard AXIsProcessTrusted() else {
            FeedbackToast.shared.show("Copied", detail: "Press ⌘V to paste", symbol: "doc.on.clipboard", tone: .neutral)
            return
        }
        Task {
            var polls = 0
            while CommandPalette.shared.holdsKeyboard, polls < 20 {
                polls += 1
                try? await Task.sleep(for: .milliseconds(25))
            }
            let source = CGEventSource(stateID: .combinedSessionState)
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: down)
                event?.flags = .maskCommand
                event?.post(tap: .cghidEventTap)
            }
        }
    }
}
