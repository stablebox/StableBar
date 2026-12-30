import AppKit
import SwiftUI

/// What scrubbing a widget with the trackpad sets, as the tooltip under it shows it.
struct TrackpadScrubReading: Equatable {
    enum Icon: Equatable {
        case symbol(String)
        /// The icon of the app whose volume it is.
        case app(NSImage)
    }

    let icon: Icon
    let readout: String
    /// The widest readout the scrub can reach, whose room is kept so the tooltip never resizes under a gesture.
    var widestReadout = "100%"
    /// Where in 0…1 the slider has a stop that catches the scrub, such as 100% before a boost.
    var detent: Double?
}

/// The level two fingers scrub on a widget, which the slider in the tooltip under it shows ahead of the source.
@MainActor @Observable
final class ControlsScrub {
    private(set) var level: Double?
    /// How many points the slider stretches while the fingers push past an end.
    let stretch: Spring
    @ObservationIgnored private let clock: SpringClock
    @ObservationIgnored private var letGo: Int?

    init(clock: SpringClock) {
        self.clock = clock
        stretch = Spring(0, role: .press, epsilon: 0.02, clock: clock)
    }

    /// `overdrag` is how far the fingers push past an end, in -1…1.
    func show(_ level: Double, overdrag: Double) {
        clock.cancel(letGo)
        self.level = level
        stretch.to(rubberBand(overdrag * 40, limit: FilledSliderTrack.overdragLimit) * clock.feel.travel)
    }

    func end() {
        guard level != nil else { return }
        stretch.to(0)
        // The source reads the last level back a moment later, and a scroll that coasts on sends more.
        clock.cancel(letGo)
        letGo = clock.after(0.3) { [weak self] in self?.level = nil }
    }
}

/// The open scrub tooltip's content, which each scroll event updates in place.
@MainActor @Observable
final class TrackpadScrub {
    private(set) var reading: TrackpadScrubReading
    let controls: ControlsScrub

    init(_ reading: TrackpadScrubReading, value: Double, clock: SpringClock) {
        self.reading = reading
        controls = ControlsScrub(clock: clock)
        controls.show(value, overdrag: 0)
    }

    func show(_ reading: TrackpadScrubReading, value: Double, overdrag: Double) {
        if self.reading != reading { self.reading = reading }
        controls.show(value, overdrag: overdrag)
    }
}

/// A scrub's symbol before the slider that Sound's hover controls show.
struct TrackpadScrubView: View {
    let scrub: TrackpadScrub
    let style: WidgetStyle
    let roles: [String: WidgetStyle]

    var body: some View {
        let appearance = WidgetAppearance(style, defaults: WidgetStyle())
        let reading = scrub.reading
        HStack(spacing: appearance.spacing) {
            Group {
                switch reading.icon {
                case let .app(icon):
                    Image(nsImage: icon).resizable().scaledToFit()
                case let .symbol(name):
                    Image(systemName: name)
                        .contentTransition(.symbolEffect(.replace))
                        .animation(.snappy(duration: 0.2), value: name)
                }
            }
            .frame(width: appearance.fontSize * 1.6, height: style.lineHeight)
            LevelSlider(title: "Level", level: scrub.controls.level ?? 0, readout: reading.readout, widestReadout: reading.widestReadout,
                        detent: reading.detent, style: LayoutStyle(inherited: style, states: StyleStates(), tracksHover: false),
                        roles: roles, width: 120)
        }
        .foregroundStyle(appearance.foreground)
        .environment(scrub.controls)
    }
}
