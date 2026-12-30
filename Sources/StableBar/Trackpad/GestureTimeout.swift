import AppKit

/// Ends a gesture that never says it ended: a mouse's wheel just stops, and the fingers' last event can go to another
/// window, such as one that opens under the pointer.
@MainActor
final class GestureTimeout {
    private let clock: any Clock<Duration>
    private var task: Task<Void, Never>?

    init(clock: any Clock<Duration> = ContinuousClock()) {
        self.clock = clock
    }

    /// Runs `end` unless the gesture's next event restarts the wait first. Resting fingers send no events, so they get
    /// longer than a pause in the middle of a gesture.
    func restart(after event: NSEvent, end: @escaping @MainActor () -> Void) {
        cancel()
        task = Task { [clock, delay = event.isFromFingers ? Duration.milliseconds(1500) : .milliseconds(400)] in
            try? await clock.sleep(for: delay)
            if !Task.isCancelled { end() }
        }
    }

    func cancel() {
        task?.cancel()
    }
}
