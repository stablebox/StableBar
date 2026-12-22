import AppKit
import SwiftUI

/// The pictures on the Store's wall, and how far each of its tabs was scrolled. Each picture is drawn once, offscreen and one
/// at a time, from the views the bar draws, since laying out and drawing every widget live would make the wall stutter. Kept
/// while the Settings window is open, and in `files` for the next time.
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

    struct Images: Sendable {
        let size: StorePictureSize
        var tile: CGImage?
        var popup: CGImage?
    }

    @MainActor @Observable
    final class Picture {
        /// Known once it's drawn, and kept when its images are let go or drawn again, so the wall keeps its place.
        fileprivate(set) var size: StorePictureSize?
        fileprivate(set) var images: Images?
        /// Whether what it's drawn from has to load: it isn't on disk.
        fileprivate(set) var needsContent = false
        /// Where its item is in the wall's content.
        @ObservationIgnored var place: CGRect?
        /// Names all that its images were drawn from. They stay until there are some for `wanted`.
        @ObservationIgnored fileprivate var shown: String?
        @ObservationIgnored fileprivate var wanted: String?
        @ObservationIgnored fileprivate var isOnDisk = false
    }

    /// What the wall shows pictures of, in its order.
    struct Job {
        let entries: [StoreWallEntry]
        /// Whether there can be more of them.
        let isLoading: Bool
        /// What widgets are drawn in. A theme shows its own look.
        let look: Configuration?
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
    var isComplete: Bool {
        guard let job, !isDrawing, !job.isLoading else { return false }
        return !job.entries.contains { $0.isLoading && !$0.picture.isOnDisk }
    }
    private var pictures: [String: Picture] = [:]
    private var job: Job?
    private var task: Task<Void, Never>?
    private var heldUntil = ContinuousClock.now
    private let files: StorePictureFiles?
    /// Never on screen.
    private lazy var window: NSWindow = {
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        return window
    }()

    init(files: StorePictureFiles? = nil) {
        self.files = files
    }

    /// The picture of the item with this ID.
    func picture(_ item: String, isTheme: Bool) -> Picture {
        if let picture = pictures[item] { return picture }
        let picture = Picture()
        if isTheme { picture.size = StorePictureSize(popup: StoreThemeScene.size) }
        pictures[item] = picture
        return picture
    }

    /// Gets what `job` misses or shows as it no longer looks, in the place of the last one: from disk, or else by drawing it.
    func draw(_ job: Job) {
        self.job = job
        let look = Self.name(of: job.style), ownLook = Self.name(of: Style(document: [:], dark: job.style.dark, scale: job.style.scale))
        for entry in job.entries {
            let picture = entry.picture
            // A theme shows its own look.
            let name = StorePictureFiles.name(of: [entry.id, entry.version, entry.item.category == nil ? ownLook : look])
            // A package made on this Mac that loads again can hold other files.
            if entry.isLoading, entry.item.changesInPlace { picture.shown = nil }
            guard picture.wanted != name else { continue }
            picture.wanted = name
            picture.isOnDisk = false
            picture.needsContent = files == nil || !entry.keepsPicture
        }
        start()
    }

    /// Names all that a picture is drawn from besides its item: `style`, and the app that draws it in the Mac's language and with
    /// its accent color.
    private static func name(of style: Style) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let app = try? Bundle.main.executableURL?.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        return StorePictureFiles.name(of: [
            String(decoding: try! encoder.encode(style.look), as: UTF8.self), "\(style.dark) \(style.scale)",
            "\(app?.timeIntervalSince1970 ?? 0)", ProcessInfo.processInfo.operatingSystemVersionString,
            Locale.current.identifier, DocsImages.date.formatted(date: .complete, time: .complete), "\(NSColor.controlAccentColor.usingColorSpace(.sRGB)!)",
        ])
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
            await find(job.entries.map(\.picture))
            while !Task.isCancelled, let next = next(in: job) {
                if next.picture.isOnDisk {
                    await load(next.picture)
                } else if ContinuousClock.now < heldUntil {
                    try? await Task.sleep(until: heldUntil)
                } else {
                    await draw(next, job: job)
                }
            }
            if !Task.isCancelled { isDrawing = false }
        }
    }

    /// Looks for `pictures` on disk, so the wall has their sizes at once.
    private func find(_ pictures: [Picture]) async {
        let pictures = pictures.filter { !$0.isOnDisk && !$0.needsContent }
        guard let files, !pictures.isEmpty else { return }
        let names = pictures.map { $0.wanted! }
        let sizes = try! await BlockingWork.run { files.sizes(of: names) }
        for (picture, name) in zip(pictures, names) where picture.wanted == name {
            picture.isOnDisk = sizes[name] != nil
            picture.needsContent = sizes[name] == nil
            if picture.size == nil { picture.size = sizes[name] }
        }
    }

    private func load(_ picture: Picture) async {
        let files = files!, name = picture.wanted!
        do {
            show(try await BlockingWork.run { try files.images(name) }, named: name, in: picture)
        } catch {
            picture.isOnDisk = false
            picture.needsContent = true
        }
    }

    private func show(_ images: Images, named name: String, in picture: Picture) {
        picture.size = images.size
        picture.images = images
        picture.shown = name
    }

    /// The next picture to get: the first whose size the wall waits for, then the nearest to what's in sight. Those that
    /// don't fit in memory beside nearer ones let their images go, the other tabs' first.
    private func next(in job: Job) -> StoreWallEntry? {
        if let unknown = job.entries.first(where: { $0.picture.size == nil && $0.isDrawable }) { return unknown }
        func distance(_ picture: Picture) -> CGFloat {
            picture.place.map { max($0.minY - visible.maxY, visible.minY - $0.maxY, 0) } ?? .greatestFiniteMagnitude
        }
        var room = Self.limit
        func fits(_ picture: Picture) -> Bool {
            guard let size = picture.size else { return false }
            let scale = Self.tileScale(size.popup, style: job.style)
            room -= [size.tile.map { $0.width * $0.height * scale * scale },
                     size.popup.map { $0.width * $0.height * job.style.scale * job.style.scale }].compactMap { $0 }.reduce(0, +) * 4
            if room < 0 { picture.images = nil }
            return room >= 0
        }
        var next: StoreWallEntry?
        for entry in job.entries.sorted(by: { distance($0.picture) < distance($1.picture) }) {
            let picture = entry.picture
            if fits(picture), next == nil, picture.images == nil || picture.shown != picture.wanted, picture.isOnDisk || entry.isDrawable {
                next = entry
            }
        }
        let shown = Set(job.entries.map { ObjectIdentifier($0.picture) })
        for picture in pictures.values where picture.images != nil && !shown.contains(ObjectIdentifier(picture)) { _ = fits(picture) }
        return next
    }

    /// One without a popup comes forward at twice its size.
    private static func tileScale(_ popup: CGSize?, style: Style) -> CGFloat { popup == nil ? 2 * style.scale : style.scale }

    private func draw(_ entry: StoreWallEntry, job: Job) async {
        let picture = entry.picture, style = job.style, name = picture.wanted!
        var tile: (image: CGImage, size: CGSize)?, popup: (image: CGImage, size: CGSize)?
        switch entry.content {
        case let .widgets(data, symbol):
            let scene = StoreWidgetScene(data: data, symbol: symbol, state: 0, look: job.look!, scheme: style.scheme)
            if let content = scene.popup { popup = await image(of: content, style: style, scale: style.scale) }
            tile = await image(of: scene.tile, style: style, scale: Self.tileScale(popup?.size, style: style))
        case let .theme(theme):
            popup = await image(of: StoreThemeScene(theme: theme, scheme: style.scheme), style: style, scale: style.scale)
        case .loading, .unavailable:
            return
        }
        let images = Images(size: StorePictureSize(tile: tile?.size, popup: popup?.size), tile: tile?.image, popup: popup?.image)
        show(images, named: name, in: picture)
        guard let files, entry.keepsPicture else { return }
        Task {
            guard (try? await BlockingWork.run { try files.save(images, as: name) }) != nil else { return }
            if picture.wanted == name { picture.isOnDisk = true }
        }
    }

    /// Draws `content` at its own size, once what its views load has arrived.
    private func image(of content: some View, style: Style, scale: CGFloat) async -> (image: CGImage, size: CGSize) {
        await withCheckedContinuation { appeared in
            var appeared: CheckedContinuation<Void, Never>? = appeared
            func resume() {
                appeared?.resume()
                appeared = nil
            }
            window.appearance = NSAppearance(named: style.dark ? .darkAqua : .aqua)
            let view = NSHostingView(rootView: content
                .environment(\.offscreenSnapshot, true)
                // Symbols are drawn at the window's scale otherwise.
                .environment(\.displayScale, scale)
                .task { resume() }
                .transaction { transaction in
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                })
            view.frame.size = view.fittingSize
            window.contentView = view
            // Starts the views' tasks now rather than with the display's next frame, which can be long in coming.
            view.layoutSubtreeIfNeeded()
            // SwiftUI decides when a view appears, and one that never does would hold up all the others.
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                resume()
            }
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
        return (bitmap.cgImage!, size)
    }
}
