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

/// Active spring-driven height motion inside a popup, and the extra height it may reach before settling.
struct PopupSpringResize: Equatable {
    var active = false
    var extraReach: CGFloat = 0
}

struct PopupSpringResizePreference: PreferenceKey {
    static let defaultValue = PopupSpringResize()

    static func reduce(value: inout PopupSpringResize, nextValue: () -> PopupSpringResize) {
        let next = nextValue()
        value.active = value.active || next.active
        value.extraReach += next.extraReach
    }
}

/// A details card growing out of its tile and shrinking back into it, sizing its slot directly from its springs.
/// `DetailsGrowthState` decides; this moves the springs it asks for.
@Observable @MainActor
final class DetailsGrowth {
    typealias Phase = DetailsGrowthState.Mode

    private(set) var phase: Phase
    let frame: EdgeFrame
    /// Drives the slot's layout height directly in points so shifting the slot's origin mid-flight never jumps its height.
    let height: Spring
    let fade: Spring
    @ObservationIgnored private var state: DetailsGrowthState
    private let clock: SpringClock

    init(open: Bool, clock: SpringClock = .shared) {
        self.clock = clock
        state = DetailsGrowthState(open: open)
        phase = state.mode
        frame = EdgeFrame(clock: clock)
        height = Spring(0, role: .morph, epsilon: 0.1, clock: clock)
        fade = Spring(open ? 1 : 0, role: .press, epsilon: 0.002, clock: clock, fades: true)
        frame.onSettle = { [weak self] in self?.settled() }
        height.onSettle = { [weak self] in self?.settled() }
        fade.onSettle = { [weak self] in self?.settled() }
    }

    /// Mounted while it grows, shows and shrinks: the details leave layout once the shrink settles at zero height.
    var mounted: Bool { phase != .closed }
    var isOpening: Bool { phase != .closing && phase != .closed }
    var isAwaitingSlot: Bool { phase == .awaiting }
    var isMoving: Bool { phase == .opening || phase == .closing }
    /// Whether this growth drives the slot's layout height continuously on `SpringClock`.
    var drivesHeight: Bool { isMoving && !clock.feel.reduced }

    /// The card's rectangle in the slot's space while it moves.
    var rect: CGRect { frame.rect }
    var grow: Double { DetailsReveal.grow(of: frame.rect, from: state.from, to: state.to) }

    /// The slot's current layout height while opening or closing: 0 closed, `to.height` open.
    var slotHeight: CGFloat { max(0, height.value) }

    /// The tallest height the slot will reach before settling, spring overshoot included.
    var reachSlotHeight: CGFloat { max(0, height.reach.high) }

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

    /// Retargets an in-flight opening to a genuine full-width content height change without restarting motion.
    func resize(height: CGFloat) {
        send(.resized(height: height, reduced: clock.feel.reduced))
    }

    func close(slot: CGRect?, tile: CGRect?) {
        send(.close(slot: slot, tile: tile, reduced: clock.feel.reduced))
    }

    private func settled() {
        // The frame, height and fade each report settling; the card has settled only once none moves.
        guard !frame.isMoving, !height.isMoving, !fade.isMoving else { return }
        send(.settled)
    }

    private func send(_ event: DetailsGrowthState.Event) {
        let effects = state.handle(event)
        for effect in effects { perform(effect) }
        // A spring that jumps settles at once, so an effect can send `settled` before this one ends.
        guard phase != state.mode else { return }
        phase = state.mode
    }

    private func perform(_ effect: DetailsGrowthState.Effect) {
        switch effect {
        case let .jumpFrame(rect):
            frame.jump(rect)
            height.jump(rect == state.to ? state.to.height : 0)
        case let .jumpFade(value): fade.jump(value)
        case let .grow(from, to):
            frame.to(to, from: from)
            height.role = abs(to.maxY - from.maxY) > 40 ? .trail : .morph
            height.to(to.height)
        case let .shrink(to):
            frame.to(to, role: .close)
            height.role = .close
            height.to(0)
        case .fadeIn:
            fade.role = .press
            fade.to(1)
        case .fadeOut:
            fade.role = clock.feel.reduced ? .quick : .close
            fade.to(0)
        case .leaveLayout: break
        }
    }
}

/// Places its one subview at the width the card has reached while sizing the slot to its animated height.
private struct GrowLayout: Layout {
    var rect: CGRect?
    var height: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let full = view.sizeThatFits(proposal)
        return CGSize(width: full.width, height: height ?? full.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let view = subviews.first else { return }
        guard let rect else {
            view.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: nil))
            return
        }
        view.place(at: CGPoint(x: bounds.minX + rect.minX, y: bounds.minY), anchor: .topLeading,
                   proposal: ProposedViewSize(width: max(1, rect.width), height: nil))
    }
}

/// A tile's details, which grow out of the tile when `open` turns on and shrink back into it when it turns off.
/// The slot's own layout height follows the springs so cards below and the popup frame move in lockstep.
struct ExpandingDetails<Content: View>: View {
    fileprivate enum Origin {
        case tile(CGRect?)
        case topEdge
    }

    let open: Bool
    private let origin: Origin
    private let space: String?
    private let appearance: WidgetAppearance?
    let radius: Double
    let topGap: Double
    @ViewBuilder let content: Content
    @State private var growth: DetailsGrowth
    /// The slot's origin and full width in `space`, updated even while moving so siblings collapsing above keep it current.
    @State private var slotFrame: CGRect?
    /// The padded content's natural unclipped height at full width.
    @State private var naturalHeight: CGFloat?
    /// Most recently reported content height, synced into `naturalHeight` once motion settles so mid-flight content changes aren't lost.
    @State private var latestHeight: CGFloat?

