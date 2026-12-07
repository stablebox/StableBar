import Observation
import SwiftUI

// MARK: - Geometry

/// Where a stepped slider's knob rests for each value and how a pointer maps onto the track. The knob's center stops
/// half a knob short of each end, as the native slider's does.
struct PopupStepTrack: Equatable {
    static let overdragLimit = 12.0

    let width: Double
    let steps: SliderSteps

    private var knob: Double { SliderSteps.knobWidth }
    private var travel: Double { max(width - knob, 1) }
    private var span: Double { steps.range.upperBound - steps.range.lowerBound }
    /// How many steps the range holds.
    private var count: Double { span / steps.step }
    /// The last step number, at most 2^52 so it converts to an `Int` however small the step; no track tells that many
    /// apart.
    private var lastIndex: Double { min((count + 1e-9).rounded(.down), 0x1p52) }

    func x(of value: Double) -> Double {
        guard span > 0 else { return knob / 2 }
        return knob / 2 + (min(max(value, steps.range.lowerBound), steps.range.upperBound) - steps.range.lowerBound) / span * travel
    }

    func x(ofStep index: Int) -> Double { x(of: steps.range.lowerBound + Double(index) * steps.step) }

    /// The step number under a pointer, which a dot is drawn for.
    func stepIndex(at x: Double) -> Int { Int(min(max(position(x).rounded(), 0), lastIndex)) }

    /// Where the knob is for a pointer at `x`: it lags the pointer near each step and catches up between them, and
    /// past an end it follows, for `drawn` to resist. Always a function of the pointer, so it needs no spring of its own.
    func magnet(_ x: Double) -> Double {
        guard span > 0 else { return self.x(of: steps.range.lowerBound) }
        let start = knob / 2, end = start + travel
        if x < start || x > end { return x }
        // Steps closer than a point pull toward nothing the eye can see, and so many can overflow the count.
        guard travel / count >= 1 else { return x }
        let p = position(x)
        let near = min(p.rounded(), count), d = p - near
        let pulled = min(near + (d < 0 ? -1 : 1) * 0.5 * pow(abs(d) * 2, 2.4), count)
        return start + pulled / count * travel
    }

    /// Where the knob is drawn for a knob at `center`: past either end, dragged or flung there, it gives with growing
    /// resistance up to a limit.
    func drawn(_ center: Double) -> Double {
        let start = knob / 2, end = start + travel
        if center < start { return start + rubberBand(center - start, limit: Self.overdragLimit) }
        if center > end { return end + rubberBand(center - end, limit: Self.overdragLimit) }
        return center
    }

    /// The step nearest a pointer at `x`.
    func value(at x: Double) -> Double {
        steps.stepped(steps.range.lowerBound + (x - knob / 2) / travel * span)
    }

    func value(after value: Double, forward: Bool) -> Double { steps.step(from: value, forward: forward) }

    private func position(_ x: Double) -> Double { (x - knob / 2) / travel * count }
}

/// The frames of a segmented control's segments, and the pill that moves between them.
struct SegmentGeometry: Equatable {
    static let overdragLimit = 10.0

    let frames: [CGRect]

    /// The pill on its way from segment `from` to `to`: its front edge, the one nearer `to`, has gone `lead` of the
    /// way and its back edge `trail` of it.
    func pill(from: Int, to: Int, progress lead: Double, trail: Double) -> CGRect {
        let a = frames[from], b = frames[to]
        func edge(_ x0: Double, _ x1: Double, _ t: Double) -> Double { x0 + (x1 - x0) * t }
        let forward = to >= from
        let minX = edge(a.minX, b.minX, forward ? trail : lead)
        let maxX = edge(a.maxX, b.maxX, forward ? lead : trail)
        return CGRect(x: minX, y: edge(a.minY, b.minY, lead), width: maxX - minX, height: edge(a.height, b.height, lead))
    }

