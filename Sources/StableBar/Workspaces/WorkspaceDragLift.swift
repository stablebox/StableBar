import AppKit
import Observation
import SwiftUI

/// Draws the dragged workspace icon above every window. AppKit draws a dragging session's image itself and only slides
/// it in fixed curves, so the session's image is blank and these windows carry the icon instead: lifted, stretched,
/// and settling with springs that pick up from wherever an interrupted one left off. One window per display: with
/// separate Spaces, macOS clips a single window spanning displays to one of them.
@MainActor
final class WorkspaceDragLift {
    @MainActor @Observable
    final class Model {
        var image: NSImage?
        /// The app's icon a tile from a preview minimizes into, and its size, lifted over the bar.
        var icon: NSImage?
        var iconSize = CGSize.zero
        var size = CGSize.zero
        /// The point of the image the pointer holds, in AppKit screen coordinates: an icon's center, or where the pointer
        /// took hold of a tile, which stays under the pointer as the tile shrinks and grows.
        var center = CGPoint.zero
        /// Where `center` is in the image, from its top-left corner (0, 0) to its bottom-right one (1, 1).
        var anchor = UnitPoint.center
        /// How far the icon trails `center`, in top-left view coordinates, springing back to zero after it tears free.
        var lag = CGSize.zero
        var scale = 1.0
        var lifted = false
        var opacity = 1.0
        /// How far a tile has minimized into its app's icon, from its still (0) to the icon (1).
        var minimized = 0.0
        /// With Reduce Motion, the still and the icon keep their sizes and only cross-fade.
        var fades = false
    }

    let model = Model()
    /// An app's icon fills its slot, stretched as the bar draws it; a snapshot of the bar keeps its proportions.
    var fillsSlot = true
    /// The app's icon a tile from a preview minimizes into over the bar, as big as an icon lifted from the bar, and
    /// where the pointer took hold of the tile, in screen coordinates.
    var icon: (image: NSImage, size: CGSize, grab: CGPoint)?
    private(set) var windows: [PassiveBarPanel] = []
    private let screens: () -> [CGRect]
    private let orderFront: Bool
    /// Counts lifts, so a fade or glide that finishes after the next lift began leaves that one alone.
    private var generation = 0
    /// Counts glides, so one that a later glide took over doesn't report coming to rest.
    private var glides = 0

    init(screens: @escaping () -> [CGRect] = { NSScreen.screens.map(\.frame) }, orderFront: Bool = true) {
        self.screens = screens
        self.orderFront = orderFront
    }

    /// Shows `image` over `home`, at the level above `level`, then lifts it to `scale`.
    func lift(_ image: NSImage, home: CGRect, scale: Double, level: NSWindow.Level, spring: WorkspaceDragMotion.Spring,
              reduceMotion: Bool) {
        generation += 1
        syncWindows(frames: screenFrames(home: home), level: NSWindow.Level(rawValue: level.rawValue + 1))
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            model.image = image
            model.icon = icon?.image
            model.iconSize = icon?.size ?? .zero
            model.anchor = icon.map { UnitPoint(x: ($0.grab.x - home.minX) / home.width, y: (home.maxY - $0.grab.y) / home.height) }
                ?? .center
            model.size = home.size
            model.center = held(around: CGPoint(x: home.midX, y: home.midY), size: home.size)
            model.lag = .zero
            model.scale = 1
            model.lifted = false
            model.opacity = 1
            model.minimized = 0
            model.fades = reduceMotion
        }
        for window in windows {
            window.contentView?.layoutSubtreeIfNeeded()
            if orderFront { window.orderFrontRegardless() }
            window.displayIfNeeded()
        }
        // With Reduce Motion, the lifted icon fades in at its size instead of growing.
        if reduceMotion {
            withTransaction(still) {
                model.scale = scale
                model.opacity = 0
            }
            // Drawn faded first, or SwiftUI fades from the last opacity it drew.
            let generation = generation
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == generation else { return }
                withAnimation(.easeOut(duration: 0.15)) {
                    self.model.opacity = 1
                    self.model.lifted = true
                }
            }
        } else {
            withAnimation(.spring(spring)) {
                model.scale = scale
                model.lifted = true
            }
        }
    }

    /// Puts the icon's center at `center` at once; with `lag`, it starts that far back and springs to the center.
    func move(to center: CGPoint, lag: CGVector?, spring: WorkspaceDragMotion.Spring) {
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            model.center = held(around: center, size: model.size)
            if let lag { model.lag = CGSize(width: lag.dx, height: -lag.dy) }
        }
        guard lag != nil else { return }
        // The lag has to be drawn before the spring takes it away, or SwiftUI animates from zero to zero.
        let generation = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == generation else { return }
            withAnimation(.spring(spring)) { self.model.lag = .zero }
        }
    }

    /// Shrinks a tile `amount` of the way into its app's icon, or grows it back, from wherever it is.
    func minimize(_ amount: Double, spring: WorkspaceDragMotion.Spring) {
        guard model.minimized != amount else { return }
        withAnimation(model.fades ? .easeOut(duration: 0.15) : .spring(spring)) { model.minimized = amount }
    }

    /// Glides the icon into `frame`, `minimized` into its app's icon or back to its still, then calls `done` unless
    /// another lift or glide began meanwhile.
    func settle(in frame: CGRect, minimized: Double, spring: WorkspaceDragMotion.Spring, done: @escaping @MainActor () -> Void) {
        let size = fillsSlot || model.size.height <= 0 ? frame.size
            : CGSize(width: model.size.width * frame.height / model.size.height, height: frame.height)
        let generation = generation
        glides += 1
        let glide = glides
        withAnimation(.spring(spring), completionCriteria: .logicallyComplete) {
            model.center = held(around: CGPoint(x: frame.midX, y: frame.midY), size: size)
            model.size = size
            if minimized == 1 { model.iconSize = size }
            model.lag = .zero
            model.scale = 1
            model.lifted = false
            model.minimized = minimized
        } completion: { [weak self] in
            if self?.generation == generation, self?.glides == glide { done() }
        }
    }

    func fadeOut() {
        let generation = generation
        withAnimation(.easeOut(duration: 0.15), completionCriteria: .logicallyComplete) {
            model.opacity = 0
        } completion: { [weak self] in
            if self?.generation == generation { self?.hide() }
        }
    }

    /// Takes the windows away a turn later, once the bar has drawn its own icon in the same place.
    func hide() {
        let generation = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == generation else { return }
            self.dismissWindows()
            self.model.image = nil
        }
    }

    func close() {
        generation += 1
        dismissWindows()
        model.image = nil
    }

    /// The point the pointer holds in an image of `size` centered on `center`.
    private func held(around center: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(x: center.x + (model.anchor.x - 0.5) * size.width, y: center.y + (0.5 - model.anchor.y) * size.height)
    }

    private func screenFrames(home: CGRect) -> [CGRect] {
        let frames = screens().filter { !$0.isEmpty }
        return frames.isEmpty ? [home.insetBy(dx: -200, dy: -200)] : frames
    }

    private func syncWindows(frames: [CGRect], level: NSWindow.Level) {
        while windows.count > frames.count {
            let extra = windows.removeLast()
            extra.orderOut(nil)
            extra.close()
        }
        for (index, frame) in frames.enumerated() {
            if index < windows.count {
                let window = windows[index]
                window.level = level
                if window.frame != frame {
                    window.setFrame(frame, display: false)
                    (window.contentView as? NSHostingView<WorkspaceDragLiftView>)?.rootView = WorkspaceDragLiftView(model: model, screen: window.frame)
                }
            } else {
                windows.append(makeWindow(frame: frame, level: level))
            }
        }
    }

    private func dismissWindows() {
        for window in windows {
            window.orderOut(nil)
            window.close()
        }
        windows.removeAll()
    }

    private func makeWindow(frame: CGRect, level: NSWindow.Level) -> PassiveBarPanel {
        let window = PassiveBarPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.level = level
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        window.setAccessibilityElement(false)
        let host = NSHostingView(rootView: WorkspaceDragLiftView(model: model, screen: window.frame))
        host.sizingOptions = []
        host.setAccessibilityElement(false)
        window.contentView = host
        return window
    }
}

