import Foundation

/// The clipboard history: the text, images and files copied lately, the pinned ones first, then the rest newest first,
/// kept in memory or, with `persist`, on disk too. It leaves out what password managers mark as secret, what's copied
/// while macOS's secure input is on and what the ignored apps may have copied, and forgets all but the pinned entries
/// when its owner clears it. While macOS asks before each read, it reads nothing until StableBar may paste from other
/// apps, then reads the copy it couldn't. Its owner, `ClipboardHistory`, watches the clipboard, reads a copy when told
/// to, pastes the entry chosen and saves the history while `persist` is on.
struct ClipboardHistoryStateMachine: StateMachine, Equatable {
    enum Mode: Equatable, Sendable {
        case off
        /// Reading the history saved on disk, before watching the clipboard.
        case loading
        case watching
        /// macOS asks before each read or refuses them, until the person allows StableBar in Paste from Other Apps.
        case needsAccess
    }

    /// What macOS lets StableBar do with other apps' copies, as `NSPasteboard.accessBehavior` tells it.
    enum Access: Equatable, Sendable {
        /// Reading is allowed, or macOS hasn't asked yet and asks once on the first read.
        case allowed
        /// macOS asks before each read.
        case asks
        case denied
    }

    /// A change of the clipboard: what it holds and who copied it.
    struct Copy: Equatable, Sendable {
        /// The clipboard's types, which carry the markers password managers add; empty when macOS doesn't allow reading.
        var types: [String] = []
        /// The bundle identifier and name of the app in front.
        var app: String?
        var appName: String?
        /// The other apps in front since the clipboard was last checked, any of which may have made the copy instead,
        /// since macOS doesn't say which did.
        var alsoInFront: Set<String> = []
        var secureInput = false
        var access = Access.allowed
    }

    /// What a copy holds.
    enum Content: Equatable, Sendable {
        /// Text, with its formatting when it was copied with some.
        case text(String, rich: ClipboardRichText? = nil)
        case image(ClipboardImage)
        /// Files copied in Finder.
        case files([URL])
    }

    /// What an entry is, which the palette filters by.
    enum Kind: CaseIterable, Sendable {
        case text
        /// Text that is one address with a scheme and a host, such as https://example.com.
        case link
        case image
        case file
    }

    struct Entry: Identifiable, Equatable, Sendable {
        let id: Int
        let content: Content
        let app: String?
        let appName: String?
        var date: Date
        /// When it was pinned; a pinned entry is listed first and is never forgotten unless deleted.
        var pinned: Date?

        var text: String? {
            if case let .text(text, _) = content { text } else { nil }
        }

        var image: ClipboardImage? {
            if case let .image(image) = content { image } else { nil }
        }

        var kind: Kind {
            switch content {
            case let .text(text, _): ClipboardHistoryStateMachine.isLink(text) ? .link : .text
            case .image: .image
            case .files: .file
            }
        }
    }

    enum Event: Equatable {
        case configure(ClipboardHistoryConfiguration)
        case changed(Copy)
        /// macOS lets StableBar read again while the clipboard holds the copy it couldn't read, which has these types;
        /// nil when StableBar's own copy has replaced it since.
        case allowed([String]?)
        /// The text of the copy last reported, once read, with its formatting; nil when the clipboard holds none.
        case read(String?, rich: ClipboardRichText? = nil, at: Date)
        /// The image `readImage` asked for; nil when it can't be read.
        case readImage(ClipboardImage?, at: Date)
        /// The files `readFiles` asked for.
        case readFiles([URL], at: Date)
        /// The history saved on disk, once read.
        case loaded([Entry])
        /// Puts the entry back on the clipboard, at the top of the history, and pastes it; `plain` leaves out the
        /// formatting of a text.
        case choose(Int, plain: Bool = false, at: Date)
        /// Puts the entry back on the clipboard, at the top of the history, without pasting it.
        case copy(Int, at: Date)
        case pin(Int, at: Date)
        case unpin(Int)
        case delete(Int)
        /// Forgets all but the pinned entries.
        case clear
        /// Forgets the unpinned entries older than the configuration keeps them.
        case expire(Date)
    }