    /// The pill dragged with its middle at `center`: it widens or narrows between neighbors and resists past the ends.
    func pill(centeredAt center: Double) -> CGRect {
        guard let first = frames.first, let last = frames.last else { return .zero }
        let low = first.midX, high = last.midX
        let held = min(max(center, low), high)
        var rect = first
        if frames.count > 1, let i = (0..<(frames.count - 1)).first(where: { held <= frames[$0 + 1].midX }) {
            let span = frames[i + 1].midX - frames[i].midX
            // Segments whose middles coincide, as before they're laid out, leave nothing to divide.
            let fraction = span > 0 ? min(max((held - frames[i].midX) / span, 0), 1) : 0
            rect = pill(from: i, to: i + 1, progress: fraction, trail: fraction)
        } else {
            rect = last
        }
        return rect.offsetBy(dx: rubberBand(center - held, limit: Self.overdragLimit), dy: 0)
    }

    func index(at x: Double) -> Int? { frames.firstIndex { $0.minX <= x && x < $0.maxX } }
}

// MARK: - Models

/// The knob of a stepped slider: it follows the pointer, carries a flick on to a step, and, while the user moves it,
/// pops each step's dot as it crosses it.
@Observable @MainActor
final class PhysicalStepModel {
    let motion: SliderMotion
    let lift: Spring
    let hover: Spring
    let pop: Spring
    /// The step whose dot popped last.
    private(set) var popIndex: Int?
    @ObservationIgnored var track = PopupStepTrack(width: 200, steps: SliderSteps(range: 0...1, step: 1))
    @ObservationIgnored private var index = 0
    @ObservationIgnored private var placed = false
    /// Whether the user moved the knob last, by a drag, the flight after it or a step, rather than a new value or
    /// track from outside.
    @ObservationIgnored private var driven = false
    @ObservationIgnored private let clock: SpringClock

    init(clock: SpringClock = .shared) {
        self.clock = clock
        motion = SliderMotion(epsilon: 0.05, clock: clock)
        lift = Spring(0, role: .press, epsilon: 0.002, clock: clock, fades: true)
        hover = Spring(0, role: .press, epsilon: 0.002, clock: clock, fades: true)
        pop = Spring(0, role: .press, epsilon: 0.002, clock: clock)
        motion.onMove = { [weak self] in self?.crossed() }
    }

    var knobX: Double { track.drawn(motion.spring.value) }

    func place(_ rest: Double) {
        if !placed {
            placed = true
            index = track.stepIndex(at: rest)
        }
        if rest != motion.spring.target { driven = false }
        motion.place(rest)
    }

    /// A step from the keyboard or VoiceOver, which moves the knob to `value` as the user's own change.
    func step(to value: Double) {
        driven = true
        motion.place(track.x(of: value))
    }

    func drag(x: Double) {
        driven = true
        if lift.target != 1 { lift.to(1) }
        motion.drag(x: x, target: track.magnet(x), transition: false)
    }

    /// Lets go: the knob lands on the step the pointer, with its speed carried on a little, is nearest.
    func release() -> Double {
        let velocity = motion.end()
        lift.to(0)
        let flick = abs(velocity) > 120 ? velocity * 0.1 : 0
        let landed = track.value(at: motion.pointerX + flick)
        motion.fly(to: track.x(of: landed), velocity: velocity, thrown: false)
        // The slider doesn't place a value it already showed while dragging, so a later cancel would return to the
        // value before this drag.
        motion.place(track.x(of: landed))
        return landed
    }

    /// The press was cancelled: the knob goes back quietly, since the way back isn't the user's change.
    func cancel() {
        driven = false
        motion.cancel()
        lift.to(0)
    }

    func setHovering(_ inside: Bool) {
        hover.to(inside ? 1 : 0)
    }

    /// A step past an end: the knob jolts and thunks.
    func bump(forward: Bool) {
        driven = true
        Haptic.thunk(clock)
        if !clock.feel.reduced { motion.spring.kick((forward ? 1 : -1) * 220) }
    }

