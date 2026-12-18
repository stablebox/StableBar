import Foundation

/// What dropping a widget or a group on a row of Settings' widget list does. The list has no dwell: the middle of a
/// standalone widget's row fuses at once, as the ring it shows says, and its top edge places the item before it.
enum ListDrop {
    typealias Subject = GroupDragStateMachine.Subject
    typealias Action = GroupDragStateMachine.DropAction

    enum Row: Equatable {
        /// A group's card, by its header.
        case group(String, position: WidgetPosition, first: String)
        /// A widget in a group's card.
        case member(String, group: String, position: WidgetPosition)
        case standalone(String, position: WidgetPosition)
        /// The space after a position's last unit.
        case end(WidgetPosition)
    }

    /// What dropping `subject` before `row`, or `onto` its middle, does; nil when it changes nothing.
    static func action(for subject: Subject, on row: Row, onto: Bool) -> Action? {
        switch (subject, row) {
        case let (.group(id, from), .group(group, position, first)):
            guard id != group else { return nil }
            return onto ? .mergeGroups(source: id, from: from, into: group, position: position) : .moveGroup(id: id, position: position, before: first)
        case (.group, .member):
            return nil
        case let (.group(id, _), .standalone(other, position)):
            return .moveGroup(id: id, position: position, before: other)
        case let (.group(id, _), .end(position)):
            return .moveGroup(id: id, position: position, before: nil)
        case let (.widget(id, source, _), .group(group, position, first)):
            guard onto else { return place(subject, in: position, before: first) }
            return source == group ? nil : .joinGroup(id: id, group: group, position: position, before: nil)
        case let (.widget(id, source, from), .member(other, group, position)):
            guard other != id else { return nil }
            guard source == group else { return .joinGroup(id: id, group: group, position: position, before: other) }
            return position == from ? .reorderInside(id: id, group: group, before: other)
                : .moveStandalone(id: id, position: position, before: other)
        case let (.widget(id, _, _), .standalone(other, position)):
            guard other != id else { return nil }
            return onto ? .fuseNewGroup(id: id, with: other) : place(subject, in: position, before: other)
        case let (.widget, .end(position)):
            return place(subject, in: position, before: nil)
        }
    }

    /// A widget dropped between units: one in a group breaks out of it there.
    private static func place(_ subject: Subject, in position: WidgetPosition, before anchor: String?) -> Action? {
        guard case let .widget(id, source, _) = subject else { return nil }
        if let source { return .breakOut(id: id, fromGroup: source, position: position, before: anchor) }
        return .moveStandalone(id: id, position: position, before: anchor)
    }
}

extension GroupDragStateMachine.Subject {
    /// What a drag of `payload` carries, among `widgets`.
    init?(_ payload: WidgetDragSession.Payload, widgets: [WidgetConfiguration]) {
        guard let widget = widgets.first(where: { $0.id == payload.widgetID }) else { return nil }
        if let group = payload.groupID {
            self = .group(id: group, position: widget.position)
        } else {
            self = .widget(id: widget.id, sourceGroup: widget.group, position: widget.position)
        }
    }
}
