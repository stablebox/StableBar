import CoreGraphics
import Foundation

/// Whether each bar sits above MenuBarAgent's strip or under the menu bar. MenuBarAgent takes the strip away while the
/// menu bar shows. On a full-screen Space of a display with a notch, the hidden menu bar's window stays at the top as a
/// black band, so a strip under a menu bar resting there means hidden once it lasts; on the desktop it lasts milliseconds.
struct MenuBarStripLevels: StateMachine {
    enum Place: Equatable {
        /// At the floating level, under the menu bar: there's no strip, or the menu bar shows.
        case underMenuBar
        /// Just above the strip, while the menu bar hides.
        case aboveStrip
        /// Under the menu bar, which rests at the top over a strip that came back at `since`.
        case settling(since: TimeInterval)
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

    private(set) var places: [CGDirectDisplayID: Place] = [:]
    /// Displays with a strip, kept while their menu bar shows, since the strip goes meanwhile.
    private(set) var strips: Set<CGDirectDisplayID> = []
    /// Displays whose menu bar shows over the bar, or slides over it.
    private(set) var shownMenuBars: Set<CGDirectDisplayID> = []

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .read(let state, let displays, let now):
            places = displays.reduce(into: [:]) { $0[$1] = place(after: places[$1], reading: state, on: $1, at: now) }
            shownMenuBars = displays.filter { state.showsMenuBar(on: $0) && places[$0] != .aboveStrip }
            strips = state.strips.union(strips.intersection(shownMenuBars))
            return displays.sorted().map { .place($0, aboveStrip: places[$0] == .aboveStrip) }
        }
    }

    private func place(after current: Place?, reading state: MenuBarStripState, on display: CGDirectDisplayID,
                       at now: TimeInterval) -> Place {
        guard state.strips.contains(display), !state.slidingMenuBars.contains(display) else { return .underMenuBar }
        guard state.showsMenuBar(on: display) else { return .aboveStrip }
        switch current {
        case .aboveStrip: return .aboveStrip
        case .settling(let since): return now - since >= Self.settleTime ? .aboveStrip : .settling(since: since)
        case .underMenuBar, nil: return .settling(since: now)
        }
    }
}
