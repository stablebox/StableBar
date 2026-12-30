import AppKit

/// Moves a card that hangs from the bar with the fingers: toward the bar as they push on it, resisting more the further
/// they go, and back once they let go.
@MainActor
final class CardPush {
    struct Card {
        let windows: [NSWindow]
        /// Where the card is in its windows' content.
        let frame: CGRect
        /// How far across the content the widget it came from is.
        let source: CGFloat
        /// How far the card moves before it meets the bar and shrinks against it, or nil when the bar covers it instead.
        let room: Double?
        let barAtBottom: Bool

        /// What the card gets ever closer to moving, however hard it's pushed.
        fileprivate var limit: Double { min(60, room.map { $0 + frame.height / 5 } ?? frame.height / 2) }
    }

    /// How far the fingers go, in points, for a push's progress of 1.
    private static let reach = 100.0

    private let push: Spring
    private let sway: Spring
    private let clock: SpringClock
    private var card: Card?
    private var offset = CGPoint.zero
    /// Runs after the card moves.
    var onMove: (() -> Void)?

    init(clock: SpringClock = .shared) {
        self.clock = clock
        push = Spring(0, role: .follow, epsilon: 0.002, clock: clock, fades: true)
        sway = Spring(0, role: .snap, epsilon: 0.1, clock: clock)
        push.onUpdate = { [weak self] in self?.move() }
        sway.onUpdate = { [weak self] in self?.move() }
    }

    func carry(_ card: Card, to progress: Double) {
        self.card = card
        push.role = .follow
        push.to(rubberBand(progress * Self.reach, limit: card.limit) / card.limit)
    }

    func letGo() {
        push.role = .snap
        push.to(0)
    }

    /// Knocks `card` sideways, from where it springs back, or dims it for a moment with Reduce Motion on: there's nothing
    /// further that way.
    func bump(_ card: Card, direction: Int) {
        self.card = card
        if clock.feel.reduced {
            push.role = .snap
            push.kick(50)
        } else {
            sway.kick(Double(direction) * 240)
        }
    }

    /// Puts the card back at once.
    func reset() {
        push.jump(0)
        sway.jump(0)
        card = nil
    }

    /// Leaves the card as it is, to close from there.
    func drop() {
        card = nil
        offset = .zero
        push.jump(0)
        sway.jump(0)
    }

    private func move() {
        guard let card else { return }
        let given = push.value * card.limit * clock.feel.travel
        // AppKit keeps a window's origin in whole points, so fractions would add up to a drift.
        let moved = (card.room.map { min(given, $0) } ?? given).rounded()
        let next = CGPoint(x: sway.value.rounded(), y: card.barAtBottom ? -moved : moved)
        let scale = card.room == nil ? 1 : 1 - (given - moved) / card.frame.height
        let edge = CGPoint(x: card.source, y: card.barAtBottom ? card.frame.minY : card.frame.maxY)
        for window in card.windows {
            window.setFrameOrigin(CGPoint(x: window.frame.minX + next.x - offset.x, y: window.frame.minY + next.y - offset.y))
            window.alphaValue = 1 - 0.3 * push.value
            // AppKit resets the transform of a view's own layer as its window moves.
            window.contentView!.layer!.sublayerTransform = CATransform3D(scale: scale, around: edge)
            window.invalidateShadow()
        }
        offset = next
        onMove?()
    }
}

extension CATransform3D {
    init(scale: CGFloat, around point: CGPoint) {
        self = CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(point.x, point.y, 0), scale, scale, 1), -point.x, -point.y, 0)
    }
}
