import AppKit
import Observation

/// Follows one drag on Settings' bar stage and list with `GroupDragStateMachine`: it hears where the pointer is, runs the
/// dwell timer the machine asks for, taps the trackpad when a fusion arms and says what the drop does.
@MainActor @Observable
final class GroupDragController {
    typealias Machine = GroupDragStateMachine

    private(set) var machine = Machine()
    /// The token of the payload whose drag the machine follows.
    @ObservationIgnored private var token: UUID?
    @ObservationIgnored private var dwell: Task<Void, Never>?

    var subject: Machine.Subject? {
        if case let .dragging(subject, _, _, _) = machine.phase { subject } else { nil }
    }

    var hover: Machine.Target? {
        if case let .dragging(_, hover, _, _) = machine.phase { hover } else { nil }
    }

    var dwellState: Machine.Dwell {
        if case let .dragging(_, _, _, dwell) = machine.phase { dwell } else { .none }
    }

    /// The pointer is over `target` in the drag `payload` carries; `subject` says what it carries when the drag is new.
    func hovered(_ target: Machine.Target, payload: WidgetDragSession.Payload, subject: () -> Machine.Subject?) {
        if token != payload.token {
            guard let subject = subject() else { return }
            token = payload.token
            perform(send(.began(subject)))
        }
        perform(send(.hovered(target)))
    }

    /// Ends the drag `payload` carries with a drop: what it does and what was dragged, or nil when the item goes back.
    func drop(_ payload: WidgetDragSession.Payload) -> (action: Machine.DropAction, subject: Machine.Subject)? {
        guard token == payload.token, let subject else { return nil }
        token = nil
        let effects = send(.dropped)
        perform(effects)
        for case let .commit(action) in effects { return (action, subject) }
        return nil
    }

    /// The drag ended without a drop, such as on Escape or outside the window.
    func cancel() {
        token = nil
        perform(send(.cancelled))
    }

    /// Hands `event` to the machine, and changes what's observed only when the machine changes.
    private func send(_ event: Machine.Event) -> [Machine.Effect] {
        var next = machine
        let effects = next.handle(event)
        if next != machine { machine = next }
        return effects
    }

    private func perform(_ effects: [Machine.Effect]) {
        for effect in effects {
            switch effect {
            case let .startDwell(token):
                dwell?.cancel()
                dwell = Task { [weak self] in
                    do { try await Task.sleep(for: Machine.dwell) } catch { return }
                    guard let self else { return }
                    perform(send(.dwellFired(token: token)))
                }
            case .cancelDwell:
                dwell?.cancel()
                dwell = nil
            case .hapticTick:
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            case .commit, .returnToOrigin:
                break
            }
        }
    }
}
