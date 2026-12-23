import AVFoundation
import Foundation
@testable import StableBar
import Testing

private func withFolders(_ body: (_ source: URL, _ output: URL) async throws -> Void) async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "stablebar-video-tests-\(UUID().uuidString)")
    let source = root.appending(path: "source"), output = root.appending(path: "output")
    for folder in [source, output] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    defer { try? FileManager.default.removeItem(at: root) }
    try await body(source, output)
}

private enum Clip {
    /// Coarse blocks that scroll, with every frame stored whole: leaner than the presets' own bitrates, so they'd copy or
    /// grow it, yet easy to store in less.
    case roomy
    /// The same with blocks too fine for its bitrate, so a smaller copy looks clearly worse.
    case detailed
    /// Two plain frames, which take less space than the file around them.
    case tiny
}

private func makeClip(_ clip: Clip, in folder: URL) async throws -> URL {
    let url = folder.appending(path: "clip.mp4")
    let width = 480, height = 272, frames = clip == .tiny ? 2 : 60
    let block = clip == .roomy ? 16 : 8
    let compression: [String: Any] = [AVVideoAverageBitRateKey: 1_000_000, AVVideoMaxKeyFrameIntervalKey: 1]
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: compression,
    ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
    ])
    writer.add(input)
    #expect(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<frames {
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
        var made: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &made)
        let buffer = try #require(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        let pixels = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt32.self)
        let stride = CVPixelBufferGetBytesPerRow(buffer) / 4
        for y in 0..<height {
            for x in 0..<width {
                // A repeatable pseudorandom gray for each block.
                let seed = UInt32(truncatingIfNeeded: (x / block) &* 73_856_093 ^ ((y + frame * 4) / block) &* 19_349_663)
                let gray = clip == .tiny ? 90 : 60 + (seed &* 2_654_435_761 >> 24) / 2
                pixels[y * stride + x] = 0xFF00_0000 | gray << 16 | gray << 8 | gray
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        #expect(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30)))
    }
    input.markAsFinished()
    await writer.finishWriting()
    #expect(writer.status == .completed)
    return url
}

@Test(arguments: DropShelfSettings.VideoPreset.allCases)
func compressShrinksAVideoLeanerThanThePreset(preset: DropShelfSettings.VideoPreset) async throws {
    try await withFolders { source, output in
        let clip = try await makeClip(.roomy, in: source)
        let before = try #require(DropShelfActions.fileSize(of: clip))

        let result = try await DropShelfActions.compressVideo(file: clip, preset: preset, into: output)

        let copy = try #require(result.items.first?.fileURL)
        let after = try #require(DropShelfActions.fileSize(of: copy))
        #expect(copy != clip && after < before * 8 / 10, "\(before) → \(after)")
        #expect(result.items.first?.badge?.hasPrefix("-") == true)
        #expect(result.toastTitle == "Compressed video" && !result.keptOriginal)
        #expect(result.ownedFiles == [copy.standardizedFileURL])
        // A size limit must lower the bitrate, not cut the video short.
        let (lengthBefore, lengthAfter) = try await (AVURLAsset(url: clip).load(.duration).seconds,
                                                     AVURLAsset(url: copy).load(.duration).seconds)
        #expect(abs(lengthBefore - lengthAfter) < 0.05)
    }
}

@Test(arguments: DropShelfSettings.VideoPreset.allCases, [Clip.detailed, .tiny])
private func compressKeepsTheOriginalWhenNoSmallerCopyIsGoodEnough(preset: DropShelfSettings.VideoPreset, kind: Clip) async throws {
    try await withFolders { source, output in
        let clip = try await makeClip(kind, in: source)
        let before = try Data(contentsOf: clip)

        let result = try await DropShelfActions.compressVideo(file: clip, preset: preset, into: output)

        #expect(result.keptOriginal && result.items.map(\.fileURL) == [clip])
        #expect(result.items.first?.badge == nil)
        #expect(result.items.first?.detail?.hasSuffix("already compact") == true)
        #expect(result.toastTitle == "Video already compact")
        // The shelf deletes the files it owns, so it must never own the user's original.
        #expect(result.ownedFiles.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: output.path).isEmpty)
        #expect(try Data(contentsOf: clip) == before)
    }
}

@Test func aVideoBehindASymbolicLinkIsMeasuredByItsOwnSize() async throws {
    try await withFolders { source, output in
        let clip = try await makeClip(.roomy, in: source)
        let link = source.appending(path: "link.mp4")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: clip)
        #expect(DropShelfActions.fileSize(of: link) == DropShelfActions.fileSize(of: clip))

        let result = try await DropShelfActions.compressVideo(file: link, preset: .hd720, into: output)

        #expect(!result.keptOriginal && result.items.first?.badge?.hasPrefix("-") == true)
    }
}

