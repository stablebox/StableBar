import Foundation

/// What dropping a widget or a group on the bar does, decided as the pointer moves. Hovering one widget over the centre of
/// another, or a group over another group, arms a fusion once the pointer rests there for `dwell`, as Launchpad makes a
/// folder; dropping before that, or anywhere else, places the item in the last gap it crossed. The owner measures the
/// bar, runs the dwell timer it's asked for, sends `dwellFired` with its token, and performs the drop.
struct GroupDragStateMachine: StateMachine, Equatable {
    /// How long the pointer rests on a widget or a group before dropping there fuses or merges.
    static let dwell: Duration = .milliseconds(250)

    enum Subject: Equatable {
        /// A widget, and the group it's in, if any.
        case widget(id: String, sourceGroup: String?, position: WidgetPosition)
        case group(id: String, position: WidgetPosition)
    }

    /// Where the pointer is.
    enum Target: Equatable {
        /// The middle of a widget: one outside any group is a place to fuse; one in a group stands for that group.
        case widgetCenter(id: String, standalone: Bool, group: String?)
        /// A gap between the members of a group, before `before` or after the last.
        case groupSlot(groupID: String, position: WidgetPosition, before: String?)
        /// A gap between the bar's units in a position, before `before` or after the last.
        case positionSlot(position: WidgetPosition, before: String?)
        /// A group as a whole, to merge another group into it.
        case groupMergeTarget(groupID: String, position: WidgetPosition)
        /// Off the bar.
        case outside
    }

    enum DropAction: Equatable {
        /// Reorders a widget among the members of its own group.
        case reorderInside(id: String, group: String, before: String?)
        /// Puts a widget in another group, in `position` when the drop says it.
        case joinGroup(id: String, group: String, position: WidgetPosition?, before: String?)
        /// Starts a group of the widget under the pointer and the dragged one.
        case fuseNewGroup(id: String, with: String)
        /// Takes a widget out of its group, to the gap it's dropped in.
        case breakOut(id: String, fromGroup: String, position: WidgetPosition, before: String?)
        /// Moves a widget outside any group, or a member to its group's pill in another position, keeping how it's grouped.
        case moveStandalone(id: String, position: WidgetPosition, before: String?)
        case moveGroup(id: String, position: WidgetPosition, before: String?)
        /// Puts the members of `source`'s pill in `from` in `into`'s pill in `position`.
        case mergeGroups(source: String, from: WidgetPosition, into: String, position: WidgetPosition)
    }

    enum Event: Equatable {
        case began(Subject)
        case hovered(Target)
        /// The dwell timer started with `token` ran out.
        case dwellFired(token: Int)
        case dropped
        case cancelled
    }

    enum Effect: Equatable {
        /// Starts a timer of `dwell` that sends `dwellFired(token:)`.
        case startDwell(token: Int)
        case cancelDwell
        /// Taps the trackpad: a fusion is ready.
        case hapticTick
        case commit(DropAction)
        /// Nothing happens, so the dragged item glides back where it came from.
        case returnToOrigin
    }

    enum Dwell: Equatable {
        case none
        case pending(token: Int)
        /// The pointer rested long enough: dropping now fuses or merges.
        case ready
    }

    enum Phase: Equatable {
        case idle
        /// `slot` is the last gap the pointer crossed, where a drop on anything else lands.
        case dragging(Subject, hover: Target, slot: Target?, dwell: Dwell)
    }

    private(set) var phase = Phase.idle
    private var lastToken = 0

