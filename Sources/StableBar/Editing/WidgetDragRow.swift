import AppKit
import SwiftUI

/// AppKit supplies the drag-end callback on every supported macOS version,
/// including Escape and drops outside the window.
struct WidgetDragRow<Content: View>: View {
    let session: WidgetDragSession
    let widgetID: String?
    /// The group the row drags as a whole, with `widgetID` its first member.
    var groupID: String?
    let name: String
    let insertionKey: String
    let select: () -> Void
    /// Whether a payload can go onto the middle of the row, rather than before it.
    var acceptsOnto: (WidgetDragSession.Payload) -> Bool = { _ in false }
    /// Drops a payload before the row, or onto it.
    let drop: (WidgetDragSession.Payload, _ onto: Bool) -> Void
    var doubleClick: (() -> Void)?
    @ViewBuilder let content: () -> Content

    var body: some View {
        // The sidebar determines wrapping and row height. A hosting view's intrinsic width can extend past the scroll bar.
        content().overlay { DragSurface(row: self) }
    }

    private struct DragSurface: NSViewRepresentable {
        let row: WidgetDragRow

        func makeNSView(context: Context) -> WidgetDragRowView {
            let view = WidgetDragRowView(rootView: AnyView(Color.clear), sizingOptions: [])
            view.registerForDraggedTypes([WidgetDragRowView.pasteboardType])
            return view
        }

        func updateNSView(_ view: WidgetDragRowView, context: Context) {
            view.session = row.session
            view.widgetID = row.widgetID
            view.groupID = row.groupID
            view.name = row.name
            view.insertionKey = row.insertionKey
            view.select = row.select
            view.acceptsOnto = row.acceptsOnto
            view.drop = row.drop
            view.doubleClick = row.doubleClick
        }
    }
}

final class WidgetDragRowView: WidgetDragSourceView {
    var session: WidgetDragSession?
    var widgetID: String?
    var groupID: String?
    var insertionKey = ""
    var select: () -> Void = {}
    var acceptsOnto: (WidgetDragSession.Payload) -> Bool = { _ in false }
    var drop: (WidgetDragSession.Payload, Bool) -> Void = { _, _ in }
    var doubleClick: (() -> Void)?
    override var dragSession: WidgetDragSession? { session }
    override var dragWidgetID: String? { widgetID }
    override var dragGroupID: String? { groupID }

    /// The insertion `session` shows while a drag is over the middle of the row with `key`.
    static func ontoKey(_ key: String) -> String { "onto:" + key }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        window?.makeFirstResponder(enclosingScrollView?.documentView)
        if event.clickCount == 2, let doubleClick { doubleClick() } else { select() }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let payload = acceptedPayload(sender) else { return [] }
        let key = onto(sender, payload: payload) ? Self.ontoKey(insertionKey) : insertionKey
        if session?.insertion != key { session?.insertion = key }
        return .move
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        if [insertionKey, Self.ontoKey(insertionKey)].contains(session?.insertion) { session?.insertion = nil }
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { acceptedPayload(sender) != nil }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let payload = acceptedPayload(sender), let session, session.accepts(payload) else { return false }
        let onto = onto(sender, payload: payload)
        // Consumed before the drop changes anything, so a second callback can't drop it again.
        session.end(payload)
        drop(payload, onto)
        return true
    }

    /// Whether the drag is over the middle of a row that takes it there; the top of the row places it before.
    private func onto(_ sender: any NSDraggingInfo, payload: WidgetDragSession.Payload) -> Bool {
        guard acceptsOnto(payload) else { return false }
        let y = convert(sender.draggingLocation, from: nil).y
        return isFlipped ? y > bounds.height * 0.3 : y < bounds.height * 0.7
    }

    private func acceptedPayload(_ sender: any NSDraggingInfo) -> WidgetDragSession.Payload? {
        guard let source = sender.draggingSource as? WidgetDragSourceView,
              let data = sender.draggingPasteboard.data(forType: Self.pasteboardType) else { return nil }
        return session?.payload(from: data, source: source.dragSession)
    }
}
