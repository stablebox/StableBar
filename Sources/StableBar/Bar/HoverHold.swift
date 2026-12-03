import AppKit
import Observation

/// Keeps a widget that expands under the pointer expanded while `HoverHoldState` says so: follows the pointer once it
/// leaves the widget and runs the grace before the widget folds.
@MainActor @Observable
final class HoverHold {
    private(set) var held = false
    @ObservationIgnored private var state = HoverHoldState()
    @ObservationIgnored private var tracking: Task<Void, Never>?
    @ObservationIgnored private var grace: Task<Void, Never>?
    @ObservationIgnored private let mouseLocation: () -> CGPoint
    @ObservationIgnored private let clock: any Clock<Duration>

    static let graceDuration = Duration.milliseconds(100)
    /// Shorter than the grace, so a pointer coming back into the zone is seen before the widget folds.
    static let trackingInterval = Duration.milliseconds(40)

    init(mouseLocation: @escaping () -> CGPoint = { NSEvent.mouseLocation }, clock: any Clock<Duration> = ContinuousClock()) {
        self.mouseLocation = mouseLocation
        self.clock = clock
    }

    func entered() { send(.entered) }

    func exited(zone: CGRect?) { send(.exited(zone: zone, at: zone == nil ? .zero : mouseLocation())) }

    func expansionRevoked() { send(.expansionRevoked) }

    func reset() { send(.reset) }

    private func send(_ event: HoverHoldState.Event) {
        for effect in state.handle(event) {
            switch effect {
            case let .hold(hold):
                if held != hold { held = hold }
            case .track(true):
                tracking?.cancel()
                tracking = Task { [weak self, clock] in
                    while true {
                        do { try await clock.sleep(for: Self.trackingInterval) } catch { return }
                        guard let self, !Task.isCancelled else { return }
                        self.send(.moved(self.mouseLocation()))
                    }
                }
            case .track(false):
                tracking?.cancel()
                tracking = nil
            case .startGrace:
                grace?.cancel()
                grace = Task { [weak self, clock] in
                    do { try await clock.sleep(for: Self.graceDuration) } catch { return }
                    guard let self, !Task.isCancelled else { return }
                    self.grace = nil
                    self.send(.moved(self.mouseLocation()))
                    self.send(.graceEnded)
                }
            case .cancelGrace:
                grace?.cancel()
                grace = nil
            }
        }
    }
}
