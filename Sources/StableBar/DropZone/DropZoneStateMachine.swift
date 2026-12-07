import Foundation

/// Where a drop can land: one of the overlay's targets, by its id, or a docked app's icon on the bar.
enum DropSlot: Hashable, Sendable {
    case target(String)
    case dockedApp(String)
}

/// What a drag over the top of the screen does: it arms the drop zone, whose overlay hangs under the bar with a slot per
/// target, highlights the slot under the pointer and runs the target dropped on; the shelf opens on its own, and
/// masking hides both, such as during a screen share. Its owner, `DropZone`, shows the overlay and the shelf, times the
/// grace before a drag that left disarms the zone, and runs the targets.
struct DropZoneStateMachine: StateMachine, Equatable {
    enum Mode: Equatable, Sendable {
        case idle
        /// A drag StableBar can take is over the bar or the overlay.
        case armed
        case hoveringSlot(DropSlot)
        /// Running the target dropped on.
        case processing(DropSlot)
        case shelfOpen
        /// Hidden, such as while the screen is shared: nothing arms the zone or opens the shelf.
        case masked
    }

    enum Event: Equatable {
        /// Whether the overlay shows during a drag. Docked app icons take drops either way.
        case configure(overlay: Bool)
        case dragEntered
        /// The slot under the pointer, or none.
        case dragMoved(DropSlot?)
        /// The drag left the bar or the overlay, which it may reach next.
        case dragExited
        case graceEnded(Int)
        case dropped(DropSlot?)
        /// The drag ended without a drop here.
        case dragEnded
        case processingFinished
        case openShelf
        case closeShelf
        case toggleShelf
        /// The left button went down or up outside the shelf: a click closes it, but a press that became a drag, such
        /// as of a file in Finder, leaves it open to take the drop.
        case pressedOutside(CGPoint)
        case releasedOutside(CGPoint)
        case mask(Bool)
    }

    enum Effect: Equatable {
        case showOverlay
        case hideOverlay
        case highlight(DropSlot?)
        case startGraceTimer(seconds: Double, Int)
        case run(DropSlot)
        case showShelf
        case hideShelf
    }

    /// How long a drag can be away from the bar and the overlay, crossing between them, before the zone disarms.
    static let grace = 0.35

    private(set) var mode = Mode.idle
    private(set) var showsOverlay = false
    private var overlayOut = false
    private var timers = 0
    /// The drop still running when the zone was masked, which unmasking waits for, so its end can't finish a later one.
    private var runningWhileMasked: DropSlot?
    private var pressedOutsideAt: CGPoint?

    /// Whether a drop now lands on a slot.
    var slot: DropSlot? {
        if case let .hoveringSlot(slot) = mode { slot } else { nil }
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case let .configure(overlay):
            showsOverlay = overlay
            guard !overlay, overlayOut else { return [] }
            overlayOut = false
            return [.hideOverlay]
        case .dragEntered:
            switch mode {
            case .idle:
                mode = .armed
                timers += 1
                guard showsOverlay else { return [] }
                overlayOut = true
                return [.showOverlay]
            case .armed, .hoveringSlot:
                // Back over the bar or the overlay before the grace ran out.
                timers += 1
                return []
            case .shelfOpen:
                // The overlay, with its own Shelf target, takes over where the open shelf hangs.
                mode = .idle
                return [.hideShelf] + handle(.dragEntered)
            case .processing, .masked:
                return []
            }
        case let .dragMoved(slot):
            switch mode {
            case .armed, .hoveringSlot:
                timers += 1
                let next: Mode = slot.map(Mode.hoveringSlot) ?? .armed
                guard next != mode else { return [] }
                mode = next
                return [.highlight(slot)]
            case .idle, .shelfOpen:
                return handle(.dragEntered) + handle(.dragMoved(slot))
            case .processing, .masked:
                return []
            }
        case .dragExited:
            guard mode == .armed || slot != nil else { return [] }
            timers += 1
            var effects: [Effect] = slot == nil ? [] : [.highlight(nil)]
            mode = .armed
            effects.append(.startGraceTimer(seconds: Self.grace, timers))
            return effects
        case let .graceEnded(timer):
            guard mode == .armed, timer == timers else { return [] }
            return disarm()
        case let .dropped(slot):
            guard mode == .armed || self.slot != nil else { return [] }
            guard let slot else { return disarm() }
            mode = .processing(slot)
            return [.run(slot)]
        case .dragEnded:
            guard mode == .armed || slot != nil else { return [] }
            return disarm()
        case .processingFinished:
            if mode == .masked {
                runningWhileMasked = nil
                return []
            }
            guard case .processing = mode else { return [] }
            return disarm()
        case .openShelf:
            guard mode == .idle else { return [] }
            mode = .shelfOpen
            pressedOutsideAt = nil
            return [.showShelf]
        case .closeShelf:
            guard mode == .shelfOpen else { return [] }
            mode = .idle
            return [.hideShelf]
        case .toggleShelf:
            return handle(mode == .shelfOpen ? .closeShelf : .openShelf)
        case let .pressedOutside(point):
            pressedOutsideAt = mode == .shelfOpen ? point : nil
            return []
        case let .releasedOutside(point):
            defer { pressedOutsideAt = nil }
            guard let pressed = pressedOutsideAt, hypot(point.x - pressed.x, point.y - pressed.y) < 5 else { return [] }
            return handle(.closeShelf)
        case let .mask(masked):
            if masked {
                guard mode != .masked else { return [] }
                var effects: [Effect] = []
                if overlayOut { effects.append(.hideOverlay) }
                if mode == .shelfOpen { effects.append(.hideShelf) }
                if case let .processing(slot) = mode { runningWhileMasked = slot }
                overlayOut = false
                timers += 1
                mode = .masked
                return effects
            }
            guard mode == .masked else { return [] }
            mode = runningWhileMasked.map(Mode.processing) ?? .idle
            runningWhileMasked = nil
            return []
        }
    }

    private mutating func disarm() -> [Effect] {
        timers += 1
        mode = .idle
        guard overlayOut else { return [] }
        overlayOut = false
        return [.hideOverlay]
    }
}

/// Where the overlay's slots sit, in its own coordinates with the origin at the bottom left.
enum DropZoneLayout {
    static let slotSize = CGSize(width: 92, height: 76)
    static let gap: CGFloat = 8
    static let padding: CGFloat = 10

    static func size(slots: Int) -> CGSize {
        let count = CGFloat(max(slots, 1))
        return CGSize(width: padding * 2 + count * slotSize.width + (count - 1) * gap, height: padding * 2 + slotSize.height)
    }

    static func frame(ofSlot index: Int) -> CGRect {
        CGRect(x: padding + CGFloat(index) * (slotSize.width + gap), y: padding, width: slotSize.width, height: slotSize.height)
    }

    /// The slot under `point`, if any, among `slots`.
    static func slot(at point: CGPoint, slots: Int) -> Int? {
        (0..<slots).first { frame(ofSlot: $0).contains(point) }
    }
}
