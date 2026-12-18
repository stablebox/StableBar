import AppKit
import Carbon.HIToolbox
import CryptoKit
import ImageIO

/// Keeps the clipboard history for the palette: it checks the clipboard twice a second while the history is on, has
/// `ClipboardHistoryStateMachine` decide what to keep, forgets all but the pinned entries when the screen locks or the
/// Mac sleeps unless `persist` keeps them on disk, and pastes the entry chosen into the app in front.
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
    /// Saves of the history on disk; nil deletes it.
    @ObservationIgnored private var saving = LatestWrite<[ClipboardHistoryStateMachine.Entry]?>()
    /// Called once the saves and deletions under way have finished, so StableBar can quit.
    @ObservationIgnored private var saved: (@MainActor () -> Void)?
    /// Where the history of the bar's configuration file is saved.
    @ObservationIgnored private var folder: ClipboardHistoryFolder!

    var entries: [ClipboardHistoryStateMachine.Entry] { machine.entries }

    init(machine: ClipboardHistoryStateMachine = ClipboardHistoryStateMachine(), folder: ClipboardHistoryFolder? = nil) {
        self.machine = machine
        self.folder = folder
    }

    /// Follows the configuration of the palette's bar, whose history is saved in `folder`.
    func configure(_ configuration: ClipboardHistoryConfiguration, folder: ClipboardHistoryFolder) {
        self.folder = folder
        send(.configure(configuration))
    }

    /// Calls `done` once the saves and deletions under way have finished; false when none is, and `done` isn't called.
    func finishSaving(done: @escaping @MainActor () -> Void) -> Bool {
        guard saving.mode != .idle else { return false }
        saved = done
        return true
    }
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
    /// Pastes entry `id`; `plain` leaves out the formatting of a text.
    func paste(_ id: Int, plain: Bool = false) { send(.choose(id, plain: plain, at: .now)) }
    func copy(_ id: Int) { send(.copy(id, at: .now)) }
    func pin(_ id: Int) { send(.pin(id, at: .now)) }
    func unpin(_ id: Int) { send(.unpin(id)) }
    func delete(_ id: Int) { send(.delete(id)) }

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
            case .read:
                let pasteboard = NSPasteboard.general
                let rich = pasteboard.availableType(from: [.rtf, .html]).flatMap { type in
                    pasteboard.data(forType: type).map { ClipboardRichText(data: $0, type: type.rawValue) }
                }
                send(.read(pasteboard.string(forType: .string), rich: rich, at: .now))
            case let .readImage(type): send(.readImage(Self.image(type), at: .now))
            case .readFiles:
                let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
                send(.readFiles(urls ?? [], at: .now))
            case .askForAccess:
                FeedbackToast.shared.show("Allow StableBar to read what you copy", detail: "Privacy & Security › Paste from Other Apps",
                                          symbol: "doc.on.clipboard", tone: .warning)
            case let .paste(content): paste(content)
            case let .copy(content):
                copy(content)
                FeedbackToast.shared.show("Copied", symbol: "doc.on.clipboard", tone: .neutral)
            case .load:
                let folder = folder!
                Task {
                    do {
                        send(.loaded(try await BlockingWork.run { try folder.load() }))
                        CommandPalette.shared.reloadClipboard()
                    } catch {
                        FeedbackToast.shared.show("Couldn’t read the clipboard history", detail: errorMessage(error), symbol: "doc.on.clipboard",
                                                  tone: .warning)
                        send(.loaded([]))
                    }
                }
            case .save: save(saving.handle(.set(machine.entries)))
            case .deleteSaved: save(saving.handle(.set(nil)))
            }
        }
    }

    /// Saves the history on disk off the main thread, or deletes it for nil; while one save runs, only the latest waits.
    private func save(_ effects: [LatestWrite<[ClipboardHistoryStateMachine.Entry]?>.Effect]) {
        for case let .write(entries) in effects {
            let folder = folder!
            Task {
                do {
                    try await BlockingWork.run {
                        if let entries { try folder.save(entries) } else { try folder.delete() }
                    }
                } catch {
                    FeedbackToast.shared.show("Couldn’t save the clipboard history", detail: errorMessage(error), symbol: "doc.on.clipboard",
                                              tone: .warning)
                }
                save(saving.handle(.finished))
                if saving.mode == .idle, let saved {
                    self.saved = nil
                    saved()
                }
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
        let forget: @Sendable (Notification) -> Void = { _ in
            MainActor.assumeIsolated { if !ClipboardHistory.shared.machine.keeps { ClipboardHistory.shared.clear() } }
        }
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
        case let .text(text, rich):
            pasteboard.setString(text, forType: .string)
            if let rich { pasteboard.setData(rich.data, forType: NSPasteboard.PasteboardType(rich.type)) }
        case let .image(image): pasteboard.setData(image.data, forType: NSPasteboard.PasteboardType(image.type))
        case let .files(urls): pasteboard.writeObjects(urls.map { $0 as NSURL })
        }
        ownChange = pasteboard.changeCount
    }

    /// Puts back `items`, what the clipboard held before a snippet was pasted, as StableBar's own change rather than a new copy.
    func putBack(_ items: [NSPasteboardItem]) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(items)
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

/// The clipboard history saved on disk while `persist` is on: an index of the entries, and a file named after its entry
/// for each image or formatted text. Only the person can read them.
struct ClipboardHistoryFolder: Sendable {
    static let root = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Application Support/StableBar/Clipboard", directoryHint: .isDirectory)

    let url: URL

    private struct Saved: Codable {
        let id: Int
        let date: Date
        let pinned: Date?
        let app: String?
        let appName: String?
        var text: String?
        var files: [URL]?
        /// The type of the image or the formatted text in the entry's own file, and an image's size in pixels.
        var type: String?
        var width = 0
        var height = 0
    }

    /// Writes the index and the files of the entries not saved yet, and removes the files of the entries gone.
    func save(_ entries: [ClipboardHistoryStateMachine.Entry]) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var index: [Saved] = []
        for entry in entries {
            var saved = Saved(id: entry.id, date: entry.date, pinned: entry.pinned, app: entry.app, appName: entry.appName)
            var payload: Data?
            switch entry.content {
            case let .text(text, rich):
                saved.text = text
                saved.type = rich?.type
                payload = rich?.data
            case let .image(image):
                saved.type = image.type
                saved.width = image.width
                saved.height = image.height
                payload = image.data
            case let .files(urls):
                saved.files = urls
            }
            // An entry's content never changes, so a file already saved for it is kept.
            let file = url.appending(path: String(entry.id))
            if let payload, !manager.fileExists(atPath: file.path) { try write(payload, to: file) }
            index.append(saved)
        }
        try write(JSONEncoder().encode(index), to: url.appending(path: "index.json"))
        let kept = Set(index.filter { $0.type != nil }.map { String($0.id) } + ["index.json"])
        for name in try manager.contentsOfDirectory(atPath: url.path) where !kept.contains(name) {
            try manager.removeItem(at: url.appending(path: name))
        }
    }

    /// The entries saved, without the images whose file is missing; none when nothing was saved.
    func load() throws -> [ClipboardHistoryStateMachine.Entry] {
        guard let index = try? Data(contentsOf: url.appending(path: "index.json")) else { return [] }
        var entries: [ClipboardHistoryStateMachine.Entry] = []
        for saved in try JSONDecoder().decode([Saved].self, from: index) {
            let payload = saved.type == nil ? nil : try? Data(contentsOf: url.appending(path: String(saved.id)))
            let content: ClipboardHistoryStateMachine.Content
            switch (saved.text, saved.files, saved.type, payload) {
            case let (text?, _, type?, payload?): content = .text(text, rich: ClipboardRichText(data: payload, type: type))
            case let (text?, _, _, _): content = .text(text)
            case let (nil, files?, _, _): content = .files(files)
            case let (nil, nil, type?, payload?):
                content = .image(ClipboardImage(data: payload, type: type, width: saved.width, height: saved.height))
            default: continue
            }
            entries.append(.init(id: saved.id, content: content, app: saved.app, appName: saved.appName, date: saved.date, pinned: saved.pinned))
        }
        return entries
    }

    func delete() throws {
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    private func write(_ data: Data, to file: URL) throws {
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}

extension ClipboardHistoryFolder {
    /// The folder of the history kept for the configuration file `configuration`, inside `root`: bars started with
    /// different `--config` files each keep their own, and numbering their entries apart never mixes them up.
    init(configuration: URL, root: URL = Self.root) {
        let path = configuration.resolvingSymlinksInPath().standardizedFileURL.path
        url = root.appending(path: SHA256.hash(data: Data(path.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined(),
                             directoryHint: .isDirectory)
    }
}
