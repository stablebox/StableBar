import AppKit
import Observation
import QuartzCore

/// Resistance past an edge: grows ever slower toward `limit`, like stretching rubber.
func rubberBand(_ overshoot: Double, limit: Double, coefficient: Double = 0.55) -> Double {
    overshoot == 0 ? 0 : (overshoot > 0 ? 1 : -1) * (1 - 1 / (abs(overshoot) * coefficient / limit + 1)) * limit
}

func smoothstep(_ x: Double) -> Double {
    let t = min(1, max(0, x))
    return t * t * (3 - 2 * t)
}

/// What a spring is for. Each role scales the feel's response and damping.
enum SpringRole: Hashable {
    case snap, press, morph, lead, trail, draw, roll, quick, close, shake, twang, follow
    case liquidLead, liquidTrail, liquidDrop, liquidRetract

    /// `response` multiplies the feel's response, `damping` adds to its damping, `fixedDamping` replaces it.
    fileprivate var scale: (response: Double, damping: Double, fixedDamping: Double?) {
        switch self {
        case .snap: (1, 0, nil)
        case .press: (0.55, 0.12, nil)
        case .morph: (1.1, 0.06, nil)
        case .lead: (0.72, 0.1, nil)
        case .trail: (1.3, 0, nil)
        case .draw: (0.9, 0.18, nil)
        case .roll: (0.55, 0, 0.86)
        case .quick: (0.3, 0, 1)
        case .close: (0.65, 0, 1)
        case .shake: (0.45, 0, 0.2)
        case .twang: (0.28, 0, 0.09)
        case .follow: (1, 0, 1)
        case .liquidLead, .liquidTrail, .liquidDrop, .liquidRetract: (1, 0, nil)
        }
    }

    /// The response and damping of a role that moves the same whatever the bar's motion: the flow surface's, whose
    /// glass should always wobble a little as it settles.
    fileprivate var fixed: (response: Double, damping: Double)? {
        switch self {
        case .liquidLead: (0.3, 0.8)
        case .liquidTrail: (0.44, 0.72)
        case .liquidDrop: (0.4, 0.66)
        case .liquidRetract: (0.3, 0.92)
        default: nil
        }
    }
}

/// How springs move: the `response` and damping fraction of a SwiftUI `.spring`, and how far fast motion stretches shapes.
struct SpringFeel: Equatable {
    var response: Double
    var damping: Double
    var stretch: Double
    var reduced: Bool

    static func of(_ motion: BarMotion, reduceMotion: Bool) -> SpringFeel {
        if reduceMotion { return reducedFeel }
        switch motion {
        case .none: return reducedFeel
        case .subtle: return SpringFeel(response: 0.26, damping: 0.86, stretch: 0.55, reduced: false)
        case .smooth: return SpringFeel(response: 0.34, damping: 0.64, stretch: 1, reduced: false)
        case .snappy: return SpringFeel(response: 0.26, damping: 0.72, stretch: 0.8, reduced: false)
        case .bouncy: return SpringFeel(response: 0.40, damping: 0.52, stretch: 1.2, reduced: false)
        }
    }

    private static let reducedFeel = SpringFeel(response: 0.2, damping: 1, stretch: 0, reduced: true)

    /// 1 normally, 0 when motion is reduced: multiplies travel, tilt and blur.
    var travel: Double { reduced ? 0 : 1 }

    /// Stiffness and damping for a unit mass.
    func constants(for role: SpringRole) -> (stiffness: Double, damping: Double) {
        let response: Double, zeta: Double
        if role == .follow {
            response = reduced ? 0.06 : 0.05 + self.response * 0.1
            zeta = 1
        } else if let fixed = role.fixed {
            response = reduced ? self.response : fixed.response
            zeta = reduced ? 1 : fixed.damping
        } else if reduced {
            response = role == .quick ? 0.1 : self.response
            zeta = 1
        } else {
            let scale = role.scale
            response = self.response * scale.response
            zeta = scale.fixedDamping ?? min(1, damping + scale.damping)
        }
        let omega = 2 * Double.pi / response
        return (omega * omega, 2 * zeta * omega)
    }
}

/// Steps every moving spring once per display frame and runs delayed work on the same clock.
/// The display link exists only while something is pending.
@MainActor
final class SpringClock: NSObject {
    static let shared = SpringClock(manual: false)

