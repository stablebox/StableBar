import CoreGraphics

/// Press-and-slide across the palette's rows, as in a menu: the row under the pointer is pressed and selected as it
/// moves, and the row it's let go on runs. Only the part of the list on screen counts, so a row scrolled out of view,
/// or one under the footer, never runs.
struct PaletteScrub: StateMachine {
    enum Event: Equatable {
        /// The pointer pressed or moved to `point`, in the list's content space; `visible` is the span of that space the
        /// list shows, `frames` are each row's top and bottom Y (or nil for an ungrouped list), and `enabled` tells for
        /// each row whether it can run.
        case moved(CGPoint, visible: ClosedRange<CGFloat>, enabled: [Bool], frames: [PaletteCardLayout.RowSpan]? = nil)
        case released(CGPoint, visible: ClosedRange<CGFloat>, rowCount: Int, frames: [PaletteCardLayout.RowSpan]? = nil)
        /// The gesture ended without a release, such as when the panel lost the pointer.
        case cancelled
        /// The palette opened again.
        case reset
    }

    enum Effect: Equatable {
        case press(Bool)
        case select(Int)
        case choose(Int)
    }

    enum Mode: Equatable {
        case idle
        /// Pressing, over `row` or over no row.
        case scrubbing(row: Int?)
    }

    private(set) var mode = Mode.idle

    /// The row held down, if any.
    var pressedRow: Int? {
        if case let .scrubbing(row) = mode { row } else { nil }
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case let .moved(point, visible, enabled, frames):
            let row: Int? = if visible.contains(point.y) {
                if let frames {
                    PaletteCardLayout.rowIndex(at: point, frames: frames, acceptsGaps: true)
                } else {
                    PaletteCardLayout.rowIndex(at: point, rowCount: enabled.count, acceptsGaps: true)
                }
            } else {
                nil
            }
            mode = .scrubbing(row: row)
            guard let row else { return [.press(false)] }
            return [.press(enabled[row]), .select(row)]
        case let .released(point, visible, rowCount, frames):
            guard mode != .idle else { return [] }
            mode = .idle
            guard visible.contains(point.y) else { return [.press(false)] }
            let row = frames.map { PaletteCardLayout.rowIndex(at: point, frames: $0) }
                ?? PaletteCardLayout.rowIndex(at: point, rowCount: rowCount)
            guard let row else { return [.press(false)] }
            return [.press(false), .choose(row)]
        case .cancelled:
            guard mode != .idle else { return [] }
            mode = .idle
            return [.press(false)]
        case .reset:
            mode = .idle
            return []
        }
    }
}
