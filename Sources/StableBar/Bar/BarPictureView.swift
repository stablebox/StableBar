import SwiftUI

/// Where a bar's picture shows, in points from the bar's left edge.
struct BarPictureLayout: Equatable {
    /// Where the left widgets end and the right ones start. Nil without any, where the picture reaches the bar's edge.
    var leftEnd: CGFloat?
    var rightStart: CGFloat?
    /// Where the picture's halves part: the notch with the widgets beside it, the widgets in the middle of a bar
    /// without one, or else the middle of the bar.
    var gap: ClosedRange<CGFloat>

    /// `frames` holds the span of each widget or group the bar shows. Edges fall on whole points, so pixel art stays sharp.
    init(width: CGFloat, notch: ClosedRange<CGFloat>?, frames: [(position: WidgetPosition, span: ClosedRange<CGFloat>)]) {
        func span(_ positions: [WidgetPosition]) -> ClosedRange<CGFloat>? {
            let spans = frames.filter { positions.contains($0.position) && $0.span.upperBound > $0.span.lowerBound }.map(\.span)
            guard let lower = spans.map(\.lowerBound).min(), let upper = spans.map(\.upperBound).max() else { return nil }
            return lower.rounded(.down)...upper.rounded(.up)
        }
        // Beside a notch, `center` runs into `right`.
        leftEnd = span([.left])?.upperBound
        rightStart = span(notch == nil ? [.right] : [.center, .right])?.lowerBound
        let middle = span(notch == nil ? [.notchLeft, .center, .notchRight] : [.notchLeft, .notchRight])
        let opening = notch.map { $0.lowerBound.rounded(.down)...$0.upperBound.rounded(.up) }
        let center = (width / 2).rounded()
        let lower = [middle?.lowerBound, opening?.lowerBound].compactMap { $0 }.min() ?? center
        let upper = [middle?.upperBound, opening?.upperBound].compactMap { $0 }.max() ?? center
        gap = lower...upper
    }

    init(width: CGFloat, notch: ClosedRange<CGFloat>?, units: [BarUnit], plan: AdaptiveBarPlan, overflowWidth: CGFloat) {
        let placed = units.filter { !$0.isSpacer }.compactMap { unit in
            plan.placements[unit.id].map { (unit.position, $0.x...($0.x + max($0.width, 0))) }
        }
        let more = plan.overflow.map { overflow in
            (notch != nil && overflow.atEnd ? WidgetPosition.left : .right, overflow.x...(overflow.x + overflowWidth))
        }
        self.init(width: width, notch: notch, frames: placed + more)
    }
}

/// How large an image of `bar.picture` is on the bar. One at least as tall as the bar shrinks to its height. A shorter
/// one grows by a whole number, with sharp pixels, until it covers the height, and stands on the bar's lower edge.
struct BarPictureScale: Equatable {
    let size: CGSize
    let sharp: Bool

    init(width: Int, height: Int, barHeight: CGFloat) {
        sharp = CGFloat(height) < barHeight
        let scale = sharp ? (barHeight / CGFloat(height)).rounded(.up) : barHeight / CGFloat(height)
        size = CGSize(width: CGFloat(width) * scale, height: CGFloat(height) * scale)
    }
}

/// The decoded images of a picture.
struct BarPictureImages: Sendable {
    let picture: BarPicture
    let folders: [URL]?
    var left: CGImage?
    var middle: CGImage?
    var right: CGImage?
    var bank: CGImage?

    /// Reads the files in `folders`, or anywhere without any. A file that isn't an image leaves its part out.
    init(reading picture: BarPicture, in folders: [URL]?) {
        self.picture = picture
        self.folders = folders
        func image(_ path: String?) -> CGImage? {
            guard let url = path.map({ URL(filePath: $0) }) else { return nil }
            if let folders, !folders.contains(where: { (try? validatePackagePath(url, inside: $0)) != nil }) { return nil }
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            // Decoded now, off the main thread, rather than when the bar first draws it.
            return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        left = image(picture.left)
        middle = image(picture.middle)
        right = image(picture.right)
        bank = image(picture.bank)
    }

    /// The pictures shown last, so one that comes back, as when the bar enters edit mode, shows at once.
    @MainActor private static var recent: [BarPictureImages] = []

    /// What was read from the same folders only: a package's preview may read less than the bar.
    @MainActor static func remembered(_ picture: BarPicture, in folders: [URL]?) -> BarPictureImages? {
        recent.first { $0.picture == picture && $0.folders == folders }
    }

    @MainActor func remember() {
        Self.recent = [self] + Self.recent.filter { $0.picture != picture || $0.folders != folders }.prefix(3)
    }
}

/// Draws `bar.picture` behind the widgets of a bar.
struct BarPictureView: View {
    let picture: BarPicture
    let layout: BarPictureLayout
    let size: CGSize
    let animation: Animation?
    @State private var images: BarPictureImages?
    @Environment(\.imageFolders) private var imageFolders
    @Environment(\.offscreenSnapshot) private var offscreen

