import AppKit

/// Moves a widget on the bar with ⌘ held, as macOS moves its menu bar items, without opening edit mode. The bars of all
/// displays share it, since a drag can go from one to another.
@MainActor
final class BarCommandDrag: NSObject, NSDraggingSource {
    private weak var editing: BarEditing?
    private var machine = CommandDragStateMachine()
    /// The press kept back until it's a click or a drag.
    private var press: NSEvent?
    private var payload: WidgetDragSession.Payload?
    /// The bar the widget was picked up from, which stays revealed until the drag ends.
    private weak var source: BarPanel?
    private var liftedImage: NSImage?
    private var aim = BarMoveAim()
    /// The layouts of the bars that can take the moved widget, by display.
    private(set) var layouts: [Int: BarMoveLayout] = [:]
    /// The view that set each of `layouts`.
    private var layoutOwners: [Int: UUID] = [:]
    /// Puts an event at the front of the queue.
    var post: (NSEvent) -> Void = { NSApp.postEvent($0, atStart: true) }
    var beginSession: (NSView, NSDraggingItem, NSEvent, any NSDraggingSource) -> Void = { view, item, event, source in
        view.beginDraggingSession(with: [item], event: event, source: source)
    }

    init(editing: BarEditing) {
        self.editing = editing
    }

    // MARK: - Presses

    /// Whether `event`, one for `panel`, is part of a press with ⌘ held, which the bar's widgets don't get.
    func keeps(_ event: NSEvent, in panel: BarPanel) -> Bool {
        let step: CommandDragStateMachine.Event
        switch event.type {
        case .leftMouseDown: step = .pressed(widget: movableWidget(under: event, in: panel), at: event.locationInWindow)
        case .leftMouseDragged: step = .moved(to: event.locationInWindow)
        case .leftMouseUp:
            step = .released(over: press.flatMap { $0.windowNumber == panel.windowNumber ? panel.widgetID(at: $0.locationInWindow) : nil })
        default: return false
        }
        let effects = machine.handle(step)
        if event.type == .leftMouseDown { press = effects.contains(.deliver) ? nil : event }
        for effect in effects {
            switch effect {
            case .deliver: break
            case .click:
                // From the queue rather than straight to the window: views read the press from `NSApp.currentEvent`.
                post(event)
                if let press { post(press) }
            case let .pickUp(id):
                press = nil
                if !pickUp(id, with: event, in: panel) { _ = machine.handle(.dragEnded) }
            }
        }
        if event.type == .leftMouseUp { press = nil }
        return !effects.contains(.deliver)
    }

    private func movableWidget(under event: NSEvent, in panel: BarPanel) -> String? {
        guard event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command, let editing,
              let id = panel.widgetID(at: event.locationInWindow), editing.canPickUp(id) else { return nil }
        return id
    }

    private func pickUp(_ id: String, with event: NSEvent, in panel: BarPanel) -> Bool {
        guard let editing, let displayID = panel.displayID, let view = panel.contentView else { return false }
        let pill = pillFrame(moving: id, in: panel)
        guard !pill.isNull else { return false }
        let home = view.convert(pill, from: nil).intersection(view.bounds)
        guard let image = view.liftedImage(of: home, cornerRadius: 6), let payload = editing.pickUp(id, on: displayID) else { return false }
        self.payload = payload
        aim = BarMoveAim()
        liftedImage = image
        source = panel
        panel.hover?.hold(.drag, true)
        NSCursor.closedHand.set()
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(payload.token.uuidString, forType: WidgetDragSourceView.pasteboardType)
        let item = NSDraggingItem(pasteboardWriter: pasteboardItem)
        item.setDraggingFrame(NSRect(x: home.midX - image.size.width / 2, y: home.midY - image.size.height / 2,
                                     width: image.size.width, height: image.size.height), contents: image)
        beginSession(view, item, event, self)
        return true
    }