    enum Effect: Equatable {
        case watch(Bool)
        /// Read the clipboard's text and send it back with `read`.
        case read
        /// Read the clipboard's data of this image type and send it back with `readImage`.
        case readImage(String)
        /// Read the clipboard's file URLs and send them back with `readFiles`.
        case readFiles
        /// Tell the person to allow StableBar in Paste from Other Apps.
        case askForAccess
        case paste(Content)
        case copy(Content)
        /// Read the history saved on disk and send it back with `loaded`.
        case load
        /// Save `entries` on disk.
        case save
        /// Delete the history saved on disk.
        case deleteSaved
    }

    /// Markers that apps put on a copy so clipboard histories leave it out, as nspasteboard.org lists them.
    static let secretTypes: Set = [
        "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType",
        "com.agilebits.onepassword", "de.petermaurer.TransientPasteboardType", "com.typeit4me.clipping", "Pasteboard generator type",
        "net.antelle.keeweb",
    ]
    /// Password managers, whose copies are left out even when they don't mark them.
    static let passwordManagers: Set = [
        "com.apple.Passwords", "com.apple.keychainaccess", "com.1password.1password", "com.agilebits.onepassword7",
        "com.bitwarden.desktop", "org.keepassxc.keepassxc", "in.sinew.Enpass-Desktop", "com.lastpass.LastPass",
    ]
    /// The longest text kept, in bytes.
    static let longest = 256 * 1024
    /// The image types kept, the first one a copy has.
    static let imageTypes = ["public.png", "public.tiff", "public.jpeg", "public.heic", "com.compuserve.gif", "org.webmproject.webp"]
    /// A copy of files in Finder, which also carries their icon as an image that isn't what was copied.
    static let fileTypes: Set = ["public.file-url", "NSFilenamesPboardType"]

    private(set) var mode = Mode.off
    private(set) var entries: [Entry] = []
    private(set) var configuration = ClipboardHistoryConfiguration()
    /// The largest image kept, in bytes and in pixels, and the most bytes the images take together before the oldest go.
    /// A small file can claim a huge size, which drawing even its thumbnail would need memory for.
    let largestImage: Int
    let mostPixels: Int
    let imageBudget: Int
    /// The copy waiting to be read, and its text once read while its image is read.
    private var pending: Copy?
    private var pendingText: String?
    /// The copy macOS didn't let StableBar read, read once it does.
    private var waiting: Copy?
    private var nextID = 1
    /// Whether a history may be saved on disk; before the first configuration, one saved by an earlier run may be.
    private var mayBeSaved = true

    init(largestImage: Int = 50 << 20, mostPixels: Int = 64_000_000, imageBudget: Int = 256 << 20) {
        self.largestImage = largestImage
        self.mostPixels = mostPixels
        self.imageBudget = imageBudget
    }

    /// Whether the history is kept on disk.
    var keeps: Bool { configuration.enabled && configuration.persist }

    /// Handles `event`, and saves the history once it changed while it's kept on disk.
    mutating func handle(_ event: Event) -> [Effect] {
        let before = (entries.map(\.id), entries.map(\.date), entries.map(\.pinned), keeps)
        var effects = update(event)
        if keeps, mode == .watching || mode == .needsAccess, before != (entries.map(\.id), entries.map(\.date), entries.map(\.pinned), keeps) {
            effects.append(.save)
        }
        return effects
    }

