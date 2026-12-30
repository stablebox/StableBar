import AppKit
import SwiftUI

/// A slider block's last stop past `max`, set apart by a notch, such as ∞ after a range of minutes.
struct SliderEndStop: Decodable, Sendable, Equatable {
    /// What the slider sends as `VALUE` on the end stop, and the value of `source` that puts the knob there.
    let value: Double
    /// Drawn under the end stop, where the steps have dots, while the knob is elsewhere, and read by VoiceOver.
    let label: String

    enum CodingKeys: String, CodingKey, CaseIterable { case value, label }

    init(value: Double, label: String) {
        self.value = value
        self.label = label
    }

    init(from decoder: Decoder) throws {
        try decoder.rejectUnknownKeys(CodingKeys.self)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        value = try values.decode(Double.self, forKey: .value)
        label = try values.decode(String.self, forKey: .label)
        guard value.isFinite else {
            throw DecodingError.dataCorruptedError(forKey: .value, in: values, debugDescription: "An end stop needs a finite value.")
        }
        guard !label.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .label, in: values, debugDescription: "An end stop needs a label, such as ∞.")
        }
    }
}

/// Where a slider with an end stop draws its steps, its notch and its end stop, and which stop a pointer picks.
/// Positions are knob centers in points from the slider's leading edge.
struct EndStopSliderTrack: Equatable {
    enum Stop: Equatable {
        case value(Double)
        case end
    }

    /// The gap between the last step and the end stop, with a hairline in its middle.
    static let notch = 8.0
    /// Dots closer than this would run together, so the slider leaves them out.
    static let minimumTickSpacing = 3.0
    /// How much wider than the knob the end stop's stretch of track is.
    static let stopPadding = 6.0

    let width: Double
    let knobWidth: Double
    let minimum: Double
    let maximum: Double
    let step: Double

    /// The end stop's stretch of track, a little wider than the knob that rests on it.
    var stopWidth: Double { knobWidth + Self.stopPadding }
    /// Where the stepped track ends and the notch begins.
    var rangeEnd: Double { max(width - Self.notch - stopWidth, knobWidth) }
    var notchCenter: Double { rangeEnd + Self.notch / 2 }
    var stopStart: Double { rangeEnd + Self.notch }

    /// The step nearest `value`, within `minimum`…`maximum`.
    func stepped(_ value: Double) -> Double {
        let clamped = min(max(value, minimum), maximum)
        return min(minimum + ((clamped - minimum) / step).rounded() * step, maximum)
    }

    func center(of stop: Stop) -> Double {
        switch stop {
        case .end: width - stopWidth / 2
        case let .value(value): knobWidth / 2 + (stepped(value) - minimum) / (maximum - minimum) * (rangeEnd - knobWidth)
        }
    }

    /// The stop under a pointer at `x`. Reaching the end stop takes most of the notch, and so does leaving it, so the
    /// knob holds at `maximum` before it snaps over and doesn't flicker between the two at the notch.
    func stop(at x: Double, from current: Stop) -> Stop {
        if x >= rangeEnd + Self.notch * (current == .end ? 0.25 : 0.75) { return .end }
        let fraction = (x - knobWidth / 2) / max(rangeEnd - knobWidth, 1)
        return .value(stepped(minimum + fraction * (maximum - minimum)))
    }

    /// Where the knob is for a pointer at `x` while it holds `current`, and how far it bows the notch's hairline
    /// (positive toward the end stop, negative back toward the steps). The knob rides freely up to the hairline, then
    /// presses into it until `stop(at:from:)` lets it through. Past either end it follows the pointer, and `drawn`
    /// resists.
    /// `travel` scales every give past a limit, 0 when motion is reduced.
    func drag(at x: Double, from current: Stop, travel: Double = 1) -> (center: Double, bend: Double) {
        if current == .end {
            let contact = notchCenter + knobWidth / 2, end = center(of: .end)
            if x >= end { return (end + (x - end) * travel, 0) }
            if x >= contact { return (x, 0) }
            let bend = -rubberBand(contact - x, limit: Self.notch) * travel
            return (contact + bend, bend)
        }
        let contact = notchCenter - knobWidth / 2, first = knobWidth / 2
        if x < first { return (first + (x - first) * travel, 0) }
        if x <= contact { return (x, 0) }
        let bend = rubberBand(x - contact, limit: Self.notch) * travel
        return (contact + bend, bend)
    }

    /// Where the knob is drawn for a knob at `center`: past either end, dragged or flung there, it gives with growing
    /// resistance up to a limit.
    func drawn(_ center: Double) -> Double {
        let first = knobWidth / 2, end = self.center(of: .end)
        if center < first { return first + rubberBand(center - first, limit: 12) }
        if center > end { return end + rubberBand(center - end, limit: 10) }
        return center
    }

