import SwiftUI

/// What scrubbing a widget with the trackpad sets, as the tooltip under it words it.
struct TrackpadScrubReading: Equatable {
    enum Tint {
        case accent
        /// Past what's normal, such as a volume boosted over 100% or a warmer display.
        case warning
        case dimmed
    }

    let symbol: String
    let title: String
    let readout: String
    /// Where in 0…1 the track has a stop that catches the scrub, such as 100% before a boost.
    var detent: Double?
    var tint = Tint.accent
}

/// The open scrub tooltip's content, which each scroll event updates in place. The fill and the stretch are springs of
/// their own, so moving them redraws the track alone.
@MainActor @Observable
final class TrackpadScrub {
    private(set) var reading: TrackpadScrubReading
    /// How much of the track is filled, in 0…1.
    let fill: Spring
    /// How many points the track stretches while the fingers push past an end.
    let stretch: Spring
    @ObservationIgnored private let clock: SpringClock

    init(_ reading: TrackpadScrubReading, value: Double, clock: SpringClock) {
        self.reading = reading
        self.clock = clock
        fill = Spring(value, role: .follow, epsilon: 0.0005, clock: clock)
        stretch = Spring(0, role: .press, epsilon: 0.02, clock: clock)
    }

    /// `overdrag` is how far the fingers push past an end, in -1…1.
    func show(_ reading: TrackpadScrubReading, value: Double, overdrag: Double) {
        if self.reading != reading { self.reading = reading }
        fill.to(value)
        stretch.to(rubberBand(overdrag * 40, limit: FilledSliderTrack.overdragLimit) * clock.feel.travel)
    }
}

/// A scrub's symbol, name and readout over its track, in the tooltip's style. Its size is the same for every reading, so
/// the tooltip never resizes under a gesture.
struct TrackpadScrubView: View {
    let scrub: TrackpadScrub
    let style: WidgetStyle
    /// The color of the theme's warning state.
    let warning: Color

    var body: some View {
        let appearance = WidgetAppearance(style, defaults: WidgetStyle())
        let reading = scrub.reading
        let width = appearance.fontSize * 16
        VStack(spacing: 6) {
            HStack(spacing: appearance.spacing) {
                Image(systemName: reading.symbol)
                    .foregroundStyle(reading.tint == .warning ? warning : appearance.foreground)
                    .contentTransition(.symbolEffect(.replace))
                    .animation(.snappy(duration: 0.2), value: reading.symbol)
                    .frame(width: appearance.fontSize * 1.6, height: style.lineHeight, alignment: .leading)
                Text(reading.title).lineLimit(1)
                Spacer(minLength: 0)
                Text(reading.readout).monospacedDigit().fixedSize()
            }
            TrackpadScrubTrack(scrub: scrub, detent: reading.detent, color: color(reading.tint, appearance),
                               foreground: appearance.foreground, cornerRadius: appearance.cornerRadius)
        }
        .frame(idealWidth: width, maxWidth: width)
    }

    private func color(_ tint: TrackpadScrubReading.Tint, _ appearance: WidgetAppearance) -> Color {
        switch tint {
        case .accent: appearance.accent
        case .warning: warning
        case .dimmed: appearance.foreground.opacity(0.5)
        }
    }
}

private struct TrackpadScrubTrack: View {
    let scrub: TrackpadScrub
    let detent: Double?
    let color: Color
    let foreground: Color
    let cornerRadius: Double

    private static let height = 6.0

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: min(cornerRadius, Self.height / 2))
        let fill = scrub.fill.value, stretch = scrub.stretch.value
        GeometryReader { geometry in
            let width = geometry.size.width
            let scale = FilledSliderTrack.stretchScale(stretch, width: width)
            ZStack {
                shape.fill(foreground.opacity(0.12))
                    .overlay(alignment: .leading) {
                        // Starts its own height before the track, which clips it, so its end is as round near 0 as elsewhere.
                        shape.fill(color)
                            .frame(width: Self.height + fill * width)
                            .offset(x: -Self.height)
                    }
                    .clipShape(shape)
                if let detent {
                    let caught = abs(fill - detent) < 0.005
                    Capsule().fill(foreground.opacity(caught ? 1 : 0.4))
                        .frame(width: caught ? 2 : 1, height: Self.height + 4)
                        .position(x: detent * width, y: Self.height / 2)
                        .animation(.snappy(duration: 0.15), value: caught)
                }
            }
            .scaleEffect(x: scale.x, y: scale.y, anchor: stretch < 0 ? .trailing : .leading)
        }
        .frame(height: Self.height)
    }
}
