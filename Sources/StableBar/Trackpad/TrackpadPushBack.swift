import AppKit

/// Closes what hangs from the bar as two fingers, or a mouse's wheel, push it back in, the reverse of the pull that
/// opens it.
@MainActor
final class TrackpadPushBack {
    private var machine = TrackpadPullStateMachine()
    private var push: CardTrackpadGestures.Push?
    private let timeout: GestureTimeout

    init(clock: any Clock<Duration> = ContinuousClock()) {
        timeout = GestureTimeout(clock: clock)
    }

    var isPushing: Bool {
        if case let .pulling(distance, .vertical, _) = machine.mode { distance > 0 } else { false }
    }

    /// Holds the push to the way toward the bar, which the fingers have already taken.
    func grab() {
        _ = machine.handle(.grabbed)
    }

    func handle(_ event: NSEvent, push: CardTrackpadGestures.Push) {
        self.push = push
        machine.configuration = .init(sensitivity: push.sensitivity)
        perform(machine.handle(event.trackpadPull(-event.trackpadPullOutDelta(barAtBottom: push.barAtBottom))))
        timeout.restart(after: event) { [weak self] in self?.cancel() }
    }

    func cancel() {
        timeout.cancel()
        perform(machine.handle(.cancel))
    }

    private func perform(_ effects: [TrackpadPullStateMachine.Effect]) {
        for effect in effects {
            switch effect {
            case let .updateProgress(progress): push!.carry(progress)
            case .armedTick: Haptic.detent()
            case .commit:
                Haptic.pop()
                return push!.close()
            case .retract: push!.carry(nil)
            }
        }
    }
}
