import AppKit
import SwiftUI

/// The pictures on the Store's wall, and how far each of its tabs was scrolled. Each picture is drawn once, offscreen and one
/// at a time, from the views the bar draws, since laying out and drawing every widget live would make the wall stutter. Kept
/// while the Settings window is open.
@MainActor
final class StorePictures {
    /// What a picture depends on besides its item: the user's look, the appearance and the screen's pixels to a point.
    struct Style: Equatable {
        fileprivate(set) var look: [String: ConfigurationValue]
        let dark: Bool
        let scale: CGFloat

        /// `document` holds the look's configuration. What's on the bar doesn't change a picture.
        init(document: [String: ConfigurationValue], dark: Bool, scale: CGFloat) {
            look = document.filter {
                ["bar", "tokens", "defaults", "popupDefaults", "groupDefaults", "groups", "roles", "workspaceDefaults"].contains($0.key)
            }
            self.dark = dark
            self.scale = scale
        }

        var scheme: ColorScheme { dark ? .dark : .light }
    }

    @MainActor @Observable
    final class Picture {
        struct Images {
            var tile: NSImage?
            var popup: NSImage?
        }

        /// Known once it's drawn, and kept when its images are let go or drawn again, so the wall keeps its place.
        fileprivate(set) var size: StorePictureSize?
        fileprivate(set) var images: Images?
        /// Where its item is in the wall's content.
        @ObservationIgnored var place: CGRect?
        /// What its images show. They stay until it's drawn for another version or style.
        @ObservationIgnored fileprivate var drawn: (version: String, style: Style)?
    }

    struct Drawing {
        let picture: Picture
        let content: StoreStage.Content
        /// Tells `content` from what the item was drawn from before, such as its package's last version.
        let version: String
    }

    /// The wall's pictures to draw, in its order.
    struct Job {
        let drawings: [Drawing]
        /// Whether what some pictures are drawn from is still loading.
        let isLoading: Bool
        let look: Configuration
        let style: Style
    }

    /// How much memory the images take at most, in bytes. The ones farthest from sight go first.
    private static let limit: CGFloat = 100_000_000

    /// The part of the wall in sight, in its content's coordinates.
    var visible = CGRect.zero {
        didSet {
            guard visible != oldValue else { return }
            hold(for: .milliseconds(200))
            if !isDrawing, let job, next(in: job) != nil { start() }
        }
    }
    /// How far each page of the wall was scrolled.
    var offsets: [StoreWallPage: CGFloat] = [:]
    private var isDrawing = false
    /// Whether every picture of the wall is drawn.
    var isComplete: Bool { !isDrawing && job?.isLoading == false }
    private var pictures: [String: Picture] = [:]
    private var job: Job?
    private var task: Task<Void, Never>?
    private var heldUntil = ContinuousClock.now
    /// Never on screen.
    private lazy var window: NSWindow = {
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        return window
    }()

    /// The picture of the item with this ID.
    func picture(_ item: String, isTheme: Bool) -> Picture {
        if let picture = pictures[item] { return picture }
        let picture = Picture()
        if isTheme { picture.size = StorePictureSize(popup: StoreThemeScene.size) }
        pictures[item] = picture
        return picture
    }

    /// Draws what `job` misses or shows as it no longer looks, in the place of the last one.
    func draw(_ job: Job) {
        self.job = job
        start()
    }

    /// Draws nothing for this long, while the wall scrolls or an item moves over it.
    func hold(for duration: Duration) {
        heldUntil = max(heldUntil, .now + duration)
    }

    func stop() {
        task?.cancel()
        job = nil
        isDrawing = false
    }

    private func start() {
        guard let job else { return }
        let previous = task
        previous?.cancel()
        isDrawing = true
        task = Task {
            // Its last picture can be one that this job draws again.
            await previous?.value
            while !Task.isCancelled, let next = next(in: job) {
                if ContinuousClock.now < heldUntil {
                    try? await Task.sleep(until: heldUntil)
                } else {
                    await draw(next, job: job)
                }
            }
            if !Task.isCancelled { isDrawing = false }
        }
    }

