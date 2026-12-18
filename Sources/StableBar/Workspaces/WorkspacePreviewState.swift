import Foundation

/// When a Workspaces widget's window preview opens, moves and closes, and what its tiles do. It opens once the pointer
/// has rested on a cell for the hover delay, with the cell's windows captured during the wait. While it's open, it moves
/// at once to each cell the pointer reaches, unless the pointer only crosses that cell on its way into the preview, and
/// it stays open while the pointer is in it. It closes a moment after the pointer leaves both, or at a click, and
/// shrinks back into its cell, opening again from where it is if the pointer comes back first.
struct WorkspacePreviewState: StateMachine {
    /// Where the pointer is while the preview is open.
    enum Pointer: Equatable {
        case onCell
        case inPreview
        /// It left the shown cell, or the preview when `fromCell` is false; the preview closes when the grace ends.
        case away(fromCell: Bool)
        /// It's on this workspace's cell, but heads past it into the preview.
        case passing(String)
    }

    enum Mode: Equatable {
        case closed
        /// The pointer rests on this workspace's cell; `capturing` once it has rested long enough to capture its windows.
        case waiting(String, capturing: Bool)
        case open(String, Pointer)
        /// A tile is dragged out of this workspace's preview, which holds still until the drag has settled.
        case dragging(String)
        /// The preview shrinks back into this workspace's cell.
        case closing(String)
        /// The preview shrinks away with its workspace's last window, and doesn't open again.
        case emptying
    }

    enum Event: Equatable {
        /// The pointer reached the cell of the workspace with this name; `aiming` when it heads into the open preview.
        case entered(String, aiming: Bool)
        case exited(String)
        case enteredPreview
        case exitedPreview
        case restEnded
        case delayEnded
        case graceEnded
        /// Whether the pointer passing a cell still heads into the preview, a moment after it reached the cell.
        case aimChecked(aiming: Bool)
        /// A click anywhere but in the preview, such as on a cell, which switches to its workspace.
        case clicked
        case tileClicked(Int)
        case closeClicked(Int)
        case minimizeClicked(Int)
        /// A window drag began, from one of the preview's tiles or from the bar.
        case dragBegan(fromPreview: Bool)
        /// The tile's drag ended and its image came to rest; `inPreview` when the pointer is in the preview, `empty` when
        /// the workspace has no windows left.
        case dragSettled(inPreview: Bool, empty: Bool)
        /// The workspace waited on or shown has no windows left.
        case emptied
        /// The bar didn't let the preview open, as over a popup opened by a click.
        case refused
        /// The preview finished shrinking into its cell.
        case hidden
        /// The widget left the bar.
        case removed
    }

    enum Effect: Equatable {
        /// Sends `restEnded` once the pointer has rested a moment.
        case startRest
        /// Sends `delayEnded` when the rest of the hover delay has passed.
        case startDelay
        /// Sends `graceEnded` after a moment.
        case startGrace
        /// Sends `aimChecked` after a moment.
        case startAimCheck
        case cancelTimer
        /// Captures the windows of the workspace about to be shown.
        case capture(String)
        /// Opens the preview under the workspace's cell, or moves it there, and captures the windows not captured yet.
        case show(String)
        /// Shrinks the preview into its cell; `hidden` follows.
        case hide
        /// Takes the preview's window away, if any, and drops its captures.
        case end
        case focus(Int)
        case close(Int)
        case minimize(Int)
    }

    private(set) var mode = Mode.closed

