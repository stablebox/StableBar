import AppKit
import SwiftUI

/// Where a filled slider's fill ends and which stop a pointer picks. The fill is at least as wide as the bar is tall,
/// so a glyph at its leading end sits on it, and its trailing end, a cap as wide as the bar is tall, follows the
/// pointer, as a knob would. With an end stop, the steps end before a notch and the end stop, laid out as
/// `EndStopSliderTrack` lays them out with the cap as its knob, and the end stop fills the whole bar. A bar narrower
/// than `minimumWidth` narrows its cap instead, so its steps still move the fill.
struct FilledSliderTrack: Equatable {
    typealias Stop = EndStopSliderTrack.Stop

    let width: Double
    let height: Double
    let minimum: Double
    let maximum: Double
    let step: Double
    var endStop = false

    /// The narrowest bar whose cap is as wide as it is tall: with an end stop, room for the notch, the end stop and as
    /// much travel for the steps as the cap's width.
    static func minimumWidth(height: Double, endStop: Bool) -> Double {
        endStop ? height * 3 + EndStopSliderTrack.notch + EndStopSliderTrack.stopPadding : height * 2
    }

    /// As wide as the bar is tall, unless the steps would then get less travel than the cap's width, as below
    /// `minimumWidth`, which an explicit `width` can make it: then the cap narrows, so every step still moves the fill.
    var cap: Double {
        let room = endStop ? (width - EndStopSliderTrack.notch - EndStopSliderTrack.stopPadding) / 3 : width / 2
        return max(min(height, room), 0)
    }
    private var stops: EndStopSliderTrack {
        EndStopSliderTrack(width: width, knobWidth: cap, minimum: minimum, maximum: maximum, step: step)
    }

    /// Where the stepped part of the bar ends: its trailing edge, or the notch before the end stop.
    var rangeEnd: Double { endStop ? stops.rangeEnd : width }
    var notchCenter: Double { stops.notchCenter }
    /// The middle of the end stop's stretch, where its label sits.
    var stopCenter: Double { stops.center(of: .end) }

    func stepped(_ value: Double) -> Double { stops.stepped(value) }

    func fillWidth(for stop: Stop) -> Double {
        switch stop {
        case .end: width
        case let .value(value): cap + (stepped(value) - minimum) / (maximum - minimum) * max(rangeEnd - cap, 0)
        }
    }

    /// The stop whose fill ends with its cap centered under a pointer at `x`. Reaching or leaving the end stop takes
    /// most of the notch, as on the end-stop slider.
    func stop(at x: Double, from current: Stop) -> Stop {
        if endStop { return stops.stop(at: x, from: current) }
        let fraction = (x - cap / 2) / max(width - cap, 1)
        return .value(stepped(minimum + fraction * (maximum - minimum)))
    }

    /// The fill's width, and how far it bows the notch's hairline, for a pointer at `x` past the last step's center,
    /// as the end-stop slider's knob does: the fill rides up to the hairline, then presses into it until
    /// `stop(at:from:)` lets it through. Nil elsewhere, where the fill keeps to its steps. `travel` scales the bow, 0
    /// when motion is reduced.
    func press(at x: Double, from current: Stop, travel: Double) -> (fill: Double, bend: Double)? {
        guard endStop, current != .end, x > stops.center(of: .value(maximum)) else { return nil }
        let pressed = stops.drag(at: x, from: current, travel: travel)
        return (pressed.center + cap / 2, pressed.bend)
    }

    /// How far a pointer at `x`, which holds the cap's center, is past the trailing end (positive) or the leading end
    /// (negative).
    func overreach(at x: Double) -> Double {
        let past = x - (width - cap / 2)
        if past > 0 { return past }
        return min(x - cap / 2, 0)
    }

    /// The fill as drawn for a fill `width` wide, which stays within the bar, and how far the whole slider stretches for
    /// what's past an end: with growing resistance, outward at the trailing end (positive) and at the leading end
    /// (negative).
    func drawn(_ width: Double) -> (fill: Double, stretch: Double) {
        let fill = min(max(width, cap), self.width)
        return (fill, rubberBand(width - fill, limit: Self.overdragLimit))
    }