    /// How far the knob bows the notch for a pointer at `x`: 0 until the knob's edge reaches the hairline.
    func bend(at x: Double, from current: Stop = .value(0)) -> Double { drag(at: x, from: current).bend }

    /// The stop one step after or before `stop`: the end stop follows `maximum`.
    func stop(after stop: Stop, forward: Bool) -> Stop {
        switch stop {
        case .end: forward ? .end : .value(stepped(maximum))
        case let .value(value):
            if forward, stepped(value) + step > maximum + step / 1000 { .end } else { .value(stepped(value + (forward ? step : -step))) }
        }
    }

    /// The knob centers of the steps, where the slider draws a dot under each, as the native slider does. Empty when
    /// the dots would run together.
    var ticks: [Double] {
        let count = Int(((maximum - minimum) / step + 1e-9).rounded(.down)) + 1
        guard count > 1, (rangeEnd - knobWidth) / Double(count - 1) >= Self.minimumTickSpacing else { return [] }
        return (0..<count).map { center(of: .value(minimum + Double($0) * step)) }
    }
}

/// The knob's motion: it jumps to the pointer while one drags and bows the notch, pops through it onto the end stop,
/// and carries a flick on to where its speed leads.
@Observable @MainActor
final class EndStopSliderModel {
    let motion: SliderMotion
    let hairline: NotchHairline

    init(clock: SpringClock = .shared) {
        motion = SliderMotion(epsilon: 0.05, clock: clock)
        hairline = NotchHairline(clock: clock)
    }

    var knob: Spring { motion.spring }
    var squash: Spring { motion.squash }
    /// How far the knob bows the notch's hairline.
    var bend: Double { hairline.bend(at: knob.value) }

    func place(_ rest: Double) { motion.place(rest) }

    func drag(track: EndStopSliderTrack, x: Double, from previous: EndStopSliderTrack.Stop, to stop: EndStopSliderTrack.Stop) {
        // The hairline lets go from where it's drawn, before the knob moves.
        if stop != previous, (stop == .end) != (previous == .end) {
            hairline.letGo(at: knob.value, velocity: stop == .end ? -40 : 40)
            motion.drag(x: x, target: track.center(of: stop), transition: true)
            return
        }
        let shown = track.drag(at: x, from: stop, travel: motion.travel)
        hairline.press(bend: shown.bend, target: shown.center, at: knob.value)
        motion.drag(x: x, target: shown.center, transition: false)
    }

    /// Lets go of the knob: a fast flick from a step lands on the step its speed carries it to, which is never the end
    /// stop; otherwise the knob settles on `shown`.
    func release(track: EndStopSliderTrack, from shown: EndStopSliderTrack.Stop) -> EndStopSliderTrack.Stop {
        hairline.letGo(at: knob.value)
        let velocity = motion.end(), projected = motion.pointerX + velocity * 0.12
        var landed = shown
        var thrown = false
        if abs(velocity) > 120 {
            if case .value = shown {
                let flicked = track.stop(at: projected, from: shown)
                landed = flicked == .end ? .value(track.stepped(track.maximum)) : flicked
                thrown = velocity < 0 && projected < track.knobWidth / 2
            } else {
                thrown = velocity > 0 && projected > track.center(of: .end)
            }
        }
        motion.fly(to: track.center(of: landed), velocity: velocity, thrown: thrown)
        return landed
    }

    func cancel() {
        hairline.letGo(at: knob.value)
        motion.cancel()
    }
}

