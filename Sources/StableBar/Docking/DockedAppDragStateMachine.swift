import Foundation

/// Whether a docked app's icon dragged out of its station has torn loose, so letting go undocks it. The icon holds on
/// while the pointer stays within `tearDistance` of where the drag began, or anywhere over a station, and tears loose
/// past it; back over a station, it holds on again. Its owner, `DockStation`, draws the pull, follows the pointer with
/// the torn icon and undocks the app.
struct DockedAppDragStateMachine: StateMachine, Equatable {
    enum Mode: Equatable, Sendable {
        case idle
        /// The icon stretches toward the pointer but stays docked.
        case pulling(String)
        /// The icon follows the pointer; letting go undocks it.
        case torn(String)
    }

    enum Event: Equatable {
        /// A drag began on the icon of the docked app with entry ID `entry`.
        case began(String)
        /// The pointer is `distance` points from where the drag began, over a station or not.
        case moved(distance: Double, overStation: Bool)
        case ended
        case cancelled
    }

    enum Effect: Equatable {
        case tore(String)
        case reattached(String)
        /// The icon springs back into its place.
        case settle(String)
        case undock(String)
    }

    /// How far the pointer pulls an icon before it tears loose, in points: past the bar's edge, so a drag along the bar
    /// or a click that slips doesn't undock an app.
    static let tearDistance = 30.0

    private(set) var mode = Mode.idle

    /// The entry ID of the app being dragged.
    var entry: String? {
        switch mode {
        case .idle: nil
        case let .pulling(entry), let .torn(entry): entry
        }
    }

    var isTorn: Bool {
        if case .torn = mode { true } else { false }
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case let .began(entry):
            let previous = self.entry
            mode = .pulling(entry)
            return previous.map { $0 == entry ? [] : [.settle($0)] } ?? []
        case let .moved(distance, overStation):
            switch mode {
            case .idle:
                return []
            case let .pulling(entry):
                guard !overStation, distance >= Self.tearDistance else { return [] }
                mode = .torn(entry)
                return [.tore(entry)]
            case let .torn(entry):
                guard overStation else { return [] }
                mode = .pulling(entry)
                return [.reattached(entry)]
            }
        case .ended:
            defer { mode = .idle }
            switch mode {
            case .idle: return []
            case let .pulling(entry): return [.settle(entry)]
            case let .torn(entry): return [.undock(entry)]
            }
        case .cancelled:
            defer { mode = .idle }
            return entry.map { [.settle($0)] } ?? []
        }
    }

    /// How hard the pointer pulls, from 0 where the drag began to 1 where the icon tears loose.
    static func pull(distance: Double) -> Double {
        min(max(distance / tearDistance, 0), 1)
    }

    /// How far a held icon gives toward the pointer, `translation` away: along the pull, easing out to `maximum` points
    /// as it nears tearing loose, as a slider holds at a detent.
    static func stretch(_ translation: CGSize, maximum: Double = 6) -> CGSize {
        let distance = hypot(translation.width, translation.height)
        guard distance > 0 else { return .zero }
        let give = SliderDetent.stretch(pull: pull(distance: distance), maximum: maximum)
        return CGSize(width: translation.width / distance * give, height: translation.height / distance * give)
    }
}