    private mutating func update(_ event: Event) -> [Effect] {
        switch event {
        case let .configure(configuration):
            self.configuration = configuration
            trim()
            let deleted: [Effect] = mayBeSaved && !keeps ? [.deleteSaved] : []
            mayBeSaved = keeps
            if !configuration.enabled {
                guard mode != .off else { return deleted }
                mode = .off
                entries = []
                pending = nil
                waiting = nil
                return [.watch(false)] + deleted
            }
            guard mode == .off else { return deleted }
            guard !keeps else {
                mode = .loading
                return [.load]
            }
            mode = .watching
            return [.watch(true)] + deleted
        case let .loaded(saved):
            guard mode == .loading else { return [] }
            entries = saved
            nextID = (saved.map(\.id).max() ?? 0) + 1
            order()
            trim()
            mode = .watching
            return [.watch(true)]
        case let .changed(copy):
            guard mode != .off else { return [] }
            pending = nil
            pendingText = nil
            guard copy.access == .allowed else {
                let asked = mode == .needsAccess
                mode = .needsAccess
                waiting = copy
                return asked ? [] : [.askForAccess]
            }
            mode = .watching
            waiting = nil
            let apps = copy.alsoInFront.union([copy.app].compactMap { $0 })
            guard !copy.secureInput, copy.types.allSatisfy({ !Self.secretTypes.contains($0) }),
                  apps.isDisjoint(with: Self.passwordManagers), apps.isDisjoint(with: configuration.ignoreApps)
            else { return [] }
            pending = copy
            return [.read]
        case let .allowed(types):
            guard mode == .needsAccess else { return [] }
            guard var copy = waiting, let types else {
                mode = .watching
                waiting = nil
                return []
            }
            copy.types = types
            copy.access = .allowed
            return handle(.changed(copy))
        case let .read(text, rich, date):
            guard mode == .watching, let copy = pending else { return [] }
            if copy.types.contains(where: Self.fileTypes.contains) {
                pendingText = text
                return [.readFiles]
            }
            // An image wins over text that's only its address, as a browser's Copy Image adds, but not over real text,
            // such as cells copied from a spreadsheet, which carry a picture of themselves too.
            if let type = Self.imageTypes.first(where: copy.types.contains), text.map(Self.isAddress) ?? true {
                pendingText = text
                return [.readImage(type)]
            }
            pending = nil
            keep(text: text, rich: rich, from: copy, at: date)
            return []
        case let .readFiles(urls, date):
            guard mode == .watching, let copy = pending else { return [] }
            let text = pendingText
            pending = nil
            pendingText = nil
            if urls.isEmpty {
                keep(text: text, from: copy, at: date)
            } else {
                keep(.files(urls), from: copy, at: date)
            }
            return []
        case let .readImage(image, date):
            guard mode == .watching, let copy = pending else { return [] }
            let text = pendingText
            pending = nil
            pendingText = nil
            guard let image, image.data.count <= largestImage, image.width > 0, image.height > 0,
                  image.width <= mostPixels / image.height else {
                keep(text: text, from: copy, at: date)
                return []
            }
            keep(.image(image), from: copy, at: date)
            // The oldest unpinned images go first once the images take too much memory.
            while entries.reduce(0, { $0 + ($1.image?.data.count ?? 0) }) > imageBudget,
                  let oldest = entries.lastIndex(where: { $0.image != nil && $0.pinned == nil }) {
                entries.remove(at: oldest)
            }
            return []
        case let .choose(id, plain, date):
            guard let content = moveUp(id, at: date) else { return [] }
            if plain, case let .text(text, _) = content { return [.paste(.text(text))] }
            return [.paste(content)]
        case let .copy(id, date):
            guard let content = moveUp(id, at: date) else { return [] }
            return [.copy(content)]
        case let .pin(id, date):
            guard let index = entries.firstIndex(where: { $0.id == id }) else { return [] }
            entries[index].pinned = date
            order()
            return []
        case let .unpin(id):
            guard let index = entries.firstIndex(where: { $0.id == id }) else { return [] }
            entries[index].pinned = nil
            order()
            trim()
            return []
        case let .delete(id):
            entries.removeAll { $0.id == id }
            return []
        case .clear:
            entries.removeAll { $0.pinned == nil }
            pending = nil
            pendingText = nil
            waiting = nil
            return []
        case let .expire(now):
            let oldest = oldest(at: now)
            entries.removeAll { $0.pinned == nil && $0.date < oldest }
            return []
        }
    }

