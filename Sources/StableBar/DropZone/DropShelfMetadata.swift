import AppKit
import AVFoundation
import ImageIO
import Quartz
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Lightweight file metadata displayed under a shelf row's title.
struct DropShelfFileInfo: Equatable, Sendable {
    var sizeBytes: Int64?
    var subtitle: String?
    var hasAlpha: Bool
    var pageCount: Int? = nil
}

/// Asynchronous cache of Quick Look thumbnails and file metadata for shelf rows.
@MainActor @Observable
final class DropShelfMetadataCache {
    static let shared = DropShelfMetadataCache()
    private static let cap = 100

    private(set) var thumbnails: [URL: NSImage] = [:]
    private(set) var infos: [URL: DropShelfFileInfo] = [:]
    @ObservationIgnored private var inFlight: Set<URL> = []
    @ObservationIgnored private var order: [URL] = []

    func thumbnail(for url: URL) -> NSImage? {
        thumbnails[url.standardizedFileURL]
    }

    func info(for url: URL) -> DropShelfFileInfo? {
        infos[url.standardizedFileURL]
    }

    func invalidate(_ url: URL) {
        let key = url.standardizedFileURL
        thumbnails.removeValue(forKey: key)
        infos.removeValue(forKey: key)
        inFlight.remove(key)
        order.removeAll { $0 == key }
    }

    /// Loads thumbnail and metadata for `url` off the main actor when not already cached.
    func loadIfNeeded(for url: URL) {
        let key = url.standardizedFileURL
        guard thumbnails[key] == nil, infos[key] == nil, !inFlight.contains(key) else { return }
        inFlight.insert(key)
        Task { [weak self] in
            let info = await Self.readInfo(for: key)
            guard let self else { return }
            if let info {
                self.storeInfo(info, for: key)
            }
            if info != nil, let thumb = await Self.generateThumbnail(for: key) {
                self.storeThumbnail(thumb, for: key)
            }
            self.inFlight.remove(key)
        }
    }

    private func storeInfo(_ info: DropShelfFileInfo, for key: URL) {
        infos[key] = info
        touch(key)
    }

    private func storeThumbnail(_ image: NSImage, for key: URL) {
        thumbnails[key] = image
        touch(key)
    }

    private func touch(_ key: URL) {
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > Self.cap {
            let evicted = order.removeFirst()
            thumbnails.removeValue(forKey: evicted)
            infos.removeValue(forKey: evicted)
        }
    }

    private static func generateThumbnail(for url: URL) async -> NSImage? {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 72, height: 72),
                                                   scale: 2.0, representationTypes: .thumbnail)
        request.iconMode = false
        return await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                continuation.resume(returning: representation?.nsImage)
            }
        }
    }

    private static func readInfo(for url: URL) async -> DropShelfFileInfo? {
        let basic = try? await BlockingWork.run { () -> (info: DropShelfFileInfo, isVideo: Bool)? in
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let keys: Set<URLResourceKey> = [.fileSizeKey, .isDirectoryKey]
            let values = try? url.resourceValues(forKeys: keys)
            if values?.isDirectory == true {
                let count = (try? FileManager.default.contentsOfDirectory(atPath: url.path).filter { !$0.hasPrefix(".") }.count) ?? 0
                let label = count == 1 ? "1 item" : "\(count) items"
                return (DropShelfFileInfo(sizeBytes: nil, subtitle: label, hasAlpha: false), false)
            }
            let size = values?.fileSize.map(Int64.init)
            var parts: [String] = []
            if let size { parts.append(DropShelfActions.formatBytes(size)) }
            var hasAlpha = false
            var pageCount: Int?
            let type = DropPayload.type(of: url)
            if type?.conforms(to: .image) == true,
               let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
                if let w = props[kCGImagePropertyPixelWidth] as? Int,
                   let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 {
                    parts.append("\(w)×\(h)")
                }
                hasAlpha = (props[kCGImagePropertyHasAlpha] as? Bool) == true
            } else if type?.conforms(to: .pdf) == true,
                      let doc = CGPDFDocument(url as CFURL) {
                let pages = doc.numberOfPages
                pageCount = pages
                parts.append(pages == 1 ? "1 page" : "\(pages) pages")
            }
            let isVideo = type?.conforms(to: .movie) == true || type?.conforms(to: .video) == true
            let subtitle = parts.isEmpty ? nil : parts.joined(separator: " · ")
            return (DropShelfFileInfo(sizeBytes: size, subtitle: subtitle, hasAlpha: hasAlpha, pageCount: pageCount), isVideo)
        }
        guard var entry = basic else { return nil }
        if entry.isVideo {
            let asset = AVURLAsset(url: url)
            if let seconds = try? await asset.load(.duration).seconds, seconds.isFinite, seconds > 0 {
                let total = Int(seconds.rounded())
                let durationText = String(format: "%d:%02d", total / 60, total % 60)
                let sizePart = entry.info.sizeBytes.map(DropShelfActions.formatBytes)
                entry.info.subtitle = [sizePart, durationText].compactMap(\.self).joined(separator: " · ")
            }
        }
        return entry.info
    }
}

