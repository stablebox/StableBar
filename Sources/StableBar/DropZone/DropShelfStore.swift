import AppKit
import CryptoKit
import UniformTypeIdentifiers

/// Something on the shelf: a file, a link or text, to drag out again, copy, or transform.
struct ShelfItem: Identifiable, Equatable, Sendable {
    enum Content: Hashable, Sendable {
        case file(URL)
        case link(URL)
        case text(String)
    }

    let id: UUID
    let content: Content
    var isPinned: Bool
    /// Short status pill shown beside the title, such as "No BG", "-78%", "OCR", or "Zip".
    var badge: String?
    /// Secondary note shown under the title, such as "14.2 MB → 1.8 MB" or "From photo.png".
    var detail: String?
    /// Original file a transformed shelf file came from, so "Save Beside Original" knows where to put it.
    var sourceURL: URL?
    /// Read once, since the shelf and the command palette ask on the main thread and the file may be on a slow volume.
    let isDirectory: Bool

    init(_ content: Content, id: UUID = UUID(), isPinned: Bool = false, badge: String? = nil,
         detail: String? = nil, sourceURL: URL? = nil) {
        self.id = id
        self.content = content
        self.isPinned = isPinned
        self.badge = badge
        self.detail = detail
        self.sourceURL = sourceURL
        isDirectory = if case let .file(url) = content {
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        } else {
            false
        }
    }

    var fileURL: URL? {
        if case let .file(url) = content { url } else { nil }
    }

    var linkURL: URL? {
        if case let .link(url) = content { url } else { nil }
    }

    var textValue: String? {
        if case let .text(text) = content { text } else { nil }
    }

    var fileType: UTType? { fileURL.flatMap(DropPayload.type(of:)) }

    var isImage: Bool { !isDirectory && fileType?.conforms(to: .image) == true }
    var isPDF: Bool { !isDirectory && fileType?.conforms(to: .pdf) == true }

    var isVideo: Bool {
        guard !isDirectory, let type = fileType else { return false }
        return type.conforms(to: .movie) || type.conforms(to: .video)
    }

    var isAudio: Bool { !isDirectory && fileType?.conforms(to: .audio) == true }
    var isZip: Bool { !isDirectory && fileURL?.pathExtension.lowercased() == "zip" }

    var canSaveBesideOriginal: Bool {
        guard let fileURL, let sourceURL else { return false }
        return fileURL.deletingLastPathComponent().standardizedFileURL != sourceURL.deletingLastPathComponent().standardizedFileURL
    }

    var title: String {
        switch content {
        case let .file(url): url.lastPathComponent
        case let .link(url): url.host() ?? url.absoluteString
        case let .text(text): text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).first ?? text
        }
    }

    /// What's said under the title: what an action noted, the file's size and the like, the link's address or the text's
    /// length.
    func subtitle(fileInfo: DropShelfFileInfo?) -> String? {
        if let detail, !detail.isEmpty { return detail }
        if let info = fileInfo?.subtitle, !info.isEmpty { return info }
        switch content {
        case let .file(url):
            let ext = url.pathExtension.uppercased()
            return ext.isEmpty ? nil : ext
        case let .link(url):
            return url.absoluteString
        case let .text(text):
            let chars = text.count
            return chars == 1 ? "1 character" : "\(chars) characters"
        }
    }
}

/// Persisted representation of a pinned shelf item.
private struct PersistedShelfItem: Codable {
    enum Kind: String, Codable { case file, link, text }
    var kind: Kind
    var value: String
    var badge: String?
    var detail: String?
    var sourcePath: String?
    var owned: Bool
    /// Finds a shelf-owned file in `Pinned/` when StableBar stopped after moving it and before saving its new path.
    var fileNumber: UInt64?

    init(_ item: ShelfItem, owned: Bool) {
        switch item.content {
        case let .file(url):
            kind = .file
            value = url.path
            if owned { fileNumber = FileID(of: url)?.number }
        case let .link(url):
            kind = .link
            value = url.absoluteString
        case let .text(text):
            kind = .text
            value = text
        }
        badge = item.badge
        detail = item.detail
        sourcePath = item.sourceURL?.path
        self.owned = owned
    }

    /// This record as its file is now: with its new path when it was moved within or into `pinnedFolder`, and not owned
    /// when another file is at its path, such as one an app saved over it, so StableBar never deletes that one.
    func relocated(in pinnedFolder: URL) -> PersistedShelfItem {
        guard kind == .file, owned else { return self }
        let current = FileID(of: URL(filePath: value))?.number
        if let current, current == fileNumber { return self }
        var record = self
        if let fileNumber,
           let files = try? FileManager.default.contentsOfDirectory(at: pinnedFolder, includingPropertiesForKeys: nil),
           let file = files.first(where: { FileID(of: $0)?.number == fileNumber }) {
            record.value = pinnedFolder.appending(path: file.lastPathComponent).path
        } else if current != nil {
            record.owned = false
        }
        return record
    }

    func toItem() -> (item: ShelfItem, owned: URL?)? {
        let source = sourcePath.map { URL(filePath: $0) }
        switch kind {
        case .file:
            let url = URL(filePath: value)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return (ShelfItem(.file(url), isPinned: true, badge: badge, detail: detail, sourceURL: source),
                    owned ? url.standardizedFileURL : nil)
        case .link:
            guard let url = URL(string: value) else { return nil }
            return (ShelfItem(.link(url), isPinned: true, badge: badge, detail: detail), nil)
        case .text:
            return (ShelfItem(.text(value), isPinned: true, badge: badge, detail: detail), nil)
        }
    }
}

/// The drop zone's shelf: what was dropped on it this session, pinned items first then newest first, with optional
/// per-configuration persistence for pinned items and single-step undo for interactive removal or clear.
@MainActor @Observable
final class DropShelfStore {
    static var shared = DropShelfStore()
    static let limit = 50

