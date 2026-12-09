import AppKit
import SwiftUI

/// The bar swelling toward a drag on its way: a tongue that follows the pointer along the bar and grows as the drag
/// nears. With motion reduced it shows at full size and fades in as the drag nears instead.
@MainActor @Observable
final class DropZoneBulge {
    let width: Spring
    let depth: Spring
    let flare: Spring
    /// Where the tongue's middle is along the bar, in screen points.
    let centre: Spring
    let opacity: Spring
    private(set) var isShowing = false
    /// Called once the bulge has gone back into the bar, so its window can go.
    @ObservationIgnored var onHidden: (() -> Void)?
    @ObservationIgnored private let clock: SpringClock
    @ObservationIgnored private var flattening = false

    static func width(_ proximity: Double) -> Double { 30 + 58 * proximity }
    static func depth(_ proximity: Double) -> Double { 4 + 28 * pow(proximity, 1.4) }
    static func flare(_ proximity: Double) -> Double { 10 + 10 * proximity }
    static let maxDepth = depth(1)

    /// Where the tongue's middle goes under a pointer at `x`: far enough from the bar's ends that its widest swell and
    /// flares stay along the bar.
    static func centre(for x: CGFloat, along bar: CGRect) -> CGFloat {
        let reach = width(1) / 2 + flare(1)
        guard bar.width > 2 * reach else { return bar.midX }
        return min(max(x, bar.minX + reach), bar.maxX - reach)
    }

    init(clock: SpringClock = .shared) {
        self.clock = clock
        width = Spring(0, role: .morph, epsilon: 0.05, clock: clock)
        depth = Spring(0, role: .morph, epsilon: 0.05, clock: clock)
        flare = Spring(10, role: .snap, epsilon: 0.05, clock: clock)
        centre = Spring(0, role: .follow, epsilon: 0.1, clock: clock)
        opacity = Spring(0, role: .quick, epsilon: 0.005, clock: clock, fades: true)
        depth.onSettle = { [weak self] in self?.settled() }
        opacity.onSettle = { [weak self] in self?.settled() }
    }

    /// Swells toward a drag at `proximity`, from 0 at the edge of the bar's reach to 1 at the bar, under `x`.
    func approach(proximity: Double, x: CGFloat) {
        let reduced = clock.feel.reduced
        let proximity = min(max(proximity, 0), 1)
        let size = reduced ? 1 : proximity
        flattening = false
        if !isShowing {
            isShowing = true
            // Out of the bar under the pointer, from a sliver.
            centre.jump(x)
            width.jump(reduced ? Self.width(1) : 18)
            depth.jump(reduced ? Self.maxDepth : 0)
            opacity.jump(reduced ? 0 : 1)
        }
        centre.to(x)
        width.to(Self.width(size))
        depth.to(Self.depth(size))
        flare.to(Self.flare(size))
        opacity.to(reduced ? proximity : 1)
    }

    /// Draws the bulge back into the bar; with motion reduced, fades it.
    func flatten() {
        guard isShowing else { return }
        flattening = true
        if clock.feel.reduced {
            opacity.to(0)
        } else {
            width.to(26)
            depth.to(0)
            flare.to(14)
        }
    }

    private func settled() {
        guard flattening, (depth.target == 0 && !depth.isMoving) || (opacity.target == 0 && !opacity.isMoving) else { return }
        flattening = false
        isShowing = false
        opacity.jump(0)
        onHidden?()
    }
}