    private func crossed() {
        let i = track.stepIndex(at: motion.spring.value)
        guard i != index else { return }
        index = i
        guard driven else { return }
        Haptic.detent(clock)
        popIndex = i
        if !clock.feel.reduced { pop.kick(9) }
    }
}

@Observable @MainActor
final class PhysicalCheckboxModel {
    let on: Spring
    let press: Spring
    let hover: Spring
    /// What the user chose, shown until a value arrives from outside.
    private(set) var chosen: Bool?

    init(on: Bool, clock: SpringClock = .shared) {
        self.on = Spring(on ? 1 : 0, role: .draw, epsilon: 0.002, clock: clock, fades: true)
        press = Spring(0, role: .press, epsilon: 0.002, clock: clock, fades: true)
        hover = Spring(0, role: .press, epsilon: 0.002, clock: clock, fades: true)
    }

    func shown(_ isOn: Bool) -> Bool { chosen ?? isOn }

    /// Flips what the box shows, and returns the new value to send.
    func toggle(from isOn: Bool) -> Bool {
        let next = !shown(isOn)
        chosen = next
        return next
    }

    /// A value from outside replaces the user's choice.
    func reset() { chosen = nil }

    /// How the box looks `on` of the way to checked: the fill grows and fades in and the tick draws on. With motion
    /// reduced, nothing grows or draws: the fill and the whole tick fade.
    nonisolated static func look(on: Double, feel: SpringFeel)
        -> (fillScale: Double, fillOpacity: Double, tick: Double, tickOpacity: Double) {
        let drawn = min(max(on, 0), 1), fade = min(max(on * 2, 0), 1)
        if feel.reduced { return (1, fade, 1, fade) }
        return (1 - 0.6 * (1 - drawn), fade, drawn, smoothstep(drawn / 0.15))
    }
}

/// The pill of a segmented control: its front edge leads and its back edge trails, and a drag carries it across the
/// segments.
@Observable @MainActor
final class PhysicalSegmentModel {
    let left: Spring
    let right: Spring
    let press: Spring
    private(set) var geometry = SegmentGeometry(frames: [])
    @ObservationIgnored private(set) var selected: Int
    @ObservationIgnored private(set) var dragging = false
    @ObservationIgnored private var down = false
    @ObservationIgnored private var downIndex: Int?
    @ObservationIgnored private var grab: Double?
    @ObservationIgnored private var start = 0.0
    @ObservationIgnored private var pointer: PointerVelocity
    @ObservationIgnored private let clock: SpringClock

    init(selected: Int, clock: SpringClock = .shared) {
        self.selected = selected
        self.clock = clock
        left = Spring(0, role: .snap, epsilon: 0.05, clock: clock)
        right = Spring(0, role: .snap, epsilon: 0.05, clock: clock)
        press = Spring(0, role: .press, epsilon: 0.002, clock: clock, fades: true)
        pointer = PointerVelocity(clock: clock)
    }

    /// The pill as drawn, or nil before the segments are measured.
    var pill: CGRect? {
        guard geometry.frames.indices.contains(selected) else { return nil }
        let frame = geometry.frames[selected]
        return CGRect(x: left.value, y: frame.minY, width: right.value - left.value, height: frame.height)
    }

    func measured(_ geometry: SegmentGeometry) {
        guard geometry != self.geometry, geometry.frames.indices.contains(selected) else { return }
        self.geometry = geometry
        guard !dragging else { return }
        left.jump(geometry.frames[selected].minX)
        right.jump(geometry.frames[selected].maxX)
    }

    /// The first measurement places the pill on `selecting` at once, with no glide or haptic from where it was before.
    func measured(_ geometry: SegmentGeometry, selecting index: Int) {
        if self.geometry.frames.isEmpty, geometry.frames.indices.contains(index) { selected = index }
        measured(geometry)
    }

    func begin(_ x: Double) {
        down = true
        start = x
        downIndex = geometry.index(at: x)
        grab = nil
        if downIndex == selected, let pill {
            press.to(1)
            grab = x - pill.midX
        }
        pointer.reset(x)
    }