    /// Isolated persistence folder scoped to `configurationURL`, so a scratch `--config` instance never reads or
    /// overwrites the developer's own pinned items.
    static func persistenceFolder(for configurationURL: URL?) -> URL {
        let base = (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support", directoryHint: .isDirectory))
            .appending(path: "StableBar/Shelf", directoryHint: .isDirectory)
        guard let configurationURL else {
            return base.appending(path: "default", directoryHint: .isDirectory)
        }
        let digest = SHA256.hash(data: Data(configurationURL.standardizedFileURL.path.utf8))
        let key = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return base.appending(path: key, directoryHint: .isDirectory)
    }

    struct UndoState: Equatable {
        let label: String
    }

    private struct UndoSnapshot {
        let label: String
        let removedEntries: [(index: Int, item: ShelfItem)]
        let deferredOwned: Set<URL>
        let retainedUntilQuit: Set<URL>
        let removedUnavailablePinned: [PersistedShelfItem]
    }

    private(set) var items: [ShelfItem] = []
    /// Hidden, such as while the screen is shared.
    private(set) var isMasked = false
    /// Non-nil while an interactive remove or clear can be reversed.
    private(set) var undoState: UndoState?
    /// What went wrong with the pinned items on disk, until a later attempt succeeds.
    private(set) var persistenceError: String?
    @ObservationIgnored let folder: URL
    @ObservationIgnored private let moveFile: @Sendable (URL, URL) throws -> Void
    @ObservationIgnored private(set) var persistenceFolder: URL?
    @ObservationIgnored var persistPinned = true
    /// Files created by StableBar itself, so cleanup never touches user-owned files.
    @ObservationIgnored private var ownedFiles: Set<URL> = []
    /// Owned files auto-removed after drag-out, kept on disk until StableBar quits so receiving apps can finish reading/uploading.
    @ObservationIgnored private var retainedUntilQuitFiles: Set<URL> = []
    /// Pinned file records whose volume/path wasn't available at launch, preserved across saves so they aren't lost.
    @ObservationIgnored private var unavailablePinnedRecords: [PersistedShelfItem] = []
    /// How long a removal can be undone. Tests that wait before they undo raise it.
    @ObservationIgnored var undoTime: Duration = .seconds(8)
    @ObservationIgnored private var undoSnapshot: UndoSnapshot?
    @ObservationIgnored private var undoCommitTask: Task<Void, Never>?
    @ObservationIgnored private var promotionTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var promotionTokens: [UUID: UUID] = [:]
    /// Reserved destination URLs in `Pinned/` for in-flight promotions, so `shutdown` can adopt a move that finished
    /// before its main-actor continuation ran.
    @ObservationIgnored private var pendingPromotionDestinations: [UUID: URL] = [:]
    /// Destinations adopted synchronously during shutdown so a cancelled promotion task's late continuation won't delete them.
    @ObservationIgnored private var adoptedPromotionURLs: Set<URL> = []
    /// Monotonic addition order per item ID, so PDF merges and image-to-PDF follow drop order even when items are pinned.
    @ObservationIgnored private var insertionOrder: [UUID: UInt64] = [:]
    @ObservationIgnored private var nextInsertionOrder: UInt64 = 0
    @ObservationIgnored private var loadedPersistenceFolder: URL?
    /// Folder whose existing `pinned.json` failed to load, blocking automatic saves from overwriting or deleting it.
    @ObservationIgnored private var loadFailedFolder: URL?
    @ObservationIgnored private var loadError: String?
    @ObservationIgnored private var saveError: String?
    /// Why saved pins are still on disk though persistence is off.
    @ObservationIgnored private var removalError: String?
    /// Where a list of pins that couldn't be read went when persistence was turned off.
    @ObservationIgnored private var unreadableListNote: String?
    @ObservationIgnored private var failedPromotionErrors: [UUID: String] = [:]
    /// Called after `items` changes, with whether the shelf now holds any items.
    @ObservationIgnored var onItemsChange: (@MainActor (Bool) -> Void)?
    /// Called when loading, promoting, saving or deleting pinned items fails, with the message to show on screen.
    @ObservationIgnored var onPersistenceError: (@MainActor (String) -> Void)?

    init(folder: URL = FileManager.default.temporaryDirectory
        .appending(path: "StableBar Shelf", directoryHint: .isDirectory)
        .appending(path: UUID().uuidString, directoryHint: .isDirectory),
         persistenceFolder: URL? = nil,
         moveFile: @escaping @Sendable (URL, URL) throws -> Void = DropShelfStore.moveWithinVolume) {
        self.moveFile = moveFile
        self.folder = folder
        self.persistenceFolder = persistenceFolder
    }

    var canUndo: Bool { undoState != nil }

    var hasUnpinnedItems: Bool { items.contains { !$0.isPinned } }

    func isOwned(_ url: URL) -> Bool {
        ownedFiles.contains(url.standardizedFileURL)
    }

    /// Configures persistence folder (scoped per configuration) and whether pinned items persist across restarts.
    func configurePersistence(folder: URL?, enabled: Bool) {
        if let folder, persistenceFolder?.standardizedFileURL != folder.standardizedFileURL {
            persistenceFolder = folder
            loadedPersistenceFolder = nil
            loadFailedFolder = nil
            unavailablePinnedRecords = []
            loadError = nil
            saveError = nil
            removalError = nil
            unreadableListNote = nil
            failedPromotionErrors = [:]
            refreshPersistenceError()
        }
        setPersistPinned(enabled)
    }

    /// Loads pinned items saved from an earlier session, once per persistence folder. Preserves an existing file when
    /// reading or decoding fails instead of letting subsequent saves overwrite or delete it.
    func loadPersistedPinnedIfNeeded() {
        guard persistPinned, let persistenceFolder else { return }
        guard loadedPersistenceFolder?.standardizedFileURL != persistenceFolder.standardizedFileURL else { return }
        guard let file = pinnedFileURL else { return }
        guard FileManager.default.fileExists(atPath: file.path) else {
            loadedPersistenceFolder = persistenceFolder
            loadFailedFolder = nil
            loadError = nil
            refreshPersistenceError()
            return
        }
        let records: [PersistedShelfItem]
        do {
            records = try Self.savedRecords(in: file)
        } catch {
            loadFailedFolder = persistenceFolder
            let detail = errorMessage(error)
            FileHandle.standardError.write(Data("Drop shelf: couldn't load pinned items: \(detail)\n".utf8))
            loadError = "Couldn't load pinned items: \(detail)"
            refreshPersistenceError(notify: true)
            return
        }
        loadedPersistenceFolder = persistenceFolder
        loadFailedFolder = nil
        loadError = nil
        refreshPersistenceError()
        var restored: [ShelfItem] = []
        var owned: Set<URL> = []
        var unavailable: [PersistedShelfItem] = []
        for record in records.map(relocated) {
            if let entry = record.toItem() {
                restored.append(entry.item)
                if let url = entry.owned { owned.insert(url) }
            } else if record.kind == .file, !record.owned {
                // Keep user-owned file pins whose volume/path may currently be unmounted.
                unavailable.append(record)
            }
        }
        unavailablePinnedRecords = unavailable
        guard !restored.isEmpty else { return }
        add(restored.reversed(), owned: owned)
    }

    func setPersistPinned(_ enabled: Bool) {
        let wasEnabled = persistPinned
        persistPinned = enabled
        if enabled {
            unreadableListNote = nil
            if removalError != nil {
                removePersistedStore()
                // Pins that were to be deleted don't come back, even while macOS won't delete their list.
                if removalError != nil { loadedPersistenceFolder = persistenceFolder }
                removalError = nil
            }
            refreshPersistenceError()
            loadPersistedPinnedIfNeeded()
            for item in items where item.isPinned {
                promoteOwnedFileForPersistenceIfNeeded(item)
            }
            savePersistedPinned()
        } else {
            if wasEnabled {
                unavailablePinnedRecords = []
                loadedPersistenceFolder = nil
                loadFailedFolder = nil
            }
            loadError = nil
            saveError = nil
            failedPromotionErrors = [:]
            // Also while it was off already, to retry a deletion that failed.
            removePersistedStore()
            refreshPersistenceError(notify: true)
        }
    }

    /// Awaits any in-flight async file promotions into the persistent `Pinned` folder.
    func waitForPendingPromotions() async {
        while !promotionTasks.isEmpty {
            for task in Array(promotionTasks.values) {
                await task.value
            }
        }
    }

    /// The items a drop adds, newest first, without one already on the shelf.
    static func items(for payload: DropPayload, imageFile: URL?) -> [ShelfItem] {
        var contents = payload.files.map(ShelfItem.Content.file) + payload.links.map(ShelfItem.Content.link)
        if let imageFile { contents.append(.file(imageFile)) }
        if let text = payload.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { contents.append(.text(text)) }
        return contents.map { ShelfItem($0) }
    }

    func add(_ payload: DropPayload, badge: String? = nil, detail: String? = nil) async throws {
        var imageFile: URL?
        if let data = payload.imageData, payload.files.isEmpty {
            let file = folder.appending(path: "Image \(UUID().uuidString.prefix(8)).png")
            let folder = folder
            imageFile = try await BlockingWork.run {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) ?? data
                try png.write(to: file, options: .atomic)
                return file
            }
        }
        if let imageFile { ownedFiles.insert(imageFile.standardizedFileURL) }
        var made = Self.items(for: payload, imageFile: imageFile)
        if badge != nil || detail != nil {
            for index in made.indices {
                made[index].badge = badge
                made[index].detail = detail
            }
        }
        add(made)
    }

