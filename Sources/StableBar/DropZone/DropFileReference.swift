import Darwin
import Foundation

/// A file as it was when it was chosen for an action. The action can wait behind others, and meanwhile pinning or
/// renaming moves the file, or another file takes its path.
struct DropFileReference: Sendable {
    let url: URL
    private let identity: Identity?

    init(_ url: URL) {
        self.url = url
        identity = Identity(of: url)
    }

    /// Where the chosen file is now. Throws when it's gone, in the Trash, or another file took its place.
    func resolve() throws -> URL {
        if let identity {
            if FileID(of: url) == identity.id { return url }
            if let moved = identity.currentURL, FileID(of: moved) == identity.id,
               !moved.pathComponents.contains(where: { $0 == ".Trash" || $0 == ".Trashes" }) {
                return moved
            }
        } else if FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        throw CommandFailure(message: "\(url.lastPathComponent) was deleted or replaced before its turn.")
    }

    private struct Identity: Sendable {
        let id: FileID
        private let volume: fsid_t

        /// Nil on a volume whose file IDs can change while a file stays the same, such as exFAT.
        init?(of url: URL) {
            guard let id = FileID(of: url),
                  (try? url.resourceValues(forKeys: [.volumeSupportsPersistentIDsKey]))?.volumeSupportsPersistentIDs == true else { return nil }
            // `statfs` follows a symbolic link, which can lead to another volume, so ask about the folder it's in.
            var information = statfs()
            guard statfs(url.deletingLastPathComponent().path, &information) == 0 else { return nil }
            self.id = id
            volume = information.f_fsid
        }

        var currentURL: URL? {
            var volume = volume
            var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
            let length = path.withUnsafeMutableBytes {
                fsgetpath($0.bindMemory(to: CChar.self).baseAddress, $0.count, &volume, id.number)
            }
            guard length > 0 else { return nil }
            return URL(filePath: String(decoding: path.prefix { $0 != 0 }, as: UTF8.self)).standardizedFileURL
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
        var information = stat()
        guard lstat(url.path, &information) == 0 else { return nil }
        volume = information.st_dev
        number = information.st_ino
    }
}
