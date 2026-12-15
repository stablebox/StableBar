import CoreGraphics

/// Where a tile's details card is between its tile and the slot the details reserve. Its owner moves the card's frame
/// and the fade of its content as the effects say, and sends `settled` once both have come to rest.
struct DetailsGrowthState: StateMachine, Equatable {
    enum Mode: Equatable {
        case closed
        /// In layout, waiting to learn where the slot and the tile are.
        case awaiting
        case opening
        case open
        /// Shrinking back into the tile; the details stay in layout until it settles.
        case closing
    }

    enum Event: Equatable {
        /// `reduced` is whether motion is reduced, so the card stays put and only its content fades.
        case open(reduced: Bool)
        /// Where the slot and the tile are, in the same space; the tile is nil when it can't be found.
        case measured(slot: CGRect, tile: CGRect?, reduced: Bool)
        /// The content's natural height changed at full width while the card was opening.
        case resized(height: CGFloat, reduced: Bool)
        case close(slot: CGRect?, tile: CGRect?, reduced: Bool)
        /// The card's frame and its content's fade have both come to rest.
        case settled
    }

    enum Effect: Equatable {
        case jumpFrame(CGRect)
        case jumpFade(Double)
        /// Grows the card out of `from` into `to`; an edge that travels far trails.
        case grow(from: CGRect, to: CGRect)
        case shrink(to: CGRect)
        case fadeIn
        /// Fades the content out quickly, ahead of the card.
        case fadeOut
        /// The details leave layout: the views below slide up into their room.
        case leaveLayout
    }

    private(set) var mode: Mode
    /// The tile and the slot, in the slot's own space: where the card grows from and to.
    private(set) var from = CGRect.zero
    private(set) var to = CGRect.zero

    /// Details open with the popup show at once, without growing.
    init(open: Bool) {
        mode = open ? .open : .closed
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch (event, mode) {
        case (.open, .closed):
            mode = .awaiting
            return []
        case let (.open(reduced), .closing):
            mode = .opening
            // Reduced, the card stands in its slot at once, even when a shrink begun before still moves it.
            return reduced ? [.jumpFrame(to), .fadeIn] : grow(reduced: false)
        case let (.measured(slot, tile?, reduced), .awaiting):
            measure(slot: slot, tile: tile)
            mode = .opening
            return [.jumpFrame(reduced ? to : from), .jumpFade(0)] + grow(reduced: reduced)
        case (.measured(_, nil, _), .awaiting):
            mode = .open
            return [.jumpFade(1)]
        case let (.resized(height, reduced), .opening):
            guard abs(height - to.height) > 0.5 else { return [] }
            to = CGRect(origin: .zero, size: CGSize(width: to.width, height: height))
            return reduced ? [.jumpFrame(to)] : [.grow(from: from, to: to)]
        case (.close, .awaiting):
            mode = .closed
            return []
        case let (.close(slot, tile, reduced), .opening), let (.close(slot, tile, reduced), .open):
            guard let slot, let tile else {
                mode = .closed
                return []
            }
            var effects: [Effect] = []
            // Mid-grow the card shrinks from where it is, open from the slot; either way into the tile where it sits now.
            measure(slot: slot, tile: tile)
            if mode == .open { effects.append(.jumpFrame(to)) }
            mode = .closing
            return effects + (reduced ? [] : [.shrink(to: from)]) + [.fadeOut]
        case (.settled, .opening):
            mode = .open
            return []
        case (.settled, .closing):
            mode = .closed
            return [.leaveLayout]
        default:
            return []
        }
    }

    private mutating func measure(slot: CGRect, tile: CGRect) {
        from = tile.offsetBy(dx: -slot.minX, dy: -slot.minY)
        to = CGRect(origin: .zero, size: slot.size)
    }

    private func grow(reduced: Bool) -> [Effect] {
        (reduced ? [] : [.grow(from: from, to: to)]) + [.fadeIn]
    }
}