    /// Where what moves with `id` shows on `panel`'s bar, in its window; null when it doesn't.
    private func pillFrame(moving id: String, in panel: BarPanel) -> CGRect {
        guard let editing, let displayID = panel.displayID else { return .null }
        let unit = editing.unit(moving: id, on: displayID)
        let tiles = panel.tileFrame(of: unit.ids), padding = unit.padding
        guard !tiles.isNull else { return .null }
        return CGRect(x: tiles.minX - padding.left, y: tiles.minY - padding.bottom,
                      width: tiles.width + padding.left + padding.right, height: tiles.height + padding.top + padding.bottom)
    }

    // MARK: - The drag

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    // With ⌘ held, AppKit otherwise offers only a generic drag, so no bar could take the move.
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) { ended() }

    /// The drag is over: the widget has settled where it was dropped, or is back where it came from.
    func ended() {
        NSCursor.arrow.set()
        source?.hover?.hold(.drag, false)
        source = nil
        liftedImage = nil
        _ = machine.handle(.dragEnded)
        if let payload { editing?.putDown(payload) }
        payload = nil
    }

    // MARK: - The bar under the drag

    /// Sets how `displayID`'s bar is laid out for the drag, or clears it with nil. Only the view that set a layout clears
    /// it, since a bar's new view can appear before the one it replaces goes.
    func setLayout(_ layout: BarMoveLayout?, on displayID: Int, from view: UUID) {
        guard layout != nil || layoutOwners[displayID] == view else { return }
        layouts[displayID] = layout
        layoutOwners[displayID] = layout == nil ? nil : view
    }

    /// A display's number is its place in the list, so it can change during a drag as others come and go.
    func displayChanged(of panel: BarPanel) {
        guard payload != nil, let editing else { return }
        if panel === source {
            editing.pickedUpOn = panel.displayID
        } else if panel.displayID == editing.pickedUpOn {
            // The widget's own bar is gone, or gets its new number next.
            editing.pickedUpOn = nil
        }
        // AppKit updates a drag even while the pointer rests, which sets it again by the new numbers.
        editing.insertion = nil
    }

    func updated(_ sender: any NSDraggingInfo, over panel: BarPanel) -> NSDragOperation {
        guard let editing, let target = target(sender, on: panel) else {
            exited(panel)
            return []
        }
        if editing.insertion != target { editing.insertion = target }
        // AppKit shows the arrow during a drag; over the bar, the hand keeps holding the widget.
        NSCursor.closedHand.set()
        return .move
    }

    func exited(_ panel: BarPanel) {
        aim = BarMoveAim()
        if let insertion = editing?.insertion, insertion.displayID == panel.displayID { editing?.insertion = nil }
    }

    func prepareDrop(_ sender: any NSDraggingInfo, on panel: BarPanel) -> Bool {
        sender.animatesToDestination = true
        return target(sender, on: panel) != nil
    }

    func performDrop(_ sender: any NSDraggingInfo, on panel: BarPanel) -> Bool {
        guard let editing, let payload, let displayID = panel.displayID, let view = panel.contentView,
              let target = target(sender, on: panel) else { return false }
        // Of a pill, this bar may show only other members than the one it's dragged by.
        if let frames = layouts[displayID]?.frames, let gap = editing.unit(moving: payload.widgetID, on: displayID).ids.compactMap({ frames[$0] }).first {
            let pill = pillFrame(moving: payload.widgetID, in: panel)
            let center = CGPoint(x: gap.midX, y: pill.isNull ? view.frame.midY : pill.midY)
            sender.settle(liftedImage, at: view.convert(center, from: nil), in: view)
        }
        return editing.drop(payload, at: target)
    }

    private func target(_ sender: any NSDraggingInfo, on panel: BarPanel) -> BarEditInsertion? {
        guard let editing, let payload, let displayID = panel.displayID, let layout = layouts[displayID] else { return nil }
        let x = sender.draggingLocation.x
        guard let position = WidgetPlacement.position(at: x, in: layout.spans) else { return nil }
        return editing.dropTarget(payload.widgetID, on: displayID, position: position, x: x, frames: layout.frames).map { aim.steady($0, at: x) }
    }
}
