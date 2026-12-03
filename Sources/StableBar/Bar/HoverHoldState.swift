import CoreGraphics

/// Whether a widget that expands under the pointer stays expanded: the bar is short, so a pointer moving along it drifts
/// off easily. It holds while the pointer is in a zone around the widget, and for a short grace after it leaves.
struct HoverHoldState: StateMachine {
    enum Mode: Equatable {
        case away
        case over
        case inZone(CGRect)
        case leaving(CGRect)
    }

    enum Event: Equatable {
        case entered
        /// `zone` is nil when the widget isn't expanded, so it lets go at once.
        case exited(zone: CGRect?, at: CGPoint)
        case moved(CGPoint)
        case graceEnded
        /// The bar took back the room the widget expanded into, so a zone around it no longer holds it.
        case expansionRevoked
        case reset
    }

    enum Effect: Equatable {
        case hold(Bool)
        case track(Bool)
        case startGrace
        case cancelGrace
    }

    /// How far the zone reaches past the bar and the widget, as a share of the bar's height.
    static let reach: CGFloat = 0.1

    /// The widget's span across the whole bar, so it covers the strips between the widget and the bar's edges.
    static func zone(widget: CGRect, bar: CGRect) -> CGRect {
        let margin = bar.height * reach
        return CGRect(x: widget.minX, y: bar.minY, width: widget.width, height: bar.height).insetBy(dx: -margin, dy: -margin)
    }

    private(set) var mode = Mode.away
    var holds: Bool { mode != .away }

    mutating func handle(_ event: Event) -> [Effect] {
        switch (event, mode) {
        case (.entered, .away):
            mode = .over
            return [.hold(true)]
        case (.entered, .inZone), (.entered, .leaving):
            mode = .over
            return [.cancelGrace, .track(false)]
        case let (.exited(zone?, point), .over):
            if zone.contains(point) {
                mode = .inZone(zone)
                return [.track(true)]
            }
            mode = .leaving(zone)
            return [.track(true), .startGrace]
        case (.exited(nil, _), .over):
            mode = .away
            return [.hold(false)]
        case let (.moved(point), .inZone(zone)) where !zone.contains(point):
            mode = .leaving(zone)
            return [.startGrace]
        case let (.moved(point), .leaving(zone)) where zone.contains(point):
            mode = .inZone(zone)
            return [.cancelGrace]
        case (.graceEnded, .leaving), (.expansionRevoked, .inZone), (.expansionRevoked, .leaving),
             (.reset, .over), (.reset, .inZone), (.reset, .leaving):
            mode = .away
            return [.cancelGrace, .track(false), .hold(false)]
        default:
            return []
        }
    }
}
