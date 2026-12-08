import SwiftUI

/// How a pressed tile leans toward the pointer.
struct TileTilt {
    static let limit = 6.0

    /// Rotation about the x and y axes in degrees: the pressed side sinks, up to `limit`, and none when `travel` is 0.
    static func angles(pointer: CGPoint, in size: CGSize, travel: Double) -> (x: Double, y: Double) {
        let px = min(1, max(-1, pointer.x / max(1, size.width) * 2 - 1))
        let py = min(1, max(-1, pointer.y / max(1, size.height) * 2 - 1))
        return (x: -py * limit * travel, y: px * limit * travel)
    }
}

/// How visible a details card, its content and the tiles it covers are while it grows or shrinks.
struct DetailsReveal {
    /// `grow` is how far the card has grown and `fade` how far its opacity driver has come, both 0...1.
    /// The card and its content arrive together, so neither shows alone; closing, the content fades just ahead of the card.
    /// Reduced, the card covers the tiles a moment before its content fades in, so no text shows twice.
    /// The details card settles in a slot of its own below its tile, so no tile needs dimming and `tiles` goes unused.
    static func opacities(grow: Double, fade: Double, opening: Bool, reduced: Bool) -> (backing: Double, content: Double, tiles: Double) {
        let closing = opening ? 1 : smoothstep((fade - 0.2) / 0.5)
        let backing = reduced ? smoothstep(fade / 0.45) : smoothstep(grow / 0.3) * (opening ? 1 : smoothstep(fade / 0.5))
        let content = reduced ? smoothstep((fade - 0.35) / 0.5) : smoothstep(grow / 0.25) * closing
        return (backing, content, 1 - 0.9 * backing)
    }

    /// The mean progress of `rect` from `start` to `end` over the edges that move more than a point, 1 when none do.
    static func grow(of rect: CGRect, from start: CGRect, to end: CGRect) -> Double {
        let edges = [(rect.minX, start.minX, end.minX), (rect.minY, start.minY, end.minY),
                     (rect.maxX, start.maxX, end.maxX), (rect.maxY, start.maxY, end.maxY)]
        let moving = edges.filter { abs($0.2 - $0.1) > 1 }
        guard !moving.isEmpty else { return 1 }
        let total = moving.reduce(0.0) { $0 + ($1.0 - $1.1) / ($1.2 - $1.1) }
        return min(1, max(0, total / Double(moving.count)))
    }
}

/// A details card growing out of its tile and shrinking back into it, in the space the details always reserve.
/// `DetailsGrowthState` decides; this moves the springs it asks for.
@Observable @MainActor
final class DetailsGrowth {
    typealias Phase = DetailsGrowthState.Mode

    /// The state's mode, set once its effects are done, so leaving layout can run under `layoutAnimation`.
    private(set) var phase: Phase
    let frame: EdgeFrame
    let fade: Spring
    @ObservationIgnored private var state: DetailsGrowthState
    private let clock: SpringClock
    /// How the views below the card slide when its slot enters or leaves layout, as the details always did; nil, when
    /// motion is reduced or off, moves them at once with the card.
    var layoutAnimation: Animation? { clock.feel.reduced ? nil : WidgetAnimation().value }

    init(open: Bool, clock: SpringClock = .shared) {
        self.clock = clock
        state = DetailsGrowthState(open: open)
        phase = state.mode
        frame = EdgeFrame(clock: clock)
        fade = Spring(open ? 1 : 0, role: .press, epsilon: 0.002, clock: clock, fades: true)
        frame.onSettle = { [weak self] in self?.settled() }
        fade.onSettle = { [weak self] in self?.settled() }
    }

    /// Mounted while it grows, shows and shrinks: the details leave layout only once the shrink settles.
    var mounted: Bool { phase != .closed }
    var isOpening: Bool { phase != .closing && phase != .closed }
    var isAwaitingSlot: Bool { phase == .awaiting }

    /// The card's rectangle in the slot's space while it moves.
    var rect: CGRect { frame.rect }
    var grow: Double { DetailsReveal.grow(of: frame.rect, from: state.from, to: state.to) }

    /// Starts opening; if the card was still mounted during its removal animation, `slot` begins the growth at once
    /// because SwiftUI reuses the card without firing its initial geometry callback again.
    func open(slot: CGRect? = nil, tile: CGRect? = nil) {
        send(.open(reduced: clock.feel.reduced))
        if let slot { send(.measured(slot: slot, tile: tile, reduced: clock.feel.reduced)) }
    }

    /// Starts the growth once the slot and the tile are known, both in the same space.
    func begin(slot: CGRect, tile: CGRect?) {
        send(.measured(slot: slot, tile: tile, reduced: clock.feel.reduced))
    }

    func close(slot: CGRect?, tile: CGRect?) {
        send(.close(slot: slot, tile: tile, reduced: clock.feel.reduced))
    }

    private func settled() {
        // The frame and the fade each report settling; the card has settled only once neither moves.
        guard !frame.isMoving, !fade.isMoving else { return }
        send(.settled)
    }

    private func send(_ event: DetailsGrowthState.Event) {
        let effects = state.handle(event)
        for effect in effects { perform(effect) }
        // A spring that jumps settles at once, so an effect can send `settled` before this one ends.
        guard phase != state.mode else { return }
        if effects.contains(.leaveLayout) {
            withAnimation(layoutAnimation) { phase = state.mode }
        } else {
            phase = state.mode
        }
    }