    /// Whether `expire` at `now` would forget an entry. Its owner asks first, since handling any event wakes the views
    /// that watch the history.
    func expires(at now: Date) -> Bool {
        entries.contains { $0.pinned == nil && $0.date < oldest(at: now) }
    }

    /// Gives entry `id` the date `date`, which lists it first among the pinned or the unpinned entries, and returns what it holds.
    private mutating func moveUp(_ id: Int, at date: Date) -> Content? {
        guard mode != .off, let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        entries[index].date = date
        let content = entries[index].content
        order()
        return content
    }

    /// Lists the pinned entries first, the latest pinned first, then the rest newest first.
    private mutating func order() {
        entries.sort { first, second in
            switch (first.pinned, second.pinned) {
            case let (one?, other?): one != other ? one > other : first.id > second.id
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): first.date != second.date ? first.date > second.date : first.id > second.id
            }
        }
    }

    /// Keeps the pinned entries and the newest `limit` of the rest.
    private mutating func trim() {
        let pinned = entries.prefix { $0.pinned != nil }.count
        entries = Array(entries.prefix(pinned + configuration.limit))
    }

    private func oldest(at now: Date) -> Date {
        now.addingTimeInterval(-Double(configuration.hours) * 3600)
    }

    private mutating func keep(text: String?, rich: ClipboardRichText? = nil, from copy: Copy, at date: Date) {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= Self.longest else { return }
        guard let rich, rich.data.count <= Self.longest else { return keep(.text(text), from: copy, at: date) }
        keep(.text(text, rich: rich), from: copy, at: date)
    }

    /// Adds `content` as the newest entry, in place of the same copy made before, whose pin it keeps. Texts are the same
    /// copy when their plain text is, whatever their formatting.
    private mutating func keep(_ content: Content, from copy: Copy, at date: Date) {
        let same = { (entry: Entry) in
            if case let .text(text, _) = content { entry.text == text } else { entry.content == content }
        }
        let pinned = entries.first(where: same)?.pinned
        entries.removeAll(where: same)
        let known = copy.alsoInFront.isEmpty
        entries.append(Entry(id: nextID, content: content, app: known ? copy.app : nil, appName: known ? copy.appName : nil, date: date,
                             pinned: pinned))
        nextID += 1
        order()
        trim()
    }

    /// Whether `text` is one address with a scheme and a host; text such as `Total:42` has a scheme only.
    static func isLink(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: \.isWhitespace), let url = URL(string: trimmed) else { return false }
        return url.scheme != nil && url.host()?.isEmpty == false
    }

    /// Whether `text` is only an address, such as the one a browser copies with an image. Text such as `Total:42` reads
    /// as an address with a scheme too, so only the schemes an image's address has count.
    private static func isAddress(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        guard !trimmed.contains(where: \.isWhitespace), let scheme = URL(string: trimmed)?.scheme?.lowercased() else { return false }
        return imageAddressSchemes.contains(scheme)
    }

    private static let imageAddressSchemes: Set = ["http", "https", "file", "data", "blob"]
}

/// The formatting copied with a text, as its data in the type it was copied as, `public.rtf` or `public.html`.
struct ClipboardRichText: Equatable, Sendable {
    let data: Data
    let type: String
}

/// An image copied, kept as its data in the type it was copied as, such as `public.png`.
struct ClipboardImage: Equatable, Sendable {
    let data: Data
    let type: String
    let width: Int
    let height: Int
}

enum ClipboardPreview {
    /// `text` on one line, its runs of spaces and line breaks made one space, cut at `length` characters.
    static func title(_ text: String, length: Int = 160) -> String {
        let line = text.prefix(length * 8).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > length ? line.prefix(length - 1) + "…" : line
    }

    /// How many lines `text` has, when more than one, such as "3 lines".
    static func lines(_ text: String) -> String? {
        let count = text.split(whereSeparator: \.isNewline).count
        return count > 1 ? "\(count) lines" : nil
    }
}