/// The bulge in the bar's surface, or as a droplet of the popups' surface under a see-through bar. Laid out in its
/// window, whose left edge is `originX` on screen, hanging from the window's top edge, or growing from its bottom edge.
struct DropZoneBulgeView: View {
    let bulge: DropZoneBulge
    let look: DropZoneLook
    let upward: Bool
    let originX: CGFloat
    /// The bar's visible rect, along the same x as the bulge's centre, whose fill the bulge continues.
    let bar: CGRect
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.offscreenSnapshot) private var offscreen
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    /// Between a see-through bar and the droplet under it.
    static let gap: CGFloat = 3

    var body: some View {
        let scheme = look.colorScheme ?? colorScheme
        GeometryReader { proxy in
            let attached = look.attached(dark: scheme == .dark, upward: upward, at: position, barSize: bar.size)
            let width = max(bulge.width.value, 0), depth = max(bulge.depth.value, 0)
            let flare = attached ? max(bulge.flare.value, 0) : 0
            let gap = attached ? 0 : Self.gap
            surface(attached: attached, width: width, depth: depth, flare: flare)
                .frame(width: width + 2 * flare, height: depth)
                .position(x: bulge.centre.value - originX, y: upward ? proxy.size.height - gap - depth / 2 : gap + depth / 2)
        }
        .environment(\.colorScheme, scheme)
        .opacity(bulge.opacity.value)
        .allowsHitTesting(false)
    }

    /// Where the bulge's centre is along the bar, from its left end (0) to its right (1).
    private var position: Double { (bulge.centre.value - bar.minX) / max(bar.width, 1) }

    @ViewBuilder
    private func surface(attached: Bool, width: CGFloat, depth: CGFloat, flare: CGFloat) -> some View {
        let tongue = TongueShape(width: width, depth: depth, flare: flare, radius: 14, upward: upward)
        let fill = look.edgeFill(upward: upward, at: position, barSize: bar.size)
        if attached, offscreen {
            // Offscreen, Liquid Glass draws a shape other than a rounded rectangle as noise: paint the fill it tints.
            tongue.fill(look.glass.painted(fill, on: \.bar, reduceTransparency: reduceTransparency)?.shapeStyle ?? AnyShapeStyle(Color.clear))
        } else if attached {
            Color.clear.modifier(GlassBackground(fill: fill, glass: look.glass, surface: \.bar, shape: tongue))
        } else {
            Color.clear
                .modifier(PopupBackground(style: look.popup, glass: look.glass, backgrounds: PopupBackgrounds()))
                .shadow(color: .black.opacity(0.22), radius: 6, y: upward ? -2 : 2)
        }
    }
}

/// The bulge's window: a strip along the bar's edge that never takes the pointer, so drags and clicks go through it.
final class DropZoneBulgePanel: NSPanel {
    /// Room for the deepest bulge, the gap under a see-through bar and the droplet's shadow.
    static let height: CGFloat = 64
    /// Room at the bar's ends for the flares and the shadow.
    static let overhang: CGFloat = 40

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 200, height: Self.height), styleMask: [.nonactivatingPanel, .borderless],
                   backing: .buffered, defer: true)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// Puts the strip along `edge`, the bar's visible rect on screen, under it or above it for a bottom bar. It joins
    /// Spaces as `behavior`, its bar's, so it never shows where the bar doesn't, such as over a full-screen app.
    func place(edge: CGRect, upward: Bool, level: NSWindow.Level, behavior: NSWindow.CollectionBehavior) -> CGRect {
        let frame = CGRect(x: edge.minX - Self.overhang, y: upward ? edge.maxY : edge.minY - Self.height,
                           width: edge.width + 2 * Self.overhang, height: Self.height).integral
        self.level = level
        collectionBehavior = behavior
        setFrame(frame, display: false)
        return frame
    }

    /// Places the strip along `edge` and draws `bulge` in it.
    func show(_ bulge: DropZoneBulge, look: DropZoneLook, edge: CGRect, upward: Bool, level: NSWindow.Level,
              behavior: NSWindow.CollectionBehavior) {
        let frame = place(edge: edge, upward: upward, level: level, behavior: behavior)
        contentView = NSHostingView(rootView: DropZoneBulgeView(bulge: bulge, look: look, upward: upward, originX: frame.minX, bar: edge))
        orderFrontRegardless()
    }
}