    /// What dropping now would do.
    var pendingAction: DropAction? {
        guard case let .dragging(subject, hover, slot, dwell) = phase else { return nil }
        return Self.action(for: subject, hover: hover, slot: slot, dwell: dwell)
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case let .began(subject):
            let effects = cancellingDwell()
            phase = .dragging(subject, hover: .outside, slot: nil, dwell: .none)
            return effects
        case let .hovered(target):
            guard case let .dragging(subject, hover, slot, dwell) = phase, target != hover else { return [] }
            var effects = dwell == .none || dwell == .ready ? [] : [Effect.cancelDwell]
            let lands = Self.landsIn(target, subject: subject)
            var next = Dwell.none
            if Self.arms(target, subject: subject) {
                lastToken += 1
                next = .pending(token: lastToken)
                effects.append(.startDwell(token: lastToken))
            }
            phase = .dragging(subject, hover: target, slot: lands ? target : target == .outside ? nil : slot, dwell: next)
            return effects
        case let .dwellFired(token):
            guard case let .dragging(subject, hover, slot, .pending(pending)) = phase, pending == token else { return [] }
            phase = .dragging(subject, hover: hover, slot: slot, dwell: .ready)
            return [.hapticTick]
        case .dropped:
            guard case let .dragging(subject, hover, slot, dwell) = phase else { return [] }
            let effects = cancellingDwell()
            phase = .idle
            return effects + [Self.action(for: subject, hover: hover, slot: slot, dwell: dwell).map(Effect.commit) ?? .returnToOrigin]
        case .cancelled:
            guard case .dragging = phase else { return [] }
            let effects = cancellingDwell()
            phase = .idle
            return effects + [.returnToOrigin]
        }
    }

    private func cancellingDwell() -> [Effect] {
        if case .dragging(_, _, _, .pending) = phase { return [.cancelDwell] }
        return []
    }

    /// Whether resting on `target` fuses or merges: a widget over another widget outside any group, or a group over
    /// another group.
    private static func arms(_ target: Target, subject: Subject) -> Bool {
        switch (subject, target) {
        case let (.widget(id, _, _), .widgetCenter(other, true, nil)): other != id
        case let (.group(id, _), .groupMergeTarget(other, _)): other != id
        default: false
        }
    }

    /// Whether `target` is a gap the subject can be dropped in, which a later drop on a widget falls back to.
    private static func landsIn(_ target: Target, subject: Subject) -> Bool {
        switch (subject, target) {
        case (_, .positionSlot): true
        case (.widget, .groupSlot): true
        default: false
        }
    }

    private static func action(for subject: Subject, hover: Target, slot: Target?, dwell: Dwell) -> DropAction? {
        switch (subject, hover) {
        case (_, .outside):
            return nil
        case let (.widget(id, _, _), .widgetCenter(other, true, nil)) where dwell == .ready && other != id:
            return .fuseNewGroup(id: id, with: other)
        case let (.widget(id, source, _), .widgetCenter(other, false, group?)) where other != id:
            return group == source ? .reorderInside(id: id, group: group, before: other) : .joinGroup(id: id, group: group, position: nil, before: other)
        case let (.widget(id, _, _), .groupMergeTarget(group, position)):
            return .joinGroup(id: id, group: group, position: position, before: nil)
        case let (.group(id, from), .groupMergeTarget(other, position)) where dwell == .ready && other != id:
            return .mergeGroups(source: id, from: from, into: other, position: position)
        case (_, .positionSlot), (.widget, .groupSlot):
            return place(subject, in: hover)
        default:
            return slot.flatMap { place(subject, in: $0) }
        }
    }

    private static func place(_ subject: Subject, in slot: Target) -> DropAction? {
        switch (subject, slot) {
        case let (.widget(id, source, from), .groupSlot(group, position, before)):
            guard group == source else { return .joinGroup(id: id, group: group, position: position, before: before) }
            return position == from ? .reorderInside(id: id, group: group, before: before)
                : .moveStandalone(id: id, position: position, before: before)
        case let (.widget(id, source?, _), .positionSlot(position, before)):
            return .breakOut(id: id, fromGroup: source, position: position, before: before)
        case let (.widget(id, nil, _), .positionSlot(position, before)):
            return .moveStandalone(id: id, position: position, before: before)
        case let (.group(id, _), .positionSlot(position, before)):
            return .moveGroup(id: id, position: position, before: before)
        default:
            return nil
        }
    }
}
