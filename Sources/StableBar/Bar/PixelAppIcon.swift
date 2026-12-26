import AppKit
import SwiftUI

/// An app icon redrawn as pixel art: a square grid of flat tones.
struct PixelIcon: Equatable, Sendable {
    let side: Int
    /// The tone of each pixel, row by row from the top left: 0 is the darkest. Nil where the icon is clear.
    let tones: [Int?]
    /// The icon's own color at each pixel, as RGBA.
    let colors: [UInt32]

    /// How many pixels wide an icon can be. A larger one is drawn in larger pixels.
    static let widest = 64
    /// How many tones an icon without `appIconColors` has.
    static let ownTones = 4
    /// Reads this many points of the icon across each pixel.
    private static let samples = 8

    init?(_ image: NSImage, side: Int, tones count: Int) {
        guard (1...Self.widest).contains(side), count > 1, let bitmap = Self.bitmap(of: image) else { return nil }
        let size = Self.size

        // The icon fills the grid, without the clear margin and the soft shadow macOS leaves around it.
        var (left, right, top, bottom) = (size, -1, size, -1)
        for y in 0..<size {
            for x in 0..<size where bitmap[(y * size + x) * 4 + 3] > 200 {
                (left, right, top, bottom) = (min(left, x), max(right, x), min(top, y), max(bottom, y))
            }
        }
        guard right >= left else { return nil }
        let extent = Double(max(right - left, bottom - top) + 1), across = side * Self.samples
        func positions(_ start: Int, _ end: Int) -> [Int] {
            let first = (Double(start + end + 1) - extent) / 2
            return (0..<across).map { Int((first + (Double($0) + 0.5) * extent / Double(across)).rounded(.down)) }
        }
        let xs = positions(left, right), ys = positions(top, bottom)
        // Where each sample's color is in the bitmap, and how bright it is. Negative where the icon is clear.
        var pixels = [Int](repeating: -1, count: across * across), brightness = pixels, histogram = [Int](repeating: 0, count: 256)
        for y in 0..<across where (0..<size).contains(ys[y]) {
            for x in 0..<across where (0..<size).contains(xs[x]) {
                let pixel = (ys[y] * size + xs[x]) * 4, alpha = Int(bitmap[pixel + 3])
                guard alpha > 127 else { continue }
                let light = 30 * Int(bitmap[pixel]) + 59 * Int(bitmap[pixel + 1]) + 11 * Int(bitmap[pixel + 2])
                pixels[y * across + x] = pixel
                brightness[y * across + x] = min(light * 255 / (100 * alpha), 255)
                histogram[brightness[y * across + x]] += 1
            }
        }
        let (toneOf, share) = Self.group(histogram, into: count)
        // A tone the icon uses little of is a detail, such as a prompt or a needle, so it wins a pixel it covers less of.
        let weights = share.map { min(max(pow(1 / (Double(count) * max($0, 0.001)), 0.6), 0.7), 4) }

        var tones = [Int?](repeating: nil, count: side * side), colors = [UInt32](repeating: 0, count: side * side)
        var covered = [Int](repeating: 0, count: count), sums = [Int](repeating: 0, count: count * 3)
        for index in 0..<side * side {
            for tone in 0..<count { covered[tone] = 0 }
            for channel in 0..<count * 3 { sums[channel] = 0 }
            var filled = 0
            for y in 0..<Self.samples {
                let start = (index / side * Self.samples + y) * across + index % side * Self.samples
                for sample in start..<start + Self.samples where pixels[sample] >= 0 {
                    let tone = toneOf[brightness[sample]], pixel = pixels[sample], alpha = Int(bitmap[pixel + 3])
                    filled += 1
                    covered[tone] += 1
                    for channel in 0..<3 { sums[tone * 3 + channel] += Int(bitmap[pixel + channel]) * 255 / alpha }
                }
            }
            guard filled * 2 >= Self.samples * Self.samples else { continue }
            let tone = covered.indices.max { Double(covered[$0]) * weights[$0] < Double(covered[$1]) * weights[$1] }!
            tones[index] = tone
            colors[index] = (0..<3).reduce(0) { $0 << 8 | UInt32(min(sums[tone * 3 + $1] / covered[tone], 255)) } << 8 | 0xff
        }
        guard tones.contains(where: { $0 != nil }) else { return nil }
        self.side = side
        self.tones = tones
        self.colors = colors
    }

    /// How many pixels wide and tall an icon is read at.
    private static let size = 128

