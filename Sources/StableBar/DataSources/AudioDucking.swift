/// Whether the mixer lowers the ducked apps now: while a reason to duck lasts, such as the microphone in use or a
/// priority app playing, it fades them down to the rule's level; once the reasons end, it holds a moment and fades them
/// back up, and only then lets their taps go. A caller such as Autopilot or the contextual HUD can force ducking on or
/// keep it off for a while. Its owner, `AudioMixer`, watches the reasons, runs the timers and sets the apps' gains.
struct AudioDucking: StateMachine, Equatable {
    /// A reason to duck.
    enum Trigger: Hashable, Sendable {
        case microphone
        /// A priority app plays, by bundle ID.
        case app(String)
    }

    /// What a caller asks of ducking, over its rule.
    enum Override: String, Equatable, Sendable {
        /// Ducks whatever the rule and the reasons say.
        case duck
        /// Never ducks.
        case suppress
    }

    enum Mode: Equatable, Sendable {
        case idle
        case ducked
        /// The reasons ended; ducking waits for the hold timer with this number before fading back up.
        case holding(Int)
        /// Fading back up; the apps' taps go once the fade timer with this number ends.
        case releasing(Int)
    }

    enum Event: Equatable {
        case configure(DuckingRule)
        case triggersChanged(Set<Trigger>)
        case setOverride(Override?)
        case holdEnded(Int)
        case fadeEnded(Int)
    }

    enum Effect: Equatable {
        /// Fades the ducked apps to `level` over `fade` seconds.
        case duck(level: Double, fade: Double)
        /// Fades them back to their own volume over `fade` seconds.
        case release(fade: Double)
        case startHoldTimer(seconds: Double, Int)
        case startFadeTimer(seconds: Double, Int)
        /// The fade back up ended, so the ducked apps no longer need their taps for it.
        case finish
    }

    private(set) var mode = Mode.idle
    private(set) var rule: DuckingRule
    private(set) var triggers: Set<Trigger> = []
    private(set) var override: Override?
    private var timer = 0

    init(rule: DuckingRule = DuckingRule()) {
        self.rule = rule
    }

    /// Whether anything asks to duck now.
    var wantsDuck: Bool {
        switch override {
        case .duck: true
        case .suppress: false
        case nil: rule.enabled && !triggers.isEmpty
        }
    }

    /// Whether the ducked apps play below their volume now, or are fading back.
    var isActive: Bool { mode != .idle }

    /// The reasons to duck among what plays: the microphone in use, when the rule listens to it, and the priority apps
    /// playing.
    static func triggers(rule: DuckingRule, microphoneInUse: Bool, playing: Set<String>) -> Set<Trigger> {
        var triggers = Set(rule.priorityApps.filter(playing.contains).map(Trigger.app))
        if rule.microphone, microphoneInUse { triggers.insert(.microphone) }
        return triggers
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case let .configure(rule):
            let level = self.rule.level
            self.rule = rule
            if mode == .ducked, wantsDuck, rule.level != level { return [.duck(level: rule.level, fade: rule.fade)] }
        case let .triggersChanged(triggers): self.triggers = triggers
        case let .setOverride(override): self.override = override
        case let .holdEnded(number):
            guard mode == .holding(number) else { return [] }
            return release()
        case let .fadeEnded(number):
            guard mode == .releasing(number) else { return [] }
            mode = .idle
            return [.finish]
        }
        return follow()
    }

    /// Ducks once something asks to, and fades back once nothing does: after the hold, or at once when ducking is
    /// suppressed.
    private mutating func follow() -> [Effect] {
        if wantsDuck {
            guard mode != .ducked else { return [] }
            mode = .ducked
            return [.duck(level: rule.level, fade: rule.fade)]
        }
        switch mode {
        case .ducked:
            guard override != .suppress, rule.hold > 0 else { return release() }
            timer += 1
            mode = .holding(timer)
            return [.startHoldTimer(seconds: rule.hold, timer)]
        case .holding: return override == .suppress ? release() : []
        case .idle, .releasing: return []
        }
    }

    private mutating func release() -> [Effect] {
        timer += 1
        mode = .releasing(timer)
        return [.release(fade: rule.fade), .startFadeTimer(seconds: rule.fade, timer)]
    }
}

/// The Sound details' replay of an app's last seconds: one at a time, which a new replay, a stop or clearing the app's
/// buffer ends. Its owner, `AudioMixer`, copies the buffer and plays it.
struct AudioRewindReplay: StateMachine, Equatable {
    enum Mode: Equatable, Sendable {
        case idle
        /// Plays `seconds` of `app`'s sound, as the playback numbered `number`.
        case playing(app: String, seconds: Double, number: Int)
    }

    enum Event: Equatable {
        /// Plays the app's last `seconds`, of the `available` seconds its buffer holds.
        case replay(app: String, seconds: Double, available: Double)
        case stop
        case finished(Int)
        case cleared(app: String?)
    }

    enum Effect: Equatable {
        case play(app: String, seconds: Double, number: Int)
        case stopPlayback
    }

    private(set) var mode = Mode.idle
    private var number = 0

    var playingApp: String? {
        guard case let .playing(app, _, _) = mode else { return nil }
        return app
    }

    /// The share of its gain the replayed app's live sound keeps while the replay plays, so the replay is heard over it.
    static let liveLevel = 0.2

    /// `ducked` with the replayed app lowered to `liveLevel`, unless ducking already holds it lower.
    func lowering(_ ducked: [String: Double]) -> [String: Double] {
        guard let app = playingApp else { return ducked }
        var lowered = ducked
        lowered[app] = min(ducked[app] ?? 1, Self.liveLevel)
        return lowered
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case let .replay(app, seconds, available):
            let length = min(seconds, available, AudioRewindBuffer.maximumSeconds)
            guard length > 0 else { return [] }
            let stops: [Effect] = mode == .idle ? [] : [.stopPlayback]
            number += 1
            mode = .playing(app: app, seconds: length, number: number)
            return stops + [.play(app: app, seconds: length, number: number)]
        case .stop:
            guard mode != .idle else { return [] }
            mode = .idle
            return [.stopPlayback]
        case let .finished(finished):
            guard case let .playing(_, _, number) = mode, number == finished else { return [] }
            mode = .idle
            return []
        case let .cleared(app):
            guard let playing = playingApp, app == nil || app == playing else { return [] }
            mode = .idle
            return [.stopPlayback]
        }
    }
}
