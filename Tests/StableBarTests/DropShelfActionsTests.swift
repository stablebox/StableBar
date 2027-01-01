import AppKit
import AVFoundation
import Darwin
import Foundation
import ImageIO
import PDFKit
@testable import StableBar
import Testing
import UniformTypeIdentifiers

// MARK: Helpers

private func makeTempFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "stablebar-shelf-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func makeImageFile(in folder: URL, name: String, width: Int = 400, height: Int = 200,
                           text: String? = nil, withMetadata: Bool = false) throws -> URL {
    let url = folder.appending(path: name)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    // Draw a patterned shape so images have non-trivial structure.
    ctx.setFillColor(CGColor(red: 0.15, green: 0.45, blue: 0.85, alpha: 1))
    ctx.fill(CGRect(x: width / 6, y: height / 6, width: width * 2 / 3, height: height * 2 / 3))
    if let text {
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let rep = NSBitmapImageRep(cgImage: try #require(ctx.makeImage()))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 48),
            .foregroundColor: NSColor.black,
        ]
        (text as NSString).draw(at: NSPoint(x: 24, y: height / 2 - 28), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
        let cg = try #require(rep.cgImage)
        try writeCGImage(cg, to: url, withMetadata: withMetadata)
        return url
    }
    let cg = try #require(ctx.makeImage())
    try writeCGImage(cg, to: url, withMetadata: withMetadata)
    return url
}

private func writeCGImage(_ image: CGImage, to url: URL, withMetadata: Bool) throws {
    let uti: String = url.pathExtension.lowercased() == "jpg" ? "public.jpeg" : "public.png"
    let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, uti as CFString, 1, nil))
    let props: [CFString: Any] = withMetadata ? [
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 46.5, kCGImagePropertyGPSLongitude: 6.6],
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "private-note"],
    ] : [:]
    CGImageDestinationAddImage(dest, image, props as CFDictionary)
    #expect(CGImageDestinationFinalize(dest))
}

private func makePDFFile(in folder: URL, name: String, pages: Int = 2, heavyImage: Bool = false,
                         author: String? = nil) throws -> URL {
    let url = folder.appending(path: name)
    let document = PDFDocument()
    for index in 0..<pages {
        let size = heavyImage ? CGSize(width: 1200, height: 1200) : CGSize(width: 300, height: 400)
        let width = Int(size.width), height = Int(size.height)
        let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        // Draw noisy gradient bands when testing compression so raw raster size is substantial.
        for strip in 0..<(heavyImage ? 60 : 4) {
            let hue = CGFloat((strip + index * 7) % 60) / 60.0
            ctx.setFillColor(CGColor(red: hue, green: 1 - hue * 0.5, blue: 0.4 + hue * 0.4, alpha: 1))
            let y = CGFloat(strip) * (size.height / CGFloat(heavyImage ? 60 : 4))
            ctx.fill(CGRect(x: 0, y: y, width: size.width, height: size.height / CGFloat(heavyImage ? 60 : 4) + 1))
        }
        let cg = try #require(ctx.makeImage())
        let nsImage = NSImage(cgImage: cg, size: NSSize(width: 300, height: 300))
        let page = try #require(PDFPage(image: nsImage))
        document.insert(page, at: index)
    }
    if let author {
        document.documentAttributes = [PDFDocumentAttribute.authorAttribute: author,
                                       PDFDocumentAttribute.titleAttribute: "Secret Title"]
    }
    #expect(document.write(to: url))
    return url
}

private func makeSampleVideo(in folder: URL, name: String = "clip.mov") async throws -> URL {
    let url = folder.appending(path: name)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let width = 160, height = 120
    let settings: [String: Any] = [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height,
    ]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height,
    ])
    #expect(writer.canAdd(input))
    writer.add(input)
    #expect(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<8 {
        while !input.isReadyForMoreMediaData {
            try await Task.sleep(for: .milliseconds(5))
        }
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32ARGB, nil, &buffer)
        #expect(status == kCVReturnSuccess)
        let pixelBuffer = try #require(buffer)
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
            let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
            memset(base, Int32(30 + frame * 25), bytesPerRow * height)
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
        let time = CMTime(value: CMTimeValue(frame), timescale: 10)
        #expect(adaptor.append(pixelBuffer, withPresentationTime: time))
    }
    input.markAsFinished()
    await writer.finishWriting()
    #expect(writer.status == .completed)
    return url
}

// MARK: Configuration and new built-in targets