    /// The workspace waited on or shown, whose windows the owner follows.
    var workspace: String? {
        switch mode {
        case .closed, .emptying: nil
        case let .waiting(name, _), let .open(name, _), let .dragging(name), let .closing(name): name
        }
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch (event, mode) {
        case let (.entered(cell, _), .closed):
            mode = .waiting(cell, capturing: false)
            return [.startRest]
        case let (.entered(cell, _), .waiting(waiting, _)) where cell != waiting:
            mode = .waiting(cell, capturing: false)
            return [.end, .startRest]
        case let (.restEnded, .waiting(cell, false)):
            mode = .waiting(cell, capturing: true)
            return [.capture(cell), .startDelay]
        case let (.delayEnded, .waiting(cell, true)):
            mode = .open(cell, .onCell)
            return [.show(cell)]
        // The pointer can reach the next cell before it leaves the last, so only leaving the current cell counts.
        case let (.exited(cell), .waiting(waiting, _)) where cell == waiting:
            mode = .closed
            return [.cancelTimer, .end]
        case (.clicked, .waiting), (.emptied, .waiting), (.dragBegan, .waiting):
            mode = .closed
            return [.cancelTimer, .end]

        case let (.entered(cell, aiming), .open(shown, pointer)):
            let (timing, fromCell) = switch pointer {
            case .onCell: (false, true)
            case .inPreview: (false, false)
            case let .away(fromCell): (true, fromCell)
            case .passing: (true, true)
            }
            if cell == shown {
                mode = .open(shown, .onCell)
                return timing ? [.cancelTimer] : []
            }
            // A cell crossed on the way from the shown one into the preview keeps the preview where it is.
            if aiming, fromCell {
                mode = .open(shown, .passing(cell))
                return [.startAimCheck]
            }
            mode = .open(cell, .onCell)
            return timing ? [.cancelTimer, .show(cell)] : [.show(cell)]
        case let (.exited(cell), .open(shown, .onCell)) where cell == shown:
            mode = .open(shown, .away(fromCell: true))
            return [.startGrace]
        case let (.exited(cell), .open(shown, .passing(passed))) where cell == passed:
            mode = .open(shown, .away(fromCell: true))
            return [.startGrace]
        case let (.aimChecked(aiming), .open(_, .passing(passed))):
            if aiming { return [.startAimCheck] }
            mode = .open(passed, .onCell)
            return [.show(passed)]
        case let (.enteredPreview, .open(shown, pointer)):
            mode = .open(shown, .inPreview)
            return pointer == .onCell || pointer == .inPreview ? [] : [.cancelTimer]
        case let (.exitedPreview, .open(shown, .inPreview)):
            mode = .open(shown, .away(fromCell: false))
            return [.startGrace]
        case let (.graceEnded, .open(shown, .away)):
            mode = .closing(shown)
            return [.hide]
        case let (.clicked, .open(shown, _)), let (.dragBegan(false), .open(shown, _)):
            mode = .closing(shown)
            return [.cancelTimer, .hide]
        case (.emptied, .open):
            mode = .emptying
            return [.cancelTimer, .hide]
        case (.refused, .open):
            mode = .closed
            return [.cancelTimer, .end]
        case let (.tileClicked(window), .open(shown, _)):
            mode = .closing(shown)
            return [.cancelTimer, .focus(window), .hide]
        case let (.closeClicked(window), .open):
            return [.close(window)]
        case let (.minimizeClicked(window), .open):
            return [.minimize(window)]
        case let (.dragBegan(true), .open(shown, _)):
            mode = .dragging(shown)
            return [.cancelTimer]

        case let (.dragSettled(inPreview, empty), .dragging(shown)):
            if empty {
                mode = .emptying
                return [.hide]
            }
            mode = .open(shown, inPreview ? .inPreview : .away(fromCell: false))
            return inPreview ? [] : [.startGrace]

        case let (.entered(cell, _), .closing), let (.entered(cell, _), .emptying):
            mode = .open(cell, .onCell)
            return [.show(cell)]
        case let (.enteredPreview, .closing(shown)):
            mode = .open(shown, .inPreview)
            return [.show(shown)]
        case (.emptied, .closing):
            mode = .emptying
            return []
        case (.hidden, .closing), (.hidden, .emptying):
            mode = .closed
            return [.end]

        case (.removed, .closed):
            return []
        case (.removed, _):
            mode = .closed
            return [.cancelTimer, .end]
        default:
            return []
        }
    }

    /// Whether the pointer, moving from `previous` to `point` in screen coordinates, heads into the open preview's
    /// `card`: it came nearer the card's edge, within the angle the card spans from `previous`.
    static func aims(_ point: CGPoint, from previous: CGPoint, at card: CGRect) -> Bool {
        guard card.maxY <= previous.y ? point.y < previous.y : point.y > previous.y else { return false }
        return popupHoverTriangleContains(point, from: previous, to: card)
    }
}
