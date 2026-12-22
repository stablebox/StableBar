import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The Store's pictures on disk, so it opens with all of them and downloads no package to draw one again. Each file is named
/// after everything its picture was drawn from, so none is ever out of date.
struct StorePictureFiles: Sendable {
    static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "StableBar/store-pictures")
    /// Room for every item in a handful of looks.
    private static let limit = 600

    private struct File: Codable {
        struct Part: Codable {
            let size: CGSize
            let png: Data
        }

        let tile: Part?
        let popup: Part?

        var size: StorePictureSize { StorePictureSize(tile: tile?.size, popup: popup?.size) }
    }

    let folder: URL

    static func name(of parts: [String]) -> String {
        SHA256.hash(data: Data(parts.joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The sizes of those of these pictures there are.
    func sizes(of names: [String]) -> [String: StorePictureSize] {
        var sizes: [String: StorePictureSize] = [:]
        for name in names {
            guard let file = try? file(name) else { continue }
            sizes[name] = file.size
            // The ones used last are kept longest.
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: folder.appending(path: name).path)
        }
        return sizes
    }

    func images(_ name: String) throws -> StorePictures.Images {
        let file = try file(name)
        return StorePictures.Images(size: file.size, tile: try file.tile.map(image), popup: try file.popup.map(image))
    }

    func save(_ images: StorePictures.Images, as name: String) throws {
        let file = File(tile: try part(images.tile, size: images.size.tile), popup: try part(images.popup, size: images.size.popup))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(file).write(to: folder.appending(path: name), options: .atomic)
        try removeOldest()
    }

    private func removeOldest() throws {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
        guard files.count > Self.limit else { return }
        let dated = try files.map { (file: $0, date: try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!) }
        for (file, _) in dated.sorted(by: { $0.date > $1.date }).dropFirst(Self.limit) { try FileManager.default.removeItem(at: file) }
    }

    private func file(_ name: String) throws -> File {
        try PropertyListDecoder().decode(File.self, from: Data(contentsOf: folder.appending(path: name)))
    }

    /// Decoded now, off the main thread, rather than when it's first drawn.
    private func image(_ part: File.Part) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(part.png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { throw CocoaError(.fileReadCorruptFile) }
        return image
    }

    private func part(_ image: CGImage?, size: CGSize?) throws -> File.Part? {
        guard let image, let size else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return File.Part(size: size, png: data as Data)
    }
}