    /// The scale that stretches a slider `width` wide by `stretch` points, thinning it a little as rubber thins.
    static func stretchScale(_ stretch: Double, width: Double) -> (x: Double, y: Double) {
        let x = 1 + abs(stretch) / max(width, 1)
        return (x, 1 / x.squareRoot())
    }

    /// Small enough that a stretched slider stays clear of a mute button beside it and within the popup's padding.
    static let overdragLimit = 6.0
    /// How many seconds of its speed a flick carries on after the pointer lets go.
    static let flickTime = 0.16

    /// The stop a flick at `velocity` points per second lands on, and whether it was thrown past an end. A flick
    /// never reaches the end stop, which only a drag takes.
    func release(from stop: Stop, velocity: Double) -> (stop: Stop, hitsWall: Bool) {
        guard case let .value(current) = stop else { return (stop, velocity > 0) }
        let projected = stepped(current) + velocity * Self.flickTime / max(rangeEnd - cap, 1) * (maximum - minimum)
        return (.value(stepped(projected)), projected > maximum || projected < minimum)
    }

    /// The stop one step after or before `stop`, for the arrow keys and VoiceOver: the end stop follows `maximum`.
    func stop(after stop: Stop, forward: Bool) -> Stop {
        if endStop { return stops.stop(after: stop, forward: forward) }
        guard case let .value(value) = stop else { return stop }
        return .value(stepped(stepped(value) + (forward ? step : -step)))
    }
}

/// A value a dragged slider sticks to: a drag within `capture` of it lands on it, and one resting on it leaves only
/// past `release`, both as shares of the slider's range.
struct SliderDetent: Equatable {
    let value: Double
    var capture = 0.03
    var release = 0.08

    func apply(_ dragged: Double, from shown: Double, range: Double) -> Double {
        let held = abs(shown - value) < 1e-9
        return abs(dragged - value) <= (held ? release : capture) * range ? value : dragged
    }

    /// How hard a held drag pulls: 0 on the detent, and -1 or 1 where it lets go.
    func pull(_ dragged: Double, range: Double) -> Double {
        min(max((dragged - value) / max(release * range, .ulpOfOne), -1), 1)
    }

    /// How many points a held fill gives toward the pointer, easing out to `maximum` as the pull nears release, so the
    /// bar reads as held rather than stuck.
    static func stretch(pull: Double, maximum: Double = 4) -> Double {
        let eased = 1 - (1 - min(abs(pull), 1)) * (1 - min(abs(pull), 1))
        return (pull < 0 ? -1 : 1) * maximum * eased
    }
}

/// The fill's motion: it jumps to the pointer while one drags, bows an end stop's notch before it breaks through,
/// carries a flick on to the wall, and stretches past an end and springs back.
@Observable @MainActor
final class FilledSliderModel {
    let motion: SliderMotion
    /// Extra width while the fill hits a wall, which is gone as it springs back.
    let bump: Spring
    /// Subtle vertical swell while pressed, as the track answers touch.
    let press: Spring
    /// The hairline of an end stop's notch.
    let hairline: NotchHairline
    /// The bar the fill is drawn in, which `stretch` measures against.
    @ObservationIgnored var track: FilledSliderTrack?
    @ObservationIgnored private let clock: SpringClock

    init(clock: SpringClock = .shared) {
        self.clock = clock
        motion = SliderMotion(epsilon: 0.05, clock: clock)
        bump = Spring(0, role: .press, epsilon: 0.02, clock: clock)
        press = Spring(0, role: .press, epsilon: 0.002, clock: clock, fades: true)
        hairline = NotchHairline(clock: clock)
        motion.onWall = { [weak self] speed in self?.hit(speed) }
    }

    var fill: Spring { motion.spring }
    var squash: Spring { motion.squash }
    /// 1 normally, 0 when motion is reduced.
    var travel: Double { motion.travel }
    /// How far the fill bows the notch's hairline.
    var bend: Double { hairline.bend(at: fill.value) }

    /// The fill's width before it's kept within the bar.
    func width(cap: Double) -> Double { fill.value + bump.value + squash.value * cap }

    /// How far the whole slider stretches while the fill is past an end.
    var stretch: Double {
        guard let track else { return 0 }
        return track.drawn(width(cap: track.cap)).stretch
    }