/// Floating Quick Look preview panel anchored beside the shelf so users can inspect items without leaving their app.
@MainActor
final class DropShelfQuickLookPanel {
    static let shared = DropShelfQuickLookPanel()

    private(set) var previewedURL: URL?
    private var panel: NSPanel?
    private var previewView: QLPreviewView?
    private let motion = PanelMotion(reducedMotionFade: 0.12)

    var window: NSWindow? { panel }

    func toggle(url: URL, beside anchorFrame: CGRect, level: NSWindow.Level) {
        if previewedURL == url, panel?.isVisible == true {
            hide()
            return
        }
        show(url: url, beside: anchorFrame, level: level)
    }

    func show(url: URL, beside anchorFrame: CGRect, level: NSWindow.Level) {
        guard NSApp != nil, FileManager.default.fileExists(atPath: url.path) else { return }
        let size = CGSize(width: 340, height: 320)
        let screen = NSScreen.screens.first { $0.frame.intersects(anchorFrame) } ?? NSScreen.main
        let bounds = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let gap: CGFloat = 10
        let x: CGFloat = if anchorFrame.maxX + gap + size.width <= bounds.maxX - 8 {
            anchorFrame.maxX + gap
        } else if anchorFrame.minX - gap - size.width >= bounds.minX + 8 {
            anchorFrame.minX - gap - size.width
        } else {
            min(max(anchorFrame.midX - size.width / 2, bounds.minX + 8), bounds.maxX - size.width - 8)
        }
        let y = min(max(anchorFrame.maxY - size.height, bounds.minY + 8), bounds.maxY - size.height - 8)
        let frame = NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)

        let panel: NSPanel
        let previewView: QLPreviewView
        if let existing = self.panel, let existingView = self.previewView {
            panel = existing
            previewView = existingView
        } else {
            let made = NSPanel(contentRect: frame, styleMask: [.nonactivatingPanel, .borderless],
                               backing: .buffered, defer: true)
            made.backgroundColor = .clear
            made.isOpaque = false
            made.hasShadow = true
            made.hidesOnDeactivate = false
            made.isReleasedWhenClosed = false
            made.animationBehavior = .none
            made.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            let container = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
            container.material = .popover
            container.blendingMode = .behindWindow
            container.state = .active
            container.wantsLayer = true
            container.layer?.cornerRadius = 14
            container.layer?.masksToBounds = true
            guard let ql = QLPreviewView(frame: container.bounds.insetBy(dx: 8, dy: 8), style: .normal) else { return }
            ql.autoresizingMask = [.width, .height]
            ql.autostarts = true
            container.addSubview(ql)
            made.contentView = container
            self.panel = made
            self.previewView = ql
            panel = made
            previewView = ql
        }

        previewedURL = url
        previewView.previewItem = url as NSURL
        panel.level = level
        if panel.isVisible {
            motion.move(panel, to: frame, duration: 0.16)
        } else {
            motion.show(panel, frame: frame, travel: 8, duration: 0.18)
        }
    }

    func hide() {
        previewedURL = nil
        previewView?.previewItem = nil
        if let panel, panel.isVisible {
            motion.hide(panel, travel: 6, duration: 0.14)
        }
    }
}