    private func perform(_ effect: DetailsGrowthState.Effect) {
        switch effect {
        case let .jumpFrame(rect): frame.jump(rect)
        case let .jumpFade(value): fade.jump(value)
        case let .grow(from, to): frame.to(to, from: from)
        case let .shrink(to): frame.to(to, role: .press)
        case .fadeIn:
            fade.role = .press
            fade.to(1)
        case .fadeOut:
            fade.role = .quick
            fade.to(0)
        case .leaveLayout: break
        }
    }
}

/// Places its one subview at the width the card has reached while reserving the room it needs at the full width.
private struct GrowLayout: Layout {
    var rect: CGRect?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(proposal) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let view = subviews.first else { return }
        guard let rect else {
            view.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
            return
        }
        view.place(at: CGPoint(x: bounds.minX + rect.minX, y: bounds.minY), anchor: .topLeading,
                   proposal: ProposedViewSize(width: max(1, rect.width), height: nil))
    }
}

/// A tile's details, which grow out of the tile when `open` turns on and shrink back into it when it turns off.
/// The details are laid out at the card's current width, so nothing is cut while it grows.
struct ExpandingDetails<Content: View>: View {
    let open: Bool
    /// The tile's frame in `space`.
    let tile: CGRect?
    let space: String
    let appearance: WidgetAppearance
    let radius: Double
    @ViewBuilder let content: Content
    @State private var growth: DetailsGrowth
    @State private var slot: CGRect?

    init(open: Bool, tile: CGRect?, space: String, appearance: WidgetAppearance, radius: Double,
         @ViewBuilder content: () -> Content) {
        self.open = open
        self.tile = tile
        self.space = space
        self.appearance = appearance
        self.radius = radius
        self.content = content()
        _growth = State(initialValue: DetailsGrowth(open: open))
    }

    var body: some View {
        Group {
            if growth.mounted { card }
        }
        .onChange(of: open) { _, open in
            // The slot slides in and out; the card's own motion stays on springs.
            withAnimation(growth.layoutAnimation) {
                if open { growth.open(slot: slot, tile: tile) } else { growth.close(slot: slot, tile: tile) }
            }
        }
    }

    private var card: some View {
        let moving = growth.phase == .opening || growth.phase == .closing
        let grow = growth.grow, fade = min(1, max(0, growth.fade.value))
        let reveal = DetailsReveal.opacities(grow: grow, fade: fade, opening: growth.isOpening, reduced: SpringClock.shared.feel.reduced)
        let rect = moving ? growth.rect : nil
        let shown = growth.isAwaitingSlot ? 0 : moving ? reveal.content : 1
        // The backing lights the card while it grows and gives way as it settles, so the settled card is the card around it.
        let lift = moving ? reveal.backing * (1 - smoothstep((grow - 0.8) / 0.2)) : 0
        let space = self.space
        return GrowLayout(rect: rect) { content.opacity(shown) }
            .mask(alignment: .topLeading) {
                if let rect {
                    RoundedRectangle(cornerRadius: radius)
                        .frame(width: rect.width, height: max(0, rect.maxY))
                        .offset(x: rect.minX)
                } else {
                    // Wider than the details, so a focus ring or a shadow isn't cut.
                    Rectangle().padding(-40)
                }
            }
            .background(alignment: .topLeading) {
                if let rect {
                    RoundedRectangle(cornerRadius: radius).fill(appearance.foreground.opacity(0.08))
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                        .opacity(lift)
                }
            }
            .transition(.identity)
            .allowsHitTesting(growth.phase != .closing)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { frame in
                slot = frame
                growth.begin(slot: frame, tile: tile)
            }
            .onDisappear { if !growth.mounted { slot = nil } }
    }
}

/// Tilts a pressed tile toward the pointer on top of the press it already has.
private struct TileTiltEffect: ViewModifier {
    @State private var size = CGSize.zero
    @State private var x = Spring(0, role: .press, epsilon: 0.01)
    @State private var y = Spring(0, role: .press, epsilon: 0.01)
    @GestureState private var pressed = false

    func body(content: Content) -> some View {
        content
            .rotation3DEffect(.degrees(x.value), axis: (1, 0, 0), perspective: 0.5)
            .rotation3DEffect(.degrees(y.value), axis: (0, 1, 0), perspective: 0.5)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .simultaneousGesture(DragGesture(minimumDistance: 0)
                .updating($pressed) { _, state, _ in state = true }
                .onChanged { tilt(toward: $0.location) })
            // SwiftUI skips `onEnded` for a cancelled gesture, but the gesture state still resets.
            .onChange(of: pressed) { _, down in if !down { level() } }
            .onDisappear { level() }
    }

    private func level() {
        x.to(0)
        y.to(0)
    }

    private func tilt(toward point: CGPoint) {
        let angles = TileTilt.angles(pointer: point, in: size, travel: SpringClock.shared.feel.travel)
        x.to(angles.x)
        y.to(angles.y)
    }
}

extension View {
    func tileTilt() -> some View { modifier(TileTiltEffect()) }
}
