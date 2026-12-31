import Foundation
import Observation

/// What the popup sliders share: a spring that carries what the pointer let go of, and a squash that follows its speed.
/// While the pointer drags, the spring jumps to it, except for a short glide after the first press or a transition.
@Observable @MainActor
final class SliderMotion {
    let spring: Spring
    let squash: Spring
    @ObservationIgnored private(set) var dragging = false
    /// Where the pointer last was, for projecting a flick from the finger rather than from a lagging spring.
    @ObservationIgnored private(set) var pointerX = 0.0
    @ObservationIgnored private var placed = false
    @ObservationIgnored private var rest = 0.0
    /// Set from a transition until the spring is near its target or `glideTime` passes: drag events retarget it instead of
    /// jumping to the pointer.
    @ObservationIgnored private var gliding = false
    @ObservationIgnored private var glideTimer: Int?
    private static let glideTime = 0.15
    @ObservationIgnored private var pointer: PointerVelocity
    @ObservationIgnored private let clock: SpringClock
    @ObservationIgnored private var idle: Int?
    @ObservationIgnored private var wall: (target: Double, rising: Bool)?
    /// Runs once when a flick first reaches the wall it was thrown at, with the spring's velocity there.
    @ObservationIgnored var onWall: ((Double) -> Void)?
    /// Runs after every step of the spring, also while the pointer drags it.
    @ObservationIgnored var onMove: (() -> Void)?

    init(epsilon: Double, clock: SpringClock) {
        self.clock = clock
        spring = Spring(0, role: .snap, epsilon: epsilon, clock: clock)
        squash = Spring(0, role: .press, epsilon: 0.002, clock: clock)
        pointer = PointerVelocity(clock: clock)
        spring.onUpdate = { [weak self] in self?.update() }
        spring.onSettle = { [weak self] in self?.settle() }
    }

    /// Where the thing rests when nothing drags it: the first call puts it there, later ones glide.
    func place(_ rest: Double, follows: Bool = false) {
        self.rest = rest
        if !placed {
            placed = true
            spring.jump(rest)
        } else if !dragging, spring.target != rest {
            spring.role = follows ? .follow : .snap
            spring.to(rest)
        }
    }

    /// A drag event: `target` is where the thing belongs for this pointer. It jumps there, unless this is the first
    /// event, which glides to a click, or a `transition` such as reaching the end stop: either glides until it's within a
    /// point of the target or `glideTime` passes.
    func drag(x: Double, target: Double, transition: Bool) {
        let starting = !dragging
        if starting {
            dragging = true
            wall = nil
            pointer.reset(x)
        } else {
            pointer.push(x)
        }
        pointerX = x
        if gliding, !starting, !transition, abs(spring.value - target) <= 1 { endGlide() }
        if starting || transition || gliding {
            if starting || transition || glideTimer == nil { startGlide() }
            spring.role = .quick
            spring.to(target)
        } else {
            spring.jump(target)
        }
        squash.to(squashAmount(pointer.value))
        clock.cancel(idle)
        idle = clock.after(0.07) { [weak self] in self?.squash.to(0) }
    }

    private func startGlide() {
        gliding = true
        clock.cancel(glideTimer)
        glideTimer = clock.after(Self.glideTime) { [weak self] in self?.endGlide() }
    }

    private func endGlide() {
        gliding = false
        clock.cancel(glideTimer)
        glideTimer = nil
        spring.role = .snap
    }

    /// The pointer lets go: returns its velocity in points per second.
    func end() -> Double {
        dragging = false
        endGlide()
        clock.cancel(idle)
        idle = nil
        squash.to(0)
        return pointer.value
    }

    /// A drag that was cancelled: the spring goes back to where the thing rests, even from a stretch past an end.
    func cancel() {
        _ = end()
        endGlide()
        spring.role = .snap
        spring.to(rest)
    }

    /// Carries on from the pointer's speed toward `target`, thunking when it reaches the wall it's `thrown` at.
    func fly(to target: Double, velocity: Double, thrown: Bool) {
        wall = thrown ? (target, velocity > 0) : nil
        spring.role = .snap
        spring.to(target, velocity: abs(velocity) > 30 ? velocity : nil)
    }

    /// 1 normally, 0 when motion is reduced.
    var travel: Double { clock.feel.travel }

    private func squashAmount(_ speed: Double) -> Double { min(abs(speed) / 4000, 0.18) * clock.feel.stretch }

    private func update() {
        onMove?()
        guard !dragging else { return }
        let amount = squashAmount(spring.velocity)
        if amount != squash.value { squash.jump(amount) }
        if let wall, wall.rising ? spring.value >= wall.target : spring.value <= wall.target {
            let speed = spring.velocity
            self.wall = nil
            Haptic.thunk(clock)
            onWall?(speed)
        }
    }

    private func settle() {
        endGlide()
        guard !dragging else { return }
        wall = nil
        if squash.value != 0 { squash.jump(0) }
    }
}
