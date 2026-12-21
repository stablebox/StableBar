import AppKit
import Darwin
import Foundation
import UniformTypeIdentifiers

/// Watches macOS's screenshot folder with a kernel file-system event source (zero polling timers), running both open
/// and directory listing off the main actor so TCC prompts and iCloud Desktop bursts never block the bar.
@MainActor
final class DropShelfScreenshotWatcher {
    enum WatchErrorKind: Equatable {
        case permissionDenied
        case missingFolder
        case other
    }

    private struct FileIdentity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
    }

    var onScreenshot: (@MainActor (URL) -> Void)?
    /// Called once per denied folder when macOS denies access to the screenshot folder.
    var onAccessDenied: (@MainActor (URL) -> Void)?
    /// Called whenever `accessError` changes (set on failure, cleared once access succeeds or watcher stops).
    var onAccessChange: (@MainActor (String?) -> Void)?
    private(set) var accessError: String? {
        didSet {
            if oldValue != accessError { onAccessChange?(accessError) }
        }
    }

    var isWatching: Bool { source != nil }
    var currentInode: UInt64? { watchedIdentity?.inode }

    private var enabled = false
    private var explicitFolder: URL?
    private var source: (any DispatchSourceFileSystemObject)?
    private var watchedDirectory: URL?
    private var watchedIdentity: FileIdentity?
    /// Folder whose access was already denied, so retries don't repeat the denial toast.
    private var deniedDirectory: URL?
    private var knownFiles: Set<String> = []
    private var startTask: Task<Void, Never>?
    private var startToken: UUID?
    private var verifyTask: Task<Void, Never>?
    private var reopenTask: Task<Void, Never>?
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

    /// Re-checks Screenshot's "Save to" folder, verifies a live watch still points at the current inode, and silently
    /// retries if opening previously failed (for example after granting Files and Folders permission or recreating the folder).
    func refresh() {
        guard enabled else { return }
        let target = (explicitFolder ?? Self.screenshotFolder()).standardizedFileURL
        if watchedDirectory == target, startTask != nil {
            return
        }
        if watchedDirectory == target, source != nil {
            let expected = watchedIdentity
            verifyTask?.cancel()
            verifyTask = Task { [weak self] in
                let current = try? await BlockingWork.run { Self.fileIdentity(at: target) }
                guard !Task.isCancelled, let self, self.enabled, self.watchedDirectory == target else { return }
                if current == nil || current != expected {
                    self.reopen(target: target)
                }
            }
            return
        }
        if watchedDirectory != target {
            deniedDirectory = nil
        }
        reopen(target: target)
    }

    func stop() {
        enabled = false
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
            self.activationObserver = nil
        }
        stopWatcherOnly()
    }

    private func reopen(target: URL) {
        stopWatcherOnly()
        start(watching: target)
    }

    private func stopWatcherOnly() {
        startTask?.cancel()
        startTask = nil
        startToken = nil
        verifyTask?.cancel()
        verifyTask = nil
        reopenTask?.cancel()
        reopenTask = nil
        source?.cancel()
        source = nil
        watchedDirectory = nil
        watchedIdentity = nil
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
            let opened: Result<(fd: Int32, identity: FileIdentity?, initial: Set<String>), any Error> = await {
                do {
                    let result = try await BlockingWork.run { () -> (Int32, FileIdentity?, Set<String>) in
                        let fd = open(directory.path, O_EVTONLY)
                        guard fd >= 0 else {
                            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                        }
                        do {
                            let identity = Self.fileIdentity(fd: fd)
                            let initial = Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
                            return (fd, identity, initial)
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
                if case let .success((fd, _, _)) = opened { close(fd) }
                return
            }
            guard !Task.isCancelled, self.startToken == token, self.watchedDirectory == directory else {
                if case let .success((fd, _, _)) = opened { close(fd) }
                return
            }
            self.startTask = nil
            self.startToken = nil
            switch opened {
            case let .failure(error):
                self.handleOpenFailure(error, directory: directory)
            case let .success((fd, identity, initial)):
                self.deniedDirectory = nil
                self.accessError = nil
                self.watchedIdentity = identity
                self.knownFiles = initial
                self.source?.cancel()
                let fsSource = Self.makeFileSystemSource(fd: fd, queue: self.queue) { [weak self] replaced in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if replaced {
                            self.handleDirectoryReplaced()
                        } else {
                            self.scheduleDirectoryScan()
                        }
                    }
                }
                self.source = fsSource
                fsSource.resume()
            }
        }
    }

    private func handleOpenFailure(_ error: any Error, directory: URL) {
        switch Self.classifyError(error) {
        case .permissionDenied:
            reportAccessDenied(directory)
        case .missingFolder:
            source?.cancel()
            source = nil
            watchedIdentity = nil
            accessError = "Screenshot folder \"\(directory.lastPathComponent)\" wasn't found."
        case .other:
            source?.cancel()
            source = nil
            watchedIdentity = nil
            accessError = "Couldn't watch \(directory.lastPathComponent): \(errorMessage(error))"
        }
    }

    private func reportAccessDenied(_ directory: URL) {
        source?.cancel()
        source = nil
        watchedIdentity = nil
        let alreadyDenied = deniedDirectory == directory
        deniedDirectory = directory
        accessError = "Allow StableBar to access \(directory.lastPathComponent) in System Settings › Privacy & Security › Files and Folders."
        if !alreadyDenied {
            onAccessDenied?(directory)
        }
    }

    /// Tears down a stale descriptor when the watched folder is deleted or replaced and reopens the current target path.
    private func handleDirectoryReplaced() {
        guard enabled else { return }
        source?.cancel()
        source = nil
        watchedIdentity = nil
        reopenTask?.cancel()
        reopenTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self, self.enabled else { return }
            let target = (self.explicitFolder ?? Self.screenshotFolder()).standardizedFileURL
            self.reopen(target: target)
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
                switch Self.classifyError(error) {
                case .permissionDenied:
                    self.reportAccessDenied(directory)
                case .missingFolder:
                    self.handleDirectoryReplaced()
                case .other:
                    FileHandle.standardError.write(Data("Drop shelf: couldn't scan \(directory.lastPathComponent): \(errorMessage(error))\n".utf8))
                }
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

    nonisolated static func classifyError(_ error: any Error) -> WatchErrorKind {
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain {
            switch Int32(ns.code) {
            case EACCES, EPERM: return .permissionDenied
            case ENOENT, ENOTDIR: return .missingFolder
            default: return .other
            }
        }
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileReadNoPermissionError, NSFileWriteNoPermissionError:
                return .permissionDenied
            case NSFileReadNoSuchFileError, NSFileNoSuchFileError:
                return .missingFolder
            default: break
            }
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            return classifyError(underlying)
        }
        return .other
    }

    /// Constructs the kernel file-system event source off `@MainActor` so its event and cancel handlers don't inherit
    /// main-actor isolation checks when Dispatch invokes them on `queue`.
    private nonisolated static func makeFileSystemSource(
        fd: Int32,
        queue: DispatchQueue,
        onEvent: @escaping @Sendable (_ replaced: Bool) -> Void
    ) -> any DispatchSourceFileSystemObject {
        let fsSource = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .revoke],
            queue: queue
        )
        fsSource.setEventHandler { [weak fsSource] in
            let flags = fsSource?.data ?? []
            onEvent(!flags.intersection([.delete, .rename, .revoke]).isEmpty)
        }
        fsSource.setCancelHandler {
            close(fd)
        }
        return fsSource
    }

    private nonisolated static func fileIdentity(fd: Int32) -> FileIdentity? {
        var st = stat()
        guard fstat(fd, &st) == 0 else { return nil }
        return FileIdentity(device: st.st_dev, inode: st.st_ino)
    }

    private nonisolated static func fileIdentity(at directory: URL) -> FileIdentity? {
        var st = stat()
        guard stat(directory.path, &st) == 0 else { return nil }
        return FileIdentity(device: st.st_dev, inode: st.st_ino)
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
