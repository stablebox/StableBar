import AVFoundation

/// How far a compressed video should shrink, and whether the copy is worth keeping.
///
/// An export preset aims for a bitrate of its own, whatever the original's: it copies a video that already fits, and
/// writes a bigger file than one that is leaner than the preset. A size limit makes the export lower its bitrate instead.
enum VideoCompression {
    /// The share of the original's size to aim for when the preset alone would write more.
    static let targetShare = 0.6
    /// The largest share of the original's size a copy may have: saving less than 5% isn't worth a second file.
    static let largestShare = 0.95
    /// The least a limited copy may resemble its original (see `similarity`). Lean footage full of detail falls below it
    /// at the target size, while screen recordings of the same bitrate stay well above.
    static let leastSimilarity = 0.965

    /// Thrown when the export made no smaller copy that still looks like the original.
    struct AlreadyCompact: Error {}

    /// The size to limit an export to, or nil when its preset is expected to stay below that on its own.
    static func sizeLimit(original: Int64, estimate: Int64?) -> Int64? {
        let target = Int64(Double(original) * targetShare)
        guard target > 0 else { return nil }
        if let estimate, estimate > 0, estimate <= target { return nil }
        return target
    }

    /// Throws `AlreadyCompact` unless `copy` is clearly smaller than `original` and, when its size was `limited`, still
    /// looks like it. Without a limit the preset chose the bitrate, which it does generously. A copy that can't be
    /// checked may be broken, so it isn't worth keeping either.
    static func checkWorthKeeping(_ copy: URL, original: URL, originalSize: Int64?, limited: Bool) async throws {
        guard let before = originalSize, let after = DropShelfActions.fileSize(of: copy),
              Double(after) <= Double(before) * largestShare else { throw AlreadyCompact() }
        guard limited else { return }
        guard let similarity = try await similarity(of: copy, to: original), similarity >= leastSimilarity else {
            throw AlreadyCompact()
        }
    }

    /// How closely `copy` resembles `original`, from a few frames of each at the copy's size: 1 means identical. Returns
    /// nil when no frame of both can be read.
    static func similarity(of copy: URL, to original: URL, frames: Int = 8) async throws -> Double? {
        let copyAsset = AVURLAsset(url: copy)
        guard let track = try await copyAsset.loadTracks(withMediaType: .video).first else { return nil }
        let (size, rate, range) = try await track.load(.naturalSize, .nominalFrameRate, .timeRange)
        guard range.duration.seconds > 0, rate > 0 else { return nil }
        let side = max(size.width, size.height)
        let generators = [copyAsset, AVURLAsset(url: original)].map { asset in
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: side, height: side)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            return generator
        }
        var scores: [Double] = []
        for index in 0..<frames {
            try Task.checkCancellation()
            let moment = range.duration.seconds * (Double(index) + 0.5) / Double(frames)
            // The middle of a frame, so rounding can't pick a neighboring frame in one of the files.
            let middle = ((moment * Double(rate)).rounded(.down) + 0.5) / Double(rate)
            let time = range.start + CMTime(seconds: middle, preferredTimescale: 60_000)
            guard let first = try? await generators[0].image(at: time).image,
                  let second = try? await generators[1].image(at: time).image else { continue }
            if let score = try await BlockingWork.run({ similarity(first, second) }) { scores.append(score) }
        }
        return scores.isEmpty ? nil : scores.reduce(0, +) / Double(scores.count)
    }

    /// The structural similarity (SSIM) of two images' brightness, averaged over blocks of 8 by 8 pixels at the size of
    /// `first`.
    static func similarity(_ first: CGImage, _ second: CGImage) -> Double? {
        let (width, height, block) = (first.width, first.height, 8)
        guard width >= block, height >= block,
              let a = grayPixels(first, width: width, height: height),
              let b = grayPixels(second, width: width, height: height) else { return nil }
        let count = Double(block * block)
        // SSIM's usual constants for 8-bit values, which keep flat blocks from dividing by zero.
        let (c1, c2) = (6.5025, 58.5225)
        var total = 0.0
        a.withUnsafeBufferPointer { a in
            b.withUnsafeBufferPointer { b in
                for top in stride(from: 0, through: height - block, by: block) {
                    for left in stride(from: 0, through: width - block, by: block) {
                        var (sumA, sumB, squaresA, squaresB, products) = (0, 0, 0, 0, 0)
                        for y in top..<top + block {
                            for index in y * width + left..<y * width + left + block {
                                let (valueA, valueB) = (Int(a[index]), Int(b[index]))
                                sumA += valueA
                                sumB += valueB
                                squaresA += valueA * valueA
                                squaresB += valueB * valueB
                                products += valueA * valueB
                            }
                        }
                        let (meanA, meanB) = (Double(sumA) / count, Double(sumB) / count)
                        let varianceA = Double(squaresA) / count - meanA * meanA
                        let varianceB = Double(squaresB) / count - meanB * meanB
                        let covariance = Double(products) / count - meanA * meanB
                        total += ((2 * meanA * meanB + c1) * (2 * covariance + c2))
                            / ((meanA * meanA + meanB * meanB + c1) * (varianceA + varianceB + c2))
                    }
                }
            }
        }
        return total / Double((width / block) * (height / block))
    }

    private static func grayPixels(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
    }
}