    func move(_ x: Double) {
        guard down, let grab, !geometry.frames.isEmpty else { return }
        if !dragging, abs(x - start) <= 3 { return }
        dragging = true
        pointer.push(x)
        let rect = geometry.pill(centeredAt: x - grab)
        left.jump(rect.minX)
        right.jump(rect.maxX)
    }

    /// The segment chosen, if any.
    func end() -> Int? {
        guard down else { return nil }
        down = false
        press.to(0)
        if dragging {
            dragging = false
            let center = ((pill?.midX) ?? 0) + pointer.value * 0.1
            let best = geometry.frames.indices.min { abs(geometry.frames[$0].midX - center) < abs(geometry.frames[$1].midX - center) }
            let chosen = best ?? selected
            select(chosen, fromDrag: true)
            return chosen
        }
        guard let downIndex else { return nil }
        select(downIndex)
        return downIndex
    }

    /// The press was cancelled: the pill goes back to its segment.
    func cancel() {
        guard down else { return }
        down = false
        dragging = false
        press.to(0)
        select(selected, fromDrag: true)
    }

    /// `haptic` ticks when the segment changes, for a change the user made.
    func select(_ i: Int, fromDrag: Bool = false, haptic: Bool = true) {
        let changed = i != selected
        selected = i
        guard geometry.frames.indices.contains(i), let pill else { return }
        let toRight = geometry.frames[i].midX > pill.midX
        left.role = fromDrag ? .snap : toRight ? .trail : .lead
        right.role = fromDrag ? .snap : toRight ? .lead : .trail
        left.to(geometry.frames[i].minX)
        right.to(geometry.frames[i].maxX)
        if changed, haptic { Haptic.detent(clock) }
    }
}

// MARK: - Press

/// Follows a press: `began` on the first change, `changed` after, and `ended` with whether it ended within 6 points of
/// the view and whether the system cancelled it.
private struct PhysicalPress: ViewModifier {
    let began: @MainActor (CGPoint) -> Void
    var changed: @MainActor (CGPoint) -> Void = { _ in }
    let ended: @MainActor (CGPoint, _ inside: Bool, _ cancelled: Bool) -> Void
    @State private var down = false
    @State private var size = CGSize.zero
    @State private var last = CGPoint.zero
    @GestureState private var active = false

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .gesture(DragGesture(minimumDistance: 0)
                .updating($active) { _, state, _ in state = true }
                .onChanged { drag in
                    last = drag.location
                    if down {
                        changed(drag.location)
                    } else {
                        down = true
                        began(drag.startLocation)
                        if drag.location != drag.startLocation { changed(drag.location) }
                    }
                }
                .onEnded { drag in finish(drag.location, cancelled: false) })
            // Whether `onEnded` ran before this change is up to SwiftUI, so decide on the next turn: a press still down
            // by then was cancelled.
            .onChange(of: active) { _, on in
                guard !on else { return }
                Task { @MainActor in finish(last, cancelled: true) }
            }
    }

    private func finish(_ point: CGPoint, cancelled: Bool) {
        guard down else { return }
        down = false
        ended(point, CGRect(origin: .zero, size: size).insetBy(dx: -6, dy: -6).contains(point), cancelled)
    }
}

private extension View {
    func physicalPress(began: @escaping @MainActor (CGPoint) -> Void,
                       changed: @escaping @MainActor (CGPoint) -> Void = { _ in },
                       ended: @escaping @MainActor (CGPoint, Bool, Bool) -> Void) -> some View {
        modifier(PhysicalPress(began: began, changed: changed, ended: ended))
    }
}

private extension WidgetAppearance {
    /// A control's outline: the theme's border at Increase Contrast, otherwise a faint line in the text color.
    func outline(_ contrast: ColorSchemeContrast, faint: Double = 0.35) -> Color {
        contrast == .increased ? foreground : foreground.opacity(faint)
    }
}

