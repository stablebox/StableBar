import CoreGraphics
import Foundation

/// Whether each bar sits above MenuBarAgent's strip or under the menu bar. MenuBarAgent takes the strip away while the
/// menu bar shows. On a full-screen Space of a display with a notch, the hidden menu bar's window stays at the top as a
/// black band, so a strip under a menu bar resting there means hidden once it lasts; on the desktop it lasts milliseconds.
struct MenuBarStripLevels: StateMachine {
    enum Place: Equatable {
        /// At the floating level, under the menu bar: there's no strip, or the menu bar shows.
        case underMenuBar
        /// Just above the strip, while the desktop's menu bar hides above the display's top edge.
        case aboveStrip
        /// Under the menu bar, which rests at the top over a strip that came back at `since`.
        case settling(since: TimeInterval)
        /// Just above the strip and the band of a full-screen Space.
        case aboveBand
        /// Above the menu bar of a full-screen Space, which macOS shows while the pointer rests anywhere on the band, so
        /// also on the bar. The bar steps aside once the pointer reaches the top edge, as on the desktop.
        case aboveShownMenuBar

        var raisesBar: Bool {
            switch self {
            case .aboveStrip, .aboveBand, .aboveShownMenuBar: true
            case .underMenuBar, .settling: false
            }
        }
    }

    enum Event {
        /// The window list read at `time`, in seconds on a clock that never goes back, for the bars on `displays`.
        case read(MenuBarStripState, displays: Set<CGDirectDisplayID>, at: TimeInterval)
    }

    enum Effect: Equatable {
        /// Puts the bar on `display` just above the strip, or at the floating level.
        case place(CGDirectDisplayID, aboveStrip: Bool)
    }

    /// How long a resting menu bar stays over the strip before it counts as hidden. On macOS 27.2, a desktop menu bar
    /// starts sliding away 7 ms after the strip comes back.
    static let settleTime: TimeInterval = 0.1
    /// How long to look closely for a strip that went while the menu bar hides. It comes back once a Space has slid in,
    /// about 0.6 s on macOS 27.2.
    static let returnTime: TimeInterval = 1
    /// How long to look closely at a menu bar that shows where a strip was. It shows for good once hiding is turned off.
    static let shownTime: TimeInterval = 10

    private var unattendedSince: [CGDirectDisplayID: TimeInterval] = [:]
    private(set) var reservedDepths: [CGDirectDisplayID: Double] = [:]
    private(set) var places: [CGDirectDisplayID: Place] = [:]
    /// Displays with a strip, kept while their menu bar shows, since the strip goes meanwhile, or while it's missing.
    private(set) var strips: Set<CGDirectDisplayID> = []
    /// Displays whose menu bar shows over the bar, or slides over it, or above which the bar keeps the menu bar shown.
    private(set) var shownMenuBars: Set<CGDirectDisplayID> = []
    /// When each shown menu bar's display took its current place.
    private(set) var shownSince: [CGDirectDisplayID: TimeInterval] = [:]
    /// When the strip went on displays whose menu bar hides, within `returnTime`.
    private(set) var missingStrips: [CGDirectDisplayID: TimeInterval] = [:]
    /// Whether to read the window list on every check rather than only with the pointer at the top edge.
    private(set) var readsClosely = false

    /// Whether a check should read the window list, which costs about a millisecond, with the pointer at the top edge
    /// of `display`: there the bar steps aside for the menu bar.
    func reads(withPointerAtTopOf display: CGDirectDisplayID?) -> Bool {
        readsClosely || display.map { strips.contains($0) && places[$0]?.raisesBar == true } ?? false
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .read(let state, let displays, let now):
            let previous = places
            places = displays.reduce(into: [:]) { $0[$1] = place(after: places[$1], reading: state, on: $1, at: now) }
            shownMenuBars = displays.filter { state.showsMenuBar(on: $0) && places[$0] != .aboveStrip && places[$0] != .aboveBand }
            shownSince = shownMenuBars.reduce(into: [:]) { $0[$1] = previous[$1] == places[$1] ? shownSince[$1] ?? now : now }
            // A transparent desktop menu can stay over the bar after the pointer leaves.
            // Once the rows separate, keep them apart while the user works in the menu.
            let resting = shownMenuBars.filter {
                places[$0] == .underMenuBar && state.menuDepths[$0] != nil && !state.slidingMenuBars.contains($0)
            }
            unattendedSince = resting.reduce(into: [:]) { times, id in
                let elapsed = now - (unattendedSince[id] ?? now)
                if elapsed >= Self.shownTime || (state.pointerAtTop != id && state.pointerOnMenuBar != id) {
                    times[id] = unattendedSince[id] ?? now
                }
            }
            reservedDepths = unattendedSince.reduce(into: [:]) { depths, entry in
                if now - entry.value >= Self.shownTime { depths[entry.key] = state.menuDepths[entry.key] }
            }
            missingStrips = displays.reduce(into: [:]) { missing, id in
                guard !state.strips.contains(id), !shownMenuBars.contains(id) else { return }
                if let since = missingStrips[id] {
                    if now - since < Self.returnTime { missing[id] = since }
                } else if strips.contains(id) {
                    missing[id] = now
                }
            }
            strips = state.strips.union(strips.intersection(shownMenuBars)).union(missingStrips.keys)
            readsClosely = !missingStrips.isEmpty
                || shownMenuBars.intersection(strips).contains { now - (shownSince[$0] ?? now) < Self.shownTime }
            return displays.sorted().map { .place($0, aboveStrip: places[$0]?.raisesBar ?? false) }
        }
    }

    private func place(after current: Place?, reading state: MenuBarStripState, on display: CGDirectDisplayID,
                       at now: TimeInterval) -> Place {
        let rests = state.showsMenuBar(on: display) && !state.slidingMenuBars.contains(display)
        guard state.strips.contains(display) else {
            guard rests else { return .underMenuBar }
            switch current {
            case .aboveShownMenuBar: return state.pointerAtTop == display ? .underMenuBar : .aboveShownMenuBar
            case .aboveBand, .settling: return state.pointerOnMenuBar == display ? .aboveShownMenuBar : .underMenuBar
            case .underMenuBar, .aboveStrip, nil: return .underMenuBar
            }
        }
        guard rests else { return state.showsMenuBar(on: display) ? .underMenuBar : .aboveStrip }
        switch current {
        case .aboveStrip, .aboveBand, .aboveShownMenuBar: return .aboveBand
        case .settling(let since): return now - since >= Self.settleTime ? .aboveBand : .settling(since: since)
        case .underMenuBar, nil: return .settling(since: now)
        }
    }
}
