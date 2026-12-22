import AppKit
import ImageIO

/// What the drop zone's built-in targets and scripts do with a drop.
@MainActor
enum DropPipes {
    /// Puts the files' paths, one per line, or the text and links on the clipboard.
    static func copy(_ payload: DropPayload) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if !payload.files.isEmpty {
            pasteboard.setString(payload.files.map(\.path).joined(separator: "\n"), forType: .string)
        } else if let text = payload.textLines {
            pasteboard.setString(text, forType: .string)
        } else if let data = payload.imageData {
            if let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) {
                pasteboard.setData(png, forType: .png)
            } else {
                pasteboard.setData(data, forType: .tiff)
            }
        }
    }

    /// Converts each image beside its original, or into `folder` when it has no file or its own folder is read-only.
    /// It goes on past an image that fails, and returns the new files with the failures.
    static func convertImages(_ payload: DropPayload, settings: DropImageSettings,
                              folder: URL) async throws -> (outputs: [URL], failures: [any Error]) {
        guard DropImageConverter.canWrite(settings.format) else {
            throw CommandFailure(message: "This Mac can't write \(settings.format.rawValue.uppercased()) images.")
        }
        var outputs: [URL] = []
        var failures: [any Error] = []
        for file in payload.imageFiles {
            let writable = FileManager.default.isWritableFile(atPath: file.deletingLastPathComponent().path)
            let source = writable ? file : folder.appending(path: file.lastPathComponent)
            do {
                let output = try await BlockingWork.run {
                    try DropImageConverter.write(beside: source, format: settings.format) {
                        try DropImageConverter.convert(file, to: $0, settings: settings)
                    }
                }
                outputs.append(output)
            } catch {
                failures.append(error)
            }
        }
        if payload.imageFiles.isEmpty, let data = payload.imageData {
            let output = try await BlockingWork.run {
                try DropImageConverter.write(beside: folder.appending(path: "Image.png"), format: settings.format) {
                    try DropImageConverter.convert(data, to: $0, settings: settings)
                }
            }
            outputs.append(output)
        }
        return (outputs, failures)
    }

    static func shareItems(_ payload: DropPayload) -> [Any] {
        payload.files.map { $0 as NSURL } + payload.links.map { $0 as NSURL } + (payload.text.map { [$0 as NSString] } ?? [])
            + (payload.files.isEmpty ? payload.imageData.flatMap(NSImage.init(data:)).map { [$0] } ?? [] : [])
    }

    static func airDrop(_ payload: DropPayload) -> Bool {
        let items = shareItems(payload)
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: items) else { return false }
        service.perform(withItems: items)
        return true
    }

    /// Runs `script` with the matching files as its arguments, so paths with spaces or quotes stay whole.
    static func run(_ script: DropScript, payload: DropPayload) async throws {
        let files = payload.matching(script)
        var environment = ["STABLEBAR_DROP_FILES": files.map(\.path).joined(separator: "\n")]
        if let text = payload.textLines { environment["STABLEBAR_DROP_TEXT"] = text }
        _ = try await runCommand("/bin/sh", arguments: ["-c", script.command, "stablebar-drop"] + files.map(\.path), timeout: 300,
                                 environment: environment)
    }

    /// Runs a script chosen on the shelf, which may have waited its turn: only while it's still one of `targets`, as it
    /// was when it was chosen, and on the very `files` chosen for it.
    static func runWhenDue(_ script: DropScript, payload: DropPayload, files: [DropFileReference], targets: [DropTarget]) async throws {
        guard targets.contains(.script(script)) else {
            throw CommandFailure(message: "\(script.title) was changed or removed before its turn.")
        }
        var payload = payload
        payload.files = try files.resolved()
        let matching = payload.matching(script)
        if let other = payload.files.first(where: { !matching.contains($0) }) {
            throw CommandFailure(message: "\(script.title) doesn't take \(other.lastPathComponent).")
        }
        try await run(script, payload: payload)
    }
}

/// Converts images with ImageIO: it decodes the image with its orientation applied, shrinks it, and writes it in the
/// chosen format with none of the original's metadata, such as EXIF and GPS.
enum DropImageConverter {
    static func canWrite(_ format: DropImageSettings.Format) -> Bool {
        (CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []).contains(format.typeIdentifier)
    }

    /// Has `write` make a hidden file beside `source`, then moves it to the first free *name optimized* name. The move
    /// fails rather than replace a file that appeared after the name was picked, and the next free name is tried.
    static func write(beside source: URL, format: DropImageSettings.Format, _ write: (URL) throws -> Void) throws -> URL {
        let folder = source.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temporary = folder.appending(path: ".\(UUID().uuidString).\(format.fileExtension)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try write(temporary)
        var taken: Set<URL> = []
        while true {
            let output = DropImageNaming.output(for: source, format: format) {
                taken.contains($0) || FileManager.default.fileExists(atPath: $0.path)
            }
            do {
                try FileManager.default.moveItem(at: temporary, to: output)
                return output
            } catch CocoaError.fileWriteFileExists {
                taken.insert(output)
            }
        }
    }

    static func convert(_ file: URL, to output: URL, settings: DropImageSettings) throws {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { throw CommandFailure(message: "\(file.lastPathComponent) isn't an image.") }
        try convert(source, to: output, settings: settings)
    }

    static func convert(_ data: Data, to output: URL, settings: DropImageSettings) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw CommandFailure(message: "The dropped image can't be read.") }
        try convert(source, to: output, settings: settings)
    }

    private static func convert(_ source: CGImageSource, to output: URL, settings: DropImageSettings) throws {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let size = CGSize(width: properties[kCGImagePropertyPixelWidth] as? Int ?? 0, height: properties[kCGImagePropertyPixelHeight] as? Int ?? 0)
        let fitted = DropImageNaming.fitted(size, maxSize: settings.maxSize)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(Int(max(fitted.width, fitted.height)), 1),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let destination = CGImageDestinationCreateWithURL(output as CFURL, settings.format.typeIdentifier as CFString, 1, nil) else {
            throw CommandFailure(message: "The image can't be converted to \(settings.format.rawValue.uppercased()).")
        }
        // Only the compression goes in, so none of the source's metadata reaches the new file.
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: settings.quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CommandFailure(message: "The converted image couldn't be written.") }
    }
}