/// A slider whose steps run from `minimum` to `maximum`, then past a notch to one more stop, such as ∞, drawn like
/// macOS's own slider. Dragging past `maximum` holds the knob there until the pointer is well into the notch, then
/// snaps it onto the end stop with a haptic tick. It sends its value when the drag ends, as the native slider does, or
/// with `continuous` each value it passes.
struct EndStopSlider: View {
    let title: String
    let value: Double
    let minimum: Double
    let maximum: Double
    let step: Double
    let endStop: SliderEndStop
    var continuous = false
    let onChange: (Double) -> Void
    @State private var dragged: EndStopSliderTrack.Stop?
    @State private var echo = SliderEcho()
    @State private var editing = false
    /// Resets however the drag ends, unlike `onEnded`, which a cancelled drag skips.
    @GestureState private var dragging = false
    @FocusState private var focused: Bool
    @State private var model = EndStopSliderModel()
    @Environment(\.controlSize) private var controlSize
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.colorScheme) private var colorScheme

    /// The native slider's measures on macOS 26 and later, per control size.
    private struct Metrics {
        let height: Double, track: Double, knob: CGSize, tickOffset: Double, labelSize: Double
    }

    private var metrics: Metrics {
        switch controlSize {
        case .mini: Metrics(height: 18, track: 4, knob: CGSize(width: 8, height: 16), tickOffset: 5, labelSize: 8)
        case .small: Metrics(height: 20, track: 4, knob: CGSize(width: 10, height: 18), tickOffset: 6, labelSize: 9)
        default: Metrics(height: 18, track: 6, knob: CGSize(width: 20, height: 16), tickOffset: 7, labelSize: 10)
        }
    }

    private var stored: EndStopSliderTrack.Stop {
        abs(value - endStop.value) < 1e-9 ? .end : .value(value)
    }

    private var shown: EndStopSliderTrack.Stop { dragged ?? stored }

    /// The stops in order, for the arrow keys and VoiceOver, which don't need the track's size.
    private var steps: EndStopSliderTrack {
        EndStopSliderTrack(width: 0, knobWidth: 0, minimum: minimum, maximum: maximum, step: step)
    }

    /// Its title beside it, as the native slider shows its label, unless labels are hidden, as in hover controls.
    var body: some View {
        LabeledContent {
            slider
        } label: {
            Text(title).accessibilityHidden(true)
        }
    }

    private var slider: some View {
        let metrics = metrics
        return GeometryReader { geometry in
            let track = EndStopSliderTrack(width: geometry.size.width, knobWidth: metrics.knob.width,
                                           minimum: minimum, maximum: maximum, step: step)
            let middle = geometry.size.height / 2
            let knob = track.drawn(model.knob.value)
            ZStack(alignment: .topLeading) {
                bar(from: 0, to: track.rangeEnd, middle: middle, fill: .primary.opacity(0.1))
                bar(from: 0, to: min(knob, track.rangeEnd), middle: middle, fill: fill)
                BowedLine(x: track.notchCenter, half: metrics.knob.height * 0.3, bend: model.bend)
                    .stroke(.primary.opacity(0.4), lineWidth: 1)
                    .offset(y: middle)
                bar(from: track.stopStart, to: track.width, middle: middle, fill: shown == .end ? fill : AnyShapeStyle(.primary.opacity(0.1)))
                ForEach(Array(track.ticks.enumerated()), id: \.offset) { _, x in
                    Circle().fill(.primary.opacity(0.25)).frame(width: 2, height: 2)
                        .offset(x: x - 1, y: middle + metrics.tickOffset - 1)
                }
                Text(endStop.label)
                    .font(.system(size: metrics.labelSize, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.5))
                    .fixedSize()
                    .frame(width: 0)
                    .offset(x: track.center(of: .end), y: middle + metrics.tickOffset - metrics.labelSize * 0.62)
                    // Under the knob, like the dots of the other steps, rather than peeking out below a wide one.
                    .opacity(shown == .end ? 0 : 1)
                    .accessibilityHidden(true)
                RoundedRectangle(cornerRadius: min(metrics.knob.width, metrics.knob.height) / 2)
                    .fill(.white)
                    .overlay {
                        RoundedRectangle(cornerRadius: min(metrics.knob.width, metrics.knob.height) / 2)
                            .pixelBorder(.black.opacity(colorScheme == .dark ? 0 : 0.08), width: 0.5)
                    }
                    .shadow(color: .black.opacity(0.22), radius: 1, y: 0.5)
                    .frame(width: metrics.knob.width, height: metrics.knob.height)
                    .scaleEffect(x: 1 + model.squash.value, y: 1 - model.squash.value / 2)
                    .overlay { if focused { FocusRingShape(shape: Capsule()) } }
                    .offset(x: knob - metrics.knob.width / 2, y: middle - metrics.knob.height / 2)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .onChange(of: track.center(of: shown), initial: true) { _, rest in model.place(rest) }
            .modifier(SliderTrackpadScrub(rest: track.center(of: shown), width: track.width) { drag(to: $0, on: track) }
                release: { finish(track) })
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($dragging) { _, active, _ in active = true }
                .onChanged { drag(to: $0.location.x, on: track) }
                .onEnded { _ in finish(track) })
        }
        .frame(minWidth: metrics.knob.width * 3 + EndStopSliderTrack.notch, maxWidth: .infinity)
        .frame(height: metrics.height)
        .focusable(interactions: .activate)
        .focused($focused)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            commit(steps.stop(after: shown, forward: press.key == .rightArrow || press.key == .upArrow))
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(shown == .end ? endStop.label : number(shown))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: commit(steps.stop(after: shown, forward: true))
            case .decrement: commit(steps.stop(after: shown, forward: false))
            @unknown default: break
            }
        }
        .onChange(of: value) { if !editing, !echo.isOutdated(value, step: step) { settle() } }
        .settlesSliderEcho(echo) { if !editing { settle() } }
        // A drag that ended without `onEnded` was cancelled: drop its value rather than keep showing it.
        .onChange(of: dragging) { _, active in
            if !active, editing {
                editing = false
                dragged = nil
                model.cancel()
            }
        }
        .preference(key: ControlEditingPreference.self, value: editing)
    }

    /// The fill of the track up to the knob: the tint in an active window, gray in an inactive one, as macOS draws it.
    private var fill: AnyShapeStyle {
        activeState == .inactive ? AnyShapeStyle(.primary.opacity(0.22)) : AnyShapeStyle(.tint)
    }

    private func bar(from start: Double, to end: Double, middle: Double, fill: some ShapeStyle) -> some View {
        Capsule().fill(fill)
            .frame(width: max(end - start, 0), height: metrics.track)
            .offset(x: start, y: middle - metrics.track / 2)
    }

    private func number(_ stop: EndStopSliderTrack.Stop) -> String {
        if case let .value(value) = stop { return min(max(value, minimum), maximum).formatted() }
        return endStop.label
    }

    private func drag(to x: Double, on track: EndStopSliderTrack) {
        let stop = track.stop(at: x, from: shown)
        model.drag(track: track, x: x, from: shown, to: stop)
        move(to: stop)
    }

    private func move(to stop: EndStopSliderTrack.Stop) {
        editing = true
        let previous = shown
        guard stop != previous else { return }
        if (stop == .end) != (previous == .end) { Haptic.detent() }
        dragged = stop
        if continuous { send(stop) }
    }

    private func finish(_ track: EndStopSliderTrack) {
        editing = false
        let previous = shown
        let landed = model.release(track: track, from: previous)
        if landed != previous {
            dragged = landed
            if continuous { send(landed) }
        }
        if continuous { echo.letGo() } else if let dragged { send(dragged) }
    }

    /// A keyboard or VoiceOver step, which applies at once.
    private func commit(_ stop: EndStopSliderTrack.Stop) {
        guard stop != shown else { return }
        dragged = stop
        send(stop)
        echo.letGo()
    }

    private func send(_ stop: EndStopSliderTrack.Stop) {
        if continuous { echo.send(sent(stop)) }
        onChange(sent(stop))
    }

    /// Shows the source's value again.
    private func settle() {
        dragged = nil
        echo.settle()
    }

    private func sent(_ stop: EndStopSliderTrack.Stop) -> Double {
        switch stop {
        case .end: endStop.value
        case let .value(value): value
        }
    }
}