    /// Adds whatever is on `pasteboard` (files, links, images or text) to the shelf. Returns how many items were added.
    @discardableResult
    func paste(from pasteboard: NSPasteboard = .general) async throws -> Int {
        let payload = DropZone.payload(from: pasteboard)
        guard !payload.isEmpty else { return 0 }
        let before = items.count
        let beforeContents = Set(items.map(\.content))
        try await add(payload)
        let added = items.filter { !beforeContents.contains($0.content) }.count
        return max(added, items.count - before)
    }

    /// Adds the items that aren't on the shelf yet. One that is keeps its place and takes the new one's detail, which
    /// says what an action just found out about it.
    func add(_ new: [ShelfItem], owned: Set<URL> = []) {
        for url in owned { ownedFiles.insert(url.standardizedFileURL) }
        var items = items
        var changedPinned = false
        for item in new {
            guard let detail = item.detail,
                  let index = items.firstIndex(where: { $0.content == item.content }), items[index].detail != detail else { continue }
            items[index].detail = detail
            if items[index].isPinned { changedPinned = true }
        }
        var seen = Set(items.map(\.content))
        let fresh = new.filter { seen.insert($0.content).inserted }
        for item in fresh where insertionOrder[item.id] == nil {
            nextInsertionOrder += 1
            insertionOrder[item.id] = nextInsertionOrder
        }
        let freshPinned = fresh.filter(\.isPinned).reversed()
        let freshUnpinned = fresh.filter { !$0.isPinned }.reversed()
        let existingPinned = items.filter(\.isPinned)
        let existingUnpinned = items.filter { !$0.isPinned }
        let combined = Array(freshPinned) + existingPinned + Array(freshUnpinned) + existingUnpinned
        let kept = Array(combined.prefix(Self.limit))
        let evicted = combined.dropFirst(Self.limit)
        self.items = kept
        for item in evicted {
            insertionOrder.removeValue(forKey: item.id)
            deleteOwnFile(of: item)
        }
        onItemsChange?(!kept.isEmpty)
        if !freshPinned.isEmpty || changedPinned { savePersistedPinned() }
    }

    /// Orders `selection` by when each item was added (first dropped first), independent of visual pin grouping.
    func orderedByAddition(_ selection: [ShelfItem]) -> [ShelfItem] {
        selection.sorted { (insertionOrder[$0.id] ?? .max) < (insertionOrder[$1.id] ?? .max) }
    }