    func place(_ rest: Double, follows: Bool = false) { motion.place(rest, follows: follows) }

    func drag(x: Double, target: Double, transition: Bool) {
        if press.target != 1 { press.to(1) }
        motion.drag(x: x, target: target, transition: transition)
    }

    /// Bows the notch's hairline by `amount` while the fill, headed for `target`, presses into it, and lets it spring
    /// back once it doesn't. Called before the fill moves, so the hairline lets go from where it's drawn.
    func press(notch amount: Double, fill target: Double) { hairline.press(bend: amount, target: target, at: fill.value) }

    /// The fill broke through the notch onto the end stop, or back off it: the hairline twangs. Called before the
    /// fill moves.
    func breakThrough(toEnd: Bool) { hairline.letGo(at: fill.value, velocity: toEnd ? -40 : 40) }

    /// Lets go of the fill: a `flick` lands on the stop its speed carries it to, otherwise the fill settles on `shown`.
    func release(track: FilledSliderTrack, from shown: FilledSliderTrack.Stop, flick: Bool) -> FilledSliderTrack.Stop {
        press.to(0)
        hairline.letGo(at: fill.value)
        let velocity = motion.end()
        if flick, abs(velocity) > 120 {
            let landing = track.release(from: shown, velocity: velocity)
            motion.fly(to: track.fillWidth(for: landing.stop), velocity: velocity, thrown: landing.hitsWall)
            return landing.stop
        }
        let rest = track.fillWidth(for: shown)
        if fill.value != rest || fill.isMoving { motion.fly(to: rest, velocity: 0, thrown: false) }
        return shown
    }

    func cancel() {
        press.to(0)
        hairline.letGo(at: fill.value)
        motion.cancel()
    }

    private func hit(_ speed: Double) {
        let compression = min(abs(speed) / 1500, 1) * 4 * clock.feel.stretch
        guard compression > 0 else { return }
        bump.jump(speed > 0 ? -compression : compression)
        bump.to(0)
    }
}

/// Stretches what it's applied to while `model`'s fill is past an end, anchored at the far end.
struct FilledSliderStretch: ViewModifier {
    let model: FilledSliderModel?

    func body(content: Content) -> some View {
        let stretch = model?.stretch ?? 0
        let press = model?.press.value ?? 0
        let travel = model?.travel ?? 0
        let dim = PressSink.look(amount: press, depth: 0, feel: SpringClock.shared.feel).opacity
        content.opacity(dim).visualEffect { view, geometry in
            let scale = FilledSliderTrack.stretchScale(stretch, width: geometry.size.width)
            // Only swell vertically on press so the fill edge stays locked to the pointer while dragging.
            return view.scaleEffect(x: scale.x, y: scale.y * (1 + 0.08 * press * travel),
                                    anchor: stretch < 0 ? .trailing : .leading)
        }
    }
}

/// A filled slider's block, box and all, which holds the slider's motion so the box stretches with the fill, since the
/// box can be the slider's track.
struct FilledSliderBox: ViewModifier {
    @State private var model = FilledSliderModel()

    func body(content: Content) -> some View {
        content.environment(model).modifier(FilledSliderStretch(model: model))
    }
}

/// A slider drawn as a bar in the block's style rather than macOS's control: its background is the track, the
/// accent fills it from the leading edge, and an optional symbol sits on the fill in the accent's text color. An end
/// stop follows a notch at its trailing end and fills the whole bar. Clicking or dragging anywhere sets the value. It
/// sends its value when the drag ends, or with `continuous`, as the built-in volume control does, each value it passes.
struct FilledSlider: View {
    let title: String
    let value: Double
    let minimum: Double
    let maximum: Double
    let step: Double
    let endStop: SliderEndStop?
    let icon: String?
    let height: Double
    /// Whether the block draws no track of its own, so the slider draws a faint one.
    let drawsTrack: Bool
    let appearance: WidgetAppearance
    var continuous = false
    var detent: SliderDetent?
    var spokenValue: ((Double) -> String)?
    let onChange: (Double) -> Void
    @State private var dragged: FilledSliderTrack.Stop?
    @State private var echo = SliderEcho()
    @State private var editing = false
    /// Where the pointer is while the detent holds the drag elsewhere: the bar stretches toward it and shows it faintly.
    @State private var reach: Double?
    /// Resets however the drag ends, unlike `onEnded`, which a cancelled drag skips.
    @GestureState private var dragging = false
    @State private var ownModel = FilledSliderModel()
    /// The motion of the block the slider is drawn in, which stretches with it.
    @Environment(FilledSliderModel.self) private var boxModel: FilledSliderModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(ControlsScrub.self) private var scrub: ControlsScrub?

