import AppKit
import SwiftUI

/// The icon the Input menu shows for an input source, tinted like a symbol when it is a mask.
struct InputSourceIcon: View {
    let path: String
    let size: Double

    var body: some View {
        if let icon = InputSourceImages.icon(at: path) {
            Image(nsImage: icon.image)
                .renderingMode(icon.isMask ? .template : .original)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        }
    }
}

/// Input source icons by path. They are small files in the input method's bundle, so the bar reads each once.
@MainActor
enum InputSourceImages {
    struct Icon {
        let image: NSImage
        let isMask: Bool
    }

    private static var icons: [String: Icon] = [:]

    static func icon(at path: String) -> Icon? {
        guard !path.isEmpty else { return nil }
        if let icon = icons[path] { return icon }
        guard let image = NSImage(contentsOfFile: path) else { return nil }
        let icon = Icon(image: image, isMask: isMask(image))
        icons[path] = icon
        return icon
    }

    /// Whether `image` is a mask like the icons of Apple's input methods, which macOS tints like symbols: one shade of
    /// gray, with its shape in transparent parts. Tinting keeps only that shape, and only a private property says whether
    /// macOS tints an icon, so a colored, opaque or two-tone one keeps its look.
    static func isMask(_ image: NSImage) -> Bool {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return false }
        let (width, height) = maskSize(width: cgImage.width, height: cgImage.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            // High quality averages the pixels a smaller size merges, so a thin colored stroke still shows.
            context.interpolationQuality = .high
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return false }
        var transparent = false
        var highestFloor = -Double.infinity, lowestCeiling = Double.infinity
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Int(pixels[index + 3])
            if alpha < 255 { transparent = true }
            let channels = pixels[index..<index + 3].map(Int.init)
            let spread = channels.max()! - channels.min()!
            // Channels are premultiplied, so compare the spread to the alpha: a faint color counts as much as an
            // opaque one. One level of spread is rounding.
            if spread > 1, spread * 255 > 8 * alpha { return false }
            guard alpha > 0 else { continue }
            // A premultiplied channel rounds its shade to a step of 255 / alpha, so a faint pixel only bounds its shade
            // within that step: one shade must fit every pixel's bounds.
            let value = Double(channels.max()!)
            highestFloor = max(highestFloor, (value - 0.5) * 255 / Double(alpha))
            lowestCeiling = min(lowestCeiling, (value + 0.5) * 255 / Double(alpha))
        }
        return transparent && highestFloor - lowestCeiling <= 32
    }

    /// The size `isMask` judges an icon of `width` × `height` pixels at: at most 64 on a side, as icons draw at symbol size,
    /// and scanning a large one in full would hold up the main actor and take megabytes.
    static func maskSize(width: Int, height: Int) -> (width: Int, height: Int) {
        let scale = min(1, 64 / Double(max(width, height, 1)))
        return (max(1, Int((Double(width) * scale).rounded())), max(1, Int((Double(height) * scale).rounded())))
    }
}
