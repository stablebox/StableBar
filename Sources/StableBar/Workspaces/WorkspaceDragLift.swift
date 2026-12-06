import AppKit
import Observation
import SwiftUI

/// Draws the dragged workspace icon above every window. AppKit draws a dragging session's image itself and only slides
/// it in fixed curves, so the session's image is blank and this window carries the icon instead: lifted, stretched,
/// and settling with springs that pick up from wherever an interrupted one left off.
@MainActor
final class WorkspaceDragLift {
    @MainActor @Observable
    final class Model {
        var image: NSImage?
        var size = CGSize.zero
        /// The icon's center, in the window's top-left coordinates.
        var center = CGPoint.zero
        /// How far the icon trails `center`, springing back to zero after it tears free.
        var lag = CGSize.zero
        var scale = 1.0
        var lifted = false
        var opacity = 1.0
    }

    let model = Model()
    /// An app's icon fills its slot, stretched as the bar draws it; a snapshot of the bar keeps its proportions.
    var fillsSlot = true
    private var window: NSPanel?
    /// Counts lifts, so a fade or glide that finishes after the next lift began leaves that one alone.
    private var generation = 0
    /// Counts glides, so one that a later glide took over doesn't report coming to rest.
    private var glides = 0

    /// Shows `image` over `home`, at the level above `level`, then lifts it to `scale`.
    func lift(_ image: NSImage, home: CGRect, scale: Double, level: NSWindow.Level, spring: WorkspaceDragMotion.Spring,
              reduceMotion: Bool) {
        generation += 1
        let window = window ?? makeWindow()
        self.window = window
        window.level = NSWindow.Level(rawValue: level.rawValue + 1)
        let screens = NSScreen.screens.reduce(CGRect.null) { $0.union($1.frame) }
        if window.frame != screens { window.setFrame(screens.isNull ? home.insetBy(dx: -200, dy: -200) : screens, display: false) }
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            model.image = image
            model.size = home.size
            model.center = local(CGPoint(x: home.midX, y: home.midY))
            model.lag = .zero
            model.scale = 1
            model.lifted = false
            model.opacity = 1
        }
        window.orderFrontRegardless()
        window.displayIfNeeded()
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
            model.center = local(center)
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

    /// Glides the icon into `frame`, then calls `done` unless another lift or glide began meanwhile.
    func settle(in frame: CGRect, spring: WorkspaceDragMotion.Spring, done: @escaping @MainActor () -> Void) {
        let size = fillsSlot || model.size.height <= 0 ? frame.size
            : CGSize(width: model.size.width * frame.height / model.size.height, height: frame.height)
        let generation = generation
        glides += 1
        let glide = glides
        withAnimation(.spring(spring), completionCriteria: .logicallyComplete) {
            model.center = local(CGPoint(x: frame.midX, y: frame.midY))
            model.size = size
            model.lag = .zero
            model.scale = 1
            model.lifted = false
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

    /// Takes the window away a turn later, once the bar has drawn its own icon in the same place.
    func hide() {
        let generation = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == generation else { return }
            self.window?.orderOut(nil)
            self.model.image = nil
        }
    }

    func close() {
        generation += 1
        window?.orderOut(nil)
        window = nil
        model.image = nil
    }

    private func local(_ point: CGPoint) -> CGPoint {
        guard let frame = window?.frame else { return point }
        return CGPoint(x: point.x - frame.minX, y: frame.maxY - point.y)
    }

    private func makeWindow() -> NSPanel {
        let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        window.setAccessibilityElement(false)
        let host = NSHostingView(rootView: WorkspaceDragLiftView(model: model))
        host.sizingOptions = []
        host.setAccessibilityElement(false)
        window.contentView = host
        return window
    }
}

private struct WorkspaceDragLiftView: View {
    let model: WorkspaceDragLift.Model

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let image = model.image {
                // Sized rather than scaled, so an app's icon is drawn sharp at every size it passes through.
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: model.size.width * model.scale, height: model.size.height * model.scale)
                    .shadow(color: .black.opacity(model.lifted ? 0.35 : 0), radius: model.lifted ? 5 : 0, y: model.lifted ? 3 : 0)
                    .opacity(model.opacity)
                    .offset(model.lag)
                    .position(model.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

extension Animation {
    static func spring(_ spring: WorkspaceDragMotion.Spring) -> Animation {
        .interactiveSpring(response: spring.response, dampingFraction: spring.damping)
    }
}