    init(picture: BarPicture, layout: BarPictureLayout, size: CGSize, animation: Animation?) {
        self.picture = picture
        self.layout = layout
        self.size = size
        self.animation = animation
        // The environment's folders aren't known yet, and only previews of packages have any.
        _images = State(initialValue: BarPictureImages.remembered(picture, in: nil))
    }

    /// The images to draw, unless they were read for a view that may read more than this one.
    private var allowedImages: BarPictureImages? { imageFolders == nil || images?.folders == imageFolders ? images : nil }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let images = allowedImages, size.width > 0, size.height > 0 {
                BarPictureDrawing(images: images, layout: layout, size: size)
                    .id(images.picture)
                    .transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: picture) {
            guard allowedImages?.picture != picture else { return }
            // The last picture stays until the new one is read, then fades into it.
            let next: BarPictureImages
            if let remembered = BarPictureImages.remembered(picture, in: imageFolders) {
                next = remembered
            } else if offscreen {
                next = BarPictureImages(reading: picture, in: imageFolders)
            } else {
                guard let read = try? await BlockingWork.run({ [picture, imageFolders] in BarPictureImages(reading: picture, in: imageFolders) }),
                      !Task.isCancelled else { return }
                next = read
            }
            if !offscreen { next.remember() }
            withAnimation(offscreen ? nil : animation) { images = next }
        }
    }
}

private struct BarPictureDrawing: View {
    let images: BarPictureImages
    let layout: BarPictureLayout
    let size: CGSize
    @Environment(\.offscreenSnapshot) private var offscreen

    var body: some View {
        let start = images.bank == nil ? 0 : layout.leftEnd ?? 0
        let end = images.bank == nil ? size.width : layout.rightStart ?? size.width
        ZStack(alignment: .bottomLeading) {
            Color.clear
            if let middle = images.middle {
                let tile = scaled(middle)
                Canvas { context, size in
                    // An image much taller than the bar can shrink to less than a point.
                    let width = max(tile.size.width, 1)
                    for x in stride(from: 0, to: size.width, by: width) {
                        context.draw(drawn(middle, tile), in: CGRect(x: x, y: size.height - tile.size.height, width: width, height: tile.size.height))
                    }
                }
                .frame(width: layout.gap.upperBound - layout.gap.lowerBound, height: size.height)
                .offset(x: layout.gap.lowerBound)
            }
            if let left = images.left {
                part(left).offset(x: layout.gap.lowerBound - scaled(left).size.width)
            }
            if let right = images.right {
                part(right).offset(x: layout.gap.upperBound)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .bottomLeading)
        .mask(alignment: .topLeading) {
            // Ends a point under each bank: at a fractional scale, the soft edge of the mask would show beside it.
            let left: CGFloat = images.bank != nil && layout.leftEnd != nil ? 1 : 0
            let right: CGFloat = images.bank != nil && layout.rightStart != nil ? 1 : 0
            Rectangle().frame(width: max(end - start - left - right, 0), height: size.height).offset(x: start + left)
        }
        .overlay(alignment: .bottomLeading) {
            if let bank = images.bank {
                let width = min(scaled(bank).size.width, max(end - start, 0))
                if layout.leftEnd != nil {
                    part(bank).frame(width: width, alignment: .leading).clipped().offset(x: start)
                }
                if layout.rightStart != nil {
                    part(bank).frame(width: width, alignment: .leading).clipped().scaleEffect(x: -1).offset(x: end - width)
                }
            }
        }
    }

    private func scaled(_ image: CGImage) -> BarPictureScale {
        BarPictureScale(width: image.width, height: image.height, barHeight: size.height)
    }

    private func drawn(_ image: CGImage, _ scaled: BarPictureScale) -> Image {
        Image(decorative: image, scale: 1).interpolation(scaled.sharp ? .none : .high)
    }

    @ViewBuilder private func part(_ image: CGImage) -> some View {
        let scaled = scaled(image)
        let drawn = drawn(image, scaled)
        Group {
            if offscreen {
                // `NSView.cacheDisplay`, which draws offscreen snapshots, smooths a layer's pixels despite its interpolation.
                Canvas { context, size in context.draw(drawn, in: CGRect(origin: .zero, size: size)) }
            } else {
                drawn.resizable()
            }
        }
        .frame(width: scaled.size.width, height: scaled.size.height)
    }
}