private struct CheckShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = rect.width / 20
        var path = Path()
        path.move(to: CGPoint(x: 5 * s, y: 10.4 * s))
        path.addLine(to: CGPoint(x: 8.1 * s, y: 13.5 * s))
        path.addLine(to: CGPoint(x: 15 * s, y: 6.6 * s))
        return path.offsetBy(dx: rect.minX, dy: rect.minY)
    }
}

// MARK: - Stepped slider

/// A popup slider that moves in steps: its knob is pulled toward the nearest step, ticks and pops each dot it crosses,
/// and grows under the pointer. It sends its value when the drag ends, and at once for a key or VoiceOver step.
struct PhysicalSteppedSlider: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let appearance: WidgetAppearance
    var onEditingChanged: (Bool) -> Void = { _ in }
    let onChange: (Double) -> Void
    @State private var local: Double?
    @State private var editing = false
    @State private var startValue = 0.0
    @State private var labelWidth = 0.0
    @State private var model = PhysicalStepModel()
    @Environment(\.colorSchemeContrast) private var contrast

    private static let spacing = 8.0

    private var steps: SliderSteps { SliderSteps(range: range, step: step) }
    private var shown: Double { local ?? steps.stepped(value) }

    var body: some View {
        HStack(spacing: Self.spacing) {
            Text(title).onGeometryChange(for: Double.self) { $0.size.width } action: { labelWidth = $0 }
            GeometryReader { geometry in
                let track = PopupStepTrack(width: geometry.size.width, steps: steps)
                trackView(track, width: geometry.size.width)
                    .contentShape(Rectangle())
                    .physicalPress(began: { drag(to: $0.x, track) }, changed: { drag(to: $0.x, track) },
                                   ended: { _, _, cancelled in release(track, cancelled: cancelled) })
                    .onChange(of: track.x(of: shown), initial: true) { _, rest in
                        model.track = track
                        if !editing { model.place(rest) }
                    }
                    .onChange(of: geometry.size.width) { model.track = track }
            }
            .frame(height: 20)
        }
        .onHover { model.setHovering($0) }
        .focusable(interactions: .activate)
        .modifier(FocusRing {
            GeometryReader { proxy in
                FocusRingShape(shape: Circle())
                    .frame(width: 20, height: 20)
                    .position(x: labelWidth + Self.spacing + model.knobX, y: proxy.size.height / 2)
            }
        })
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            move(forward: press.key == .rightArrow || press.key == .upArrow)
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(shown.formatted())
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: move(forward: true)
            case .decrement: move(forward: false)
            @unknown default: break
            }
        }
        .onChange(of: value) { if !editing { local = nil } }
        .preference(key: ControlEditingPreference.self, value: editing)
    }

    private func trackView(_ track: PopupStepTrack, width: Double) -> some View {
        let x = model.knobX
        let grow = model.motion.travel
        let lift = model.lift.value, hover = model.hover.value
        let stretch = model.motion.squash.value
        let size = 1 + (0.16 * lift + 0.06 * hover) * grow
        return ZStack(alignment: .topLeading) {
            Capsule().fill(appearance.foreground.opacity(0.15)).frame(width: width, height: 4).offset(y: 8)
            Capsule().fill(appearance.accent).frame(width: min(max(x, 0), width), height: 4).offset(y: 8)
            if steps.ticksFit(width: width) {
                ForEach(0...track.stepIndexCount, id: \.self) { i in
                    let on = track.x(ofStep: i) <= x + 0.5
                    let popped = model.popIndex == i ? 1 + 2.2 * model.pop.value * grow : 1
                    Circle()
                        .fill(on ? appearance.accentText.opacity(0.8) : appearance.foreground.opacity(0.3))
                        .frame(width: 4, height: 4)
                        .scaleEffect(popped)
                        .offset(x: track.x(ofStep: i) - 2, y: 8)
                }
            }
            ZStack {
                Circle().fill(.black.opacity(0.5)).padding(3).blur(radius: 3.5)
                    .scaleEffect(x: 1 + stretch, y: 1)
                    .offset(y: 1 + 3 * lift * grow)
                    .opacity(0.3 + 0.25 * lift)
                Circle().fill(appearance.accentText)
                    .overlay(Circle().pixelBorder(appearance.outline(contrast, faint: 0.2 + 0.25 * hover)))
                    .scaleEffect(x: (1 + stretch) * size, y: (1 - stretch * 0.5) * size)
            }
            .frame(width: 20, height: 20)
            .offset(x: x - 10, y: 0)
        }
        .frame(width: width, height: 20, alignment: .topLeading)
    }

    private func drag(to x: Double, _ track: PopupStepTrack) {
        model.track = track
        if !editing {
            editing = true
            startValue = shown
            onEditingChanged(true)
        }
        local = track.value(at: x)
        model.drag(x: x)
    }

    private func release(_ track: PopupStepTrack, cancelled: Bool) {
        guard editing else { return }
        editing = false
        defer { onEditingChanged(false) }
        guard !cancelled else {
            local = startValue
            model.cancel()
            return
        }
        let landed = model.release()
        local = landed
        if landed != startValue { onChange(landed) }
    }

    /// One step, sent as an edit of its own, as a drag is.
    private func move(forward: Bool) {
        let next = steps.step(from: shown, forward: forward)
        guard next != shown else {
            model.bump(forward: forward)
            return
        }
        onEditingChanged(true)
        local = next
        model.step(to: next)
        onChange(next)
        onEditingChanged(false)
    }
}

