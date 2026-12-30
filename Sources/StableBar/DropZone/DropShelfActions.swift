import AppKit
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Darwin
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

/// Result of running a shelf or drop-zone transform.
struct ShelfActionOutput: Sendable {
    var items: [ShelfItem]
    var ownedFiles: Set<URL>
    var toastTitle: String?
    var toastDetail: String?
    var toastSymbol: String
    /// The action had nothing to improve: `items` holds the original file, not a copy of it.
    var keptOriginal: Bool

    init(items: [ShelfItem] = [], ownedFiles: Set<URL> = [], toastTitle: String? = nil,
         toastDetail: String? = nil, toastSymbol: String = "checkmark.circle.fill", keptOriginal: Bool = false) {
        self.items = items
        self.ownedFiles = ownedFiles
        self.toastTitle = toastTitle
        self.toastDetail = toastDetail
        self.toastSymbol = toastSymbol
        self.keptOriginal = keptOriginal
    }
}

/// Native macOS 14+ file and media transformations for the shelf and drop zone, running off the main actor.
enum DropShelfActions {
    private static let sharedCIContext = CIContext(options: [.useSoftwareRenderer: false])

    // MARK: Formatting and file helpers

    static func formatBytes(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file))
    }

    static func fileSize(of url: URL) -> Int64? {
        // Asked about a symbolic link, macOS gives the size of the link itself.
        let file = url.resolvingSymlinksInPath()
        guard let values = try? file.resourceValues(forKeys: [.fileSizeKey]), let size = values.fileSize else { return nil }
        return Int64(size)
    }

    /// Computes a short savings badge (`-78%`) and `before → after` detail when `after` is smaller than `before`.
    static func sizeSummary(before: Int64?, after: Int64?, fallbackBadge: String? = nil) -> (badge: String?, detail: String?) {
        guard let after, after > 0 else { return (fallbackBadge, nil) }
        if let before, before > 0, after < before {
            let saved = Int(((Double(before - after) / Double(before)) * 100).rounded())
            let badge = saved > 0 ? "-\(saved)%" : fallbackBadge
            return (badge, "\(formatBytes(before)) → \(formatBytes(after))")
        }
        return (fallbackBadge, formatBytes(after))
    }

    /// The largest share of the original's size a smaller copy may have: saving less than 5% isn't worth a second file.
    static let largestCopyShare = 0.95

    /// Whether a copy is clearly smaller than its original. One that can't be measured isn't worth keeping either.
    static func isWorthKeeping(copySize: Int64?, originalSize: Int64?) -> Bool {
        guard let copySize, let originalSize else { return false }
        return Double(copySize) <= Double(originalSize) * largestCopyShare
    }

    /// What an action returns when it can't make `file` smaller: the original itself, left out of `ownedFiles` because
    /// the shelf deletes the files it owns.
    static func alreadyCompact(_ file: URL, kind: String, symbol: String) -> ShelfActionOutput {
        let size = fileSize(of: file).map(formatBytes)
        let item = ShelfItem(.file(file), detail: [size, "already compact"].compactMap(\.self).joined(separator: " · "))
        return ShelfActionOutput(items: [item], toastTitle: "\(kind) already compact",
                                 toastDetail: [size, "kept the original"].compactMap(\.self).joined(separator: " · "),
                                 toastSymbol: symbol, keptOriginal: true)
    }

    /// Writes atomically into `folder` under the first free `<stem><suffix>.<ext>` name without overwriting anything.
    static func writeUnique(in folder: URL, stem: String, suffix: String = "", extension ext: String,
                            _ write: (URL) throws -> Void) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let cleanStem = sanitizedStem(stem)
        let tempExt = ext.isEmpty ? "tmp" : ext
        let temporary = folder.appending(path: ".\(UUID().uuidString).\(tempExt)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try write(temporary)
        return try moveToUnique(temporary, in: folder, stem: cleanStem, suffix: suffix, extension: ext)
    }

    /// Reserves a unique temporary file path in `folder` for async writers such as `AVAssetExportSession`, then moves it
    /// to the first free final name.
    static func writeUniqueAsync(in folder: URL, stem: String, suffix: String = "", extension ext: String,
                                 _ write: (URL) async throws -> Void) async throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let cleanStem = sanitizedStem(stem)
        let tempExt = ext.isEmpty ? "tmp" : ext
        let temporary = folder.appending(path: ".\(UUID().uuidString).\(tempExt)")
        do {
            try await write(temporary)
            return try moveToUnique(temporary, in: folder, stem: cleanStem, suffix: suffix, extension: ext)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    private static func moveToUnique(_ temporary: URL, in folder: URL, stem: String, suffix: String, extension ext: String) throws -> URL {
        let base = suffix.isEmpty ? stem : "\(stem) \(suffix)"
        var number = 1
        while true {
            let name = number == 1 ? base : "\(base) \(number)"
            let filename = ext.isEmpty ? name : "\(name).\(ext)"
            let destination = folder.appending(path: filename)
            do {
                try FileManager.default.moveItem(at: temporary, to: destination)
                return destination
            } catch CocoaError.fileWriteFileExists {
                number += 1
            }
        }
    }

    static func sanitizedStem(_ raw: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let limited = String(cleaned.prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return limited.isEmpty ? "Shelf Item" : limited
    }

    /// Copies a transformed shelf file beside its original `source` without overwriting any existing file.
    static func saveBesideOriginal(file: URL, source: URL) async throws -> URL {
        try await BlockingWork.run {
            let folder = source.deletingLastPathComponent()
            guard FileManager.default.isWritableFile(atPath: folder.path) else {
                throw CommandFailure(message: "Can't write to \(folder.lastPathComponent).")
            }
            let stem = file.deletingPathExtension().lastPathComponent
            let ext = file.pathExtension
            return try writeUnique(in: folder, stem: stem, extension: ext) { temporary in
                try FileManager.default.copyItem(at: file, to: temporary)
            }
        }
    }

    /// Renames a shelf-owned file in place without allowing path traversal or clobbering another file.
    static func renameOwnedFile(_ file: URL, to proposedName: String) async throws -> URL {
        let trimmed = proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.contains(":"), trimmed != ".", trimmed != ".." else {
            throw CommandFailure(message: "Choose a valid file name.")
        }
        return try await BlockingWork.run {
            let folder = file.deletingLastPathComponent()
            let existingExt = file.pathExtension
            let proposedExt = URL(filePath: trimmed).pathExtension
            let keepsTypedExtension = !proposedExt.isEmpty && (
                proposedExt.caseInsensitiveCompare(existingExt) == .orderedSame
                || UTType(filenameExtension: proposedExt)?.isDynamic == false
            )
            let finalName = (!existingExt.isEmpty && !keepsTypedExtension) ? "\(trimmed).\(existingExt)" : trimmed
            let destination = folder.appending(path: finalName)
            guard destination.standardizedFileURL != file.standardizedFileURL else { return file }
            if let taken = FileID(of: destination), taken != FileID(of: file) {
                throw CommandFailure(message: "\(finalName) already exists.")
            }
            try FileManager.default.moveItem(at: file, to: destination)
            return destination
        }
    }

    // MARK: Images

    /// Isolates the foreground subject of an image file using Vision and writes a transparent PNG into `folder`.
    static func removeBackground(file: URL, into folder: URL) async throws -> ShelfActionOutput {
        let output = try await BlockingWork.run {
            let handler = VNImageRequestHandler(url: file, options: [:])
            let stem = file.deletingPathExtension().lastPathComponent
            return try renderForegroundMask(handler: handler, stem: stem, into: folder)
        }
        let size = fileSize(of: output).map(formatBytes)
        let item = ShelfItem(.file(output), badge: "No BG", detail: size, sourceURL: file)
        return ShelfActionOutput(items: [item], ownedFiles: [output.standardizedFileURL],
                                 toastTitle: "Removed background", toastDetail: output.lastPathComponent,
                                 toastSymbol: "wand.and.stars")
    }

    /// Isolates the foreground subject from raw image data (such as a browser drag).
    static func removeBackground(data: Data, stem: String = "Image", into folder: URL) async throws -> ShelfActionOutput {
        let output = try await BlockingWork.run {
            let handler = VNImageRequestHandler(data: data, options: [:])
            return try renderForegroundMask(handler: handler, stem: stem, into: folder)
        }
        let size = fileSize(of: output).map(formatBytes)
        let item = ShelfItem(.file(output), badge: "No BG", detail: size)
        return ShelfActionOutput(items: [item], ownedFiles: [output.standardizedFileURL],
                                 toastTitle: "Removed background", toastDetail: output.lastPathComponent,
                                 toastSymbol: "wand.and.stars")
    }

    private static func renderForegroundMask(handler: VNImageRequestHandler, stem: String, into folder: URL) throws -> URL {
        let request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        guard let result = request.results?.first, !result.allInstances.isEmpty else {
            throw CommandFailure(message: "No foreground subject was found in \(stem).")
        }
        let maskedBuffer = try result.generateMaskedImage(ofInstances: result.allInstances,
                                                          from: handler,
                                                          croppedToInstancesExtent: false)
        let ciImage = CIImage(cvPixelBuffer: maskedBuffer)
        guard let cgImage = sharedCIContext.createCGImage(ciImage, from: ciImage.extent) else {
            throw CommandFailure(message: "Couldn't render the cutout for \(stem).")
        }
        return try writeUnique(in: folder, stem: stem, suffix: "no-bg", extension: "png") { destination in
            guard let writer = CGImageDestinationCreateWithURL(destination as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                throw CommandFailure(message: "Couldn't write PNG cutout.")
            }
            CGImageDestinationAddImage(writer, cgImage, nil)
            guard CGImageDestinationFinalize(writer) else {
                throw CommandFailure(message: "Couldn't finalize PNG cutout.")
            }
        }
    }

    /// Converts, resizes, or strips metadata from an image file and writes the result into `folder`.
    static func convertImage(file: URL, format: DropImageSettings.Format, quality: Double = 0.82,
                             maxSize: Int? = nil, scale: Double? = nil, into folder: URL) async throws -> ShelfActionOutput {
        guard DropImageConverter.canWrite(format) else {
            throw CommandFailure(message: "This Mac can't write \(format.displayName) images.")
        }
        let beforeSize = fileSize(of: file)
        let output = try await BlockingWork.run {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else {
                throw CommandFailure(message: "\(file.lastPathComponent) isn't an image.")
            }
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
            let width = props[kCGImagePropertyPixelWidth] as? Int ?? 0
            let height = props[kCGImagePropertyPixelHeight] as? Int ?? 0
            let longest = max(width, height)
            let effectiveMax: Int
            if let scale, scale > 0, scale < 1, longest > 0 {
                effectiveMax = max(Int((Double(longest) * scale).rounded()), 16)
            } else if let maxSize {
                let fitted = DropImageNaming.fitted(CGSize(width: width, height: height), maxSize: maxSize)
                effectiveMax = max(Int(max(fitted.width, fitted.height)), 1)
            } else {
                effectiveMax = max(longest, 1)
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: effectiveMax,
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw CommandFailure(message: "Couldn't decode \(file.lastPathComponent).")
            }
            let suffix: String = if let scale {
                "\(Int(scale * 100))%"
            } else if let maxSize {
                "\(maxSize)px"
            } else {
                format.rawValue
            }
            return try writeUnique(in: folder, stem: file.deletingPathExtension().lastPathComponent,
                                   suffix: suffix, extension: format.fileExtension) { destination in
                guard let writer = CGImageDestinationCreateWithURL(destination as CFURL, format.typeIdentifier as CFString, 1, nil) else {
                    throw CommandFailure(message: "Couldn't create \(format.displayName) output.")
                }
                CGImageDestinationAddImage(writer, cgImage, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
                guard CGImageDestinationFinalize(writer) else {
                    throw CommandFailure(message: "Couldn't write \(format.displayName) image.")
                }
            }
        }
        let afterSize = fileSize(of: output)
        let summary = sizeSummary(before: beforeSize, after: afterSize, fallbackBadge: format.displayName)
        let item = ShelfItem(.file(output), badge: summary.badge, detail: summary.detail, sourceURL: file)
        return ShelfActionOutput(items: [item], ownedFiles: [output.standardizedFileURL],
                                 toastTitle: "Saved as \(format.displayName)", toastDetail: summary.detail,
                                 toastSymbol: "photo.badge.arrow.down")
    }

    /// Rewrites an image in its original format (falling back to PNG) without EXIF, GPS, or camera metadata.
    static func stripImageMetadata(file: URL, into folder: URL) async throws -> ShelfActionOutput {
        let format = preferredWritableFormat(for: file)
        let beforeSize = fileSize(of: file)
        let output = try await BlockingWork.run {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else {
                throw CommandFailure(message: "\(file.lastPathComponent) isn't an image.")
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw CommandFailure(message: "Couldn't decode \(file.lastPathComponent).")
            }
            return try writeUnique(in: folder, stem: file.deletingPathExtension().lastPathComponent,
                                   suffix: "clean", extension: format.fileExtension) { destination in
                guard let writer = CGImageDestinationCreateWithURL(destination as CFURL, format.typeIdentifier as CFString, 1, nil) else {
                    throw CommandFailure(message: "Couldn't write cleaned image.")
                }
                CGImageDestinationAddImage(writer, cgImage, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
                guard CGImageDestinationFinalize(writer) else {
                    throw CommandFailure(message: "Couldn't finalize cleaned image.")
                }
            }
        }
        let summary = sizeSummary(before: beforeSize, after: fileSize(of: output), fallbackBadge: "Clean")
        let item = ShelfItem(.file(output), badge: "Clean", detail: summary.detail ?? "Metadata stripped", sourceURL: file)
        return ShelfActionOutput(items: [item], ownedFiles: [output.standardizedFileURL],
                                 toastTitle: "Stripped metadata", toastDetail: output.lastPathComponent,
                                 toastSymbol: "eye.slash")
    }

    /// Rotates an image by a multiple of 90° clockwise (`quarterTurns`: 1 = 90° CW, 2 = 180°, 3 = 90° CCW) and writes
    /// it into `folder`.
    static func rotateImage(file: URL, clockwise: Bool = true, into folder: URL) async throws -> ShelfActionOutput {
        try await rotateImage(file: file, quarterTurns: clockwise ? 1 : 3, into: folder)
    }

    static func rotateImage(file: URL, quarterTurns: Int, into folder: URL) async throws -> ShelfActionOutput {
        let turns = ((quarterTurns % 4) + 4) % 4
        guard turns != 0 else {
            throw CommandFailure(message: "Rotation must be a non-zero multiple of 90°.")
        }
        let format = preferredWritableFormat(for: file)
        let output = try await BlockingWork.run {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else {
                throw CommandFailure(message: "\(file.lastPathComponent) isn't an image.")
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw CommandFailure(message: "Couldn't decode \(file.lastPathComponent).")
            }
            let swapsAxes = turns == 1 || turns == 3
            let newWidth = swapsAxes ? cgImage.height : cgImage.width
            let newHeight = swapsAxes ? cgImage.width : cgImage.height
            // Always render into sRGB RGBA so grayscale, CMYK, and indexed-color sources never fail CGContext init.
            let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(data: nil, width: newWidth, height: newHeight, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw CommandFailure(message: "Couldn't allocate canvas to rotate image.")
            }
            ctx.translateBy(x: CGFloat(newWidth) / 2, y: CGFloat(newHeight) / 2)
            let radians: CGFloat = switch turns {
            case 1: -.pi / 2
            case 2: .pi
            default: .pi / 2
            }
            ctx.rotate(by: radians)
            ctx.draw(cgImage, in: CGRect(x: -CGFloat(cgImage.width) / 2, y: -CGFloat(cgImage.height) / 2,
                                         width: CGFloat(cgImage.width), height: CGFloat(cgImage.height)))
            guard let rotated = ctx.makeImage() else {
                throw CommandFailure(message: "Couldn't render rotated image.")
            }
            return try writeUnique(in: folder, stem: file.deletingPathExtension().lastPathComponent,
                                   suffix: "rotated", extension: format.fileExtension) { destination in
                guard let writer = CGImageDestinationCreateWithURL(destination as CFURL, format.typeIdentifier as CFString, 1, nil) else {
                    throw CommandFailure(message: "Couldn't write rotated image.")
                }
                CGImageDestinationAddImage(writer, rotated, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
                guard CGImageDestinationFinalize(writer) else {
                    throw CommandFailure(message: "Couldn't finalize rotated image.")
                }
            }
        }
        let item = ShelfItem(.file(output), badge: "Rotated", detail: fileSize(of: output).map(formatBytes), sourceURL: file)
        let title = turns == 1 ? "Rotated image" : (turns == 2 ? "Rotated image 180°" : "Rotated image -90°")
        return ShelfActionOutput(items: [item], ownedFiles: [output.standardizedFileURL],
                                 toastTitle: title, toastDetail: output.lastPathComponent,
                                 toastSymbol: turns == 3 ? "rotate.left" : "rotate.right")
    }

    /// Combines one or more image files into a single PDF document.
    static func imagesToPDF(files: [URL], into folder: URL) async throws -> ShelfActionOutput {
        guard !files.isEmpty else { throw CommandFailure(message: "Choose at least one image.") }
        let output = try await BlockingWork.run {
            let document = PDFDocument()
            for file in files {
                guard let image = NSImage(contentsOf: file), let page = PDFPage(image: image) else {
                    throw CommandFailure(message: "Couldn't read \(file.lastPathComponent) as an image.")
                }
                document.insert(page, at: document.pageCount)
            }
            let stem = files.count == 1 ? files[0].deletingPathExtension().lastPathComponent : "Combined Images"
            return try writeUnique(in: folder, stem: stem, extension: "pdf") { destination in
                guard document.write(to: destination) else {
                    throw CommandFailure(message: "Couldn't write PDF.")
                }
            }
        }
        let size = fileSize(of: output).map(formatBytes)
        let pages = files.count == 1 ? "1 page" : "\(files.count) pages"
        let detail = [pages, size].compactMap(\.self).joined(separator: " · ")
        let item = ShelfItem(.file(output), badge: "PDF", detail: detail, sourceURL: files.count == 1 ? files[0] : nil)
        return ShelfActionOutput(items: [item], ownedFiles: [output.standardizedFileURL],
                                 toastTitle: "Created PDF", toastDetail: detail, toastSymbol: "doc.richtext")
    }

    /// Scans QR codes and barcodes in an image using Vision.
    static func scanBarcodes(file: URL) async throws -> ShelfActionOutput {
        let payloads = try await BlockingWork.run {
            let handler = VNImageRequestHandler(url: file, options: [:])
            let request = VNDetectBarcodesRequest()
            try handler.perform([request])
            var seen: Set<String> = []
            return (request.results ?? []).compactMap(\.payloadStringValue)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && seen.insert($0).inserted }
        }
        guard !payloads.isEmpty else {
            throw CommandFailure(message: "No QR code or barcode found in \(file.lastPathComponent).")
        }
        let items: [ShelfItem] = payloads.map { value in
            if let url = URL(string: value), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host() != nil {
                return ShelfItem(.link(url), badge: "QR", detail: "Scanned from \(file.lastPathComponent)")
            }
            return ShelfItem(.text(value), badge: "QR", detail: "Scanned from \(file.lastPathComponent)")
        }
        return ShelfActionOutput(items: items, toastTitle: payloads.count == 1 ? "Scanned QR code" : "Scanned \(payloads.count) codes",
                                 toastDetail: payloads[0], toastSymbol: "qrcode.viewfinder")
    }

    private static func preferredWritableFormat(for file: URL) -> DropImageSettings.Format {
        switch file.pathExtension.lowercased() {
        case "jpg", "jpeg": .jpeg
        case "webp": DropImageConverter.canWrite(.webp) ? .webp : .png
        case "heic", "heif": DropImageConverter.canWrite(.heic) ? .heic : .jpeg
        default: .png
        }
    }

    // MARK: OCR

    /// Extracts text from an image or PDF using Vision OCR (using embedded text directly for PDF pages that have one).
    static func extractText(from file: URL) async throws -> ShelfActionOutput {
        let isPDF = DropPayload.type(of: file)?.conforms(to: .pdf) == true
        let (text, note): (String, String?) = try await BlockingWork.run {
            if isPDF {
                return try recognizeTextInPDF(file)
            }
            let handler = VNImageRequestHandler(url: file, options: [:])
            return (try recognizeText(handler: handler), nil)
        }
        guard !text.isEmpty else {
            throw CommandFailure(message: "No text found in \(file.lastPathComponent).")
        }
        let words = text.split { $0.isWhitespace }.count
        let wordSummary = words == 1 ? "1 word · copied" : "\(words) words · copied"
        let summary = [note, wordSummary].compactMap(\.self).joined(separator: " · ")
        let item = ShelfItem(.text(text), badge: "OCR", detail: "From \(file.lastPathComponent) · \(summary)")
        return ShelfActionOutput(items: [item], toastTitle: "Extracted text", toastDetail: summary,
                                 toastSymbol: "text.viewfinder")
    }

    static func extractText(from imageData: Data, label: String = "Image") async throws -> ShelfActionOutput {
        let text = try await BlockingWork.run {
            let handler = VNImageRequestHandler(data: imageData, options: [:])
            return try recognizeText(handler: handler)
        }
        guard !text.isEmpty else {
            throw CommandFailure(message: "No text found in \(label).")
        }
        let words = text.split { $0.isWhitespace }.count
        let summary = words == 1 ? "1 word · copied" : "\(words) words · copied"
        let item = ShelfItem(.text(text), badge: "OCR", detail: summary)
        return ShelfActionOutput(items: [item], toastTitle: "Extracted text", toastDetail: summary,
                                 toastSymbol: "text.viewfinder")
    }

    private static func recognizeText(handler: VNImageRequestHandler) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try handler.perform([request])
        return (request.results ?? [])
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func recognizeTextInPDF(_ file: URL) throws -> (text: String, note: String?) {
        guard let document = PDFDocument(url: file) else {
            throw CommandFailure(message: "\(file.lastPathComponent) isn't a readable PDF.")
        }
        if document.isLocked {
            throw CommandFailure(message: "\(file.lastPathComponent) is password-protected.")
        }
        let ocrCap = 25
        var ocrPagesRun = 0
        var skippedForCap = 0
        var chunks: [String] = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else {
                throw CommandFailure(message: "Couldn't read page \(index + 1) of \(file.lastPathComponent).")
            }
            // Prefer embedded selectable text when present so large digital PDFs extract every page instantly.
            if let embedded = page.string?.trimmingCharacters(in: .whitespacesAndNewlines), !embedded.isEmpty {
                chunks.append(embedded)
                continue
            }
            guard ocrPagesRun < ocrCap else {
                skippedForCap += 1
                continue
            }
            guard let image = renderPDFPage(page, dpi: 144) else {
                throw CommandFailure(message: "Couldn't render page \(index + 1) of \(file.lastPathComponent) for OCR.")
            }
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            let text = try recognizeText(handler: handler)
            ocrPagesRun += 1
            if !text.isEmpty { chunks.append(text) }
        }
        let note = skippedForCap > 0 ? "first \(ocrCap) of \(ocrCap + skippedForCap) scanned pages" : nil
        return (chunks.joined(separator: "\n\n"), note)
    }

    // MARK: PDFs

    /// Compresses a PDF by recompressing pages as embedded JPEG streams at the chosen quality preset, picking the smallest
    /// result between JPEG recompression and metadata-stripped rewrite, or returns the original when neither is clearly
    /// smaller.
    static func reducePDFSize(file: URL, quality: DropShelfSettings.PDFQuality, into folder: URL) async throws -> ShelfActionOutput {
        let symbol = "arrow.down.right.and.arrow.up.left"
        let beforeSize = fileSize(of: file)
        let output: (URL, Bool)? = try await BlockingWork.run {
            guard let document = PDFDocument(url: file) else {
                throw CommandFailure(message: "\(file.lastPathComponent) isn't a readable PDF.")
            }
            if document.isLocked {
                throw CommandFailure(message: "\(file.lastPathComponent) is password-protected.")
            }
            guard document.pageCount > 0 else {
                throw CommandFailure(message: "\(file.lastPathComponent) has no pages.")
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let rasterTemp = folder.appending(path: ".\(UUID().uuidString)-raster.pdf")
            let strippedTemp = folder.appending(path: ".\(UUID().uuidString)-stripped.pdf")
            defer {
                try? FileManager.default.removeItem(at: rasterTemp)
                try? FileManager.default.removeItem(at: strippedTemp)
            }
            try writeCompressedPDF(document, quality: quality, fileName: file.lastPathComponent, to: rasterTemp)
            document.documentAttributes = [:]
            let wroteStripped = document.write(to: strippedTemp)
            let rasterSize = fileSize(of: rasterTemp) ?? .max
            let strippedSize = wroteStripped ? (fileSize(of: strippedTemp) ?? .max) : .max
            // Keep the lossless metadata-stripped PDF (preserving selectable text) unless raster compression saves ≥5%.
            let useRaster = Double(rasterSize) < Double(strippedSize) * 0.95
            let (chosen, chosenSize) = useRaster ? (rasterTemp, rasterSize) : (strippedTemp, strippedSize)
            guard chosenSize < .max else {
                throw CommandFailure(message: "Couldn't write a compressed copy of \(file.lastPathComponent).")
            }
            guard isWorthKeeping(copySize: chosenSize, originalSize: beforeSize) else { return nil }
            let output = try writeUnique(in: folder, stem: file.deletingPathExtension().lastPathComponent,
                                         suffix: "compressed", extension: "pdf") { destination in
                try FileManager.default.moveItem(at: chosen, to: destination)
            }
            return (output, useRaster)
        }
        guard let (copy, rasterized) = output else { return alreadyCompact(file, kind: "PDF", symbol: symbol) }
        let summary = sizeSummary(before: beforeSize, after: fileSize(of: copy), fallbackBadge: quality.displayName)
        let baseDetail = summary.detail ?? "Compressed"
        let detail = rasterized ? "\(baseDetail) · rasterized" : baseDetail
        let item = ShelfItem(.file(copy), badge: summary.badge ?? "PDF", detail: detail, sourceURL: file)
        return ShelfActionOutput(items: [item], ownedFiles: [copy.standardizedFileURL],
                                 toastTitle: "Reduced PDF size", toastDetail: detail, toastSymbol: symbol)
    }

    /// Draws each PDF page as a JPEG-backed `CGImage` so CoreGraphics embeds raw `/DCTDecode` bytes in the output PDF.
    private static func writeCompressedPDF(_ document: PDFDocument, quality: DropShelfSettings.PDFQuality,
                                           fileName: String, to destination: URL) throws {
        guard let consumer = CGDataConsumer(url: destination as CFURL) else {
            throw CommandFailure(message: "Couldn't create compressed PDF.")
        }
        var defaultBox = document.page(at: 0)?.bounds(for: .cropBox) ?? CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let pdfContext = CGContext(consumer: consumer, mediaBox: &defaultBox, nil) else {
            throw CommandFailure(message: "Couldn't initialize PDF writer.")
        }
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index),
                  let rendered = renderPDFPage(page, dpi: quality.dpi),
                  let jpegImage = encodeAsJPEGBackedCGImage(rendered, quality: quality.jpegQuality) else {
                pdfContext.closePDF()
                throw CommandFailure(message: "Couldn't render page \(index + 1) of \(fileName).")
            }
            let pageBox = page.bounds(for: .cropBox)
            let rotation = ((page.rotation % 360) + 360) % 360
            let outputBox = (rotation == 90 || rotation == 270)
                ? CGRect(x: 0, y: 0, width: pageBox.height, height: pageBox.width)
                : CGRect(x: 0, y: 0, width: pageBox.width, height: pageBox.height)
            var box = outputBox
            pdfContext.beginPDFPage([kCGPDFContextMediaBox: Data(bytes: &box, count: MemoryLayout<CGRect>.size)] as CFDictionary)
            pdfContext.draw(jpegImage, in: outputBox)
            pdfContext.endPDFPage()
        }
        pdfContext.closePDF()
    }

    private static func renderPDFPage(_ page: PDFPage, dpi: CGFloat) -> CGImage? {
        let bounds = page.bounds(for: .cropBox)
        let rotation = ((page.rotation % 360) + 360) % 360
        let rotatedSize = (rotation == 90 || rotation == 270)
            ? CGSize(width: bounds.height, height: bounds.width)
            : bounds.size
        guard rotatedSize.width > 0, rotatedSize.height > 0 else { return nil }
        let rawScale = dpi / 72.0
        let capScale = 3600.0 / max(rotatedSize.width, rotatedSize.height)
        let scale = min(rawScale, max(capScale, 0.25))
        let pixelWidth = max(Int((rotatedSize.width * scale).rounded()), 1)
        let pixelHeight = max(Int((rotatedSize.height * scale).rounded()), 1)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: CGFloat(pixelWidth) / rotatedSize.width, y: CGFloat(pixelHeight) / rotatedSize.height)
        // `PDFPage.draw(with:to:)` applies page rotation and cropBox origin translation internally, falling back to mediaBox when uncropped.
        page.draw(with: .cropBox, to: ctx)
        return ctx.makeImage()
    }

    private static func encodeAsJPEGBackedCGImage(_ image: CGImage, quality: CGFloat) -> CGImage? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination),
              let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Merges two or more PDFs into one document in order.
    static func mergePDFs(files: [URL], into folder: URL) async throws -> ShelfActionOutput {
        guard files.count >= 2 else { throw CommandFailure(message: "Select at least two PDFs to merge.") }
        let (output, totalPages) = try await BlockingWork.run {
            let merged = PDFDocument()
            for file in files {
                guard let doc = PDFDocument(url: file) else {
                    throw CommandFailure(message: "\(file.lastPathComponent) isn't a readable PDF.")
                }
                if doc.isLocked {
                    throw CommandFailure(message: "\(file.lastPathComponent) is password-protected.")
                }
                for index in 0..<doc.pageCount {
                    if let page = doc.page(at: index)?.copy() as? PDFPage {
                        merged.insert(page, at: merged.pageCount)
                    }
                }
            }
            let url = try writeUnique(in: folder, stem: "Merged PDF", extension: "pdf") { destination in
                guard merged.write(to: destination) else {
                    throw CommandFailure(message: "Couldn't write merged PDF.")
                }
            }
            return (url, merged.pageCount)
        }
        let size = fileSize(of: output).map(formatBytes)
        let detail = ["\(totalPages) pages", size].compactMap(\.self).joined(separator: " · ")
        let item = ShelfItem(.file(output), badge: "Merged", detail: detail)
        return ShelfActionOutput(items: [item], ownedFiles: [output.standardizedFileURL],
                                 toastTitle: "Merged \(files.count) PDFs", toastDetail: detail,
                                 toastSymbol: "doc.on.doc")
    }

    /// Exports PDF pages as PNG images (individual shelf items up to 8 pages, or a zip archive for larger documents).
    static func exportPDFPagesAsImages(file: URL, into folder: URL) async throws -> ShelfActionOutput {
        let stem = file.deletingPathExtension().lastPathComponent
        let stageDir = folder.appending(path: ".\(UUID().uuidString)-pages", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: stageDir) }
        let (pages, zippedStage): ([URL], Bool) = try await BlockingWork.run {
            guard let doc = PDFDocument(url: file) else {
                throw CommandFailure(message: "\(file.lastPathComponent) isn't a readable PDF.")
            }
            if doc.isLocked { throw CommandFailure(message: "\(file.lastPathComponent) is password-protected.") }
            guard doc.pageCount > 0 else { throw CommandFailure(message: "\(file.lastPathComponent) has no pages.") }
            let useStage = doc.pageCount > 8
            let targetDir = useStage ? stageDir : folder
            try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
            var written: [URL] = []
            do {
                for index in 0..<doc.pageCount {
                    guard let page = doc.page(at: index), let cgImage = renderPDFPage(page, dpi: 144) else {
                        throw CommandFailure(message: "Couldn't render page \(index + 1) of \(file.lastPathComponent).")
                    }
                    let url = try writeUnique(in: targetDir, stem: stem, suffix: "p\(index + 1)", extension: "png") { dest in
                        guard let writer = CGImageDestinationCreateWithURL(dest as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                            throw CommandFailure(message: "Couldn't write page \(index + 1).")
                        }
                        CGImageDestinationAddImage(writer, cgImage, nil)
                        guard CGImageDestinationFinalize(writer) else {
                            throw CommandFailure(message: "Couldn't finalize page \(index + 1).")
                        }
                    }
                    written.append(url)
                }
            } catch {
                if !useStage { written.forEach { try? FileManager.default.removeItem(at: $0) } }
                throw error
            }
            return (written, useStage)
        }
        if zippedStage {
            let zipURL = try await writeUniqueAsync(in: folder, stem: stem, suffix: "pages", extension: "zip") { destination in
                _ = try await runCommand("/usr/bin/ditto", arguments: ["-c", "-k", "--sequesterRsrc", stageDir.path, destination.path], timeout: 600)
            }
            let detail = ["\(pages.count) PNGs", fileSize(of: zipURL).map(formatBytes)].compactMap(\.self).joined(separator: " · ")
            let item = ShelfItem(.file(zipURL), badge: "PNGs", detail: detail, sourceURL: file)
            return ShelfActionOutput(items: [item], ownedFiles: [zipURL.standardizedFileURL],
                                     toastTitle: "Exported \(pages.count) pages", toastDetail: zipURL.lastPathComponent,
                                     toastSymbol: "photo.on.rectangle.angled")
        }
        let items = pages.enumerated().map { index, url in
            ShelfItem(.file(url), badge: "p\(index + 1)", detail: fileSize(of: url).map(formatBytes), sourceURL: file)
        }
        return ShelfActionOutput(items: items, ownedFiles: Set(pages.map(\.standardizedFileURL)),
                                 toastTitle: "Exported \(pages.count) page\(pages.count == 1 ? "" : "s")",
                                 toastSymbol: "photo.on.rectangle.angled")
    }

    /// Splits a multi-page PDF into single-page PDFs (or a zip when more than 8 pages).
    static func splitPDF(file: URL, into folder: URL) async throws -> ShelfActionOutput {
        let stem = file.deletingPathExtension().lastPathComponent
        let stageDir = folder.appending(path: ".\(UUID().uuidString)-split", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: stageDir) }
        let (pages, zippedStage): ([URL], Bool) = try await BlockingWork.run {
            guard let doc = PDFDocument(url: file) else {
                throw CommandFailure(message: "\(file.lastPathComponent) isn't a readable PDF.")
            }
            if doc.isLocked { throw CommandFailure(message: "\(file.lastPathComponent) is password-protected.") }
            guard doc.pageCount > 1 else {
                throw CommandFailure(message: "\(file.lastPathComponent) has only 1 page.")
            }
            let useStage = doc.pageCount > 8
            let targetDir = useStage ? stageDir : folder
            try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
            var written: [URL] = []
            do {
                for index in 0..<doc.pageCount {
                    guard let page = doc.page(at: index)?.copy() as? PDFPage else {
                        throw CommandFailure(message: "Couldn't copy page \(index + 1) of \(file.lastPathComponent).")
                    }
                    let single = PDFDocument()
                    single.insert(page, at: 0)
                    let url = try writeUnique(in: targetDir, stem: stem, suffix: "p\(index + 1)", extension: "pdf") { dest in
                        guard single.write(to: dest) else { throw CommandFailure(message: "Couldn't write page \(index + 1).") }
                    }
                    written.append(url)
                }
            } catch {
                if !useStage { written.forEach { try? FileManager.default.removeItem(at: $0) } }
                throw error
            }
            return (written, useStage)
        }
        if zippedStage {
            let zipURL = try await writeUniqueAsync(in: folder, stem: stem, suffix: "split", extension: "zip") { destination in
                _ = try await runCommand("/usr/bin/ditto", arguments: ["-c", "-k", "--sequesterRsrc", stageDir.path, destination.path], timeout: 600)
            }
            let detail = ["\(pages.count) PDFs", fileSize(of: zipURL).map(formatBytes)].compactMap(\.self).joined(separator: " · ")
            let item = ShelfItem(.file(zipURL), badge: "Split", detail: detail, sourceURL: file)
            return ShelfActionOutput(items: [item], ownedFiles: [zipURL.standardizedFileURL],
                                     toastTitle: "Split into \(pages.count) pages", toastDetail: zipURL.lastPathComponent,
                                     toastSymbol: "rectangle.split.2x1")
        }
        let items = pages.enumerated().map { index, url in
            ShelfItem(.file(url), badge: "p\(index + 1)", detail: fileSize(of: url).map(formatBytes), sourceURL: file)
        }
        return ShelfActionOutput(items: items, ownedFiles: Set(pages.map(\.standardizedFileURL)),
                                 toastTitle: "Split into \(pages.count) PDFs", toastSymbol: "rectangle.split.2x1")
    }

    static func rotatePDF(file: URL, clockwise: Bool = true, into folder: URL) async throws -> ShelfActionOutput {
        try await rotatePDF(file: file, quarterTurns: clockwise ? 1 : 3, into: folder)
    }

    static func rotatePDF(file: URL, quarterTurns: Int, into folder: URL) async throws -> ShelfActionOutput {
        let turns = ((quarterTurns % 4) + 4) % 4
        guard turns != 0 else {
            throw CommandFailure(message: "Rotation must be a non-zero multiple of 90°.")
        }
        let output = try await BlockingWork.run {
            guard let doc = PDFDocument(url: file) else {
                throw CommandFailure(message: "\(file.lastPathComponent) isn't a readable PDF.")
            }
            if doc.isLocked { throw CommandFailure(message: "\(file.lastPathComponent) is password-protected.") }
            let delta = turns * 90
            for index in 0..<doc.pageCount {
                if let page = doc.page(at: index) {
                    page.rotation = (page.rotation + delta) % 360
                }
            }
            return try writeUnique(in: folder, stem: file.deletingPathExtension().lastPathComponent,
                                   suffix: "rotated", extension: "pdf") { dest in
                guard doc.write(to: dest) else { throw CommandFailure(message: "Couldn't write rotated PDF.") }
            }
        }
        let item = ShelfItem(.file(output), badge: "Rotated", detail: fileSize(of: output).map(formatBytes), sourceURL: file)
        let title = turns == 1 ? "Rotated PDF" : (turns == 2 ? "Rotated PDF 180°" : "Rotated PDF -90°")
        return ShelfActionOutput(items: [item], ownedFiles: [output.standardizedFileURL],
                                 toastTitle: title, toastDetail: output.lastPathComponent,
                                 toastSymbol: turns == 3 ? "rotate.left" : "rotate.right")
    }

    static func stripPDFMetadata(file: URL, into folder: URL) async throws -> ShelfActionOutput {
        let output = try await BlockingWork.run {
            guard let doc = PDFDocument(url: file) else {
                throw CommandFailure(message: "\(file.lastPathComponent) isn't a readable PDF.")
            }
            if doc.isLocked { throw CommandFailure(message: "\(file.lastPathComponent) is password-protected.") }
            doc.documentAttributes = [:]
            return try writeUnique(in: folder, stem: file.deletingPathExtension().lastPathComponent,
                                   suffix: "clean", extension: "pdf") { dest in
                guard doc.write(to: dest) else { throw CommandFailure(message: "Couldn't write cleaned PDF.") }
            }
        }
        let item = ShelfItem(.file(output), badge: "Clean", detail: "Metadata stripped", sourceURL: file)
        return ShelfActionOutput(items: [item], ownedFiles: [output.standardizedFileURL],
                                 toastTitle: "Stripped PDF metadata", toastDetail: output.lastPathComponent,
                                 toastSymbol: "eye.slash")
    }

    static func encryptPDF(file: URL, password: String, into folder: URL) async throws -> ShelfActionOutput {
        guard !password.isEmpty else { throw CommandFailure(message: "Enter a password to lock the PDF.") }
        let output = try await BlockingWork.run {
            guard let doc = PDFDocument(url: file) else {
                throw CommandFailure(message: "\(file.lastPathComponent) isn't a readable PDF.")
            }
            if doc.isLocked { throw CommandFailure(message: "\(file.lastPathComponent) is already locked.") }
            let options: [PDFDocumentWriteOption: Any] = [
                .userPasswordOption: password,
                .ownerPasswordOption: password,
            ]
            return try writeUnique(in: folder, stem: file.deletingPathExtension().lastPathComponent,
                                   suffix: "locked", extension: "pdf") { dest in
                guard doc.write(to: dest, withOptions: options) else {
                    throw CommandFailure(message: "Couldn't encrypt PDF.")
                }
            }
        }
        let item = ShelfItem(.file(output), badge: "Locked", detail: fileSize(of: output).map(formatBytes), sourceURL: file)
        return ShelfActionOutput(items: [item], ownedFiles: [output.standardizedFileURL],
                                 toastTitle: "Locked PDF", toastDetail: output.lastPathComponent,
                                 toastSymbol: "lock.fill")
    }

    // MARK: Archives

    /// Compresses one or more files or folders into a `.zip` archive using `ditto` (matching Finder).
    static func zipFiles(_ files: [URL], name: String? = nil, into folder: URL) async throws -> ShelfActionOutput {
        guard !files.isEmpty else { throw CommandFailure(message: "Choose at least one file to zip.") }
        let stem = name ?? (files.count == 1 ? files[0].deletingPathExtension().lastPathComponent : "Archive")
        let output: URL
        if files.count == 1 {
            let source = files[0]
            let isDirectory = (try? source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            output = try await writeUniqueAsync(in: folder, stem: stem, extension: "zip") { destination in
                var arguments = ["-c", "-k", "--sequesterRsrc"]
                if isDirectory { arguments.append("--keepParent") }
                arguments.append(contentsOf: [source.path, destination.path])
                _ = try await runCommand("/usr/bin/ditto", arguments: arguments, timeout: 600)
            }
        } else {
            let stage = folder.appending(path: ".\(UUID().uuidString)-zipstage", directoryHint: .isDirectory)
            defer { try? FileManager.default.removeItem(at: stage) }
            try await BlockingWork.run {
                try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
                for file in files {
                    let base = file.deletingPathExtension().lastPathComponent
                    let ext = file.pathExtension
                    var dest = stage.appending(path: file.lastPathComponent)
                    var index = 2
                    while FileManager.default.fileExists(atPath: dest.path) {
                        let nextName = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
                        dest = stage.appending(path: nextName)
                        index += 1
                    }
                    // Prefer hard links for speed and zero extra disk space; fall back to copy across volumes or folders.
                    do {
                        try FileManager.default.linkItem(at: file, to: dest)
                    } catch {
                        try FileManager.default.copyItem(at: file, to: dest)
                    }
                }
            }
            output = try await writeUniqueAsync(in: folder, stem: stem, extension: "zip") { destination in
                _ = try await runCommand("/usr/bin/ditto",
                                         arguments: ["-c", "-k", "--sequesterRsrc", stage.path, destination.path],
                                         timeout: 600)
            }
        }
        let size = fileSize(of: output).map(formatBytes)
        let countLabel = files.count == 1 ? nil : "\(files.count) items"
        let detail = [countLabel, size].compactMap(\.self).joined(separator: " · ")
        let item = ShelfItem(.file(output), badge: "Zip", detail: detail, sourceURL: files.count == 1 ? files[0] : nil)
        return ShelfActionOutput(items: [item], ownedFiles: [output.standardizedFileURL],
                                 toastTitle: "Created archive", toastDetail: output.lastPathComponent,
                                 toastSymbol: "doc.zipper")
    }

    /// Extracts a `.zip` archive into a fresh subfolder inside `folder` and returns the extracted entries.
    static func unzipFile(_ file: URL, into folder: URL) async throws -> ShelfActionOutput {
        let extractDir = folder.appending(path: "\(sanitizedStem(file.deletingPathExtension().lastPathComponent))-\(UUID().uuidString.prefix(6))",
                                          directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
        do {
            _ = try await runCommand("/usr/bin/ditto", arguments: ["-x", "-k", file.path, extractDir.path], timeout: 600)
        } catch {
            try? FileManager.default.removeItem(at: extractDir)
            throw error
        }
        let entries = try await BlockingWork.run {
            let all = try FileManager.default.contentsOfDirectory(at: extractDir, includingPropertiesForKeys: nil)
            var visible: [URL] = []
            for entry in all {
                let name = entry.lastPathComponent
                if name == "__MACOSX" || name == ".DS_Store" {
                    // Remove macOS archive metadata so the extraction folder empties cleanly once items leave the shelf.
                    try? FileManager.default.removeItem(at: entry)
                } else {
                    visible.append(entry)
                }
            }
            return visible.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }
        guard !entries.isEmpty else {
            try? FileManager.default.removeItem(at: extractDir)
            throw CommandFailure(message: "\(file.lastPathComponent) is empty.")
        }
        // Keep large archives as one folder item so unzipping dozens of files doesn't evict the rest of the shelf.
        if entries.count > 8 {
            let item = ShelfItem(.file(extractDir), badge: "Unzipped", detail: "\(entries.count) items")
            return ShelfActionOutput(items: [item], ownedFiles: [extractDir.standardizedFileURL],
                                     toastTitle: "Extracted \(entries.count) items",
                                     toastDetail: extractDir.lastPathComponent,
                                     toastSymbol: "archivebox")
        }
        let items = entries.map { url in
            ShelfItem(.file(url), badge: "Unzipped", detail: fileSize(of: url).map(formatBytes))
        }
        let owned = Set(entries.map(\.standardizedFileURL))
        return ShelfActionOutput(items: items, ownedFiles: owned,
                                 toastTitle: "Extracted \(entries.count) item\(entries.count == 1 ? "" : "s")",
                                 toastSymbol: "archivebox")
    }

    // MARK: Video & Audio

    /// Transcodes a video to a smaller MP4/MOV file using `AVAssetExportSession`, or returns the original when no smaller
    /// file of acceptable quality can be made.
    static func compressVideo(file: URL, preset: DropShelfSettings.VideoPreset, into folder: URL) async throws -> ShelfActionOutput {
        let beforeSize = fileSize(of: file)
        let asset = AVURLAsset(url: file)
        let candidates: [String] = switch preset {
        case .hd1080: [AVAssetExportPreset1920x1080, AVAssetExportPresetMediumQuality]
        case .hd720: [AVAssetExportPreset1280x720, AVAssetExportPresetMediumQuality]
        case .hevc: [AVAssetExportPresetHEVC1920x1080, AVAssetExportPresetHEVCHighestQuality, AVAssetExportPreset1920x1080]
        }
        var chosenPreset: String?
        for candidate in candidates {
            if await AVAssetExportSession.compatibility(ofExportPreset: candidate, with: asset, outputFileType: .mp4) {
                chosenPreset = candidate
                break
            }
        }
        let finalPreset = chosenPreset ?? AVAssetExportPresetMediumQuality
        guard let session = AVAssetExportSession(asset: asset, presetName: finalPreset) else {
            throw CommandFailure(message: "Couldn't start video export.")
        }
        guard let (fileType, ext) = chooseVideoOutputType(from: session.supportedFileTypes, preferred: .mp4) else {
            throw CommandFailure(message: "No supported video export container is available for \(file.lastPathComponent).")
        }
        let stem = file.deletingPathExtension().lastPathComponent
        let output: URL
        do {
            output = try await writeUniqueAsync(in: folder, stem: stem, suffix: preset.rawValue, extension: ext) { destination in
                session.outputURL = destination
                session.outputFileType = fileType
                session.shouldOptimizeForNetworkUse = true
                let limit = VideoCompression.sizeLimit(original: beforeSize ?? 0,
                                                       estimate: try? await session.estimatedOutputFileLengthInBytes)
                if let limit { session.fileLengthLimit = limit }
                try await export(session)
                try await VideoCompression.checkWorthKeeping(destination, original: file, originalSize: beforeSize, limited: limit != nil)
            }
        } catch is VideoCompression.AlreadyCompact {
            return alreadyCompact(file, kind: "Video", symbol: "film")
        }
        let summary = sizeSummary(before: beforeSize, after: fileSize(of: output), fallbackBadge: preset.displayName)
        let item = ShelfItem(.file(output), badge: summary.badge ?? preset.displayName, detail: summary.detail, sourceURL: file)
        return ShelfActionOutput(items: [item], ownedFiles: [output.standardizedFileURL],
                                 toastTitle: "Compressed video", toastDetail: summary.detail,
                                 toastSymbol: "film")
    }

    /// Converts up to the first `maxDuration` seconds of a video into a looping animated GIF.
    static func videoToGIF(file: URL, fps: Double = 10, maxWidth: CGFloat = 640, maxDuration: Double = 15,
                           into folder: URL) async throws -> ShelfActionOutput {
        let asset = AVURLAsset(url: file)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else {
            throw CommandFailure(message: "\(file.lastPathComponent) has no playable video.")
        }
        let clipped = min(duration, maxDuration)
        let frameCount = max(Int((clipped * fps).rounded()), 1)
        let delay = 1.0 / fps
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxWidth, height: maxWidth)
        generator.requestedTimeToleranceBefore = CMTime(seconds: delay * 0.4, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: delay * 0.4, preferredTimescale: 600)
        var frames: [CGImage] = []
        frames.reserveCapacity(frameCount)
        for index in 0..<frameCount {
            try Task.checkCancellation()
            let time = CMTime(seconds: Double(index) * delay, preferredTimescale: 600)
            if let result = try? await generator.image(at: time) {
                frames.append(result.image)
            }
        }
        guard !frames.isEmpty else {
            throw CommandFailure(message: "Couldn't read video frames from \(file.lastPathComponent).")
        }
        let capturedFrames = frames
        let output = try await BlockingWork.run {
            try writeUnique(in: folder, stem: file.deletingPathExtension().lastPathComponent, extension: "gif") { destination in
                guard let writer = CGImageDestinationCreateWithURL(destination as CFURL, UTType.gif.identifier as CFString,
                                                                   capturedFrames.count, nil) else {
                    throw CommandFailure(message: "Couldn't create GIF output.")
                }
                let fileProperties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary
                CGImageDestinationSetProperties(writer, fileProperties)
                let frameProperties = [
                    kCGImagePropertyGIFDictionary: [
                        kCGImagePropertyGIFUnclampedDelayTime: delay,
                        kCGImagePropertyGIFDelayTime: delay,
                    ],
                ] as CFDictionary
                for frame in capturedFrames {
                    CGImageDestinationAddImage(writer, frame, frameProperties)
                }
                guard CGImageDestinationFinalize(writer) else {
                    throw CommandFailure(message: "Couldn't finalize GIF.")
                }
            }
        }
        let size = fileSize(of: output).map(formatBytes)
        let detail = ["\(capturedFrames.count) frames", size].compactMap(\.self).joined(separator: " · ")
        let item = ShelfItem(.file(output), badge: "GIF", detail: detail, sourceURL: file)
        return ShelfActionOutput(items: [item], ownedFiles: [output.standardizedFileURL],
                                 toastTitle: "Converted to GIF", toastDetail: detail,
                                 toastSymbol: "photo.stack")
    }

    /// Removes all audio tracks from a video without re-encoding the video stream.
    static func stripAudio(file: URL, into folder: URL) async throws -> ShelfActionOutput {
        let asset = AVURLAsset(url: file)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard !videoTracks.isEmpty else {
            throw CommandFailure(message: "\(file.lastPathComponent) has no video track.")
        }
        let duration = try await asset.load(.duration)
        let composition = AVMutableComposition()
        for track in videoTracks {
            let transform = try await track.load(.preferredTransform)
            if let dest = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
                try dest.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: track, at: .zero)
                dest.preferredTransform = transform
            }
        }
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw CommandFailure(message: "Couldn't start audio removal.")
        }
        let preferred: AVFileType = file.pathExtension.lowercased() == "mov" ? .mov : .mp4
        guard let (fileType, ext) = chooseVideoOutputType(from: session.supportedFileTypes, preferred: preferred) else {
            throw CommandFailure(message: "No supported video export container is available for \(file.lastPathComponent).")
        }
        let output = try await writeUniqueAsync(in: folder, stem: file.deletingPathExtension().lastPathComponent,
                                                suffix: "muted", extension: ext) { destination in
            session.outputURL = destination
            session.outputFileType = fileType
            try await export(session)
        }
        let size = fileSize(of: output).map(formatBytes)
        let item = ShelfItem(.file(output), badge: "Muted", detail: size, sourceURL: file)
        return ShelfActionOutput(items: [item], ownedFiles: [output.standardizedFileURL],
                                 toastTitle: "Removed audio", toastDetail: output.lastPathComponent,
                                 toastSymbol: "speaker.slash.fill")
    }

    /// Extracts the audio stream of a video or audio file into an `.m4a` file.
    static func extractAudio(file: URL, into folder: URL) async throws -> ShelfActionOutput {
        let asset = AVURLAsset(url: file)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard !audioTracks.isEmpty else {
            throw CommandFailure(message: "\(file.lastPathComponent) has no audio track.")
        }
        let output = try await writeUniqueAsync(in: folder, stem: file.deletingPathExtension().lastPathComponent,
                                                extension: "m4a") { destination in
            guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
                throw CommandFailure(message: "Couldn't start audio export.")
            }
            session.outputURL = destination
            session.outputFileType = .m4a
            try await export(session)
        }
        let size = fileSize(of: output).map(formatBytes)
        let item = ShelfItem(.file(output), badge: "M4A", detail: size, sourceURL: file)
        return ShelfActionOutput(items: [item], ownedFiles: [output.standardizedFileURL],
                                 toastTitle: "Extracted audio", toastDetail: output.lastPathComponent,
                                 toastSymbol: "waveform")
    }

    /// Chooses an `AVFileType` supported by the export session together with its matching filename extension.
    static func chooseVideoOutputType(from supported: [AVFileType], preferred: AVFileType) -> (fileType: AVFileType, extension: String)? {
        let fallbacks: [AVFileType] = preferred == .mov ? [.mov, .mp4, .m4v] : [.mp4, .mov, .m4v]
        let ordered = fallbacks.filter { supported.contains($0) } + supported.filter { !fallbacks.contains($0) }
        for fileType in ordered {
            if let ext = fileExtension(for: fileType) {
                return (fileType, ext)
            }
        }
        return nil
    }

    private static func fileExtension(for fileType: AVFileType) -> String? {
        switch fileType {
        case .mp4: "mp4"
        case .mov: "mov"
        case .m4v: "m4v"
        case .m4a: "m4a"
        default: UTType(fileType.rawValue)?.preferredFilenameExtension
        }
    }

    private static func export(_ session: AVAssetExportSession) async throws {
        // Bridge Swift task cancellation directly to AVAssetExportSession so Cancel stops encoding immediately.
        nonisolated(unsafe) let exportSession = session
        await withTaskCancellationHandler {
            await exportSession.export()
        } onCancel: {
            exportSession.cancelExport()
        }
        switch session.status {
        case .completed: return
        case .cancelled: throw CancellationError()
        default: throw session.error ?? CommandFailure(message: "Export failed.")
        }
    }

    // MARK: Text & Links

    /// Removes known tracking query parameters from `url`, reusing `CleanURL`.
    static func cleanLink(_ url: URL) -> (url: URL, removed: Int) {
        CleanURL.clean(url)
    }

    /// Renders a crisp QR code PNG for a link or text string.
    static func generateQRCode(for content: String, label: String, into folder: URL) async throws -> ShelfActionOutput {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CommandFailure(message: "Nothing to encode as a QR code.") }
        let output = try await BlockingWork.run {
            let filter = CIFilter.qrCodeGenerator()
            filter.message = Data(trimmed.utf8)
            filter.correctionLevel = "M"
            guard let raw = filter.outputImage else {
                throw CommandFailure(message: "Couldn't generate QR code.")
            }
            let scale: CGFloat = 12
            let scaled = raw.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let padding: CGFloat = 24
            let width = Int(scaled.extent.width + padding * 2)
            let height = Int(scaled.extent.height + padding * 2)
            guard let qrCG = sharedCIContext.createCGImage(scaled, from: scaled.extent),
                  let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw CommandFailure(message: "Couldn't render QR code image.")
            }
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.interpolationQuality = .none
            ctx.draw(qrCG, in: CGRect(x: padding, y: padding, width: scaled.extent.width, height: scaled.extent.height))
            guard let finalImage = ctx.makeImage() else {
                throw CommandFailure(message: "Couldn't finalize QR code image.")
            }
            return try writeUnique(in: folder, stem: label, suffix: "qr", extension: "png") { destination in
                guard let writer = CGImageDestinationCreateWithURL(destination as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                    throw CommandFailure(message: "Couldn't write QR code PNG.")
                }
                CGImageDestinationAddImage(writer, finalImage, nil)
                guard CGImageDestinationFinalize(writer) else {
                    throw CommandFailure(message: "Couldn't finalize QR code PNG.")
                }
            }
        }
        let item = ShelfItem(.file(output), badge: "QR", detail: fileSize(of: output).map(formatBytes))
        return ShelfActionOutput(items: [item], ownedFiles: [output.standardizedFileURL],
                                 toastTitle: "Generated QR code", toastDetail: output.lastPathComponent,
                                 toastSymbol: "qrcode")
    }

    /// Writes a text snippet into a `.txt` or `.md` file inside `folder` so it can be dragged as a file.
    static func saveTextAsFile(_ text: String, title: String, extension ext: String, into folder: URL) async throws -> ShelfActionOutput {
        let output = try await BlockingWork.run {
            try writeUnique(in: folder, stem: title, extension: ext) { destination in
                try Data(text.utf8).write(to: destination, options: .atomic)
            }
        }
        let item = ShelfItem(.file(output), badge: ext.uppercased(), detail: fileSize(of: output).map(formatBytes))
        return ShelfActionOutput(items: [item], ownedFiles: [output.standardizedFileURL],
                                 toastTitle: "Saved as .\(ext)", toastDetail: output.lastPathComponent,
                                 toastSymbol: "doc.text")
    }

    static func isJSON(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.first == "{" || trimmed.first == "[",
              let data = trimmed.data(using: .utf8) else { return false }
        return (try? JSONSerialization.jsonObject(with: data)) != nil
    }

    /// Pretty-prints validated JSON by re-indenting tokens verbatim so numbers keep exact decimal precision and slashes stay unescaped.
    static func formatJSON(_ text: String) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8) else {
            throw CommandFailure(message: "Text isn't valid UTF-8.")
        }
        _ = try JSONSerialization.jsonObject(with: data)
        var result = ""
        result.reserveCapacity(trimmed.count + trimmed.count / 4)
        var depth = 0
        var inString = false
        var escaped = false
        let scalars = Array(trimmed.unicodeScalars)
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if inString {
                result.unicodeScalars.append(scalar)
                if escaped {
                    escaped = false
                } else if scalar == "\\" {
                    escaped = true
                } else if scalar == "\"" {
                    inString = false
                }
                index += 1
                continue
            }
            switch scalar {
            case "\"":
                inString = true
                result.unicodeScalars.append(scalar)
                index += 1
            case " ", "\t", "\r", "\n":
                index += 1
            case "{", "[":
                let close: UnicodeScalar = scalar == "{" ? "}" : "]"
                var lookahead = index + 1
                while lookahead < scalars.count,
                      scalars[lookahead] == " " || scalars[lookahead] == "\t"
                        || scalars[lookahead] == "\r" || scalars[lookahead] == "\n" {
                    lookahead += 1
                }
                if lookahead < scalars.count, scalars[lookahead] == close {
                    result.unicodeScalars.append(scalar)
                    result.unicodeScalars.append(close)
                    index = lookahead + 1
                } else {
                    depth += 1
                    result.unicodeScalars.append(scalar)
                    result.append("\n")
                    result.append(String(repeating: "  ", count: depth))
                    index += 1
                }
            case "}", "]":
                depth = max(depth - 1, 0)
                result.append("\n")
                result.append(String(repeating: "  ", count: depth))
                result.unicodeScalars.append(scalar)
                index += 1
            case ",":
                result.unicodeScalars.append(scalar)
                result.append("\n")
                result.append(String(repeating: "  ", count: depth))
                index += 1
            case ":":
                result.append(": ")
                index += 1
            default:
                result.unicodeScalars.append(scalar)
                index += 1
            }
        }
        return result
    }
}
