import AppKit

@MainActor
final class WorkspaceAppIcons {
    // Fresh NSWorkspace images compare unequal in SwiftUI, even for the same icon.
    // Keep their identity stable while hover and workspace animations redraw the row.
    private struct Key: Hashable {
        let bundleID: String
        let size: NSSize
        let scale: CGFloat
    }
    private var images: [Key: NSImage] = [:]
    private var artworks: [String: NSImage] = [:]
    private let retainArtwork: Bool
    private let maxCachedImages: Int?
    private let load: (String) -> NSImage?

    /// `load` finds an app by its bundle identifier, or by its path when it starts with a slash, such as for an app
    /// LaunchServices doesn't know by its identifier. Callers that only ever draw one size can set `retainArtwork`
    /// to false so 256pt intermediate bitmaps aren't kept alongside the scaled thumbnails.
    init(retainArtwork: Bool = true, maxCachedImages: Int? = nil, load: @escaping (String) -> NSImage? = loadIcon(for:)) {
        self.retainArtwork = retainArtwork
        self.maxCachedImages = maxCachedImages
        self.load = load
    }

    /// The icon of the app with bundle identifier `app`, or at path `app` when it starts with a slash.
    nonisolated static func loadIcon(for app: String) -> NSImage? {
        if app.hasPrefix("/") {
            return FileManager.default.fileExists(atPath: app) ? NSWorkspace.shared.icon(forFile: app) : nil
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    func image(for bundleID: String, size: NSSize = NSSize(width: 14, height: 14), scale: CGFloat = 1) -> NSImage? {
        guard size.width > 0, size.height > 0, scale > 0,
              let width = Int(exactly: ceil(size.width * scale)), let height = Int(exactly: ceil(size.height * scale)) else { return nil }
        let key = Key(bundleID: bundleID, size: size, scale: scale)
        if let image = images[key] { return image }
        guard let artwork = artwork(for: bundleID) else { return nil }
        let image: NSImage
        if let pixels = artwork.cgImage(forProposedRect: nil, context: nil, hints: nil),
           let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            context.interpolationQuality = .high
            context.draw(pixels, in: CGRect(x: 0, y: 0, width: width, height: height))
            image = context.makeImage().map { NSImage(cgImage: $0, size: size) } ?? artwork
        } else {
            image = artwork
        }
        if let maxCachedImages, images.count >= maxCachedImages {
            images.removeAll(keepingCapacity: true)
        }
        images[key] = image
        return image
    }

    private func artwork(for bundleID: String) -> NSImage? {
        if let image = artworks[bundleID] { return image }
        guard let source = load(bundleID) else { return nil }
        // Resolve detailed pixels before the view scales the icon. Keeping the
        // multi-representation image lets AppKit reselect small artwork at draw time.
        let artwork = source.copy() as! NSImage
        artwork.size = NSSize(width: 256, height: 256)
        var rect = NSRect(origin: .zero, size: artwork.size)
        let image = if let pixels = artwork.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
            NSImage(cgImage: pixels, size: rect.size)
        } else {
            artwork
        }
        if retainArtwork { artworks[bundleID] = image }
        return image
    }
}
