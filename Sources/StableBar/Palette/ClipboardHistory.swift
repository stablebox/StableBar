import AppKit
import Carbon.HIToolbox
import ImageIO

/// Keeps the clipboard history for the palette: it checks the clipboard twice a second while the history is on, has
/// `ClipboardHistoryStateMachine` decide what to keep, forgets everything when the screen locks or the Mac sleeps, and
/// pastes the entry chosen into the app in front.
@MainActor @Observable
final class ClipboardHistory {
    static var shared = ClipboardHistory()

    private(set) var machine: ClipboardHistoryStateMachine
    @ObservationIgnored private var polling: Task<Void, Never>?
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var lastChange = -1
    /// The apps in front since the clipboard was last checked, any of which may have made a change.
    @ObservationIgnored private var inFront: Set<String> = []
    /// The change StableBar made itself by putting an entry back, which isn't a new copy.
    @ObservationIgnored private var ownChange: Int?
    /// Small copies of the images kept, by entry, for the palette's rows.
    @ObservationIgnored private var thumbnails: [Int: NSImage] = [:]
    @ObservationIgnored private(set) var failedThumbnails: Set<Int> = []

    var entries: [ClipboardHistoryStateMachine.Entry] { machine.entries }

    init(machine: ClipboardHistoryStateMachine = ClipboardHistoryStateMachine()) {
        self.machine = machine
    }

    func configure(_ configuration: ClipboardHistoryConfiguration) { send(.configure(configuration)) }
    func clear() {
        thumbnails = [:]
        failedThumbnails = []
        // A copy made before, such as just before the screen locked, isn't kept once the poll sees it.
        lastChange = NSPasteboard.general.changeCount
        send(.clear)
    }
    /// Forgets the entries older than the configuration keeps them, checked on every poll; true when it forgot any.
    @discardableResult
    func expire(at now: Date = .now) -> Bool {
        guard machine.expires(at: now) else { return false }
        send(.expire(now))
        return true
    }
    func paste(_ id: Int) { send(.choose(id, at: .now)) }

    /// The image of entry `id`, drawn at most `size` points wide or high.
    func thumbnail(_ id: Int, size: CGFloat = 48) -> NSImage? {
        if let thumbnail = thumbnails[id] { return thumbnail }
        if failedThumbnails.contains(id) { return nil }
        guard let image = entries.first(where: { $0.id == id })?.image else { return nil }
        guard let source = CGImageSourceCreateWithData(image.data as CFData, nil),
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                         kCGImageSourceCreateThumbnailWithTransform: true,
                                                                         kCGImageSourceThumbnailMaxPixelSize: size] as CFDictionary)
        else {
            if thumbnails.count + failedThumbnails.count >= entries.count { pruneThumbnails() }
            failedThumbnails.insert(id)
            return nil
        }
        let thumbnail = NSImage(cgImage: small, size: .zero)
        if thumbnails.count + failedThumbnails.count >= entries.count { pruneThumbnails() }
        thumbnails[id] = thumbnail
        return thumbnail
    }

    private func pruneThumbnails() {
        guard !thumbnails.isEmpty || !failedThumbnails.isEmpty else { return }
        let live = Set(entries.map(\.id))
        thumbnails = thumbnails.filter { live.contains($0.key) }
        failedThumbnails.formIntersection(live)
    }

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

    private func send(_ event: ClipboardHistoryStateMachine.Event) {
        let beforeCount = machine.entries.count
        let beforeFirst = machine.entries.first?.id
        let beforeLast = machine.entries.last?.id
        let effects = machine.handle(event)
        if machine.entries.count != beforeCount
            || machine.entries.first?.id != beforeFirst
            || machine.entries.last?.id != beforeLast {
            pruneThumbnails()
        }
        perform(effects)
    }

    private func perform(_ effects: [ClipboardHistoryStateMachine.Effect]) {
        for effect in effects {
            switch effect {
            case .watch(true): start()
            case .watch(false): stop()
            case .read: send(.read(NSPasteboard.general.string(forType: .string), at: .now))
            case let .readImage(type): send(.readImage(Self.image(type), at: .now))
            case .askForAccess:
                FeedbackToast.shared.show("Allow StableBar to read what you copy", detail: "Privacy & Security › Paste from Other Apps",
                                          symbol: "doc.on.clipboard", tone: .warning)
            case let .paste(content): paste(content)
            }
        }
    }

    private func start() {
        // Who copied what's on the clipboard already can't be known, so only later copies are kept.
        lastChange = NSPasteboard.general.changeCount
        inFront = Set([NSWorkspace.shared.frontmostApplication?.bundleIdentifier].compactMap { $0 })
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
            (workspace, workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
                let app = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                MainActor.assumeIsolated { if let app { ClipboardHistory.shared.inFront.insert(app) } }
            }),
        ]
    }

    private func stop() {
        polling?.cancel()
        polling = nil
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        thumbnails = [:]
        failedThumbnails = []
    }

    /// The clipboard's image of `type`, with its size in pixels, read without drawing it.
    static func image(_ type: String, on pasteboard: NSPasteboard = .general) -> ClipboardImage? {
        guard let data = pasteboard.data(forType: NSPasteboard.PasteboardType(type)),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return ClipboardImage(data: data, type: type, width: width, height: height)
    }

    private func check() {
        if expire() { CommandPalette.shared.reloadClipboard() }
        let front = NSWorkspace.shared.frontmostApplication
        let others = inFront.subtracting([front?.bundleIdentifier].compactMap { $0 })
        inFront = Set([front?.bundleIdentifier].compactMap { $0 })
        let pasteboard = NSPasteboard.general
        let change = pasteboard.changeCount
        guard change != lastChange else {
            if machine.mode == .needsAccess, Self.access == .allowed {
                // StableBar's own copy, such as a palette answer, may have taken the place of the copy that waited.
                send(.allowed(change == ownChange ? nil : pasteboard.types?.map(\.rawValue) ?? []))
            }
            return
        }
        lastChange = change
        guard change != ownChange else { return }
        let access = Self.access
        // Nothing but the change count is touched while macOS would ask before each read.
        let types = access == .allowed ? pasteboard.types?.map(\.rawValue) ?? [] : []
        send(.changed(.init(types: types, app: front?.bundleIdentifier, appName: front?.localizedName, alsoInFront: others,
                            secureInput: IsSecureEventInputEnabled(), access: access)))
    }

    /// Puts the command palette's answer on the clipboard, and pastes it into the app in front when `pasting`.
    func put(_ text: String, pasting: Bool) {
        guard pasting else {
            copy(.text(text))
            FeedbackToast.shared.show("Copied \(text)", symbol: "doc.on.clipboard", tone: .neutral)
            return
        }
        paste(.text(text))
    }

    /// Puts `content` on the clipboard, as StableBar's own change rather than a new copy.
    private func copy(_ content: ClipboardHistoryStateMachine.Content) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        switch content {
        case let .text(text): pasteboard.setString(text, forType: .string)
        case let .image(image): pasteboard.setData(image.data, forType: NSPasteboard.PasteboardType(image.type))
        }
        ownChange = pasteboard.changeCount
    }

    /// Puts `content` on the clipboard and presses ⌘V in the app in front once the palette has let go of the keyboard.
    /// Without Accessibility access, which posting keys needs, it's only copied.
    private func paste(_ content: ClipboardHistoryStateMachine.Content) {
        copy(content)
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
