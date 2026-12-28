import AppKit

/// Finds files and folders in the home folder by name, through Spotlight, for the command palette.
@MainActor
final class PaletteFileSearch {
    private var query: NSMetadataQuery?
    private var observer: NSObjectProtocol?
    private var gathered: CheckedContinuation<[PaletteEntry], Never>?

    /// The files and folders whose name holds every word of `text`, most recently used first, at most 8. Searching again
    /// cancels this search, which then returns nothing.
    func search(_ text: String) async -> [PaletteEntry] {
        cancel()
        let query = NSMetadataQuery()
        query.predicate = Self.predicate(text)
        query.searchScopes = [NSMetadataQueryUserHomeScope]
        query.sortDescriptors = [NSSortDescriptor(key: kMDItemLastUsedDate as String, ascending: false)]
        self.query = query
        return await withCheckedContinuation { continuation in
            gathered = continuation
            // NSMetadataQuery reports on the run loop it started on, so it starts here on the main thread.
            observer = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: query,
                                                              queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.listResults() }
            }
            if !query.start() { finish([]) }
        }
    }

    /// Stops the search under way, which then returns nothing.
    func cancel() {
        finish([])
    }

    private func listResults() {
        finish(Self.entries(query!))
    }

    private func finish(_ entries: [PaletteEntry]) {
        query?.stop()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        gathered?.resume(returning: entries)
        query = nil
        observer = nil
        gathered = nil
    }

    /// Every word of `text` in the file's name, ignoring case and accents. Spotlight refuses an AND of one predicate,
    /// so the words are joined in a format.
    nonisolated static func predicate(_ text: String) -> NSPredicate {
        let words = text.split(whereSeparator: \.isWhitespace)
        return NSPredicate(format: words.map { _ in "%K CONTAINS[cd] %@" }.joined(separator: " AND "),
                           argumentArray: words.flatMap { [kMDItemFSName as String, String($0)] })
    }

    /// Whether a file Spotlight found at `path` is listed: not in `~/Library`, and neither hidden nor in a hidden folder.
    nonisolated static func isListed(_ path: String) -> Bool {
        let parts = path.dropFirst(NSHomeDirectory().count + 1).split(separator: "/")
        return parts.first != "Library" && !parts.contains { $0.hasPrefix(".") }
    }

    /// The folder of `path`, with `~` for the home folder, as the palette shows it under the file's name.
    nonisolated static func folder(of path: String) -> String {
        ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
    }

    private static func entries(_ query: NSMetadataQuery) -> [PaletteEntry] {
        var entries: [PaletteEntry] = []
        for index in 0..<query.resultCount where entries.count < 8 {
            if let path = (query.result(at: index) as! NSMetadataItem).value(forAttribute: kMDItemPath as String) as? String, isListed(path) {
                entries.append(entry(path))
            }
        }
        return entries
    }

    /// The file or folder a command it found opens.
    nonisolated static func url(of command: PaletteCommand) -> URL {
        URL(fileURLWithPath: String(command.id.dropFirst("file:".count)))
    }

    private static func entry(_ path: String) -> PaletteEntry {
        let url = URL(fileURLWithPath: path)
        let name = url.lastPathComponent
        var command = PaletteCommand(id: "file:\(path)", title: name, kind: .file, subtitle: folder(of: path), appIcon: path)
        command.actions = [
            PaletteCommand.Action(id: "reveal", title: "Show in Finder", symbol: "folder", shortcut: "⌘↩"),
            PaletteCommand.Action(id: "quickLook", title: "Quick Look", symbol: "eye", shortcut: "⌘Y", keepsOpen: true),
            PaletteCommand.Action(id: "copyPath", title: "Copy Path", symbol: "doc.on.doc", shortcut: "⇧⌘C"),
        ]
        return PaletteEntry(command: command, perform: { action in
            switch action {
            case "reveal": NSWorkspace.shared.activateFileViewerSelecting([url])
            case "quickLook": PaletteQuickLook.shared.toggle(url)
            default: ClipboardHistory.shared.put(path, pasting: false)
            }
        }) { open(url) }
    }

    /// Opens a file or folder in its app, and says on screen why when it can't.
    static func open(_ url: URL) {
        let name = url.lastPathComponent
        NSWorkspace.shared.open(url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard let error else { return }
            let detail = error.localizedDescription
            Task { @MainActor in
                FeedbackToast.shared.show("Couldn’t open \(name)", detail: detail, symbol: "exclamationmark.triangle.fill", tone: .warning)
            }
        }
    }
}
