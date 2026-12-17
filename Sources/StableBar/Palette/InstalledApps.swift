import AppKit

/// An app found in one of the Applications folders, which the palette opens when it isn't running.
struct InstalledApp: Equatable, Sendable {
    let url: URL
    let bundleID: String?
    /// The name Finder shows, in the person's language.
    let name: String
    /// Its other names, such as its English name or its bundle's, so either finds it.
    let otherNames: [String]
    /// Cached standardized path so opening the palette doesn't call `standardizedFileURL` on every app on the main actor.
    let standardizedPath: String

    init(url: URL, bundleID: String?, name: String, otherNames: [String]) {
        self.url = url
        self.bundleID = bundleID
        self.name = name
        self.otherNames = otherNames
        standardizedPath = url.standardizedFileURL.path
    }

    /// The palette's id for an app: its bundle identifier, its standardized path, or its process id when neither exists.
    static func commandID(bundleID: String?, url: URL?, pid: pid_t? = nil) -> String {
        "app:\(bundleID ?? url?.standardizedFileURL.path ?? pid.map(String.init) ?? "")"
    }

    /// The palette's id for the app, shared with its row while it runs, so recents follow it.
    var commandID: String { "app:\(bundleID ?? standardizedPath)" }

    /// The app at `url`, or nil for one that isn't an app someone opens, such as a background helper.
    static func read(_ url: URL, fileManager: FileManager = .default) -> InstalledApp? {
        guard url.pathExtension == "app",
              (try? url.resourceValues(forKeys: [.isHiddenKey]).isHidden) != true,
              let info = (NSDictionary(contentsOf: url.appending(path: "Contents/Info.plist"))
                          ?? NSDictionary(contentsOf: url.appending(path: "WrappedBundle/Info.plist"))) as? [String: Any],
              info["LSBackgroundOnly"] as? Bool != true,
              info["LSBackgroundOnly"] as? String != "1" else { return nil }
        let file = url.deletingPathExtension().lastPathComponent
        let display = fileManager.displayName(atPath: url.path)
        let name = display.hasSuffix(".app") ? String(display.dropLast(4)) : display
        var seen: Set<String> = [name.lowercased()]
        let others = [file, info["CFBundleDisplayName"] as? String, info["CFBundleName"] as? String]
            .compactMap { $0 }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        return InstalledApp(url: url.standardizedFileURL, bundleID: info["CFBundleIdentifier"] as? String, name: name, otherNames: others)
    }
}

/// The apps in the Applications folders, read off the main thread and kept, so the palette opens at once. It reads
/// them again only once a folder changed, which a cheap look at the folders' dates tells.
@MainActor
final class InstalledApps {
    static let shared = InstalledApps()

    /// Where apps are installed: an app at the top or one folder down, such as in Utilities, but not inside an app.
    nonisolated static let standardFolders: [URL] = [
        URL(filePath: "/Applications"),
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications"),
        URL(filePath: "/System/Applications"),
        URL(filePath: "/System/Library/CoreServices/Applications"),
        // Safari is updated apart from macOS, so it lives here, and /Applications holds only a hidden link to it.
        URL(filePath: "/System/Cryptexes/App/System/Applications"),
    ]

    private(set) var apps: [InstalledApp] = []
    private var fingerprint: [String: Date]?
    private var refreshing: Task<Bool, Never>?
    private let folders: [URL]
    private let excluded: String?

    init(folders: [URL] = InstalledApps.standardFolders, excluded: String? = Bundle.main.bundleIdentifier) {
        self.folders = folders
        self.excluded = excluded
    }

    /// Reads the folders again when they changed since last time, and says whether the apps did.
    @discardableResult
    func refresh() async -> Bool {
        if let refreshing { return await refreshing.value }
        let folders = folders, excluded = excluded, known = fingerprint
        let task = Task { [weak self] () -> Bool in
            let found = try? await BlockingWork.run { () -> (fingerprint: [String: Date], apps: [InstalledApp]?) in
                let current = InstalledApps.fingerprint(of: folders)
                guard current != known else { return (current, nil) }
                return (current, InstalledApps.scan(folders, excluding: excluded))
            }
            guard let self, let found else { return false }
            fingerprint = found.fingerprint
            guard let apps = found.apps, apps != self.apps else { return false }
            self.apps = apps
            return true
        }
        refreshing = task
        let changed = await task.value
        refreshing = nil
        return changed
    }

    /// The modification dates of the folders apps are found in, which change when an app is added, removed or renamed.
    nonisolated static func fingerprint(of folders: [URL], fileManager: FileManager = .default) -> [String: Date] {
        var dates: [String: Date] = [:]
        for folder in folders {
            guard let date = modified(folder) else { continue }
            dates[folder.path] = date
            for sub in subfolders(of: folder, fileManager: fileManager) { dates[sub.path] = modified(sub) }
        }
        return dates
    }

    /// The apps in `folders` and one folder down, by name, each app once: the first folder that has it wins.
    nonisolated static func scan(_ folders: [URL], excluding excluded: String?, fileManager: FileManager = .default) -> [InstalledApp] {
        var apps: [InstalledApp] = []
        var bundleIDs: Set<String> = [], paths: Set<String> = []
        for folder in folders {
            let found = contents(of: folder, fileManager: fileManager)
            let nested = subfolders(of: folder, fileManager: fileManager).flatMap { contents(of: $0, fileManager: fileManager) }
            for url in found + nested where url.pathExtension == "app" {
                guard let app = InstalledApp.read(url, fileManager: fileManager), app.bundleID == nil || app.bundleID != excluded,
                      paths.insert(app.url.path).inserted else { continue }
                if let bundleID = app.bundleID, !bundleIDs.insert(bundleID).inserted { continue }
                apps.append(app)
            }
        }
        return apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private nonisolated static func contents(of folder: URL, fileManager: FileManager) -> [URL] {
        (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isHiddenKey],
                                              options: [.skipsHiddenFiles])) ?? []
    }

    /// The folders right inside `folder` that aren't apps, such as Utilities.
    private nonisolated static func subfolders(of folder: URL, fileManager: FileManager) -> [URL] {
        contents(of: folder, fileManager: fileManager).filter {
            $0.pathExtension != "app" && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
    }

    private nonisolated static func modified(_ url: URL) -> Date? {
        // A URL keeps the values it read, and the folders' URLs are kept, so read the date afresh.
        var url = url
        url.removeAllCachedResourceValues()
        return try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}