private extension PopupStepTrack {
    /// The last step number.
    var stepIndexCount: Int { stepIndex(at: x(of: steps.range.upperBound)) }
}

// MARK: - Checkbox

/// A checkbox that squashes under the pointer and draws its tick on. It toggles when the pointer is released on it, or
/// for Space.
struct PhysicalCheckbox: View {
    let title: String
    let isOn: Bool
    let appearance: WidgetAppearance
    let onChange: (Bool) -> Void
    @State private var model: PhysicalCheckboxModel
    @Environment(\.colorSchemeContrast) private var contrast

    init(title: String, isOn: Bool, appearance: WidgetAppearance, onChange: @escaping (Bool) -> Void) {
        self.title = title
        self.isOn = isOn
        self.appearance = appearance
        self.onChange = onChange
        _model = State(initialValue: PhysicalCheckboxModel(on: isOn))
    }

    private var shown: Bool { model.shown(isOn) }

    var body: some View {
        let feel = SpringClock.shared.feel
        let look = PhysicalCheckboxModel.look(on: model.on.value, feel: feel)
        let squash = PressSink.look(amount: model.press.value, depth: 0.14, feel: feel)
        HStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous).pixelBorder(appearance.outline(contrast, faint: 0.5), width: 1.5)
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(appearance.accent)
                    .scaleEffect(look.fillScale)
                    .opacity(look.fillOpacity)
                CheckShape().trim(from: 0, to: look.tick)
                    .stroke(appearance.accentText, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                    .opacity(look.tickOpacity)
            }
            .frame(width: 18, height: 18)
            .scaleEffect(squash.scale)
            .opacity(squash.opacity)
            // Laid out as tall as the text, so the row is as tall as the native checkbox's; the box overhangs it a little.
            .padding(.vertical, -1)
            Text(title)
        }
        .background {
            RoundedRectangle(cornerRadius: 6).fill(appearance.hoverBackground).padding(.horizontal, -4).padding(.vertical, -2)
                .opacity(model.hover.value)
        }
        .contentShape(Rectangle())
        .onHover { model.hover.to($0 ? 1 : 0) }
        .physicalPress(began: { _ in model.press.to(1) }, ended: { _, inside, cancelled in
            model.press.to(0)
            if inside, !cancelled { toggle() }
        })
        .focusable(interactions: .activate)
        .modifier(FocusRing {
            // The box is a square as tall as the row at its leading edge.
            FocusRingShape(shape: RoundedRectangle(cornerRadius: 8)).aspectRatio(1, contentMode: .fit).frame(maxWidth: .infinity, alignment: .leading)
        })
        .onKeyPress(.space) {
            toggle()
            return .handled
        }
        .onChange(of: shown, initial: true) { _, on in model.on.to(on ? 1 : 0) }
        .onChange(of: isOn) { model.reset() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(shown ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
        .accessibilityAction { toggle() }
    }

    private func toggle() { onChange(model.toggle(from: isOn)) }
}