@Test func aCopyThatCantBeCheckedIsNotKept() async throws {
    try await withFolders { source, output in
        let copy = try await makeClip(.tiny, in: source)
        let size = try #require(DropShelfActions.fileSize(of: copy))
        let unreadable = output.appending(path: "unreadable.mp4")
        try Data(repeating: 0, count: Int(size) * 10).write(to: unreadable)
        let missing = output.appending(path: "missing.mp4")

        // Small enough, and without a limit the preset's quality isn't in doubt.
        try await VideoCompression.checkWorthKeeping(copy, original: unreadable, originalSize: size * 10, limited: false)
        await #expect(throws: VideoCompression.AlreadyCompact.self, "No frame to compare") {
            try await VideoCompression.checkWorthKeeping(copy, original: unreadable, originalSize: size * 10, limited: true)
        }
        await #expect(throws: VideoCompression.AlreadyCompact.self, "No size for the original") {
            try await VideoCompression.checkWorthKeeping(copy, original: unreadable, originalSize: nil, limited: false)
        }
        await #expect(throws: VideoCompression.AlreadyCompact.self, "No size for the copy") {
            try await VideoCompression.checkWorthKeeping(missing, original: unreadable, originalSize: size * 10, limited: false)
        }
    }
}

@Test func onlyAnExportExpectedToStayTooBigIsLimited() {
    // A ProRes master the preset shrinks by itself keeps the preset's own quality.
    #expect(VideoCompression.sizeLimit(original: 604_200_000, estimate: 45_000_000) == nil)
    #expect(VideoCompression.sizeLimit(original: 34_500_000, estimate: 75_000_000) == 20_700_000)
    #expect(VideoCompression.sizeLimit(original: 1000, estimate: 601) == 600)
    #expect(VideoCompression.sizeLimit(original: 1000, estimate: nil) == 600)
    #expect(VideoCompression.sizeLimit(original: 1000, estimate: 0) == 600)
    #expect(VideoCompression.sizeLimit(original: 0, estimate: nil) == nil)
}

@Test func similarityFallsWithLostDetail() throws {
    func image(_ gray: (Int, Int) -> UInt8) throws -> CGImage {
        let side = 64
        var pixels = (0..<side * side).map { gray($0 % side, $0 / side) }
        let context = try #require(CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        return try #require(context.makeImage())
    }
    let checks = try image { x, y in (x / 2 + y / 2) % 2 == 0 ? 40 : 200 }
    let faded = try image { x, y in (x / 2 + y / 2) % 2 == 0 ? 60 : 180 }
    let flat = try image { _, _ in 120 }

    #expect(VideoCompression.similarity(checks, checks) == 1)
    #expect(VideoCompression.similarity(flat, flat) == 1)
    let (slight, lost) = try (#require(VideoCompression.similarity(faded, checks)), #require(VideoCompression.similarity(flat, checks)))
    #expect(slight < 1 && slight > lost)
    #expect(lost < 0.1)
}

/// What a batch says after compressing `made` files that get a copy and `kept` files whose original stays.
@MainActor private func batchMessage(made: Int, kept: Int) async throws -> ShelfActionOutput {
    let folder = FileManager.default.temporaryDirectory.appending(path: "stablebar-video-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let files = (0..<made + kept).map { folder.appending(path: $0 < made ? "made \($0).mp4" : "kept \($0).mp4") }
    for file in files { try Data("video".utf8).write(to: file) }
    return try await DropShelfActionRunner.collectPerFile(
        files.map(DropFileReference.init),
        toastTitle: { "Compressed \($0)" }, keptTitle: { "\($0) already compact" }, toastSymbol: "film"
    ) { file in
        file.lastPathComponent.hasPrefix("made")
            ? ShelfActionOutput(items: [ShelfItem(.file(file), detail: "2 MB → 1 MB")], ownedFiles: [file])
            : ShelfActionOutput(items: [ShelfItem(.file(file), detail: "2 MB · already compact")],
                                toastTitle: "Video already compact", toastDetail: "2 MB · kept the original", keptOriginal: true)
    }
}

@MainActor @Test func aBatchNeverCountsAKeptOriginalAsCompressed() async throws {
    let one = try await batchMessage(made: 0, kept: 1)
    #expect(one.toastTitle == "Video already compact" && one.toastDetail == "2 MB · kept the original")
    #expect(one.items.count == 1 && one.ownedFiles.isEmpty)

    let several = try await batchMessage(made: 0, kept: 3)
    #expect(several.toastTitle == "3 already compact" && several.toastDetail == nil)

    let mixed = try await batchMessage(made: 2, kept: 1)
    #expect(mixed.toastTitle == "Compressed 2" && mixed.toastDetail == "1 already compact")
    #expect(mixed.items.count == 3 && mixed.ownedFiles.count == 2)

    let made = try await batchMessage(made: 1, kept: 0)
    #expect(made.toastTitle == "Compressed 1" && made.toastDetail == "2 MB → 1 MB")
}
