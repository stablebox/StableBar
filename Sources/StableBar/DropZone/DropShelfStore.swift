import AppKit

/// Something on the shelf: a file, a link or text, to drag out again or copy.
struct ShelfItem: Identifiable, Equatable, Sendable {
    enum Content: Hashable, Sendable {
        case file(URL)
        case link(URL)
        case text(String)
    }

    let id: UUID
    let content: Content

    init(_ content: Content, id: UUID = UUID()) {
        self.id = id
        self.content = content
    }

    var title: String {
        switch content {
        case let .file(url): url.lastPathComponent
        case let .link(url): url.host() ?? url.absoluteString
        case let .text(text): text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).first ?? text
        }
    }
}

/// The drop zone's shelf: what was dropped on it this session, newest first, kept until cleared or StableBar quits. An
/// image without a file gets one in a folder of StableBar's own, which clearing the shelf empties.
@MainActor @Observable
final class DropShelfStore {
    static var shared = DropShelfStore()
    static let limit = 50

    private(set) var items: [ShelfItem] = []
    /// Hidden, such as while the screen is shared.
    private(set) var isMasked = false
    @ObservationIgnored let folder: URL
    /// Files created by StableBar itself this session, so cleanup never touches user-owned files.
    @ObservationIgnored private var ownedFiles: Set<URL> = []
    /// Called after `items` changes, with whether the shelf now holds any items.
    @ObservationIgnored var onItemsChange: (@MainActor (Bool) -> Void)?

    init(folder: URL = FileManager.default.temporaryDirectory
        .appending(path: "StableBar Shelf", directoryHint: .isDirectory)
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)) {
        self.folder = folder
    }

    /// The items a drop adds, newest first, without one already on the shelf.
    static func items(for payload: DropPayload, imageFile: URL?) -> [ShelfItem] {
        var contents = payload.files.map(ShelfItem.Content.file) + payload.links.map(ShelfItem.Content.link)
        if let imageFile { contents.append(.file(imageFile)) }
        if let text = payload.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { contents.append(.text(text)) }
        return contents.map { ShelfItem($0) }
    }

    func add(_ payload: DropPayload) async throws {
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
        add(Self.items(for: payload, imageFile: imageFile))
    }

    func add(_ new: [ShelfItem], owned: Set<URL> = []) {
        for url in owned { ownedFiles.insert(url.standardizedFileURL) }
        var seen = Set(items.map(\.content))
        let fresh = new.filter { seen.insert($0.content).inserted }
        let combined = fresh.reversed() + items
        let kept = Array(combined.prefix(Self.limit))
        let evicted = combined.dropFirst(Self.limit)
        items = kept
        for item in evicted { deleteOwnFile(of: item) }
        onItemsChange?(!items.isEmpty)
    }

    func remove(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        items.removeAll { $0.id == id }
        deleteOwnFile(of: item)
        onItemsChange?(!items.isEmpty)
    }

    func clear() {
        let removed = items
        items = []
        removed.forEach(deleteOwnFile)
        onItemsChange?(false)
    }

    func setMasked(_ masked: Bool) {
        if isMasked != masked { isMasked = masked }
    }

    func copy(_ item: ShelfItem) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        switch item.content {
        case let .file(url): pasteboard.writeObjects([url as NSURL])
        case let .link(url): pasteboard.writeObjects([url as NSURL])
        case let .text(text): pasteboard.setString(text, forType: .string)
        }
    }

    /// Deletes a file only when StableBar explicitly created and owns it.
    private func deleteOwnFile(of item: ShelfItem) {
        guard case let .file(url) = item.content else { return }
        let standardized = url.standardizedFileURL
        guard ownedFiles.remove(standardized) != nil else { return }
        try? FileManager.default.removeItem(at: standardized)
    }
}