// MARK: - Segmented

/// A segmented control whose pill stretches toward the segment it goes to, and can be dragged across the segments.
/// Arrow keys move one segment.
struct PhysicalSegmented: View {
    let title: String
    let options: [PopupControlOption]
    let selection: String
    let appearance: WidgetAppearance
    let onChange: (String) -> Void
    @State private var local: String?
    @State private var model: PhysicalSegmentModel
    @State private var frames: [Int: CGRect] = [:]
    @Environment(\.colorSchemeContrast) private var contrast

    init(title: String, options: [PopupControlOption], selection: String, appearance: WidgetAppearance,
         onChange: @escaping (String) -> Void) {
        self.title = title
        self.options = options
        self.selection = selection
        self.appearance = appearance
        self.onChange = onChange
        _model = State(initialValue: PhysicalSegmentModel(selected: options.firstIndex { $0.value == selection } ?? 0))
    }

    private var shown: String { local ?? selection }
    private var index: Int { options.firstIndex { $0.value == shown } ?? 0 }
    private var radius: Double { min(appearance.cornerRadius, 9) }

    var body: some View {
        LabeledContent {
            control
        } label: {
            Text(title).accessibilityHidden(true)
        }
        .onChange(of: selection) { local = nil }
    }

    private var control: some View {
        let press = PressSink.look(amount: model.press.value, depth: 0.05, feel: SpringClock.shared.feel)
        return labels(appearance.foreground.opacity(0.75), measuring: true)
            .background(alignment: .topLeading) { pill(scale: press.scale, color: appearance.accent).opacity(press.opacity) }
            .overlay { labels(appearance.accentText, measuring: false).mask(alignment: .topLeading) { pill(scale: press.scale, color: .black) } }
            .background(RoundedRectangle(cornerRadius: radius).fill(appearance.foreground.opacity(0.1)))
            .overlay { if contrast == .increased { RoundedRectangle(cornerRadius: radius).pixelBorder(appearance.foreground) } }
            .coordinateSpace(.named("segments"))
            .contentShape(Rectangle())
            .physicalPress(began: { model.begin($0.x) }, changed: { model.move($0.x) }, ended: { _, _, cancelled in
                if cancelled { model.cancel() } else if let i = model.end() { send(i) }
            })
            .focusable(interactions: .activate)
            .modifier(FocusRing { FocusRingShape(shape: RoundedRectangle(cornerRadius: radius + 2)) })
            .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                choose(index + (press.key == .rightArrow ? 1 : -1))
                return .handled
            }
            .onChange(of: index) { _, i in if i != model.selected { model.select(i, haptic: false) } }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(title)
    }

    private func labels(_ color: Color, measuring: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { i, option in
                Text(option.title)
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("segments")) } action: { frame in
                        guard measuring else { return }
                        frames[i] = frame
                        if frames.count == options.count { model.measured(SegmentGeometry(frames: options.indices.compactMap { frames[$0] })) }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(option.title)
                    .accessibilityAddTraits(i == index ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { choose(i) }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(!measuring)
    }

    @ViewBuilder
    private func pill(scale: Double, color: Color) -> some View {
        if let rect = model.pill {
            RoundedRectangle(cornerRadius: max(radius - 2, 0))
                .fill(color)
                .frame(width: max(rect.width - 4, 0), height: max(rect.height - 4, 0))
                .scaleEffect(scale)
                .offset(x: rect.minX + 2, y: rect.minY + 2)
        }
    }

    private func choose(_ i: Int) {
        guard options.indices.contains(i) else { return }
        model.select(i)
        send(i)
    }

    private func send(_ i: Int) {
        guard options[i].value != shown else { return }
        local = options[i].value
        onChange(options[i].value)
    }
}

