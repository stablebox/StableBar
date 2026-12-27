import CryptoKit
import Foundation
import os

/// The folder where one bar's scripts and providers keep what they save between runs, given to them as
/// `STABLEBAR_STATE_DIR`. It stays on this Mac: Sync with iCloud shares the configuration folder, and Macs that rewrite
/// the same file there leave iCloud Drive's conflict copies.
struct ScriptStateFolder: Sendable {
    static let root = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Application Support/StableBar/State", directoryHint: .isDirectory)

    static let logger = Logger(subsystem: "org.stablebar.app", category: "scripts")

    let url: URL

    init(url: URL) { self.url = url }

    /// The folder of the bar started with the configuration file `configuration`, so bars opened with other `--config`
    /// files keep theirs apart, and a screen setup's own bar shares its main bar's.
    init(configuration: URL, root: URL = Self.root) {
        url = root.appending(path: configurationKey(configuration), directoryHint: .isDirectory)
    }

    /// Creates the folder, readable only by its user, unless it's there already.
    func create() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    /// The folder that the described widget `id` has to itself, beside this one, so deleting the widget can delete it.
    func folder(ofDescribed id: String) -> ScriptStateFolder {
        ScriptStateFolder(url: url.deletingLastPathComponent().appending(path: "\(url.lastPathComponent)-\(id)", directoryHint: .isDirectory))
    }

    func remove() throws {
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}

/// A name for the configuration file `url` that stays the same however the file is reached, such as through the link
/// Sync with iCloud leaves at `~/.config/stablebar`, and before the first launch creates it.
func configurationKey(_ url: URL) -> String {
    let path = resolvingSymlinks(url).standardizedFileURL.path
    return SHA256.hash(data: Data(path.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
}