    /// The next picture to draw: the first whose size the wall waits for, then the nearest to what's in sight. Those that
    /// don't fit in memory beside nearer ones let their images go, the other tabs' first.
    private func next(in job: Job) -> Drawing? {
        if let unknown = job.drawings.first(where: { $0.picture.size == nil }) { return unknown }
        func distance(_ picture: Picture) -> CGFloat {
            picture.place.map { max($0.minY - visible.maxY, visible.minY - $0.maxY, 0) } ?? .greatestFiniteMagnitude
        }
        var room = Self.limit
        func fits(_ picture: Picture) -> Bool {
            room -= [picture.size!.tile, picture.size!.popup].compactMap { $0 }.reduce(0) { $0 + $1.width * $1.height }
                * job.style.scale * job.style.scale * 4
            if room < 0 { picture.images = nil }
            return room >= 0
        }
        func isCurrent(_ drawing: Drawing) -> Bool {
            guard drawing.picture.images != nil, let drawn = drawing.picture.drawn else { return false }
            return drawn.version == drawing.version && drawn.style == style(of: drawing, in: job)
        }
        var next: Drawing?
        for drawing in job.drawings.sorted(by: { distance($0.picture) < distance($1.picture) }) {
            if fits(drawing.picture), next == nil, !isCurrent(drawing) { next = drawing }
        }
        let shown = Set(job.drawings.map { ObjectIdentifier($0.picture) })
        for picture in pictures.values where picture.images != nil && !shown.contains(ObjectIdentifier(picture)) { _ = fits(picture) }
        return next
    }

    private func style(of drawing: Drawing, in job: Job) -> Style {
        var style = job.style
        // A theme shows its own look.
        if case .theme = drawing.content { style.look = [:] }
        return style
    }

    private func draw(_ drawing: Drawing, job: Job) async {
        let picture = drawing.picture, style = job.style
        switch drawing.content {
        case let .widgets(data, symbol):
            let scene = StoreWidgetScene(data: data, symbol: symbol, state: 0, look: job.look, scheme: style.scheme)
            let popupView = scene.popup
            // One without a popup comes forward at twice its size.
            let tile = await image(of: scene.tile, style: style, scale: popupView == nil ? 2 * style.scale : style.scale)
            let popup: NSImage? = if let popupView { await image(of: popupView, style: style, scale: style.scale) } else { nil }
            picture.size = StorePictureSize(tile: tile.size, popup: popup?.size)
            picture.images = Picture.Images(tile: tile, popup: popup)
        case let .theme(theme):
            picture.images = Picture.Images(popup: await image(of: StoreThemeScene(theme: theme, scheme: style.scheme), style: style, scale: style.scale))
        case .loading, .unavailable:
            break
        }
        picture.drawn = (drawing.version, self.style(of: drawing, in: job))
    }

    /// Draws `content` at its own size, once what its views load has arrived.
    private func image(of content: some View, style: Style, scale: CGFloat) async -> NSImage {
        await withCheckedContinuation { appeared in
            var appeared: CheckedContinuation<Void, Never>? = appeared
            window.appearance = NSAppearance(named: style.dark ? .darkAqua : .aqua)
            let view = NSHostingView(rootView: content
                .environment(\.offscreenSnapshot, true)
                // Symbols are drawn at the window's scale otherwise.
                .environment(\.displayScale, scale)
                .task {
                    appeared?.resume()
                    appeared = nil
                }
                .transaction { transaction in
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                })
            view.frame.size = view.fittingSize
            window.contentView = view
            // Starts the views' tasks now rather than with the display's next frame, which can be long in coming.
            view.layoutSubtreeIfNeeded()
        }
        // The views' own tasks started with the one above.
        await Task.yield()
        let view = window.contentView!
        view.layoutSubtreeIfNeeded()
        view.frame.size = view.fittingSize
        view.layoutSubtreeIfNeeded()
        let size = view.frame.size
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0, bitsPerPixel: 0)!.retagging(with: .sRGB)!
        bitmap.size = size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        window.contentView = nil
        let image = NSImage(size: size)
        image.addRepresentation(bitmap)
        return image
    }
}