@Test func dropZoneDecodesNewBuiltInTargetsHEICAndShelfSettings() throws {
    let configuration = try JSONDecoder().decode(Configuration.self, from: Data(#"""
    {"dropZone":{
        "enabled":true,
        "targets":["shelf","removeBackground","reducePDF","extractText","zip","copy"],
        "image":{"format":"heic","quality":0.75,"maxSize":1600},
        "shelf":{"pdfQuality":"small","videoPreset":"hevc","autoCatchScreenshots":true,"persistPinned":false,"autoRemoveAfterDrag":true}
     },
     "widgets":[]}
    """#.utf8))
    let zone = configuration.dropZone
    #expect(zone.targets.map(\.id) == ["shelf", "removeBackground", "reducePDF", "extractText", "zip", "copy"])
    #expect(zone.image == DropImageSettings(format: .heic, quality: 0.75, maxSize: 1600))
    #expect(zone.shelf == DropShelfSettings(pdfQuality: .small, videoPreset: .hevc,
                                            autoCatchScreenshots: true, persistPinned: false, autoRemoveAfterDrag: true))
}

@Test func newBuiltInDropTargetsAcceptOnlyMatchingPayloads() {
    let image = URL(filePath: "/tmp/pic.png")
    let pdf = URL(filePath: "/tmp/doc.pdf")
    let video = URL(filePath: "/tmp/demo.mp4")
    let zip = URL(filePath: "/tmp/bundle.zip")
    let txt = URL(filePath: "/tmp/notes.txt")
    let textOnly = DropPayload(text: "hello")

    #expect(DropPayload(files: [image]).accepts(.builtIn(.removeBackground)))
    #expect(DropPayload(imageData: Data([1])).accepts(.builtIn(.removeBackground)))
    #expect(!DropPayload(files: [pdf]).accepts(.builtIn(.removeBackground)))

    #expect(DropPayload(files: [pdf]).accepts(.builtIn(.reducePDF)))
    #expect(!DropPayload(files: [image]).accepts(.builtIn(.reducePDF)))

    #expect(DropPayload(files: [image]).accepts(.builtIn(.extractText)))
    #expect(DropPayload(files: [pdf]).accepts(.builtIn(.extractText)))
    #expect(DropPayload(imageData: Data([1])).accepts(.builtIn(.extractText)))
    #expect(!DropPayload(files: [txt]).accepts(.builtIn(.extractText)))

    #expect(DropPayload(files: [video]).accepts(.builtIn(.compressVideo)))
    #expect(!DropPayload(files: [pdf]).accepts(.builtIn(.compressVideo)))

    #expect(DropPayload(files: [txt]).accepts(.builtIn(.zip)))
    #expect(!DropPayload(files: [zip]).accepts(.builtIn(.zip)))
    #expect(DropPayload(files: [zip, txt]).accepts(.builtIn(.zip)))
    #expect(!textOnly.accepts(.builtIn(.zip)))
}

@MainActor @Test func overlayTargetsFilterOutImpossibleActionsForDroppedFileType() {
    let zone = DropZone()
    let config = DropZoneConfiguration()
    zone.showSample(SceneFile.DropZone(payload: .files), configuration: config)
    // Sample `.files` is a PDF: no image or video targets should appear.
    let pdfIDs = zone.targets.map(\.id)
    #expect(pdfIDs.contains("shelf") && pdfIDs.contains("reducePDF") && pdfIDs.contains("extractText") && pdfIDs.contains("zip"))
    #expect(!pdfIDs.contains("removeBackground") && !pdfIDs.contains("image") && !pdfIDs.contains("compressVideo"))

    zone.showSample(SceneFile.DropZone(payload: .image), configuration: config)
    let imageIDs = zone.targets.map(\.id)
    #expect(imageIDs.contains("removeBackground") && imageIDs.contains("image") && imageIDs.contains("extractText"))
    #expect(!imageIDs.contains("reducePDF") && !imageIDs.contains("compressVideo"))

    zone.showSample(SceneFile.DropZone(payload: .text), configuration: config)
    #expect(zone.targets.map(\.id) == ["shelf", "copy", "share"])

    // When none of the configured targets match the payload, return empty instead of showing impossible actions.
    var pdfOnly = DropZoneConfiguration()
    pdfOnly.targets = [.builtIn(.reducePDF)]
    zone.showSample(SceneFile.DropZone(payload: .text), configuration: pdfOnly)
    #expect(zone.targets.isEmpty)
}

@Test func aShelfEditPreservesSiblingShelfSettings() throws {
    var ids: [String] = []
    let root: [String: ConfigurationValue] = ["dropZone": .object(["shelf": .object(["pdfQuality": .string("small")])])]
    let edited = try ConfigurationEdit(action: .dropZone, properties: ["shelf": .object(["autoCatchScreenshots": .bool(true)])])
        .applying(to: root, widgetIDs: &ids)
    #expect(edited["dropZone"] == .object(["shelf": .object(["pdfQuality": .string("small"), "autoCatchScreenshots": .bool(true)])]))
}

// MARK: Store: Pinning, Persistence, Undo, Paste

@MainActor @Test func pinnedItemsStayOnTopSurviveClearAndPersistAcrossRestarts() async throws {
    let sessionA = try makeTempFolder()
    let sessionB = try makeTempFolder()
    let persist = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: sessionA)
        try? FileManager.default.removeItem(at: sessionB)
        try? FileManager.default.removeItem(at: persist)
    }

    let ownedTemp = sessionA.appending(path: "cutout.png")
    try Data("png-bytes".utf8).write(to: ownedTemp)
    let unpinnedOwned = sessionA.appending(path: "ephemeral.png")
    try Data("temp-bytes".utf8).write(to: unpinnedOwned)

    let storeA = DropShelfStore(folder: sessionA, persistenceFolder: persist)
    storeA.add([ShelfItem(.file(unpinnedOwned)), ShelfItem(.file(ownedTemp), badge: "No BG"), ShelfItem(.text("Keep me"))],
               owned: [ownedTemp, unpinnedOwned])
    let textID = try #require(storeA.items.first { $0.textValue == "Keep me" }?.id)
    let cutoutID = try #require(storeA.items.first { $0.fileURL?.lastPathComponent == "cutout.png" }?.id)

    storeA.togglePin(textID)
    storeA.togglePin(cutoutID)
    await storeA.waitForPendingPromotions()
    #expect(storeA.items.prefix(2).allSatisfy { $0.isPinned })

    // Normal clear removes only unpinned items.
    storeA.clear()
    #expect(storeA.items.count == 2)
    #expect(!FileManager.default.fileExists(atPath: unpinnedOwned.path))

    // Shutdown preserves pinned items and their promoted owned files.
    storeA.shutdown()

    let storeB = DropShelfStore(folder: sessionB, persistenceFolder: persist)
    storeB.loadPersistedPinnedIfNeeded()
    #expect(storeB.items.count == 2)
    #expect(storeB.items.allSatisfy { $0.isPinned })
    let restoredCutout = try #require(storeB.items.compactMap(\.fileURL).first)
    #expect(FileManager.default.fileExists(atPath: restoredCutout.path))
    #expect(try String(contentsOf: restoredCutout, encoding: .utf8) == "png-bytes")

    // Clearing with includePinned empties everything.
    storeB.clear(includePinned: true)
    #expect(storeB.items.isEmpty)

    // Turning persistence off cleans up Pinned/ and pinned.json.
    storeB.setPersistPinned(false)
    #expect(!FileManager.default.fileExists(atPath: persist.appending(path: "pinned.json").path))
    #expect(!FileManager.default.fileExists(atPath: persist.appending(path: "Pinned").path))

    // Distinct configurations get isolated persistence folders.
    let folderA = DropShelfStore.persistenceFolder(for: URL(filePath: "/tmp/a/config.json"))
    let folderB = DropShelfStore.persistenceFolder(for: URL(filePath: "/tmp/b/config.json"))
    #expect(folderA != folderB)
}

@MainActor @Test func undoAfterPinningAnotherItemProducesNoDuplicateIDsAndKeepsThePin() async throws {
    let session = try makeTempFolder()
    let persist = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: session)
        try? FileManager.default.removeItem(at: persist)
    }
    let fileB = session.appending(path: "b.png")
    try Data("b".utf8).write(to: fileB)
    let store = DropShelfStore(folder: session, persistenceFolder: persist)
    store.undoTime = .seconds(3600)
    store.add([ShelfItem(.text("A")), ShelfItem(.file(fileB))], owned: [fileB])
    let idA = try #require(store.items.first { $0.textValue == "A" }?.id)
    let idB = try #require(store.items.first { $0.fileURL?.lastPathComponent == "b.png" }?.id)

    store.remove(idA, allowUndo: true)
    store.togglePin(idB)
    await store.waitForPendingPromotions()
    store.undo()

    let ids = store.items.map(\.id)
    #expect(ids.count == 2 && Set(ids).count == 2)
    let itemB = try #require(store.items.first { $0.id == idB })
    #expect(itemB.isPinned)
    #expect(FileManager.default.fileExists(atPath: try #require(itemB.fileURL).path))
    #expect(store.items.contains { $0.id == idA })
}

@MainActor @Test func undoClearAndRemoveRestoresItemsAndDefersTempFileDeletion() throws {
    let folder = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let owned = folder.appending(path: "generated.png")
    try Data("data".utf8).write(to: owned)

    let store = DropShelfStore(folder: folder)
    store.add([ShelfItem(.file(owned)), ShelfItem(.text("note"))], owned: [owned])
    #expect(store.items.count == 2)

    store.clear(allowUndo: true)
    #expect(store.items.isEmpty && store.canUndo)
    // Owned file is still on disk until undo expires or commits.
    #expect(FileManager.default.fileExists(atPath: owned.path))

    store.undo()
    #expect(store.items.count == 2 && !store.canUndo)
    #expect(FileManager.default.fileExists(atPath: owned.path))

    // Once committed, the deferred temp file is deleted.
    store.clear(allowUndo: true)
    store.commitUndo()
    #expect(!store.canUndo && !FileManager.default.fileExists(atPath: owned.path))
}

@MainActor @Test func pasteFromPasteboardAddsTextAndLinks() async throws {
    let folder = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = DropShelfStore(folder: folder)
    let pasteboard = NSPasteboard.withUniqueName()
    pasteboard.clearContents()
    pasteboard.setString("Hello from clipboard", forType: .string)

    let added = try await store.paste(from: pasteboard)
    #expect(added == 1)
    #expect(store.items.first?.textValue == "Hello from clipboard")
}

// MARK: Image, OCR, and QR actions

@Test func imageConvertResizeStripMetadataRotateAndToPDFWorkNatively() async throws {
    let folder = try makeTempFolder()
    let out = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: out)
    }

    let source = try makeImageFile(in: folder, name: "photo.jpg", width: 400, height: 200, withMetadata: true)

    // Convert & resize 50%
    let resized = try await DropShelfActions.convertImage(file: source, format: .png, scale: 0.5, into: out)
    let resizedURL = try #require(resized.items.first?.fileURL)
    let resizedSource = try #require(CGImageSourceCreateWithURL(resizedURL as CFURL, nil))
    let resizedProps = try #require(CGImageSourceCopyPropertiesAtIndex(resizedSource, 0, nil) as? [CFString: Any])
    #expect(resizedProps[kCGImagePropertyPixelWidth] as? Int == 200)
    #expect(resizedProps[kCGImagePropertyPixelHeight] as? Int == 100)

    // Strip metadata keeps dimensions and removes GPS/EXIF comment
    let stripped = try await DropShelfActions.stripImageMetadata(file: source, into: out)
    let strippedURL = try #require(stripped.items.first?.fileURL)
    let strippedSource = try #require(CGImageSourceCreateWithURL(strippedURL as CFURL, nil))
    let strippedProps = try #require(CGImageSourceCopyPropertiesAtIndex(strippedSource, 0, nil) as? [CFString: Any])
    #expect(strippedProps[kCGImagePropertyPixelWidth] as? Int == 400)
    #expect(strippedProps[kCGImagePropertyGPSDictionary] == nil)
    #expect((strippedProps[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifUserComment] == nil)

    // Rotate 90° swaps width and height
    let rotated = try await DropShelfActions.rotateImage(file: source, clockwise: true, into: out)
    let rotatedURL = try #require(rotated.items.first?.fileURL)
    let rotatedSource = try #require(CGImageSourceCreateWithURL(rotatedURL as CFURL, nil))
    let rotatedProps = try #require(CGImageSourceCopyPropertiesAtIndex(rotatedSource, 0, nil) as? [CFString: Any])
    #expect(rotatedProps[kCGImagePropertyPixelWidth] as? Int == 200)
    #expect(rotatedProps[kCGImagePropertyPixelHeight] as? Int == 400)

    // Images → PDF combines multiple images into a multi-page PDF
    let pdfOut = try await DropShelfActions.imagesToPDF(files: [source, resizedURL], into: out)
    let pdfURL = try #require(pdfOut.items.first?.fileURL)
    let doc = try #require(PDFDocument(url: pdfURL))
    #expect(doc.pageCount == 2)
}

@Test func qrCodeRoundTripsThroughVisionBarcodeScanner() async throws {
    let folder = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }

    let generated = try await DropShelfActions.generateQRCode(for: "https://stablebar.app/shelf", label: "stablebar", into: folder)
    let qrURL = try #require(generated.items.first?.fileURL)
    #expect(FileManager.default.fileExists(atPath: qrURL.path))

    let scanned = try await DropShelfActions.scanBarcodes(file: qrURL)
    #expect(scanned.items.first?.linkURL?.absoluteString == "https://stablebar.app/shelf")
}

@Test func visionOCRExtractsTextFromRenderedImage() async throws {
    let folder = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }

    let imageURL = try makeImageFile(in: folder, name: "sign.png", width: 520, height: 140, text: "STABLEBAR 2026")
    let result = try await DropShelfActions.extractText(from: imageURL)
    let extracted = try #require(result.items.first?.textValue)
    #expect(extracted.uppercased().contains("STABLEBAR"))
    #expect(result.items.first?.badge == "OCR")
}

// MARK: PDF actions

/// A page of text saved without metadata, which no preset can make smaller.
private func makeCompactPDFFile(in folder: URL, name: String) throws -> URL {
    let drawn = folder.appending(path: "drawn \(name)")
    var page = CGRect(x: 0, y: 0, width: 612, height: 792)
    let context = try #require(CGContext(drawn as CFURL, mediaBox: &page, nil))
    context.beginPDFPage(nil)
    context.textPosition = CGPoint(x: 72, y: 700)
    CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Dear reader, this letter is already small.")), context)
    context.endPDFPage()
    context.closePDF()
    let url = folder.appending(path: name)
    let document = try #require(PDFDocument(url: drawn))
    document.documentAttributes = [:]
    #expect(document.write(to: url))
    try FileManager.default.removeItem(at: drawn)
    return url
}

@Test(arguments: DropShelfSettings.PDFQuality.allCases)
func reducePDFKeepsTheOriginalWhenItCannotShrink(quality: DropShelfSettings.PDFQuality) async throws {
    let folder = try makeTempFolder()
    let out = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: out)
    }
    let letter = try makeCompactPDFFile(in: folder, name: "letter.pdf")
    let before = try Data(contentsOf: letter)

    let result = try await DropShelfActions.reducePDFSize(file: letter, quality: quality, into: out)

    #expect(result.keptOriginal && result.items.map(\.fileURL) == [letter])
    #expect(result.items.first?.badge == nil)
    #expect(result.items.first?.detail?.hasSuffix("already compact") == true)
    #expect(result.toastTitle == "PDF already compact")
    // The shelf deletes the files it owns, so it must never own the user's original.
    #expect(result.ownedFiles.isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)
    #expect(try Data(contentsOf: letter) == before)
}

@Test(arguments: DropShelfSettings.PDFQuality.allCases)
func reducePDFAddsACopyThatIsSmaller(quality: DropShelfSettings.PDFQuality) async throws {
    let folder = try makeTempFolder()
    let out = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: out)
    }
    let deck = try makePDFFile(in: folder, name: "deck.pdf", heavyImage: true)
    let before = try #require(DropShelfActions.fileSize(of: deck))

    let result = try await DropShelfActions.reducePDFSize(file: deck, quality: quality, into: out)

    let copy = try #require(result.items.first?.fileURL)
    let after = try #require(DropShelfActions.fileSize(of: copy))
    #expect(copy != deck && Double(after) <= Double(before) * 0.95, "\(before) → \(after)")
    #expect(result.toastTitle == "Reduced PDF size" && !result.keptOriginal)
    #expect(result.ownedFiles == [copy.standardizedFileURL])
}

@Test func aCopyIsWorthKeepingFromFivePercentSaved() {
    #expect(DropShelfActions.isWorthKeeping(copySize: 95, originalSize: 100))
    #expect(!DropShelfActions.isWorthKeeping(copySize: 96, originalSize: 100))
    #expect(!DropShelfActions.isWorthKeeping(copySize: 100, originalSize: 100))
    #expect(!DropShelfActions.isWorthKeeping(copySize: 120, originalSize: 100))
    #expect(!DropShelfActions.isWorthKeeping(copySize: nil, originalSize: 100))
    #expect(!DropShelfActions.isWorthKeeping(copySize: 50, originalSize: nil))
}

@MainActor @Test func aBatchOfPDFsNeverCountsAKeptOriginalAsReduced() async throws {
    let folder = try makeTempFolder()
    let out = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: out)
    }
    let letter = try makeCompactPDFFile(in: folder, name: "letter.pdf")
    let deck = try makePDFFile(in: folder, name: "deck.pdf", heavyImage: true)
    func reduce(_ files: [URL]) async throws -> ShelfActionOutput {
        try await DropShelfActionRunner.collectPerFile(
            files.map(DropFileReference.init), toastTitle: { "Reduced \($0)" },
            keptTitle: { "\($0) already compact" }, toastSymbol: "doc"
        ) { try await DropShelfActions.reducePDFSize(file: $0, quality: .balanced, into: out) }
    }

    let kept = try await reduce([letter])
    #expect(kept.toastTitle == "PDF already compact" && kept.items.map(\.fileURL) == [letter])

    let mixed = try await reduce([letter, deck])
    #expect(mixed.toastTitle == "Reduced 1" && mixed.toastDetail == "1 already compact")
    #expect(mixed.items.count == 2 && mixed.ownedFiles.count == 1)
    #expect(!mixed.ownedFiles.contains(letter.standardizedFileURL))
}

@Test func pdfReduceMergeSplitExportRotateStripAndEncryptWorkNatively() async throws {
    let folder = try makeTempFolder()
    let out = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: out)
    }

    let heavy = try makePDFFile(in: folder, name: "deck.pdf", pages: 2, heavyImage: true, author: "Jane Doe")
    let extra = try makePDFFile(in: folder, name: "appendix.pdf", pages: 1)

    // Reduce PDF size
    let beforeBytes = try #require(DropShelfActions.fileSize(of: heavy))
    let reduced = try await DropShelfActions.reducePDFSize(file: heavy, quality: .small, into: out)
    let reducedURL = try #require(reduced.items.first?.fileURL)
    let afterBytes = try #require(DropShelfActions.fileSize(of: reducedURL))
    #expect(afterBytes < beforeBytes)
    #expect(PDFDocument(url: reducedURL)?.pageCount == 2)
    #expect(reduced.items.first?.badge?.hasPrefix("-") == true)

    // Merge PDFs
    let merged = try await DropShelfActions.mergePDFs(files: [heavy, extra], into: out)
    let mergedURL = try #require(merged.items.first?.fileURL)
    #expect(PDFDocument(url: mergedURL)?.pageCount == 3)

    // Split PDF
    let split = try await DropShelfActions.splitPDF(file: mergedURL, into: out)
    #expect(split.items.count == 3)
    for item in split.items {
        let pageURL = try #require(item.fileURL)
        #expect(PDFDocument(url: pageURL)?.pageCount == 1)
    }
    await #expect(throws: (any Error).self) {
        _ = try await DropShelfActions.splitPDF(file: extra, into: out)
    }

    // Export pages as PNG
    let exported = try await DropShelfActions.exportPDFPagesAsImages(file: heavy, into: out)
    #expect(exported.items.count == 2)
    #expect(exported.items.allSatisfy { $0.fileURL?.pathExtension == "png" })

    // Rotate PDF
    let rotated = try await DropShelfActions.rotatePDF(file: extra, clockwise: true, into: out)
    let rotatedDoc = try #require(rotated.items.first?.fileURL.flatMap(PDFDocument.init(url:)))
    #expect(rotatedDoc.page(at: 0)?.rotation == 90)

    // Strip metadata
    let cleaned = try await DropShelfActions.stripPDFMetadata(file: heavy, into: out)
    let cleanedDoc = try #require(cleaned.items.first?.fileURL.flatMap(PDFDocument.init(url:)))
    #expect(cleanedDoc.documentAttributes?[PDFDocumentAttribute.authorAttribute] == nil)

    // Encrypt PDF
    let locked = try await DropShelfActions.encryptPDF(file: extra, password: "shelf-pass", into: out)
    let lockedURL = try #require(locked.items.first?.fileURL)
    let lockedDoc = try #require(PDFDocument(url: lockedURL))
    #expect(lockedDoc.isLocked)
    #expect(lockedDoc.unlock(withPassword: "shelf-pass"))
}

// MARK: Archives

@Test func zipAndUnzipRoundTripMultipleFilesFromDifferentFolders() async throws {
    let dirA = try makeTempFolder()
    let dirB = try makeTempFolder()
    let out = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: dirA)
        try? FileManager.default.removeItem(at: dirB)
        try? FileManager.default.removeItem(at: out)
    }

    let fileA = dirA.appending(path: "alpha.txt")
    let fileB = dirB.appending(path: "beta.txt")
    try Data("hello alpha".utf8).write(to: fileA)
    try Data("hello beta".utf8).write(to: fileB)

    let zipped = try await DropShelfActions.zipFiles([fileA, fileB], into: out)
    let zipURL = try #require(zipped.items.first?.fileURL)
    #expect(zipURL.pathExtension == "zip")

    let unzipped = try await DropShelfActions.unzipFile(zipURL, into: out)
    let names = unzipped.items.compactMap { $0.fileURL?.lastPathComponent }.sorted()
    #expect(names == ["alpha.txt", "beta.txt"])
    let restoredA = try #require(unzipped.items.compactMap(\.fileURL).first { $0.lastPathComponent == "alpha.txt" })
    #expect(try String(contentsOf: restoredA, encoding: .utf8) == "hello alpha")
}

// MARK: Video actions

@Test func videoCompressGIFAndStripAudioWorkNatively() async throws {
    let folder = try makeTempFolder()
    let out = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: out)
    }

    let clip = try await makeSampleVideo(in: folder)

    let compressed = try await DropShelfActions.compressVideo(file: clip, preset: .hd720, into: out)
    let compressedURL = try #require(compressed.items.first?.fileURL)
    #expect(FileManager.default.fileExists(atPath: compressedURL.path))

    let gif = try await DropShelfActions.videoToGIF(file: clip, fps: 8, maxWidth: 160, into: out)
    let gifURL = try #require(gif.items.first?.fileURL)
    let gifSource = try #require(CGImageSourceCreateWithURL(gifURL as CFURL, nil))
    #expect(CGImageSourceGetCount(gifSource) >= 2)

    let muted = try await DropShelfActions.stripAudio(file: clip, into: out)
    let mutedURL = try #require(muted.items.first?.fileURL)
    let mutedAsset = AVURLAsset(url: mutedURL)
    let audioTracks = try await mutedAsset.loadTracks(withMediaType: .audio)
    let videoTracks = try await mutedAsset.loadTracks(withMediaType: .video)
    #expect(audioTracks.isEmpty && !videoTracks.isEmpty)
}

// MARK: Links, text, save beside original, rename, screenshot detection

@Test func linkCleaningJSONFormattingTextSavingRenameAndSaveBesideWork() async throws {
    let sourceDir = try makeTempFolder()
    let shelfDir = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: sourceDir)
        try? FileManager.default.removeItem(at: shelfDir)
    }

    // Clean link
    let dirty = try #require(URL(string: "https://example.com/post?id=42&utm_source=twitter&fbclid=abc"))
    let cleaned = DropShelfActions.cleanLink(dirty)
    #expect(cleaned.removed == 2)
    #expect(cleaned.url.absoluteString == "https://example.com/post?id=42")

    // JSON formatting
    #expect(DropShelfActions.isJSON(#"{"b":1,"a":2}"#))
    #expect(!DropShelfActions.isJSON("plain text"))
    let pretty = try DropShelfActions.formatJSON(#"{"b":1,"a":2}"#)
    #expect(pretty.contains("\n"))

    // Save text as file
    let savedText = try await DropShelfActions.saveTextAsFile("# Hello", title: "Release Notes", extension: "md", into: shelfDir)
    let mdURL = try #require(savedText.items.first?.fileURL)
    #expect(mdURL.lastPathComponent == "Release Notes.md")
    #expect(try String(contentsOf: mdURL, encoding: .utf8) == "# Hello")

    // Rename owned file preserves extension and blocks traversal
    let renamed = try await DropShelfActions.renameOwnedFile(mdURL, to: "Changelog")
    #expect(renamed.lastPathComponent == "Changelog.md")
    await #expect(throws: (any Error).self) { _ = try await DropShelfActions.renameOwnedFile(renamed, to: "../escape") }
    await #expect(throws: (any Error).self) { _ = try await DropShelfActions.renameOwnedFile(renamed, to: "a/b") }

    // Save beside original writes without overwriting
    let orig = sourceDir.appending(path: "report.pdf")
    try Data("orig".utf8).write(to: orig)
    let beside = try await DropShelfActions.saveBesideOriginal(file: renamed, source: orig)
    #expect(beside.deletingLastPathComponent().standardizedFileURL == sourceDir.standardizedFileURL)
    #expect(beside.lastPathComponent == "Changelog.md")
    let beside2 = try await DropShelfActions.saveBesideOriginal(file: renamed, source: orig)
    #expect(beside2.lastPathComponent == "Changelog 2.md")
}

@Test func rotatingAGrayscaleImageSucceedsInSRGBCanvas() async throws {
    let folder = try makeTempFolder()
    let out = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: out)
    }
    let grayURL = folder.appending(path: "gray.png")
    let ctx = try #require(CGContext(data: nil, width: 120, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
    ctx.setFillColor(gray: 0.5, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 60))
    let grayImage = try #require(ctx.makeImage())
    let dest = try #require(CGImageDestinationCreateWithURL(grayURL as CFURL, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(dest, grayImage, nil)
    #expect(CGImageDestinationFinalize(dest))

    let rotated = try await DropShelfActions.rotateImage(file: grayURL, clockwise: true, into: out)
    let rotatedURL = try #require(rotated.items.first?.fileURL)
    let source = try #require(CGImageSourceCreateWithURL(rotatedURL as CFURL, nil))
    let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    #expect(props[kCGImagePropertyPixelWidth] as? Int == 60)
    #expect(props[kCGImagePropertyPixelHeight] as? Int == 120)
}

@MainActor @Test func autoRemoveAfterDragRetainsOwnedFilesUntilShutdown() throws {
    let folder = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let draggedFile = folder.appending(path: "upload.png")
    try Data("pixels".utf8).write(to: draggedFile)

    let store = DropShelfStore(folder: folder)
    store.add([ShelfItem(.file(draggedFile))], owned: [draggedFile])
    let id = try #require(store.items.first?.id)

    store.remove(Set([id]), allowUndo: true, retainOwnedFilesUntilQuit: true)
    store.commitUndo()
    // File stays on disk after undo expires so receiving apps can finish reading or uploading it.
    #expect(store.items.isEmpty)
    #expect(FileManager.default.fileExists(atPath: draggedFile.path))

    // Shutdown deletes retained session files cleanly.
    store.shutdown()
    #expect(!FileManager.default.fileExists(atPath: draggedFile.path))
}

@MainActor @Test func collectPerFileKeepsSuccessfulOutputsWhenOneFileFails() async throws {
    let folder = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let good = folder.appending(path: "good.txt")
    let bad = folder.appending(path: "bad.txt")
    try Data("ok".utf8).write(to: good)
    try Data("fail".utf8).write(to: bad)

    let result = try await DropShelfActionRunner.collectPerFile(
        [good, bad].map(DropFileReference.init),
        toastTitle: { "Processed \($0)" },
        toastSymbol: "checkmark"
    ) { url in
        if url.lastPathComponent == "bad.txt" {
            throw CommandFailure(message: "corrupt")
        }
        return ShelfActionOutput(items: [ShelfItem(.file(url))], ownedFiles: [])
    }
    #expect(result.items.count == 1)
    #expect(result.items.first?.fileURL == good)
    #expect(result.toastDetail?.contains("1 failed") == true)
}

@MainActor @Test func undoOnAFullShelfDeletesEvictedOwnedFile() throws {
    let folder = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let oldestOwned = folder.appending(path: "oldest.png")
    try Data("old".utf8).write(to: oldestOwned)

    let store = DropShelfStore(folder: folder)
    var initial: [ShelfItem] = [ShelfItem(.file(oldestOwned))]
    initial.append(contentsOf: (1..<DropShelfStore.limit).map { ShelfItem(.text("item \($0)")) })
    store.add(initial, owned: [oldestOwned])
    #expect(store.items.count == DropShelfStore.limit)

    // Remove the newest item with undo, add a replacement so the shelf is full again, then Undo.
    let newestID = try #require(store.items.first?.id)
    store.remove(newestID, allowUndo: true)
    store.add([ShelfItem(.text("brand new"))])
    #expect(store.items.count == DropShelfStore.limit)
    store.undo()
    #expect(store.items.count == DropShelfStore.limit)
    // The evicted oldest owned item was deleted cleanly rather than leaked in temp.
    #expect(!FileManager.default.fileExists(atPath: oldestOwned.path))
}

@Test func unzippingMoreThanEightEntriesReturnsSingleExtractionFolder() async throws {
    let sourceDir = try makeTempFolder()
    let out = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: sourceDir)
        try? FileManager.default.removeItem(at: out)
    }
    var files: [URL] = []
    for i in 1...10 {
        let file = sourceDir.appending(path: "f\(i).txt")
        try Data("v\(i)".utf8).write(to: file)
        files.append(file)
    }
    let zipped = try await DropShelfActions.zipFiles(files, into: out)
    let zipURL = try #require(zipped.items.first?.fileURL)

    let unzipped = try await DropShelfActions.unzipFile(zipURL, into: out)
    #expect(unzipped.items.count == 1)
    let folderURL = try #require(unzipped.items.first?.fileURL)
    #expect(unzipped.items.first?.isDirectory == true)
    #expect(unzipped.ownedFiles == [folderURL.standardizedFileURL])
}

@Test func screenshotWatcherRecognizesMacOSScreenCaptureAttribute() throws {
    let folder = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }

    let random = try makeImageFile(in: folder, name: "diagram.png", width: 40, height: 40)
    #expect(!DropShelfScreenshotWatcher.isScreenshotFile(random))

    let capture = try makeImageFile(in: folder, name: "capture.png", width: 40, height: 40)
    let value: [UInt8] = [1]
    #expect(setxattr(capture.path, "com.apple.metadata:kMDItemIsScreenCapture", value, value.count, 0, 0) == 0)
    #expect(DropShelfScreenshotWatcher.isScreenshotFile(capture))
    // An older screenshot renamed or moved later must not re-trigger capture.
    #expect(!DropShelfScreenshotWatcher.isScreenshotFile(capture, now: Date().addingTimeInterval(120)))
}

@Test func videoOutputTypeMatchesExtensionToSelectedContainer() {
    let mp4 = DropShelfActions.chooseVideoOutputType(from: [.mp4, .mov], preferred: .mp4)
    #expect(mp4?.fileType == .mp4 && mp4?.extension == "mp4")

    let fallbackMov = DropShelfActions.chooseVideoOutputType(from: [.mov], preferred: .mp4)
    #expect(fallbackMov?.fileType == .mov && fallbackMov?.extension == "mov")

    let fallbackM4v = DropShelfActions.chooseVideoOutputType(from: [.m4v], preferred: .mov)
    #expect(fallbackM4v?.fileType == .m4v && fallbackM4v?.extension == "m4v")

    #expect(DropShelfActions.chooseVideoOutputType(from: [], preferred: .mp4) == nil)
}

@MainActor @Test func pinnedPersistenceFailureSurfacesErrorAndClearsOnRecovery() throws {
    let temp = try makeTempFolder()
    let validPersist = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: temp)
        try? FileManager.default.removeItem(at: validPersist)
    }
    // A regular file at the persistence folder path forces directory creation and writes to fail.
    let blocker = temp.appending(path: "not-a-directory")
    try Data("block".utf8).write(to: blocker)

    let store = DropShelfStore(folder: temp, persistenceFolder: blocker)
    var reported: [String] = []
    store.onPersistenceError = { reported.append($0) }
    store.add([ShelfItem(.text("Keep me"))])
    let id = try #require(store.items.first?.id)
    store.togglePin(id)

    #expect(store.persistenceError != nil)
    #expect(reported.count == 1)

    // Switching to a writable folder and saving clears the error.
    store.configurePersistence(folder: validPersist, enabled: true)
    #expect(store.persistenceError == nil)
}

@MainActor @Test func shutdownKeepsAdoptedPinnedFileEvenWhenPromotionContinuationRunsLate() async throws {
    let sessionDir = try makeTempFolder()
    let persistDir = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: sessionDir)
        try? FileManager.default.removeItem(at: persistDir)
    }

    let file = sessionDir.appending(path: "clip.dat")
    try Data(repeating: 0xAB, count: 4096).write(to: file)

    let store = DropShelfStore(folder: sessionDir, persistenceFolder: persistDir)
    store.add([ShelfItem(.file(file))], owned: [file])
    let id = try #require(store.items.first?.id)
    store.togglePin(id)
    // Quit immediately while the background promotion may be in flight or just finished on disk.
    store.shutdown()
    // Let any cancelled promotion task continuation run on the main actor.
    for _ in 0..<10 { await Task.yield() }

    let reloaded = DropShelfStore(folder: sessionDir, persistenceFolder: persistDir)
    reloaded.loadPersistedPinnedIfNeeded()
    let restoredURL = try #require(reloaded.items.first?.fileURL)
    #expect(FileManager.default.fileExists(atPath: restoredURL.path))
    #expect(try Data(contentsOf: restoredURL) == Data(repeating: 0xAB, count: 4096))
}

@MainActor @Test func finishShuttingDownWaitsForPendingPromotions() async throws {
    let sessionDir = try makeTempFolder()
    let persistDir = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: sessionDir)
        try? FileManager.default.removeItem(at: persistDir)
    }

    let file = sessionDir.appending(path: "promo.dat")
    try Data("payload".utf8).write(to: file)

    let store = DropShelfStore(folder: sessionDir, persistenceFolder: persistDir)
    store.add([ShelfItem(.file(file))], owned: [file])
    let id = try #require(store.items.first?.id)
    store.togglePin(id)

    var finished = false
    let deferred = store.finishShuttingDown { finished = true }
    if deferred {
        try await awaitCondition { finished }
    }
    let reloaded = DropShelfStore(folder: sessionDir, persistenceFolder: persistDir)
    reloaded.loadPersistedPinnedIfNeeded()
    let restoredURL = try #require(reloaded.items.first?.fileURL)
    #expect(FileManager.default.fileExists(atPath: restoredURL.path))
}

@MainActor @Test func screenshotWatcherDistinguishesMissingFolderAndReopensAfterDirectoryReplacement() async throws {
    #expect(DropShelfScreenshotWatcher.classifyError(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))) == .permissionDenied)
    #expect(DropShelfScreenshotWatcher.classifyError(NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))) == .permissionDenied)
    #expect(DropShelfScreenshotWatcher.classifyError(NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)) == .permissionDenied)
    #expect(DropShelfScreenshotWatcher.classifyError(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))) == .missingFolder)
    #expect(DropShelfScreenshotWatcher.classifyError(NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoSuchFileError)) == .missingFolder)
    #expect(DropShelfScreenshotWatcher.classifyError(NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))) == .other)
    let wrapped = NSError(domain: NSCocoaErrorDomain, code: 0,
                          userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))])
    #expect(DropShelfScreenshotWatcher.classifyError(wrapped) == .permissionDenied)

    let root = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let target = root.appending(path: "Shots", directoryHint: .isDirectory)

    let watcher = DropShelfScreenshotWatcher()
    defer { watcher.stop() }
    var deniedCount = 0
    watcher.onAccessDenied = { _ in deniedCount += 1 }

    // Missing folder reports a non-permission message and never triggers the Privacy & Security denial path.
    watcher.setEnabled(true, folder: target)
    try await awaitCondition { watcher.accessError != nil }
    #expect(deniedCount == 0)
    #expect(watcher.accessError?.contains("Privacy & Security") == false)

    // Creating the folder and refreshing recovers cleanly.
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    watcher.refresh()
    try await awaitCondition { watcher.isWatching && watcher.accessError == nil }
    let originalInode = try #require(watcher.currentInode)

    // Replacing the folder at the same path triggers rename/delete handling and reopens on the new inode.
    var caught: [URL] = []
    watcher.onScreenshot = { caught.append($0) }
    let backup = root.appending(path: "Shots-old", directoryHint: .isDirectory)
    try FileManager.default.moveItem(at: target, to: backup)
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    try await awaitCondition { watcher.isWatching && watcher.currentInode != nil && watcher.currentInode != originalInode }

    // Writing a new screenshot into the replaced directory fires the write event and delivers it.
    let shot = try makeImageFile(in: target, name: "Screenshot 2026-01-01 at 12.00.00.png", width: 20, height: 20)
    try await awaitCondition { caught.contains { $0.standardizedFileURL == shot.standardizedFileURL } }
}

@Test func legacyCustomScriptsWithNewBuiltInIDsStillDecodeUnlessDuplicated() throws {
    let customOnly = try JSONDecoder().decode(Configuration.self, from: Data(#"""
    {"widgets":[],"dropZone":{"targets":["shelf",{"id":"zip","title":"Custom Zip","command":"zip \"$@\""}]}}
    """#.utf8))
    #expect(customOnly.dropZone.targets.map(\.id) == ["shelf", "zip"])
    guard case let .script(script) = customOnly.dropZone.targets[1] else {
        Issue.record("Expected legacy custom script for id 'zip'")
        return
    }
    #expect(script.title == "Custom Zip")

    // Combining the built-in name and a script with the same ID is still rejected as a duplicate.
    #expect(throws: (any Error).self) {
        try JSONDecoder().decode(Configuration.self, from: Data(#"""
        {"widgets":[],"dropZone":{"targets":["zip",{"id":"zip","title":"Custom Zip","command":"zip \"$@\""}]}}
        """#.utf8))
    }
}

@Test func rotatedNonSquarePDFPageRendersOnceWithoutDoubleRotationOrClipping() async throws {
    let dir = try makeTempFolder()
    let out = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.removeItem(at: out)
    }

    // Create a 200x100 landscape PDF with a solid red block in its top-left quadrant (CG coords: x 0..100, y 50..100).
    let pdfURL = dir.appending(path: "landscape.pdf")
    var box = CGRect(x: 0, y: 0, width: 200, height: 100)
    let consumer = try #require(CGDataConsumer(url: pdfURL as CFURL))
    let pdfCtx = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
    pdfCtx.beginPDFPage(nil)
    pdfCtx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    pdfCtx.fill(box)
    pdfCtx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    pdfCtx.fill(CGRect(x: 0, y: 50, width: 100, height: 50))
    pdfCtx.endPDFPage()
    pdfCtx.closePDF()

    // Rotate 90° clockwise -> 100x200 portrait, red block moves from top-left to top-right quadrant.
    let rotated = try await DropShelfActions.rotatePDF(file: pdfURL, clockwise: true, into: out)
    let rotatedPDF = try #require(rotated.items.first?.fileURL)
    let exported = try await DropShelfActions.exportPDFPagesAsImages(file: rotatedPDF, into: out)
    let pngURL = try #require(exported.items.first?.fileURL)
    let imgSource = try #require(CGImageSourceCreateWithURL(pngURL as CFURL, nil))
    let cgImage = try #require(CGImageSourceCreateImageAtIndex(imgSource, 0, nil))

    // Verify portrait aspect ratio (width * 2 == height) and pixel colors in all 4 quadrants.
    #expect(cgImage.height == cgImage.width * 2)
    let w = cgImage.width
    let h = cgImage.height
    var rgba = [UInt8](repeating: 0, count: w * h * 4)
    try rgba.withUnsafeMutableBytes { buffer in
        let bitmap = try #require(CGContext(
            data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        bitmap.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    // Bitmap buffer row 0 is the TOP of the image.
    func pixel(_ xFrac: Double, _ yFrac: Double) -> (r: UInt8, g: UInt8, b: UInt8) {
        let px = Int(Double(w) * xFrac)
        let py = Int(Double(h) * yFrac)
        let offset = (py * w + px) * 4
        return (rgba[offset], rgba[offset + 1], rgba[offset + 2])
    }
    let topRight = pixel(0.75, 0.25)
    let topLeft = pixel(0.25, 0.25)
    let bottomLeft = pixel(0.25, 0.75)
    let bottomRight = pixel(0.75, 0.75)
    #expect(topRight.r > 200 && topRight.g < 50 && topRight.b < 50)
    #expect(topLeft.r > 200 && topLeft.g > 200 && topLeft.b > 200)
    #expect(bottomLeft.r > 200 && bottomLeft.g > 200 && bottomLeft.b > 200)
    #expect(bottomRight.r > 200 && bottomRight.g > 200 && bottomRight.b > 200)
}

@Test func unzipPreservesDotfilesIncludingDotfileOnlyArchives() async throws {
    let src = try makeTempFolder()
    let out = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: src)
        try? FileManager.default.removeItem(at: out)
    }

    let envFile = src.appending(path: ".env")
    try Data("KEY=VALUE\n".utf8).write(to: envFile)
    let readme = src.appending(path: "README.md")
    try Data("hi".utf8).write(to: readme)

    let mixedZip = try await DropShelfActions.zipFiles([readme, envFile], into: out)
    let mixedZipURL = try #require(mixedZip.items.first?.fileURL)
    let mixedUnzip = try await DropShelfActions.unzipFile(mixedZipURL, into: out)
    let mixedNames = mixedUnzip.items.compactMap { $0.fileURL?.lastPathComponent }.sorted()
    #expect(mixedNames == [".env", "README.md"])

    // An archive containing only a dotfile must not be treated as empty.
    let dotOnlyZip = try await DropShelfActions.zipFiles([envFile], into: out)
    let dotOnlyZipURL = try #require(dotOnlyZip.items.first?.fileURL)
    let dotOnlyUnzip = try await DropShelfActions.unzipFile(dotOnlyZipURL, into: out)
    #expect(dotOnlyUnzip.items.compactMap { $0.fileURL?.lastPathComponent } == [".env"])
}

@MainActor @Test func corruptPinnedStoreIsPreservedAndBlocksAutomaticOverwrites() throws {
    let temp = try makeTempFolder()
    let persist = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: temp)
        try? FileManager.default.removeItem(at: persist)
    }
    let pinnedJSON = persist.appending(path: "pinned.json")
    let corruptBytes = Data("{ not valid json".utf8)
    try corruptBytes.write(to: pinnedJSON)

    let store = DropShelfStore(folder: temp, persistenceFolder: persist)
    var errors: [String] = []
    store.onPersistenceError = { errors.append($0) }
    store.setPersistPinned(true)

    // Load failed: error is surfaced, and the existing corrupt file is preserved instead of deleted.
    #expect(store.persistenceError != nil)
    #expect(!errors.isEmpty)
    #expect(try Data(contentsOf: pinnedJSON) == corruptBytes)

    // Pinning another item must not overwrite the unreadable store either.
    store.add([ShelfItem(.text("New pin"))])
    let id = try #require(store.items.first?.id)
    store.togglePin(id)
    #expect(try Data(contentsOf: pinnedJSON) == corruptBytes)
}

@MainActor @Test func promotionFailureStaysVisibleAfterSuccessfulJSONSave() async throws {
    let temp = try makeTempFolder()
    let persist = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: temp)
        try? FileManager.default.removeItem(at: persist)
    }
    // Block persistenceFolder/Pinned with a regular file while leaving persist/pinned.json writable.
    let pinnedBlocker = persist.appending(path: "Pinned")
    try Data("blocker".utf8).write(to: pinnedBlocker)

    let ownedFile = temp.appending(path: "cutout.png")
    try Data("img".utf8).write(to: ownedFile)

    let store = DropShelfStore(folder: temp, persistenceFolder: persist)
    store.add([ShelfItem(.file(ownedFile))], owned: [ownedFile])
    let id = try #require(store.items.first?.id)
    store.togglePin(id)
    await store.waitForPendingPromotions()

    #expect(store.persistenceError != nil)
    // A subsequent successful JSON save for another pin must not clear the promotion error.
    store.add([ShelfItem(.text("Text pin"))])
    let textID = try #require(store.items.first(where: { $0.textValue == "Text pin" })?.id)
    store.togglePin(textID)
    #expect(store.persistenceError != nil)

    // Removing with Undo clears the error while gone; Undo retries promotion and re-surfaces the failure while still blocked.
    store.remove(id, allowUndo: true)
    #expect(store.persistenceError == nil)
    store.undo()
    await store.waitForPendingPromotions()
    #expect(store.persistenceError != nil)

    // Unblocking Pinned and undoing again retries promotion into Pinned/ and clears the error.
    try FileManager.default.removeItem(at: pinnedBlocker)
    store.remove(id, allowUndo: true)
    store.undo()
    await store.waitForPendingPromotions()
    #expect(store.persistenceError == nil)
    let promoted = try #require(store.items.first(where: { $0.id == id })?.fileURL)
    #expect(promoted.deletingLastPathComponent().lastPathComponent == "Pinned")
    #expect(FileManager.default.fileExists(atPath: promoted.path))
}

@MainActor @Test func disablingPersistencePreservesUndoRetainedAndNonOwnedPinnedFiles() async throws {
    let temp = try makeTempFolder()
    let persist = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: temp)
        try? FileManager.default.removeItem(at: persist)
    }

    let undoSource = temp.appending(path: "undo-me.png")
    let dragSource = temp.appending(path: "drag-me.png")
    try Data("undo".utf8).write(to: undoSource)
    try Data("drag".utf8).write(to: dragSource)

    let store = DropShelfStore(folder: temp, persistenceFolder: persist)
    store.add([ShelfItem(.file(undoSource)), ShelfItem(.file(dragSource))], owned: [undoSource, dragSource])
    let undoID = try #require(store.items.first(where: { $0.fileURL?.lastPathComponent == "undo-me.png" })?.id)
    let dragID = try #require(store.items.first(where: { $0.fileURL?.lastPathComponent == "drag-me.png" })?.id)
    store.togglePin(undoID)
    store.togglePin(dragID)
    await store.waitForPendingPromotions()

    let promotedUndoURL = try #require(store.items.first(where: { $0.id == undoID })?.fileURL)
    let promotedDragURL = try #require(store.items.first(where: { $0.id == dragID })?.fileURL)
    let pinnedFolder = promotedUndoURL.deletingLastPathComponent()

    // Simulate "Save Beside Original" writing a non-owned copy into Pinned/.
    let userSavedCopy = pinnedFolder.appending(path: "user-saved-copy.png")
    try Data("keep".utf8).write(to: userSavedCopy)

    // Remove dragID as retained-until-quit (commit immediately), then remove undoID with Undo active.
    store.remove(Set([dragID]), allowUndo: false, retainOwnedFilesUntilQuit: true)
    store.remove(undoID, allowUndo: true)

    // Turn off persistence: none of the Undo, retained-until-quit, or non-owned copies may be deleted.
    store.setPersistPinned(false)
    #expect(FileManager.default.fileExists(atPath: promotedUndoURL.path))
    #expect(FileManager.default.fileExists(atPath: promotedDragURL.path))
    #expect(FileManager.default.fileExists(atPath: userSavedCopy.path))

    // Undo still restores the item with a live file.
    store.undo()
    let restored = try #require(store.items.first(where: { $0.id == undoID })?.fileURL)
    #expect(FileManager.default.fileExists(atPath: restored.path))

    // Shutdown deletes the retained dragged file but leaves the non-owned user copy untouched.
    store.shutdown()
    #expect(!FileManager.default.fileExists(atPath: promotedDragURL.path))
    #expect(FileManager.default.fileExists(atPath: userSavedCopy.path))
}

@MainActor @Test func renameReconcilesWithConcurrentRemovalAndUndo() async throws {
    let temp = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: temp) }

    let file = temp.appending(path: "draft.txt")
    try Data("notes".utf8).write(to: file)

    let store = DropShelfStore(folder: temp)
    store.undoTime = .seconds(3600)
    store.add([ShelfItem(.file(file))], owned: [file])
    let id = try #require(store.items.first?.id)

    // Remove the item with Undo while rename is awaiting disk I/O so the file moves after removal.
    let result = try await store.renameOwnedItem(id, to: "final") { url, name in
        store.remove(id, allowUndo: true)
        return try await DropShelfActions.renameOwnedFile(url, to: name)
    }
    #expect(!result.stillPresent)
    #expect(result.newURL.lastPathComponent == "final.txt")
    #expect(FileManager.default.fileExists(atPath: result.newURL.path))

    // Undo restores the renamed URL instead of the dangling old URL.
    store.undo()
    let restoredURL = try #require(store.items.first?.fileURL)
    #expect(restoredURL.lastPathComponent == "final.txt")
    #expect(FileManager.default.fileExists(atPath: restoredURL.path))

    // Removing without Undo now deletes the renamed owned file cleanly.
    store.remove(id, allowUndo: false)
    #expect(!FileManager.default.fileExists(atPath: restoredURL.path))
}

@MainActor @Test func renamingReAddedOwnedFileUpdatesUndoSnapshotAndAvoidsDanglingDuplicate() async throws {
    let temp = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: temp) }

    let file = temp.appending(path: "clip.txt")
    try Data("hello".utf8).write(to: file)

    let store = DropShelfStore(folder: temp)
    store.undoTime = .seconds(3600)
    store.add([ShelfItem(.file(file))], owned: [file])
    let originalID = try #require(store.items.first?.id)
    store.remove(originalID, allowUndo: true)

    // Re-add the same file under a new item ID while Undo still holds the removed entry, then rename it.
    store.add([ShelfItem(.file(file))])
    let pastedID = try #require(store.items.first?.id)
    #expect(pastedID != originalID)
    let result = try await store.renameOwnedItem(pastedID, to: "renamed")
    #expect(result.stillPresent)
    #expect(result.newURL.lastPathComponent == "renamed.txt")

    // Undoing must not resurrect a dangling item pointing to the old URL or duplicate the renamed item.
    store.undo()
    #expect(store.items.count == 1)
    #expect(store.items.first?.fileURL?.lastPathComponent == "renamed.txt")
    #expect(FileManager.default.fileExists(atPath: result.newURL.path))
}

@MainActor @Test func mergingPDFsFromShelfPreservesDropOrder() async throws {
    let src = try makeTempFolder()
    let out = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: src)
        try? FileManager.default.removeItem(at: out)
    }

    // Give each chapter distinct text by writing single-page PDFs with chapter markers.
    func makeLabeledPDF(name: String, label: String) throws -> URL {
        let url = src.appending(path: name)
        var box = CGRect(x: 0, y: 0, width: 200, height: 100)
        let consumer = try #require(CGDataConsumer(url: url as CFURL))
        let ctx = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        ctx.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        (label as NSString).draw(at: NSPoint(x: 20, y: 40), withAttributes: [.font: NSFont.systemFont(ofSize: 20)])
        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage()
        ctx.closePDF()
        return url
    }
    let ch1 = try makeLabeledPDF(name: "chapter1.pdf", label: "FIRST")
    let ch2 = try makeLabeledPDF(name: "chapter2.pdf", label: "SECOND")
    let ch3 = try makeLabeledPDF(name: "chapter3.pdf", label: "THIRD")

    let store = DropShelfStore(folder: out)
    store.add([ShelfItem(.file(ch1)), ShelfItem(.file(ch2)), ShelfItem(.file(ch3))])
    // Pinning the first chapter moves it visually above unpinned items, but merge order must still follow drop order.
    let ch1ID = try #require(store.items.first(where: { $0.fileURL == ch1 })?.id)
    store.togglePin(ch1ID)
    let ordered = store.orderedByAddition(store.items.filter(\.isPDF)).compactMap(\.fileURL)
    let merged = try await DropShelfActions.mergePDFs(files: ordered, into: out)
    let mergedURL = try #require(merged.items.first?.fileURL)
    let doc = try #require(PDFDocument(url: mergedURL))
    #expect(doc.pageCount == 3)
    #expect(doc.page(at: 0)?.string?.contains("FIRST") == true)
    #expect(doc.page(at: 1)?.string?.contains("SECOND") == true)
    #expect(doc.page(at: 2)?.string?.contains("THIRD") == true)
}

@Test func pdfExportAndReduceRespectCropBox() async throws {
    let src = try makeTempFolder()
    let out = try makeTempFolder()
    defer {
        try? FileManager.default.removeItem(at: src)
        try? FileManager.default.removeItem(at: out)
    }

    // Create a 300x300 page with a crop box of 100x80 inside it. The noise around it gives every macOS room to shrink it.
    var noise = [UInt8](repeating: 0, count: 100 * 100 * 4)
    arc4random_buf(&noise, noise.count)
    let bitmap = try #require(CGContext(data: &noise, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 400,
                                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let pdfURL = src.appending(path: "cropped.pdf")
    var media = CGRect(x: 0, y: 0, width: 300, height: 300)
    var crop = CGRect(x: 50, y: 60, width: 100, height: 80)
    let consumer = try #require(CGDataConsumer(url: pdfURL as CFURL))
    let ctx = try #require(CGContext(consumer: consumer, mediaBox: &media, nil))
    let pageInfo: [CFString: Any] = [
        kCGPDFContextMediaBox: Data(bytes: &media, count: MemoryLayout<CGRect>.size),
        kCGPDFContextCropBox: Data(bytes: &crop, count: MemoryLayout<CGRect>.size),
    ]
    ctx.beginPDFPage(pageInfo as CFDictionary)
    ctx.draw(try #require(bitmap.makeImage()), in: media)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(crop)
    ctx.endPDFPage()
    ctx.closePDF()

    let exported = try await DropShelfActions.exportPDFPagesAsImages(file: pdfURL, into: out)
    let pngURL = try #require(exported.items.first?.fileURL)
    let imgSource = try #require(CGImageSourceCreateWithURL(pngURL as CFURL, nil))
    let cgImage = try #require(CGImageSourceCreateImageAtIndex(imgSource, 0, nil))
    // 100x80 pt at 144 dpi (2x) == 200x160 px, never uncropped 600x600.
    #expect(cgImage.width == 200 && cgImage.height == 160)

    let reduced = try await DropShelfActions.reducePDFSize(file: pdfURL, quality: .small, into: out)
    try #require(!reduced.keptOriginal)
    let reducedURL = try #require(reduced.items.first?.fileURL)
    let reducedDoc = try #require(PDFDocument(url: reducedURL))
    let reducedCrop = try #require(reducedDoc.page(at: 0)?.bounds(for: .cropBox))
    #expect(Int(reducedCrop.width.rounded()) == 100 && Int(reducedCrop.height.rounded()) == 80)
}

@MainActor @Test func removingShelfItemCancelsRunningItemAction() async throws {
    @MainActor final class Flag { var cancelled = false }
    let flag = Flag()
    let runner = DropShelfActionRunner()
    let id = UUID()
    runner.run(itemID: id, status: "Working…") {
        let (stream, _) = AsyncStream<Void>.makeStream()
        return try await withTaskCancellationHandler {
            for await _ in stream {}
            try Task.checkCancellation()
            return ShelfActionOutput()
        } onCancel: {
            Task { @MainActor in flag.cancelled = true }
        }
    }
    #expect(runner.runningItems[id] == "Working…")
    runner.pruneSelection(keeping: [])
    #expect(runner.runningItems[id] == nil)
    try await awaitCondition { flag.cancelled }
}

@Test func renameAllowsCaseOnlyChangeAndKeepsExtensionForDottedNames() async throws {
    let dir = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: dir) }

    let orig = dir.appending(path: "report.pdf")
    try Data("pdf".utf8).write(to: orig)

    // Case-only rename succeeds even on case-insensitive APFS.
    let upper = try await DropShelfActions.renameOwnedFile(orig, to: "Report.pdf")
    #expect(upper.lastPathComponent == "Report.pdf")
    #expect(FileManager.default.fileExists(atPath: upper.path))

    // Version numbers with dots preserve the original `.pdf` extension.
    let versioned = try await DropShelfActions.renameOwnedFile(upper, to: "Report v1.2")
    #expect(versioned.lastPathComponent == "Report v1.2.pdf")

    // Changing to another known extension uses the requested extension.
    let changed = try await DropShelfActions.renameOwnedFile(versioned, to: "Notes.txt")
    #expect(changed.lastPathComponent == "Notes.txt")

    // Renaming onto a different existing file still fails.
    let other = dir.appending(path: "other.txt")
    try Data("other".utf8).write(to: other)
    await #expect(throws: (any Error).self) {
        _ = try await DropShelfActions.renameOwnedFile(changed, to: "other.txt")
    }
}

@Test func formatJSONPreservesExactNumbersSlashesAndKeyOrder() throws {
    let raw = #"{"price":0.1,"id":9007199254740993,"url":"https://example.com/a/b","empty":{},"list":[]}"#
    let pretty = try DropShelfActions.formatJSON(raw)
    #expect(pretty.contains(#""price": 0.1,"#))
    #expect(!pretty.contains("0.10000000000000001"))
    #expect(pretty.contains(#""id": 9007199254740993,"#))
    #expect(pretty.contains(#""url": "https://example.com/a/b""#))
    #expect(!pretty.contains(#"\/"#))
    #expect(pretty.contains(#""empty": {},"#))
    #expect(pretty.contains(#""list": []"#))
    #expect(throws: (any Error).self) {
        _ = try DropShelfActions.formatJSON("{invalid}")
    }
}

@Test func settingsSearchFindsNewDropZoneAndShelfSettings() {
    for query in ["screenshot", "pdf", "video", "pinned", "heic", "compress"] {
        #expect(SettingsSearchResult.dropZone.matches(query), "Expected Drop zone search to match \(query)")
    }
}
