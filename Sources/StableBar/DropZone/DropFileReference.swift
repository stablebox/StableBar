import Darwin
import Foundation

/// A file as it was when it was chosen for an action. The action can wait behind others, and meanwhile pinning or
/// renaming moves the file, or another file takes its path.
struct DropFileReference: Sendable {
    let url: URL
    private let identity: Identity?

    init(_ url: URL) {
        let volume = try? url.resourceValues(forKeys: [.volumeSupportsPersistentIDsKey])
        self.init(url, tracksByID: volume?.volumeSupportsPersistentIDs == true)
    }

    /// `tracksByID` is false on a volume whose file IDs can change while a file stays the same, such as exFAT.
    init(_ url: URL, tracksByID: Bool) {
        self.url = url
        identity = Identity(of: url, tracksByID: tracksByID)
    }

    /// Where the chosen file is now. Throws when it's gone, was trashed since, or another file took its place.
    func resolve() throws -> URL {
        switch identity {
        case let .tracked(id, volume):
            if FileID(of: url) == id { return url }
            if let moved = id.path(on: volume), FileID(of: moved) == id,
               !moved.pathComponents.contains(where: { $0 == ".Trash" || $0 == ".Trashes" }) {
                return moved
            }
        case let .untracked(state):
            if FileState(of: url) == state { return url }
        case nil:
            break
        }
        throw CommandFailure(message: "\(url.lastPathComponent) was moved, changed or deleted before its turn.")
    }

    private enum Identity: Sendable {
        case tracked(FileID, volume: fsid_t)
        /// The file can't be followed, only compared with how it was.
        case untracked(FileState)

        init?(of url: URL, tracksByID: Bool) {
            // `statfs` follows a symbolic link, which can lead to another volume, so ask about the folder it's in.
            var information = statfs()
            if tracksByID, let id = FileID(of: url), statfs(url.deletingLastPathComponent().path, &information) == 0 {
                self = .tracked(id, volume: information.f_fsid)
            } else if let state = FileState(of: url) {
                self = .untracked(state)
            } else {
                return nil
            }
        }
    }

    private struct FileState: Equatable, Sendable {
        let created: Date
        let modified: Date
        let size: off_t

        init?(of url: URL) {
            guard let information = fileInformation(url) else { return nil }
            created = Date(information.st_birthtimespec)
            modified = Date(information.st_mtimespec)
            size = information.st_size
        }
    }
}

extension [DropFileReference] {
    func resolved() throws -> [URL] { try map { try $0.resolve() } }
}

/// Tells a file apart from any other, whatever its name; a symbolic link is itself, not what it points to.
struct FileID: Equatable, Sendable {
    let volume: dev_t
    let number: UInt64

    init?(of url: URL) {
        guard let information = fileInformation(url) else { return nil }
        volume = information.st_dev
        number = information.st_ino
    }

    fileprivate func path(on volume: fsid_t) -> URL? {
        var volume = volume
        var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        let length = path.withUnsafeMutableBytes {
            fsgetpath($0.bindMemory(to: CChar.self).baseAddress, $0.count, &volume, number)
        }
        guard length > 0 else { return nil }
        return URL(filePath: String(decoding: path.prefix { $0 != 0 }, as: UTF8.self)).standardizedFileURL
    }
}

private func fileInformation(_ url: URL) -> stat? {
    var information = stat()
    return lstat(url.path, &information) == 0 ? information : nil
}

private extension Date {
    init(_ time: timespec) {
        self.init(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1_000_000_000)
    }
}