    private var model: FilledSliderModel { boxModel ?? ownModel }

    private var stored: FilledSliderTrack.Stop {
        if let endStop, abs(value - endStop.value) < 1e-9 { return .end }
        return .value(value)
    }

    private var shown: FilledSliderTrack.Stop { dragged ?? stored }

    /// The stops in order, for the arrow keys and VoiceOver, which don't need the bar's size.
    private var steps: FilledSliderTrack {
        FilledSliderTrack(width: 0, height: 0, minimum: minimum, maximum: maximum, step: step, endStop: endStop != nil)
    }

    var body: some View {
        let radius = min(appearance.cornerRadius, height / 2)
        GeometryReader { geometry in
            let track = FilledSliderTrack(width: geometry.size.width, height: height, minimum: minimum, maximum: maximum,
                                          step: step, endStop: endStop != nil)
            ZStack(alignment: .topLeading) {
                if drawsTrack {
                    RoundedRectangle(cornerRadius: radius).fill(appearance.foreground.opacity(0.12))
                }
                let pull = reach.flatMap { detent?.pull($0, range: maximum - minimum) } ?? 0
                // Past an end the fill stops at it and the whole slider stretches instead.
                let fill = track.drawn(model.width(cap: track.cap) + SliderDetent.stretch(pull: pull) * model.travel).fill
                // Pulled past the detent, a faint fill reaches to the pointer; pulled back, the held part of the fill pales.
                if let reach, pull > 0 {
                    RoundedRectangle(cornerRadius: radius)
                        .fill(appearance.accent.opacity(0.2 + 0.15 * pull))
                        .frame(width: track.fillWidth(for: .value(reach)))
                }
                RoundedRectangle(cornerRadius: radius)
                    .fill(appearance.accent)
                    .frame(width: fill)
                    .overlay(alignment: .leading) {
                        if let reach, pull < 0 {
                            let start = track.fillWidth(for: .value(reach))
                            Rectangle()
                                .fill(appearance.accentText.opacity(0.12 + 0.2 * -pull))
                                .frame(width: max(fill - start, 0))
                                .offset(x: start)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: radius))
                if let endStop {
                    let filled = shown == .end
                    // Long enough that, bowed by the fill's rounded end, it curves ahead of it rather than under it.
                    BowedLine(x: track.notchCenter, half: height * 0.4, bend: model.bend)
                        .stroke(filled ? appearance.accentText.opacity(0.35) : appearance.foreground.opacity(0.3), lineWidth: 1)
                        .offset(y: height / 2)
                    Text(endStop.label)
                        .font(appearance.font.weight(.semibold))
                        .foregroundStyle(filled ? appearance.accentText : appearance.foreground.opacity(0.5))
                        .fixedSize()
                        .frame(width: 0, height: height)
                        .offset(x: track.stopCenter)
                        .accessibilityHidden(true)
                }
                if let icon {
                    let level = max(min((fill - track.cap) / max(track.rangeEnd - track.cap, 1), 1), 0)
                    Image(systemName: icon, variableValue: level)
                        .font(.system(size: appearance.iconSize))
                        .foregroundStyle(appearance.accentText)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: track.cap, height: height)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: geometry.size.width, height: height, alignment: .topLeading)
            .onChange(of: track, initial: true) { _, track in model.track = track }
            .onChange(of: track.fillWidth(for: shown), initial: true) { _, rest in model.place(rest, follows: scrub?.level != nil) }
            .modifier(SliderTrackpadScrub(rest: track.fillWidth(for: shown) - track.cap / 2, width: track.width) { drag(to: $0, on: track) }
                release: { finish(track) })
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($dragging) { _, active, _ in active = true }
                .onChanged { drag(to: $0.location.x, on: track) }
                .onEnded { _ in finish(track) })
        }
        // An ideal width rather than a minimum, which would clamp an explicit narrower width before the track sees it.
        .frame(idealWidth: FilledSliderTrack.minimumWidth(height: height, endStop: endStop != nil), maxWidth: .infinity)
        .frame(height: height)
        // Drawn on its own, the slider stretches by itself.
        .modifier(FilledSliderStretch(model: boxModel == nil ? ownModel : nil))
        .focusable(interactions: .activate)
        .modifier(FocusRing { FocusRingShape(shape: RoundedRectangle(cornerRadius: radius + 4)) })
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            commit(steps.stop(after: shown, forward: press.key == .rightArrow || press.key == .upArrow))
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(spoken(shown))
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
                reach = nil
                model.cancel()
            }
        }
        .preference(key: ControlEditingPreference.self, value: editing)
    }

    func spoken(_ stop: FilledSliderTrack.Stop) -> String {
        switch stop {
        case .end: endStop?.label ?? ""
        // A value set between steps, such as a boost, is spoken as it is, as the caller shows it.
        case let .value(value): spokenValue?(value) ?? steps.stepped(value).formatted()
        }
    }

    private func drag(to x: Double, on track: FilledSliderTrack) {
        let pointer = track.stop(at: x, from: shown)
        let stop = detained(pointer)
        let previous = shown
        let crossing = (stop == .end) != (previous == .end)
        let pressed = held(stop) || crossing ? nil : track.press(at: x, from: stop, travel: model.travel)
        // The fill follows the pointer, past an end too, unless a detent or the end stop holds it.
        let stretch = held(stop) ? 0 : track.overreach(at: x) * model.travel
        let target = pressed?.fill ?? track.fillWidth(for: stop) + stretch
        if crossing {
            model.breakThrough(toEnd: stop == .end)
        } else {
            model.press(notch: pressed?.bend ?? 0, fill: target)
        }
        model.drag(x: x, target: target, transition: held(stop) != held(previous) || crossing)
        move(to: stop)
        if held(stop), case let .value(value) = pointer, let detent, abs(value - detent.value) > 1e-9 {
            reach = value
        } else {
            reach = nil
        }
    }

    /// The dragged stop, or the detent when it holds the drag.
    private func detained(_ stop: FilledSliderTrack.Stop) -> FilledSliderTrack.Stop {
        guard let detent, case let .value(value) = stop else { return stop }
        let current: Double = if case let .value(shown) = shown { shown } else { .infinity }
        return .value(detent.apply(value, from: current, range: maximum - minimum))
    }

    private func held(_ stop: FilledSliderTrack.Stop) -> Bool {
        guard let detent, case let .value(value) = stop else { return false }
        return abs(value - detent.value) < 1e-9
    }

    private func move(to stop: FilledSliderTrack.Stop) {
        editing = true
        let previous = shown
        guard stop != previous else { return }
        if held(stop) != held(previous) {
            if held(stop) { Haptic.detent() }
        } else if (stop == .end) != (previous == .end) {
            Haptic.detent()
        }
        dragged = stop
        if continuous { send(stop) }
    }

    private func finish(_ track: FilledSliderTrack) {
        editing = false
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { reach = nil }
        let previous = shown
        let landed = model.release(track: track, from: previous, flick: !held(previous))
        if landed != previous {
            dragged = landed
            if continuous { send(landed) }
        }
        if continuous { echo.letGo() } else if let dragged { send(dragged) }
    }

    /// A keyboard or VoiceOver step, which applies at once.
    private func commit(_ stop: FilledSliderTrack.Stop) {
        guard stop != shown else { return }
        dragged = stop
        send(stop)
        echo.letGo()
    }

    private func send(_ stop: FilledSliderTrack.Stop) {
        if continuous { echo.send(sent(stop)) }
        onChange(sent(stop))
    }

    /// Shows the source's value again.
    private func settle() {
        dragged = nil
        echo.settle()
    }

    private func sent(_ stop: FilledSliderTrack.Stop) -> Double {
        switch stop {
        case .end: endStop?.value ?? maximum
        case let .value(value): steps.stepped(value)
        }
    }
}