/// The hairline in an end stop's notch: a knob or fill pressing into it bows it, and it twangs as one breaks through.
@Observable @MainActor
final class NotchHairline {
    /// The bow it springs back with once nothing presses it.
    let spring: Spring
    /// Where what presses it is headed, and how far it bows the hairline there.
    private var press: (target: Double, bend: Double)?

    init(clock: SpringClock) {
        spring = Spring(0, role: .twang, epsilon: 0.02, clock: clock)
    }

    /// How far it's bowed with what presses it at `position`, which bows it only once it gets there: a knob or fill
    /// still gliding over to the pointer doesn't yet, and the hairline goes on springing back until it does.
    func bend(at position: Double) -> Double {
        guard let press else { return spring.value }
        let reached = position - (press.target - press.bend)
        return press.bend > 0 ? max(min(press.bend, max(reached, 0)), spring.value)
            : min(max(press.bend, min(reached, 0)), spring.value)
    }

    /// Pressed by a knob or fill headed for `target`, which bows it by `bend` there, now at `position`. A bend of 0
    /// lets go.
    func press(bend: Double, target: Double, at position: Double) {
        guard bend != 0 else { return letGo(at: position) }
        press = (target, bend)
    }

    /// Springs back from where it's drawn with what pressed it at `position`, flicked by `velocity` as one breaks
    /// through.
    func letGo(at position: Double, velocity: Double? = nil) {
        if press != nil {
            spring.jump(bend(at: position))
            press = nil
        }
        if velocity != nil || spring.target != 0 { spring.to(0, velocity: velocity) }
    }
}

/// A vertical hairline through `x` at the origin, bowed sideways by `bend` at its middle.
struct BowedLine: Shape {
    let x: Double
    let half: Double
    let bend: Double

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: x, y: -half))
        path.addQuadCurve(to: CGPoint(x: x, y: half), control: CGPoint(x: x + 2 * bend, y: 0))
        return path
    }
}