    /// Replaces `id` in place, keeping its slot and pinned status.
    func replace(_ id: UUID, with updated: ShelfItem, owned: Set<URL> = []) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let previous = items[index]
        for url in owned { ownedFiles.insert(url.standardizedFileURL) }
        var replacement = updated
        replacement.isPinned = previous.isPinned
        if let order = insertionOrder[previous.id] {
            insertionOrder[replacement.id] = order
            if replacement.id != previous.id { insertionOrder.removeValue(forKey: previous.id) }
        }
        items[index] = replacement
        onItemsChange?(true)
        if previous.content != replacement.content {
            deleteOwnFile(of: previous)
        }
        if replacement.isPinned {
            promoteOwnedFileForPersistenceIfNeeded(replacement)
            savePersistedPinned()
        }
    }

    /// Renames a shelf-owned file on disk and reconciles active items, Undo snapshots, and quit-cleanup sets even if
    /// the item is removed or cleared while the rename runs.
    func renameOwnedItem(
        _ id: UUID,
        to proposedName: String,
        performRename: @escaping @MainActor (URL, String) async throws -> URL = DropShelfActions.renameOwnedFile
    ) async throws -> (oldURL: URL, newURL: URL, stillPresent: Bool) {
        if let pendingPromotion = promotionTasks[id] {
            await pendingPromotion.value
            try Task.checkCancellation()
        }
        guard let current = items.first(where: { $0.id == id }),
              let currentURL = current.fileURL else {
            throw CommandFailure(message: "Item is no longer on the shelf.")
        }
        let oldStd = currentURL.standardizedFileURL
        guard ownedFiles.contains(oldStd) else {
            throw CommandFailure(message: "Only shelf-created files can be renamed.")
        }
        let renamed = try await performRename(currentURL, proposedName)
        let stillPresent = reconcileMovedOwnedFile(itemID: id, from: oldStd, to: renamed)
        if stillPresent, let updated = items.first(where: { $0.id == id && $0.isPinned }) {
            promoteOwnedFileForPersistenceIfNeeded(updated)
        }
        return (currentURL, renamed, stillPresent)
    }

    /// Pins or unpins `id`, keeping pinned items at the top and promoting owned files off the main thread.
    func togglePin(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items.remove(at: index)
        item.isPinned.toggle()
        if item.isPinned {
            items.insert(item, at: 0)
            promoteOwnedFileForPersistenceIfNeeded(item)
        } else {
            promotionTasks[id]?.cancel()
            promotionTasks.removeValue(forKey: id)
            promotionTokens.removeValue(forKey: id)
            pendingPromotionDestinations.removeValue(forKey: id)
            if failedPromotionErrors.removeValue(forKey: id) != nil { refreshPersistenceError() }
            let unpinnedStart = items.firstIndex(where: { !$0.isPinned }) ?? items.count
            items.insert(item, at: unpinnedStart)
        }
        onItemsChange?(true)
        savePersistedPinned()
    }

    func remove(_ id: UUID, allowUndo: Bool = false) {
        remove(Set([id]), allowUndo: allowUndo)
    }

    func remove(_ ids: Set<UUID>, allowUndo: Bool = false, retainOwnedFilesUntilQuit: Bool = false) {
        let removedEntries = items.enumerated().compactMap { index, item -> (index: Int, item: ShelfItem)? in
            ids.contains(item.id) ? (index, item) : nil
        }
        guard !removedEntries.isEmpty else { return }
        commitUndo()
        items.removeAll { ids.contains($0.id) }
        var clearedError = false
        for id in ids where failedPromotionErrors.removeValue(forKey: id) != nil { clearedError = true }
        if clearedError { refreshPersistenceError() }
        if allowUndo {
            let label = removedEntries.count == 1 ? "Removed \(removedEntries[0].item.title)" : "Removed \(removedEntries.count) items"
            stageUndo(label: label, removedEntries: removedEntries, retainOwnedFilesUntilQuit: retainOwnedFilesUntilQuit)
        } else if retainOwnedFilesUntilQuit {
            for entry in removedEntries {
                insertionOrder.removeValue(forKey: entry.item.id)
                retainOwnFileUntilQuit(of: entry.item)
            }
        } else {
            removedEntries.forEach {
                insertionOrder.removeValue(forKey: $0.item.id)
                deleteOwnFile(of: $0.item)
            }
        }
        onItemsChange?(!items.isEmpty)
        if removedEntries.contains(where: { $0.item.isPinned }) { savePersistedPinned() }
    }

    /// Clears unpinned items, keeping pinned ones. When `includePinned` is true, empties everything.
    func clear(includePinned: Bool = false, allowUndo: Bool = false) {
        let removedEntries = items.enumerated().compactMap { index, item -> (index: Int, item: ShelfItem)? in
            (includePinned || !item.isPinned) ? (index, item) : nil
        }
        let clearedUnavailable = includePinned ? unavailablePinnedRecords : []
        guard !removedEntries.isEmpty || !clearedUnavailable.isEmpty else { return }
        commitUndo()
        items = includePinned ? [] : items.filter(\.isPinned)
        if includePinned {
            unavailablePinnedRecords = []
            if !failedPromotionErrors.isEmpty {
                failedPromotionErrors = [:]
                refreshPersistenceError()
            }
        }
        if allowUndo && (!removedEntries.isEmpty || !clearedUnavailable.isEmpty) {
            let totalCount = removedEntries.count + clearedUnavailable.count
            let label = totalCount == 1 ? "Cleared 1 item" : "Cleared \(totalCount) items"
            stageUndo(label: label, removedEntries: removedEntries, removedUnavailablePinned: clearedUnavailable)
        } else {
            removedEntries.forEach {
                insertionOrder.removeValue(forKey: $0.item.id)
                deleteOwnFile(of: $0.item)
            }
        }
        onItemsChange?(!items.isEmpty)
        if includePinned { savePersistedPinned() }
    }

    /// Reverses the most recent interactive remove or clear without clobbering pins, renames, or additions made since.
    func undo() {
        guard let snapshot = undoSnapshot else { return }
        undoCommitTask?.cancel()
        undoCommitTask = nil
        undoSnapshot = nil
        undoState = nil
        for url in snapshot.deferredOwned { ownedFiles.insert(url) }
        for url in snapshot.retainedUntilQuit {
            retainedUntilQuitFiles.remove(url)
            ownedFiles.insert(url)
        }
        if !snapshot.removedUnavailablePinned.isEmpty {
            unavailablePinnedRecords.append(contentsOf: snapshot.removedUnavailablePinned)
        }
        let existingIDs = Set(items.map(\.id))
        let existingContents = Set(items.map(\.content))
        var next = items
        for entry in snapshot.removedEntries.sorted(by: { $0.index < $1.index }) {
            guard !existingIDs.contains(entry.item.id), !existingContents.contains(entry.item.content) else { continue }
            let clamped = min(max(entry.index, 0), next.count)
            next.insert(entry.item, at: clamped)
        }
        let pinned = next.filter(\.isPinned)
        let unpinned = next.filter { !$0.isPinned }
        let combined = pinned + unpinned
        items = Array(combined.prefix(Self.limit))
        for evicted in combined.dropFirst(Self.limit) {
            insertionOrder.removeValue(forKey: evicted.id)
            deleteOwnFile(of: evicted)
        }
        onItemsChange?(!items.isEmpty)
        if snapshot.removedEntries.contains(where: { $0.item.isPinned }) {
            for item in items where item.isPinned {
                promoteOwnedFileForPersistenceIfNeeded(item)
            }
        }
        if snapshot.removedEntries.contains(where: { $0.item.isPinned }) || !snapshot.removedUnavailablePinned.isEmpty {
            savePersistedPinned()
        }
    }

    /// Commits any staged undo deletion immediately and deletes deferred temporary files no longer on the shelf.
    func commitUndo() {
        undoCommitTask?.cancel()
        undoCommitTask = nil
        guard let snapshot = undoSnapshot else { return }
        undoSnapshot = nil
        undoState = nil
        let activeIDs = Set(items.map(\.id))
        for entry in snapshot.removedEntries where !activeIDs.contains(entry.item.id) {
            insertionOrder.removeValue(forKey: entry.item.id)
        }
        let activeFiles = Set(items.compactMap { $0.fileURL?.standardizedFileURL })
        for url in snapshot.deferredOwned where !activeFiles.contains(url) {
            removeOwnedURL(url)
        }
        for url in snapshot.retainedUntilQuit where !activeFiles.contains(url) {
            ownedFiles.remove(url)
            retainedUntilQuitFiles.insert(url)
        }
    }

    /// Runs `shutdown()` now when no pinned-file promotions are in flight, or waits for them to finish before calling
    /// `shutdown()` and `done`. Returns `true` when app termination should wait for `done`.
    func finishShuttingDown(done: @escaping @MainActor () -> Void) -> Bool {
        guard !promotionTasks.isEmpty else {
            shutdown()
            return false
        }
        Task { @MainActor [weak self] in
            await self?.waitForPendingPromotions()
            self?.shutdown()
            done()
        }
        return true
    }

    /// Called when StableBar quits: cleans session temporary files while preserving persisted pinned items.
    func shutdown() {
        commitUndo()
        let activeFiles = Set(items.compactMap { $0.fileURL?.standardizedFileURL })
        for url in retainedUntilQuitFiles where !activeFiles.contains(url) {
            try? FileManager.default.removeItem(at: url)
            removeEmptyShelfSubdirectory(containing: url)
        }
        retainedUntilQuitFiles.removeAll()
        if persistPinned, persistenceFolder != nil {
            var originals: [URL] = []
            // Ensure any still-pending pinned temp file is moved or adopted before quit so it survives reboot.
            for index in items.indices where items[index].isPinned {
                let id = items[index].id
                promotionTasks[id]?.cancel()
                promotionTasks.removeValue(forKey: id)
                promotionTokens.removeValue(forKey: id)
                let reserved = pendingPromotionDestinations.removeValue(forKey: id)
                if let promoted = promoteSyncIfNeeded(items[index], reservedDestination: reserved) {
                    items[index] = promoted.item
                    if let original = promoted.original { originals.append(original) }
                }
            }
            savePersistedPinned()
            deleteCopiedOriginals(originals)
            clear(includePinned: false, allowUndo: false)
        } else {
            clear(includePinned: true, allowUndo: false)
        }
    }

    func setMasked(_ masked: Bool) {
        if isMasked != masked { isMasked = masked }
    }

    func copy(_ item: ShelfItem) {
        copy([item])
    }

    func copy(_ selection: [ShelfItem]) {
        guard !selection.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        var urls: [NSURL] = []
        var texts: [String] = []
        for item in selection {
            switch item.content {
            case let .file(url): urls.append(url as NSURL)
            case let .link(url): urls.append(url as NSURL)
            case let .text(text): texts.append(text)
            }
        }
        if !urls.isEmpty {
            pasteboard.writeObjects(urls)
        } else if !texts.isEmpty {
            pasteboard.setString(texts.joined(separator: "\n"), forType: .string)
        }
    }

    func copyPaths(_ selection: [ShelfItem]) {
        let lines = selection.map { item -> String in
            switch item.content {
            case let .file(url): url.path
            case let .link(url): url.absoluteString
            case let .text(text): text
            }
        }
        guard !lines.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(lines.joined(separator: "\n"), forType: .string)
    }

    // MARK: Private

    private var pinnedFileURL: URL? { persistenceFolder?.appending(path: "pinned.json") }
    private var pinnedFilesFolder: URL? { persistenceFolder?.appending(path: "Pinned", directoryHint: .isDirectory) }

    private func stageUndo(label: String, removedEntries: [(index: Int, item: ShelfItem)],
                           retainOwnedFilesUntilQuit: Bool = false,
                           removedUnavailablePinned: [PersistedShelfItem] = []) {
        let ownedRemoved = Set(removedEntries.compactMap { entry -> URL? in
            guard let url = entry.item.fileURL?.standardizedFileURL, ownedFiles.contains(url) else { return nil }
            return url
        })
        let deferred = retainOwnedFilesUntilQuit ? Set<URL>() : ownedRemoved
        let retained = retainOwnedFilesUntilQuit ? ownedRemoved : Set<URL>()
        undoSnapshot = UndoSnapshot(label: label, removedEntries: removedEntries, deferredOwned: deferred,
                                    retainedUntilQuit: retained, removedUnavailablePinned: removedUnavailablePinned)
        undoState = UndoState(label: label)
        undoCommitTask = Task { [weak self, undoTime] in
            try? await Task.sleep(for: undoTime)
            guard !Task.isCancelled else { return }
            self?.commitUndo()
        }
    }

    /// Moves a session-owned temporary file into the persistent `Pinned` folder off the main actor so pinning large
    /// videos or folders never blocks the bar. Always reconciles ownership after the move completes even if the item
    /// was unpinned, removed, or replaced in flight.
    private func promoteOwnedFileForPersistenceIfNeeded(_ item: ShelfItem) {
        guard persistPinned, let destFolder = pinnedFilesFolder,
              let url = item.fileURL else { return }
        let standardized = url.standardizedFileURL
        guard ownedFiles.contains(standardized),
              url.deletingLastPathComponent().standardizedFileURL != destFolder.standardizedFileURL else { return }
        let id = item.id
        guard promotionTasks[id] == nil else { return }
        let token = UUID()
        let reserved = nextPersistentDestination(for: standardized, in: destFolder)
        promotionTokens[id] = token
        pendingPromotionDestinations[id] = reserved
        promotionTasks[id] = Task { @MainActor [weak self, moveFile] in
            defer {
                if self?.promotionTokens[id] == token {
                    self?.promotionTasks.removeValue(forKey: id)
                    self?.promotionTokens.removeValue(forKey: id)
                    self?.pendingPromotionDestinations.removeValue(forKey: id)
                }
            }
            do {
                let (destination, original) = try await BlockingWork.run {
                    try Self.moveIntoPersistentFolder(standardized, preferredDestination: reserved, destFolder: destFolder, moveFile: moveFile)
                }
                guard let self else { return }
                if self.failedPromotionErrors.removeValue(forKey: id) != nil {
                    self.refreshPersistenceError()
                }
                // Reconcile ownership unconditionally because the file already moved on disk.
                self.reconcileMovedOwnedFile(itemID: id, from: standardized, to: destination)
                if let original { self.deleteCopiedOriginals([original]) }
            } catch {
                guard let self, !Task.isCancelled else { return }
                // Report only if persistence is still enabled for this folder and the item is still pinned at its temp path.
                guard self.persistPinned,
                      self.persistenceFolder?.standardizedFileURL == destFolder.deletingLastPathComponent().standardizedFileURL,
                      self.items.contains(where: { $0.id == id && $0.isPinned && $0.fileURL?.standardizedFileURL == standardized }) else { return }
                self.reportPromotionFailure(error, for: id)
            }
        }
    }

    /// Reconciles shelf items, Undo snapshots, and quit-cleanup sets after an owned file moves on disk (from promotion
    /// into `Pinned/` or an in-place rename), even if the item was removed, re-added, or cleared while moving.
    @discardableResult
    private func reconcileMovedOwnedFile(itemID id: UUID, from oldStd: URL, to destination: URL) -> Bool {
        let destStd = destination.standardizedFileURL
        guard oldStd != destStd else { return true }
        let updatedUndo = rewriteUndoSnapshot(from: oldStd, to: destination)
        let updatedRetained = retainedUntilQuitFiles.remove(oldStd) != nil
        if updatedRetained { retainedUntilQuitFiles.insert(destStd) }
        if let index = items.firstIndex(where: { $0.id == id && $0.fileURL?.standardizedFileURL == oldStd }) {
            ownedFiles.remove(oldStd)
            ownedFiles.insert(destStd)
            let current = items[index]
            items[index] = ShelfItem(.file(destination), id: current.id, isPinned: current.isPinned,
                                     badge: current.badge, detail: current.detail, sourceURL: current.sourceURL)
            onItemsChange?(true)
            if current.isPinned { savePersistedPinned() }
            return true
        }
        if updatedUndo {
            ownedFiles.remove(oldStd)
            ownedFiles.insert(destStd)
            return false
        }
        if updatedRetained {
            return false
        }
        if adoptedPromotionURLs.contains(destStd)
            || ownedFiles.contains(destStd)
            || items.contains(where: { $0.fileURL?.standardizedFileURL == destStd }) {
            // Destination was already adopted synchronously (for example during shutdown): keep it intact.
            ownedFiles.remove(oldStd)
            return false
        }
        // Item was already permanently removed or replaced while moving: delete the moved copy cleanly.
        ownedFiles.remove(oldStd)
        try? FileManager.default.removeItem(at: destStd)
        removeEmptyShelfSubdirectory(containing: destStd)
        return false
    }

    @discardableResult
    private func rewriteUndoSnapshot(from oldStd: URL, to destination: URL) -> Bool {
        guard let snapshot = undoSnapshot else { return false }
        let destStd = destination.standardizedFileURL
        let matches = snapshot.deferredOwned.contains(oldStd)
            || snapshot.retainedUntilQuit.contains(oldStd)
            || snapshot.removedEntries.contains(where: { $0.item.fileURL?.standardizedFileURL == oldStd })
        guard matches else { return false }
        let updatedEntries = snapshot.removedEntries.map { entry -> (index: Int, item: ShelfItem) in
            guard entry.item.fileURL?.standardizedFileURL == oldStd else { return entry }
            let updated = ShelfItem(.file(destination), id: entry.item.id, isPinned: entry.item.isPinned,
                                    badge: entry.item.badge, detail: entry.item.detail, sourceURL: entry.item.sourceURL)
            return (entry.index, updated)
        }
        var deferred = snapshot.deferredOwned
        if deferred.remove(oldStd) != nil { deferred.insert(destStd) }
        var retained = snapshot.retainedUntilQuit
        if retained.remove(oldStd) != nil { retained.insert(destStd) }
        undoSnapshot = UndoSnapshot(label: snapshot.label, removedEntries: updatedEntries,
                                    deferredOwned: deferred, retainedUntilQuit: retained,
                                    removedUnavailablePinned: snapshot.removedUnavailablePinned)
        return true
    }

    private func promoteSyncIfNeeded(_ item: ShelfItem, reservedDestination: URL?) -> (item: ShelfItem, original: URL?)? {
        guard persistPinned, let destFolder = pinnedFilesFolder,
              let url = item.fileURL else { return nil }
        let standardized = url.standardizedFileURL
        guard ownedFiles.contains(standardized),
              url.deletingLastPathComponent().standardizedFileURL != destFolder.standardizedFileURL else { return nil }
        // If an in-flight background move already landed at its reserved destination, adopt it directly.
        if !FileManager.default.fileExists(atPath: standardized.path),
           let reserved = reservedDestination,
           FileManager.default.fileExists(atPath: reserved.path) {
            let reservedStd = reserved.standardizedFileURL
            ownedFiles.remove(standardized)
            ownedFiles.insert(reservedStd)
            adoptedPromotionURLs.insert(reservedStd)
            if failedPromotionErrors.removeValue(forKey: item.id) != nil { refreshPersistenceError() }
            return (ShelfItem(.file(reserved), id: item.id, isPinned: item.isPinned,
                              badge: item.badge, detail: item.detail, sourceURL: item.sourceURL), nil)
        }
        do {
            let (destination, original) = try Self.moveIntoPersistentFolder(
                standardized, preferredDestination: reservedDestination, destFolder: destFolder, moveFile: moveFile)
            let destStd = destination.standardizedFileURL
            ownedFiles.remove(standardized)
            ownedFiles.insert(destStd)
            adoptedPromotionURLs.insert(destStd)
            if failedPromotionErrors.removeValue(forKey: item.id) != nil { refreshPersistenceError() }
            return (ShelfItem(.file(destination), id: item.id, isPinned: item.isPinned,
                              badge: item.badge, detail: item.detail, sourceURL: item.sourceURL), original)
        } catch {
            reportPromotionFailure(error, for: item.id)
            return nil
        }
    }

    private func nextPersistentDestination(for source: URL, in destFolder: URL) -> URL {
        let reserved = Set(pendingPromotionDestinations.values.map(\.standardizedFileURL))
        var index = 1
        while true {
            let candidate = Self.numberedURL(for: source, index, in: destFolder)
            if !reserved.contains(candidate.standardizedFileURL),
               !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            index += 1
        }
    }

    private nonisolated static func numberedURL(for source: URL, _ index: Int, in folder: URL) -> URL {
        guard index > 1 else { return folder.appending(path: source.lastPathComponent) }
        let stem = source.deletingPathExtension().lastPathComponent
        let ext = source.pathExtension
        return folder.appending(path: ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)")
    }

    /// Renames `source` to `destination`, failing when `destination` exists or is on another volume.
    nonisolated static func moveWithinVolume(_ source: URL, to destination: URL) throws {
        guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) != 0 else { return }
        let code = errno
        // Some network volumes can't rename without replacing.
        guard code == ENOTSUP else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        try FileManager.default.moveItem(at: source, to: destination)
    }

    /// Moves `source` into `destFolder` under the first free name. From another volume it's copied instead, and
    /// `original` is the file to delete once the list of pins has the copy's path.
    private nonisolated static func moveIntoPersistentFolder(
        _ source: URL, preferredDestination: URL?, destFolder: URL, moveFile: (URL, URL) throws -> Void
    ) throws -> (destination: URL, original: URL?) {
        try FileManager.default.createDirectory(at: destFolder, withIntermediateDirectories: true)
        var copy: URL?
        defer { if let copy { try? FileManager.default.removeItem(at: copy) } }
        var index = preferredDestination == nil ? 1 : 0
        while true {
            let destination = index == 0 ? preferredDestination ?? numberedURL(for: source, 1, in: destFolder)
                : numberedURL(for: source, index, in: destFolder)
            do {
                try moveFile(copy ?? source, destination)
                return (destination, copy == nil ? nil : source)
            } catch POSIXError.EEXIST, CocoaError.fileWriteFileExists {
                index += 1
            } catch POSIXError.EXDEV where copy == nil {
                // Copied under a hidden name first, so a copy cut short is never taken for the file.
                let hidden = destFolder.appending(path: ".\(UUID().uuidString)")
                copy = hidden
                try FileManager.default.copyItem(at: source, to: hidden)
            }
        }
    }

    /// Deletes files copied into `Pinned/`, unless the list of pins couldn't be saved and still names them.
    private func deleteCopiedOriginals(_ originals: [URL]) {
        guard saveError == nil else { return }
        for original in originals {
            try? FileManager.default.removeItem(at: original)
            removeEmptyShelfSubdirectory(containing: original)
        }
    }

    private func savePersistedPinned() {
        guard persistPinned, let file = pinnedFileURL, let folder = persistenceFolder else { return }
        // Never overwrite or delete an existing pinned store whose initial load failed.
        if loadFailedFolder?.standardizedFileURL == folder.standardizedFileURL { return }
        let pinned = items.filter(\.isPinned)
        let records = pinned.map { item in
            let owned = item.fileURL.map { ownedFiles.contains($0.standardizedFileURL) } ?? false
            return PersistedShelfItem(item, owned: owned)
        } + unavailablePinnedRecords
        if records.isEmpty {
            if FileManager.default.fileExists(atPath: file.path) {
                do {
                    try FileManager.default.removeItem(at: file)
                } catch {
                    reportSaveFailure(error)
                    return
                }
            }
            saveError = nil
            refreshPersistenceError()
            return
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(records)
            try data.write(to: file, options: .atomic)
            saveError = nil
            refreshPersistenceError()
        } catch {
            reportSaveFailure(error)
        }
    }

    private func reportSaveFailure(_ error: any Error) {
        let detail = errorMessage(error)
        FileHandle.standardError.write(Data("Drop shelf: couldn't save pinned items: \(detail)\n".utf8))
        saveError = "Couldn't save pinned items: \(detail)"
        refreshPersistenceError(notify: true)
    }

    private func reportPromotionFailure(_ error: any Error, for itemID: UUID) {
        let detail = errorMessage(error)
        FileHandle.standardError.write(Data("Drop shelf: couldn't persist pinned file: \(detail)\n".utf8))
        failedPromotionErrors[itemID] = "Couldn't keep pinned file on disk: \(detail)"
        refreshPersistenceError(notify: true)
    }

    private func refreshPersistenceError(notify: Bool = false) {
        let next = loadError ?? failedPromotionErrors.values.first ?? saveError ?? removalError ?? unreadableListNote
        guard persistenceError != next else { return }
        persistenceError = next
        if notify, let next { onPersistenceError?(next) }
    }

    private nonisolated static func savedRecords(in file: URL) throws -> [PersistedShelfItem] {
        try JSONDecoder().decode([PersistedShelfItem].self, from: Data(contentsOf: file))
    }

    private func relocated(_ record: PersistedShelfItem) -> PersistedShelfItem {
        pinnedFilesFolder.map(record.relocated) ?? record
    }

    /// Moves a list of pins that can't be read beside itself, so turning persistence off never destroys the only copy.
    private func setAsideUnreadableList(_ file: URL) throws {
        var copy = file.deletingLastPathComponent().appending(path: "pinned-unreadable.json")
        var number = 2
        while FileManager.default.fileExists(atPath: copy.path) {
            copy = file.deletingLastPathComponent().appending(path: "pinned-unreadable \(number).json")
            number += 1
        }
        try FileManager.default.moveItem(at: file, to: copy)
        unreadableListNote = "StableBar couldn't read the saved pins, so it kept them in \((copy.path as NSString).abbreviatingWithTildeInPath)."
    }

    /// Deletes the saved pins and the files StableBar made for them, except those the shelf still uses.
    private func removePersistedStore() {
        removalError = nil
        guard let list = pinnedFileURL, let pinnedFolder = pinnedFilesFolder else { return }
        if FileManager.default.fileExists(atPath: list.path) {
            do {
                if let records = try? Self.savedRecords(in: list) {
                    // Turned off before this launch, the saved pins were never loaded, so their files aren't known yet.
                    for record in records.map(relocated) where record.kind == .file && record.owned {
                        let file = URL(filePath: record.value).standardizedFileURL
                        if file.deletingLastPathComponent() == pinnedFolder.standardizedFileURL { ownedFiles.insert(file) }
                    }
                    try FileManager.default.removeItem(at: list)
                } else {
                    try setAsideUnreadableList(list)
                }
            } catch {
                let detail = errorMessage(error)
                FileHandle.standardError.write(Data("Drop shelf: couldn't delete saved pins: \(detail)\n".utf8))
                removalError = "Couldn't delete the saved pins: \(detail)"
            }
        }
        var protectedFiles = Set(items.compactMap { $0.fileURL?.standardizedFileURL })
        protectedFiles.formUnion(retainedUntilQuitFiles)
        protectedFiles.formUnion(pendingPromotionDestinations.values.map(\.standardizedFileURL))
        if let snapshot = undoSnapshot {
            protectedFiles.formUnion(snapshot.deferredOwned)
            protectedFiles.formUnion(snapshot.retainedUntilQuit)
            protectedFiles.formUnion(snapshot.removedEntries.compactMap { $0.item.fileURL?.standardizedFileURL })
        }
        if let entries = try? FileManager.default.contentsOfDirectory(at: pinnedFolder, includingPropertiesForKeys: nil) {
            for entry in entries {
                let standardized = entry.standardizedFileURL
                guard !protectedFiles.contains(standardized) else { continue }
                // Delete only files StableBar explicitly owns; never delete user-saved copies (e.g. Save Beside Original).
                guard ownedFiles.remove(standardized) != nil else { continue }
                try? FileManager.default.removeItem(at: entry)
            }
        }
        // Remove the Pinned directory itself when empty.
        if let remaining = try? FileManager.default.contentsOfDirectory(atPath: pinnedFolder.path), remaining.isEmpty {
            try? FileManager.default.removeItem(at: pinnedFolder)
        }
    }

    /// Moves an owned file to the quit-cleanup set without deleting it immediately (for auto-remove after drag-out).
    private func retainOwnFileUntilQuit(of item: ShelfItem) {
        guard case let .file(url) = item.content else { return }
        let standardized = url.standardizedFileURL
        guard ownedFiles.remove(standardized) != nil else { return }
        retainedUntilQuitFiles.insert(standardized)
    }

    /// Deletes a file only when StableBar explicitly created and owns it.
    private func deleteOwnFile(of item: ShelfItem) {
        guard case let .file(url) = item.content else { return }
        removeOwnedURL(url.standardizedFileURL)
    }

    private func removeOwnedURL(_ standardized: URL) {
        guard ownedFiles.remove(standardized) != nil else { return }
        try? FileManager.default.removeItem(at: standardized)
        removeEmptyShelfSubdirectory(containing: standardized)
    }

    private func removeEmptyShelfSubdirectory(containing standardized: URL) {
        // Clean up an empty extraction subdirectory created inside the shelf's own temp folder.
        let parent = standardized.deletingLastPathComponent().standardizedFileURL
        let shelfRoot = folder.standardizedFileURL
        if parent != shelfRoot, parent.path.hasPrefix(shelfRoot.path + "/"),
           let contents = try? FileManager.default.contentsOfDirectory(atPath: parent.path), contents.isEmpty {
            try? FileManager.default.removeItem(at: parent)
        }
    }
}