// MARK: - Buttons and rows

/// How far a pressed button has sunk, on a spring that carries on from where it is when the press lets go. It's a
/// fade, so with motion reduced the press still shows, as a dim.
@Observable @MainActor
final class PressSink {
    let spring: Spring
    @ObservationIgnored private let clock: SpringClock

    init(clock: SpringClock = .shared) {
        self.clock = clock
        spring = Spring(0, role: .press, epsilon: 0.002, clock: clock, fades: true)
    }

    var amount: Double { spring.value }

    func set(pressed: Bool) { spring.to(pressed ? 1 : 0) }

    /// How the control looks now, for a sink of `depth`.
    func look(depth: Double) -> (scale: Double, opacity: Double) { Self.look(amount: amount, depth: depth, feel: clock.feel) }

    /// A control `amount` of the way down sinks by `depth` of its size, or, with motion reduced, dims instead.
    nonisolated static func look(amount: Double, depth: Double, feel: SpringFeel) -> (scale: Double, opacity: Double) {
        (1 - depth * amount * feel.travel, 1 - 0.3 * amount * (1 - feel.travel))
    }
}

/// A button that sinks while pressed and springs back with the overshoot the motion setting gives it.
struct PressButtonStyle: ButtonStyle {
    var depth = 0.04

    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        PressSinking(configuration: configuration, depth: depth)
    }
}

private struct PressSinking: View {
    let configuration: ButtonStyleConfiguration
    let depth: Double
    @State private var sink = PressSink()
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let look = sink.look(depth: depth)
        configuration.label
            .opacity((isEnabled ? 1 : 0.5) * look.opacity)
            .scaleEffect(look.scale)
            .onChange(of: configuration.isPressed) { _, down in sink.set(pressed: down && isEnabled) }
    }
}

/// The fade of a hover fill: quick in, slower out. A fade, so it stays under Reduce Motion.
enum HoverFillFade {
    static func duration(hovering: Bool) -> Double { hovering ? 0.08 : 0.15 }
}

private struct HoverFill<Fill: ShapeStyle, FillShape: Shape>: ViewModifier {
    let fill: Fill
    let shape: FillShape
    let enabled: Bool
    @State private var hovering = false

    func body(content: Content) -> some View {
        let shown = hovering && enabled
        content
            .background { shape.fill(fill).opacity(shown ? 1 : 0).animation(.easeOut(duration: HoverFillFade.duration(hovering: shown)), value: shown) }
            .onHover { hovering = $0 }
    }
}

/// A row that sinks while pressed and runs `action` when the pointer lets go on it.
private struct PressRow: ViewModifier {
    let depth: Double
    let action: () -> Void
    @State private var sink = PressSink()
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        let look = sink.look(depth: depth)
        content
            .scaleEffect(look.scale)
            .opacity(look.opacity)
            .physicalPress(began: { _ in if isEnabled { sink.set(pressed: true) } }, ended: { _, inside, cancelled in
                sink.set(pressed: false)
                if isEnabled, inside, !cancelled { action() }
            })
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}

extension View {
    /// A background that fades in under the pointer, in the shape given.
    func hoverFill<Fill: ShapeStyle, FillShape: Shape>(_ fill: Fill, in shape: FillShape, enabled: Bool = true) -> some View {
        modifier(HoverFill(fill: fill, shape: shape, enabled: enabled))
    }

    /// Fades what a hover state draws in and out, quicker in than out.
    func hoverFade(_ hovering: Bool) -> some View {
        animation(.easeOut(duration: HoverFillFade.duration(hovering: hovering)), value: hovering)
    }

    /// Sinks while pressed and runs `action` on release over the view, for a row that isn't a `Button`.
    func pressableRow(depth: Double = 0.02, action: @escaping () -> Void) -> some View {
        modifier(PressRow(depth: depth, action: action))
    }
}