    var motion: BarMotion = .smooth
    private var storedReduceMotion: Bool?
    /// The Mac's own setting, or off on a manual clock, until something sets it.
    var reduceMotion: Bool {
        get { storedReduceMotion ?? (!manual && NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) }
        set { storedReduceMotion = newValue }
    }
    var feel: SpringFeel { .of(motion, reduceMotion: reduceMotion) }
    /// Set while StableBar draws scenes offscreen: every spring jumps to its target, fades too, since a still image
    /// can't show motion and a spring caught moving would look like its resting state.
    var drawsStills = false

    private let manual: Bool
    private var springs: [ObjectIdentifier: Spring] = [:]
    private var tasks: [Int: @MainActor (Double) -> Bool] = [:]
    private var timers: [Int: (at: Double, run: @MainActor () -> Void)] = [:]
    private var frameUpdates: [ObjectIdentifier: @MainActor () -> Void] = [:]
    private var stepping = false
    private var nextID = 0
    private var time: Double = 0
    private var manualNow: Double = 1000
    /// A screen's display link stops for good once its screen goes away, so each motion starts a link on the screen
    /// there is then.
    private(set) var link: CADisplayLink?
    private var last: CFTimeInterval = 0

    /// A manual clock moves only on `advance`, so a test draws frames at exact moments.
    init(manual: Bool) {
        self.manual = manual
        super.init()
        guard !manual else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    /// Wall-clock time, for pointer speeds and holds.
    var now: Double { manual ? manualNow : CACurrentMediaTime() }

    private var pending: Bool { !(springs.isEmpty && tasks.isEmpty && timers.isEmpty) }

    var isRunning: Bool { manual ? pending : link != nil }

    fileprivate func isActive(_ spring: Spring) -> Bool { springs[ObjectIdentifier(spring)] != nil }
    fileprivate func add(_ spring: Spring) { springs[ObjectIdentifier(spring)] = spring; wake() }
    fileprivate func remove(_ spring: Spring) { springs[ObjectIdentifier(spring)] = nil }

    /// Runs `step` every frame with the frame's duration until it returns false.
    func task(_ step: @escaping @MainActor (Double) -> Bool) { nextID += 1; tasks[nextID] = step; wake() }

    @discardableResult
    func after(_ seconds: Double, _ run: @escaping @MainActor () -> Void) -> Int {
        nextID += 1
        timers[nextID] = (time + seconds, run)
        wake()
        return nextID
    }

    func cancel(_ id: Int?) { if let id { timers[id] = nil } }

    /// The haptics a manual clock was asked to play, which it keeps instead, so a test can tell which played.
    private(set) var played: [NSHapticFeedbackManager.FeedbackPattern] = []
    /// Plays a sound with each haptic, with `bar.sounds`, for a mouse or a trackpad that doesn't tick.
    var sounds: (any ControlSoundPlaying)?

    func play(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        sounds?.play(pattern)
        if manual {
            played.append(pattern)
        } else {
            NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
        }
    }

    /// Runs `update` once this frame's springs have all moved, however often `owner` asks during the frame; between
    /// frames, at once.
    func afterSprings(of owner: AnyObject, _ update: @escaping @MainActor () -> Void) {
        guard stepping else { return update() }
        frameUpdates[ObjectIdentifier(owner)] = update
    }

    private func wake() {
        guard !manual, link == nil, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        last = CACurrentMediaTime()
        let link = screen.displayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private func sleep() {
        link?.invalidate()
        link = nil
    }

    /// Moves what's pending onto a link of the screens there are now; with no screen, it waits for one.
    @objc func screensChanged() {
        sleep()
        if pending { wake() }
    }

    @objc private func frame(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        step(now - last)
        last = now
        if !pending { sleep() }
    }

    /// Moves a manual clock forward in 1/60 s frames.
    func advance(_ seconds: Double) {
        precondition(manual, "Only a manual clock is advanced by hand.")
        var left = seconds
        while left > 0.0001 {
            let dt = min(left, 1.0 / 60)
            manualNow += dt
            step(dt)
            left -= dt
        }
    }

    private func step(_ elapsed: Double) {
        let dt = min(max(elapsed, 0), 1.0 / 24)
        time += dt
        stepping = true
        for (id, timer) in timers.sorted(by: { $0.value.at < $1.value.at }) where timer.at <= time {
            guard timers[id] != nil else { continue }
            timers[id] = nil
            timer.run()
        }
        for (id, task) in tasks where !task(dt) { tasks[id] = nil }
        let feel = self.feel
        var constants: [SpringRole: (stiffness: Double, damping: Double)] = [:]
        let substeps = max(1, Int((dt * 600).rounded(.up))), h = dt / Double(substeps)
        var settled: [Spring] = []
        for (id, spring) in springs where springs[id] === spring {
            var x = spring.value, v = spring.velocity
            // Motion reduced while a spring moves puts it on its target, as `to` would have.
            let jumps = spring.jumps(feel)
            if !jumps {
                let p = constants[spring.role] ?? feel.constants(for: spring.role)
                constants[spring.role] = p
                for _ in 0..<substeps {
                    v += (-p.stiffness * (x - spring.target) - p.damping * v) * h
                    x += v * h
                }
            }
            // A value that isn't finite never comes within epsilon, so it would keep the clock running.
            if jumps || !x.isFinite || !v.isFinite || abs(x - spring.target) < spring.epsilon && abs(v) < spring.epsilon * 10 {
                x = spring.target
                v = 0
                springs[id] = nil
                settled.append(spring)
            }
            spring.set(x, v)
            spring.onUpdate?()
        }
        stepping = false
        let updates = frameUpdates
        frameUpdates = [:]
        for update in updates.values { update() }
        for spring in settled { spring.onSettle?() }
    }
}

/// A value that moves toward its target like a mass on a spring, keeping its speed when the target changes.
@Observable @MainActor
final class Spring {
    private(set) var value: Double
    private(set) var velocity: Double = 0
    @ObservationIgnored private(set) var target: Double
    @ObservationIgnored var role: SpringRole
    @ObservationIgnored let epsilon: Double
    @ObservationIgnored private let clock: SpringClock
    /// A fade keeps moving when motion is reduced, on critically damped constants, so an opacity change still reads.
    @ObservationIgnored private let fades: Bool
    /// Runs after each step, for logic that reacts to where the spring is, such as crossing a detent.
    @ObservationIgnored var onUpdate: (() -> Void)?
    @ObservationIgnored var onSettle: (() -> Void)?

    init(_ value: Double = 0, role: SpringRole = .snap, epsilon: Double = 0.001, clock: SpringClock = .shared,
         fades: Bool = false) {
        self.value = value
        target = value
        self.role = role
        self.epsilon = epsilon
        self.clock = clock
        self.fades = fades
    }

    var isMoving: Bool { clock.isActive(self) }

    /// The lowest and highest values this spring will pass through from here until it settles.
    var reach: (low: Double, high: Double) {
        var x = value, v = velocity, low = min(x, target), high = max(x, target)
        guard isMoving else { return (low, high) }
        let p = clock.feel.constants(for: role), h = 1.0 / 600
        for _ in 0..<6000 {
            v += (-p.stiffness * (x - target) - p.damping * v) * h
            x += v * h
            guard x.isFinite, v.isFinite else { break }
            low = min(low, x)
            high = max(high, x)
            if abs(x - target) < epsilon && abs(v) < epsilon * 10 { break }
        }
        return (low, high)
    }

    /// A target or speed that isn't finite is ignored.
    func to(_ target: Double, velocity: Double? = nil) {
        guard target.isFinite else { return }
        let velocity = velocity.flatMap { $0.isFinite ? $0 : nil }
        if jumps(clock.feel) {
            jump(target)
            onSettle?()
            return
        }
        self.target = target
        if let velocity { self.velocity = velocity }
        clock.add(self)
    }

    /// Whether the spring goes straight to its target rather than moving there.
    fileprivate func jumps(_ feel: SpringFeel) -> Bool { clock.drawsStills || feel.reduced && !fades }

    func jump(_ value: Double) {
        guard value.isFinite else { return }
        self.value = value
        target = value
        velocity = 0
        clock.remove(self)
        onUpdate?()
    }

    /// Moves the value along with its target, so a spring under way goes on as it was.
    func shift(by offset: Double) {
        value += offset
        target += offset
        onUpdate?()
    }

    func kick(_ velocity: Double) {
        guard velocity.isFinite, !clock.drawsStills else { return }
        self.velocity += velocity
        clock.add(self)
    }

    fileprivate func set(_ value: Double, _ velocity: Double) {
        if value != self.value { self.value = value }
        if velocity != self.velocity { self.velocity = velocity }
    }
}

/// Pointer speed in units per second, from the last 80 ms of samples.
@MainActor
struct PointerVelocity {
    private var samples: [(t: Double, x: Double)] = []
    private let clock: SpringClock
    private static let window = 0.08

    init(clock: SpringClock = .shared) { self.clock = clock }

    mutating func reset(_ x: Double) { samples = [(clock.now, x)] }

    mutating func push(_ x: Double) {
        let t = clock.now
        samples.append((t, x))
        while samples.count > 2, t - samples[0].t > Self.window { samples.removeFirst() }
    }

    var value: Double {
        guard let a = samples.first, let b = samples.last, clock.now - b.t <= 0.06 else { return 0 }
        // A sample older than the window is the last one before a pause: the pointer stayed there until the window
        // began, so the pause doesn't count.
        let dt = b.t - max(a.t, b.t - Self.window)
        return dt > 0.008 ? (b.x - a.x) / dt : 0
    }
}

/// Force Touch trackpad feedback, played through a spring clock.
@MainActor
enum Haptic {
    static func detent(_ clock: SpringClock = .shared) { clock.play(.alignment) }
    static func thunk(_ clock: SpringClock = .shared) { clock.play(.levelChange) }
    static func pop(_ clock: SpringClock = .shared) { clock.play(.generic) }
}

/// Four springs for the four edges of a frame that grows out of one rectangle into another.
@Observable @MainActor
final class EdgeFrame {
    private let edges: [Spring]
    @ObservationIgnored private let clock: SpringClock
    /// Runs once a frame while the frame moves, after all four edges have moved, and once when it jumps.
    @ObservationIgnored var onUpdate: (() -> Void)?
    @ObservationIgnored var onSettle: (() -> Void)?
    @ObservationIgnored private var pending = false
    @ObservationIgnored private var changing = false
    @ObservationIgnored private var movedWhileChanging = false

    init(clock: SpringClock = .shared) {
        self.clock = clock
        edges = (0..<4).map { _ in Spring(0, role: .morph, epsilon: 0.1, clock: clock) }
        for edge in edges {
            edge.onUpdate = { [weak self] in self?.edgeMoved() }
            edge.onSettle = { [weak self] in self?.settleIfIdle() }
        }
    }

    var rect: CGRect {
        let left = edges[0].value, top = edges[1].value
        return CGRect(x: left, y: top, width: max(0, edges[2].value - left), height: max(0, edges[3].value - top))
    }

    var isMoving: Bool { edges.contains(where: \.isMoving) }

    /// Everywhere the frame goes from where it is until it settles, unless it's sent elsewhere: each edge is stepped
    /// ahead from its speed as the clock steps it.
    var reach: CGRect {
        let spans = edges.map(\.reach)
        return CGRect(x: spans[0].low, y: spans[1].low, width: max(0, spans[2].high - spans[0].low),
                      height: max(0, spans[3].high - spans[1].low))
    }

    func jump(_ rect: CGRect) {
        pending = false
        change { for (edge, value) in zip(edges, [rect.minX, rect.minY, rect.maxX, rect.maxY]) { edge.jump(value) } }
    }

    /// Moves each edge to `rect`; an edge that travels far trails behind, so the frame stretches as it goes.
    func to(_ rect: CGRect, role: SpringRole? = nil, from start: CGRect? = nil) {
        let targets = [rect.minX, rect.minY, rect.maxX, rect.maxY]
        let origins = start.map { [$0.minX, $0.minY, $0.maxX, $0.maxY] }
        pending = true
        change {
            for (i, edge) in edges.enumerated() {
                if let role {
                    edge.role = role
                } else if let origins {
                    edge.role = abs(targets[i] - origins[i]) > 40 ? .trail : .morph
                }
                edge.to(targets[i])
            }
        }
        settleIfIdle()
    }

    /// Changes the edges together: one update for all four, and no settling halfway.
    private func change(_ body: () -> Void) {
        changing = true
        movedWhileChanging = false
        body()
        changing = false
        if movedWhileChanging { edgeMoved() }
    }

    private func edgeMoved() {
        if changing {
            movedWhileChanging = true
        } else {
            clock.afterSprings(of: self) { [weak self] in self?.onUpdate?() }
        }
    }

    private func settleIfIdle() {
        guard pending, !changing, !isMoving else { return }
        pending = false
        onSettle?()
    }
}
