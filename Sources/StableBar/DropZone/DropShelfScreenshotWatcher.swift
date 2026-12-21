import AppKit
import Darwin
import Foundation
import UniformTypeIdentifiers

/// Watches macOS's screenshot folder with a kernel file-system event source (zero polling timers), running both open
/// and directory listing off the main actor so TCC prompts and iCloud Desktop bursts never block the bar.
@MainActor
final class DropShelfScreenshotWatcher {
    var onScreenshot: (@MainActor (URL) -> Void)?
    /// Called once per denied folder when macOS denies access to the screenshot folder.
    var onAccessDenied: (@MainActor (URL) -> Void)?
    /// Called whenever `accessError` changes (set on denial, cleared once access succeeds or watcher stops).
    var onAccessChange: (@MainActor (String?) -> Void)?
    private(set) var accessError: String? {
        didSet {
            if oldValue != accessError { onAccessChange?(accessError) }
        }
    }

    private var enabled = false
    private var explicitFolder: URL?
    private var source: (any DispatchSourceFileSystemObject)?
    private var watchedDirectory: URL?
    /// Folder whose access was already denied, so retries don't repeat the denial toast.
    private var deniedDirectory: URL?
    private var knownFiles: Set<String> = []
    private var startTask: Task<Void, Never>?
    private var startToken: UUID?
    private var debounceTask: Task<Void, Never>?
    private var pendingTasks: [String: Task<Void, Never>] = [:]
    private var activationObserver: Any?
    private let queue = DispatchQueue(label: "com.stablebar.shelf.screenshots", qos: .utility)

    /// The folder macOS currently writes screenshots to (`com.apple.screencapture` `location`, defaulting to Desktop).
    static func screenshotFolder() -> URL {
        if let raw = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"),
           !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let expanded = (raw as NSString).expandingTildeInPath
            let url = URL(filePath: expanded, directoryHint: .isDirectory)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                return url
            }
        }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: "Desktop", directoryHint: .isDirectory)
    }

    func setEnabled(_ enabled: Bool, folder: URL? = nil) {
        self.enabled = enabled
        explicitFolder = folder
        if !enabled {
            accessError = nil
            deniedDirectory = nil
            stop()
            return
        }
        installActivationObserverIfNeeded()
        let target = (folder ?? Self.screenshotFolder()).standardizedFileURL
        if watchedDirectory == target, (source != nil || startTask != nil || deniedDirectory == target) {
            return
        }
        deniedDirectory = nil
        stopWatcherOnly()
        start(watching: target)
    }

    /// Re-checks Screenshot's "Save to" folder and silently retries if access was previously denied (for example,
    /// after the user grants Files and Folders permission in System Settings).
    func refresh() {
        guard enabled else { return }
        let target = (explicitFolder ?? Self.screenshotFolder()).standardizedFileURL
        if watchedDirectory == target, source != nil || startTask != nil {
            return
        }
        if watchedDirectory != target {
            deniedDirectory = nil
        }
        stopWatcherOnly()
        start(watching: target)
    }

    func stop() {
        enabled = false
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
            self.activationObserver = nil
        }
        stopWatcherOnly()
    }

    private func stopWatcherOnly() {
        startTask?.cancel()
        startTask = nil
        startToken = nil
        source?.cancel()
        source = nil
        watchedDirectory = nil
        knownFiles = []
        debounceTask?.cancel()
        debounceTask = nil
        pendingTasks.values.forEach { $0.cancel() }
        pendingTasks = [:]
    }

    private func installActivationObserverIfNeeded() {
        guard activationObserver == nil, NSApp != nil else { return }
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    private func start(watching directory: URL) {
        watchedDirectory = directory
        let token = UUID()
        startToken = token
        // Open and list off the main actor so macOS's Files and Folders prompt and Desktop reads never stall the bar.
        startTask = Task { [weak self] in
            let opened: Result<(fd: Int32, initial: Set<String>), any Error> = await {
                do {
                    let result = try await BlockingWork.run { () -> (Int32, Set<String>) in
                        let fd = open(directory.path, O_EVTONLY)
                        guard fd >= 0 else {
                            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                        }
                        do {
                            let initial = Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
                            return (fd, initial)
                        } catch {
                            close(fd)
                            throw error
                        }
                    }
                    return .success(result)
                } catch {
                    return .failure(error)
                }
            }()
            guard let self else {
                if case let .success((fd, _)) = opened { close(fd) }
                return
            }
            guard !Task.isCancelled, self.startToken == token, self.watchedDirectory == directory else {
                if case let .success((fd, _)) = opened { close(fd) }
                return
            }
            self.startTask = nil
            self.startToken = nil
            switch opened {
            case .failure:
                self.reportAccessDenied(directory)
            case let .success((fd, initial)):
                self.deniedDirectory = nil
                self.accessError = nil
                self.knownFiles = initial
                self.source?.cancel()
                let fsSource = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: self.queue)
                fsSource.setEventHandler { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.scheduleDirectoryScan()
                    }
                }
                fsSource.setCancelHandler {
                    close(fd)
                }
                self.source = fsSource
                fsSource.resume()
            }
        }
    }

    private func reportAccessDenied(_ directory: URL) {
        source?.cancel()
        source = nil
        let alreadyDenied = deniedDirectory == directory
        deniedDirectory = directory
        accessError = "Allow StableBar to access \(directory.lastPathComponent) in System Settings › Privacy & Security › Files and Folders."
        if !alreadyDenied {
            onAccessDenied?(directory)
        }
    }

    /// Coalesces bursts of writes (such as iCloud Drive syncing Desktop) and lists the directory off the main actor.
    private func scheduleDirectoryScan() {
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self, let directory = self.watchedDirectory else { return }
            let current: Set<String>
            do {
                current = try await BlockingWork.run {
                    Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
                }
            } catch {
                guard !Task.isCancelled, self.watchedDirectory == directory else { return }
                self.reportAccessDenied(directory)
                return
            }
            guard !Task.isCancelled, self.watchedDirectory == directory else { return }
            let added = current.subtracting(self.knownFiles)
            self.knownFiles = current
            for name in added {
                guard !name.hasPrefix("."), self.pendingTasks[name] == nil else { continue }
                let url = directory.appending(path: name)
                guard Self.isCandidateImage(url) else { continue }
                self.pendingTasks[name] = Task { [weak self] in
                    // macOS creates the file and finishes writing its pixels and screen-capture xattr shortly after.
                    try? await Task.sleep(for: .milliseconds(300))
                    guard !Task.isCancelled, let self else { return }
                    self.pendingTasks.removeValue(forKey: name)
                    let accepted = (try? await BlockingWork.run {
                        Self.isScreenshotFile(url)
                    }) ?? false
                    guard accepted, !Task.isCancelled else { return }
                    self.onScreenshot?(url)
                }
            }
        }
    }

    private static func isCandidateImage(_ url: URL) -> Bool {
        DropPayload.type(of: url)?.conforms(to: .image) == true
    }

    /// Requires a recent creation date (so renaming or moving an old screenshot never retriggers) along with either
    /// macOS's `kMDItemIsScreenCapture` extended attribute or a standard screenshot filename.
    nonisolated static func isScreenshotFile(_ url: URL, now: Date = Date()) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path),
              let created = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate),
              abs(now.timeIntervalSince(created)) < 30 else { return false }
        let size = getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0)
        if size > 0 { return true }
        let name = url.lastPathComponent.lowercased()
        return name.hasPrefix("screenshot ") || name.hasPrefix("screen shot ")
            || name.hasPrefix("capture d") || name.hasPrefix("bildschirmfoto ")
    }
}