    /// The icon as premultiplied RGBA, row by row from the top.
    private static func bitmap(of image: NSImage) -> [UInt8]? {
        var bitmap = [UInt8](repeating: 0, count: size * size * 4)
        let drawn = bitmap.withUnsafeMutableBytes { bytes -> Bool in
            var rect = CGRect(x: 0, y: 0, width: size, height: size)
            guard let icon = image.cgImage(forProposedRect: &rect, context: nil, hints: nil),
                  let context = CGContext(data: bytes.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.interpolationQuality = .high
            let scale = Double(size) / Double(max(icon.width, icon.height))
            let width = Double(icon.width) * scale, height = Double(icon.height) * scale
            context.draw(icon, in: CGRect(x: (Double(size) - width) / 2, y: (Double(size) - height) / 2, width: width, height: height))
            return true
        }
        return drawn ? bitmap : nil
    }

    /// Splits brightnesses into `count` groups around the ones the icon uses most. Returns the group of each brightness,
    /// from the darkest, and each group's share of the icon.
    private static func group(_ histogram: [Int], into count: Int) -> (groups: [Int], share: [Double]) {
        let total = histogram.reduce(0, +)
        func brightness(at share: Double) -> Double {
            var left = Int(Double(total) * share)
            return Double(histogram.firstIndex { left -= $0; return left < 0 } ?? 255)
        }
        let low = brightness(at: 0.004), high = brightness(at: 0.996)
        var centers = (0..<count).map { low + (high - low) * Double($0) / Double(count - 1) }
        var groups = [Int](repeating: 0, count: 256), sizes = [Int](repeating: 0, count: count)
        for _ in 0..<12 {
            var sums = [Int](repeating: 0, count: count)
            sizes = sums
            for value in 0..<256 {
                groups[value] = centers.indices.min { abs(centers[$0] - Double(value)) < abs(centers[$1] - Double(value)) }!
                sums[groups[value]] += value * histogram[value]
                sizes[groups[value]] += histogram[value]
            }
            for group in 0..<count where sizes[group] > 0 { centers[group] = Double(sums[group]) / Double(sizes[group]) }
        }
        return (groups, sizes.map { Double($0) / Double(max(total, 1)) })
    }

    /// The color of each pixel from `palette`, darkest first. The rim leaves out the palette's darkest and lightest
    /// colors, which the bar and a focused workspace are often drawn in, so the icon keeps its shape on both.
    func painted(with palette: [HexColor]) -> [HexColor?] {
        guard !palette.isEmpty else { return zip(tones, colors).map { $0 == nil ? nil : HexColor($1) } }
        return tones.indices.map { index in
            guard let tone = tones[index] else { return nil }
            let row = index / side, column = index % side
            let rim = row == 0 || column == 0 || row == side - 1 || column == side - 1
                || [index - 1, index + 1, index - side, index + side].contains { tones[$0] == nil }
            return palette[rim && palette.count > 2 ? min(max(tone, 1), palette.count - 2) : tone]
        }
    }
}

/// Keeps the pixel art of each icon for as long as the icon is in use.
@MainActor enum PixelIcons {
    /// By side and number of tones. Nil for an icon that has no pixel art, so it's tried only once.
    private final class Entry { var icons: [[Int]: PixelIcon?] = [:] }
    private static let entries = NSMapTable<NSImage, Entry>(keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

    static func icon(for image: NSImage, side: Int, tones: Int) -> PixelIcon? {
        let entry = entries.object(forKey: image) ?? Entry()
        if let icon = entry.icons[[side, tones]] { return icon }
        let icon = PixelIcon(image, side: side, tones: tones)
        // An app shows at one or two sizes at once. More are left from sizes tried in Settings.
        if entry.icons.count >= 4 { entry.icons = [:] }
        entry.icons.updateValue(icon, forKey: [side, tones])
        entries.setObject(entry, forKey: image)
        return icon
    }

    private static let sources = WorkspaceAppIcons(retainArtwork: false, maxCachedImages: 128)

    /// What to draw the app with this bundle identifier or path from: the same image each time, with more detail than an
    /// icon on the bar has, so each app is read once.
    static func source(for app: String) -> NSImage? {
        sources.image(for: app, size: NSSize(width: 128, height: 128))
    }
}

/// Draws an app icon as pixel art in the middle of the space it gets, in pixels of two points. One too faint or too thin to
/// turn into pixels is drawn as it is.
struct PixelAppIcon: View {
    let image: NSImage
    let palette: [HexColor]

    var body: some View {
        GeometryReader { geometry in
            let space = min(geometry.size.width, geometry.size.height)
            let pixel = max(WorkspaceCellShape.step, space / CGFloat(PixelIcon.widest))
            let side = Int(space / pixel)
            if let icon = PixelIcons.icon(for: image, side: side, tones: palette.isEmpty ? PixelIcon.ownTones : palette.count) {
                let colors = icon.painted(with: palette)
                Canvas { context, _ in
                    for row in 0..<side {
                        var column = 0
                        while column < side {
                            let start = column, color = colors[row * side + start]
                            while column < side, colors[row * side + column] == color { column += 1 }
                            guard let color else { continue }
                            let run = CGRect(x: CGFloat(start) * pixel, y: CGFloat(row) * pixel, width: CGFloat(column - start) * pixel, height: pixel)
                            context.fill(Path(run), with: .color(color.color), style: FillStyle(antialiased: false))
                        }
                    }
                }
                .frame(width: CGFloat(side) * pixel, height: CGFloat(side) * pixel)
                .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
            } else {
                Image(nsImage: image).resizable().scaledToFit().frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
    }
}
