import Foundation
import UniformTypeIdentifiers

/// What a drag carries, as the drop zone's targets use it: files, web links, text, or an image that isn't a file yet,
/// such as one dragged from a browser.
struct DropPayload: Equatable, Sendable {
    var files: [URL] = []
    var links: [URL] = []
    var text: String?
    /// PNG or TIFF data, when the image has no file.
    var imageData: Data?

    var isEmpty: Bool { files.isEmpty && links.isEmpty && text == nil && imageData == nil }

    var imageFiles: [URL] { files.filter { Self.type(of: $0)?.conforms(to: .image) == true } }

    /// The dropped text and links, one per line, for `copy` and a script's `STABLEBAR_DROP_TEXT`.
    var textLines: String? {
        let lines = links.map(\.absoluteString) + (text.map { [$0] } ?? [])
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    static func type(of file: URL) -> UTType? {
        UTType(filenameExtension: file.pathExtension.lowercased())
    }

    /// Whether `target` can take this drop, so the overlay dims the slots that can't.
    func accepts(_ target: DropTarget) -> Bool {
        switch target {
        case .builtIn(.shelf), .builtIn(.copy): !isEmpty
        case .builtIn(.image): !imageFiles.isEmpty || imageData != nil
        case .builtIn(.share): !isEmpty
        case .builtIn(.airDrop): !files.isEmpty || !links.isEmpty || imageData != nil
        // A script gets paths and text, so an image with no file has nothing to give it.
        case let .script(script): !matching(script).isEmpty || (script.types.isEmpty && script.extensions.isEmpty && textLines != nil)
        }
    }

    /// The files a script takes: those of its types or extensions, or every file when it names neither.
    func matching(_ script: DropScript) -> [URL] {
        guard !script.types.isEmpty || !script.extensions.isEmpty else { return files }
        let types = script.types.compactMap { UTType($0) }
        return files.filter { file in
            script.extensions.contains(file.pathExtension.lowercased())
                || Self.type(of: file).map { type in types.contains { type.conforms(to: $0) } } == true
        }
    }
}

/// Where the image target writes: beside the original with a suffix, numbered when that name is taken.
enum DropImageNaming {
    static func output(for source: URL, format: DropImageSettings.Format, exists: (URL) -> Bool) -> URL {
        let folder = source.deletingLastPathComponent()
        let name = source.deletingPathExtension().lastPathComponent
        var candidate = folder.appending(path: "\(name) optimized.\(format.fileExtension)")
        var number = 2
        while exists(candidate) {
            candidate = folder.appending(path: "\(name) optimized \(number).\(format.fileExtension)")
            number += 1
        }
        return candidate
    }

    /// The size an image of `size` shrinks to so its longest side is at most `maxSize`.
    static func fitted(_ size: CGSize, maxSize: Int?) -> CGSize {
        guard let maxSize, max(size.width, size.height) > CGFloat(maxSize), size.width > 0, size.height > 0 else { return size }
        let scale = CGFloat(maxSize) / max(size.width, size.height)
        return CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }
}