    init(open: Bool, tile: CGRect?, space: String, appearance: WidgetAppearance, radius: Double, topGap: Double = 0,
         @ViewBuilder content: () -> Content) {
        self.open = open
        origin = .tile(tile)
        self.space = space
        self.appearance = appearance
        self.radius = radius
        self.topGap = topGap
        self.content = content()
        _growth = State(initialValue: DetailsGrowth(open: open))
    }

    fileprivate init(open: Bool, radius: Double, topGap: Double, @ViewBuilder content: () -> Content) {
        self.open = open
        origin = .topEdge
        space = nil
        appearance = nil
        self.radius = radius
        self.topGap = topGap
        self.content = content()
        _growth = State(initialValue: DetailsGrowth(open: open))
    }

    private var slot: CGRect? {
        guard let slotFrame, let naturalHeight else { return nil }
        return CGRect(x: slotFrame.minX, y: slotFrame.minY, width: slotFrame.width, height: naturalHeight)
    }

    var body: some View {
        let resize = springResize
        Group {
            if growth.mounted { card }
        }
        // Merge instead of replacing so nested disclosures (such as Keep awake's app list) still reach the popup.
        .transformPreference(PopupSpringResizePreference.self) { value in
            value.active = value.active || resize.active
            value.extraReach += resize.extraReach
        }
        .onChange(of: open) { _, open in
            let current = slot
            if open {
                growth.open(slot: current, tile: originRect(for: current))
            } else {
                growth.close(slot: current, tile: originRect(for: current))
            }
        }
        .onChange(of: growth.phase) { _, phase in
            if phase == .open, let latestHeight { naturalHeight = latestHeight }
        }
    }

    private var springResize: PopupSpringResize {
        guard growth.drivesHeight else { return PopupSpringResize() }
        return PopupSpringResize(active: true, extraReach: max(0, growth.reachSlotHeight - growth.slotHeight))
    }

    private func originRect(for slot: CGRect?) -> CGRect? {
        switch origin {
        case let .tile(rect): rect
        case .topEdge: slot.map { CGRect(x: $0.minX, y: $0.minY, width: $0.width, height: 0) }
        }
    }

    private func tryBegin() {
        guard let current = slot else { return }
        growth.begin(slot: current, tile: originRect(for: current))
    }

    private var card: some View {
        let moving = growth.isMoving
        let reduced = SpringClock.shared.feel.reduced
        let rect = moving ? growth.rect : nil
        let slotHeight: CGFloat? = if growth.isAwaitingSlot { 0 } else if moving { growth.slotHeight } else { nil }
        let shown: Double
        let lift: Double
        if growth.isAwaitingSlot {
            shown = 0
            lift = 0
        } else if moving {
            let grow = growth.grow, fade = min(1, max(0, growth.fade.value))
            let reveal = DetailsReveal.opacities(grow: grow, fade: fade, opening: growth.isOpening, reduced: reduced)
            shown = reveal.content
            // The backing lights the card while it grows and gives way as it settles, so the settled card is the card around it.
            lift = appearance != nil ? reveal.backing * (1 - smoothstep((grow - 0.8) / 0.2)) : 0
        } else {
            shown = 1
            lift = 0
        }
        let spaceName = space
        // Highlight only while a narrower tile (like Wi-Fi or Bluetooth) widens into the full card, never slicing across the pill above.
        let showsWidthLift = appearance != nil && lift > 0 && rect.map { abs($0.width - (slotFrame?.width ?? $0.width)) > 1 } == true
        return GrowLayout(rect: rect, height: slotHeight) {
            content
                .padding(.top, topGap)
                .opacity(shown)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    latestHeight = height
                    // Ignore heights measured while a narrower tile is still widening into the full card.
                    let atFullWidth = !growth.isMoving || slotFrame.map { abs(growth.rect.width - $0.width) <= 1 } == true
                    guard atFullWidth else { return }
                    naturalHeight = height
                    if growth.phase == .opening {
                        growth.resize(height: height)
                    } else {
                        tryBegin()
                    }
                }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: spaceName.map { .named($0) } ?? .local) } action: { frame in
            slotFrame = frame
            tryBegin()
        }
        .mask(alignment: .topLeading) {
            if growth.isAwaitingSlot {
                Color.clear
            } else if let rect, let slotHeight {
                RoundedRectangle(cornerRadius: radius)
                    .frame(width: rect.width, height: max(0, slotHeight))
                    .offset(x: rect.minX)
            } else {
                // Wider than the details, so a focus ring or a shadow isn't cut.
                Rectangle().padding(-40)
            }
        }
        .background(alignment: .topLeading) {
            if let rect, let slotHeight, let appearance, showsWidthLift {
                RoundedRectangle(cornerRadius: radius).fill(appearance.foreground.opacity(0.08))
                    .frame(width: rect.width, height: max(0, slotHeight))
                    .offset(x: rect.minX)
                    .opacity(lift)
            }
        }
        .transition(.identity)
        .allowsHitTesting(growth.phase != .closing)
        .onDisappear {
            if !growth.mounted {
                slotFrame = nil
                naturalHeight = nil
                latestHeight = nil
            }
        }
    }
}

/// An inline disclosure section (such as display resolutions or audio devices) that expands and collapses on springs,
/// clipped to its animated height so siblings never overlap its fading content.
struct CollapsibleDetails<Content: View>: View {
    let open: Bool
    var radius: Double = 8
    var topGap: Double = 0
    @ViewBuilder let content: () -> Content

    var body: some View {
        ExpandingDetails(open: open, radius: radius, topGap: topGap, content: content)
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
