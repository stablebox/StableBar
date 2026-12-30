import SwiftUI

/// Drags a slider with two fingers as the pointer does, starting where its value rests, so detents, end stops and flicks
/// feel the same both ways. In a widget's hover controls, up and down move it too, as they do on the widget.
struct SliderTrackpadScrub: ViewModifier {
    /// How far the fingers travel for the whole track.
    private static let travel = 200.0
    /// How far past an end they still count, for the slider to resist.
    private static let reach = 40.0

    /// Where the slider's value rests on its track.
    let rest: Double
    let width: Double
    let drag: (Double) -> Void
    let release: () -> Void
    @State private var x: Double?
    @State private var axis = TrackpadScrubAxis()
    @Environment(\.trackpadSettings) private var settings
    @Environment(ControlsScrub.self) private var scrub: ControlsScrub?

    func body(content: Content) -> some View {
        content.background {
            if settings.enabled, settings.widgetScroll {
                TrackpadScrollCapture(accepts: { scrub != nil || abs($0.scrollingDeltaX) > abs($0.scrollingDeltaY) }) { event in
                    switch event.phase {
                    case .changed:
                        let moved = scrub != nil ? axis.travel(of: event) : event.trackpadPhysicalRightDelta
                        let next = min(max((x ?? rest) + moved * settings.sensitivity * width / Self.travel, -Self.reach), width + Self.reach)
                        x = next
                        drag(next)
                    case .ended, .cancelled:
                        x = nil
                        axis = TrackpadScrubAxis()
                        release()
                    default:
                        break
                    }
                }
            }
        }
    }
}