private struct WorkspaceDragLiftView: View {
    let model: WorkspaceDragLift.Model
    /// This panel's frame in AppKit screen coordinates.
    let screen: CGRect

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let image = model.image {
                let center = CGPoint(x: model.center.x - screen.minX, y: screen.maxY - model.center.y)
                WorkspaceDragImage(image: image, icon: model.icon,
                                   size: CGSize(width: model.size.width * model.scale, height: model.size.height * model.scale),
                                   iconSize: model.iconSize, minimized: model.minimized, anchor: model.anchor, fades: model.fades)
                    .shadow(color: .black.opacity(model.lifted ? 0.35 : 0), radius: model.lifted ? 5 : 0, y: model.lifted ? 3 : 0)
                    .opacity(model.opacity)
                    .offset(model.lag)
                    .position(center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

/// The carried image, `minimized` of the way from its still to its app's icon: the still shrinks until it fits inside
/// the icon, which shrinks with it from the square around it, and the two cross-fade over the last part. Both keep
/// `anchor` in place, under the pointer.
private struct WorkspaceDragImage: View, Animatable {
    let image: NSImage
    let icon: NSImage?
    var size: CGSize
    var iconSize: CGSize
    var minimized: Double
    let anchor: UnitPoint
    let fades: Bool

    nonisolated var animatableData: AnimatablePair<AnimatablePair<CGSize.AnimatableData, CGSize.AnimatableData>, Double> {
        get { AnimatablePair(AnimatablePair(size.animatableData, iconSize.animatableData), minimized) }
        set { (size.animatableData, iconSize.animatableData, minimized) = (newValue.first.first, newValue.first.second, newValue.second) }
    }

    var body: some View {
        let fit = min(iconSize.width / size.width, iconSize.height / size.height)
        let shrink = fades ? 1 : 1 + (fit - 1) * minimized
        let last = min(max((minimized - 0.6) / 0.35, 0), 1)
        let swap = fades ? minimized : last * last * (3 - 2 * last)
        ZStack {
            layer(image, CGSize(width: size.width * shrink, height: size.height * shrink))
                .opacity(1 - swap)
            if let icon {
                layer(icon, fades ? iconSize : CGSize(width: iconSize.width * shrink / fit, height: iconSize.height * shrink / fit))
                    .opacity(swap)
            }
        }
    }

    /// Sized rather than scaled, so an app's icon is drawn sharp at every size it passes through.
    private func layer(_ image: NSImage, _ size: CGSize) -> some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .frame(width: size.width, height: size.height)
            .offset(x: (0.5 - anchor.x) * size.width, y: (0.5 - anchor.y) * size.height)
    }
}

extension Animation {
    static func spring(_ spring: WorkspaceDragMotion.Spring) -> Animation {
        .interactiveSpring(response: spring.response, dampingFraction: spring.damping)
    }
}
