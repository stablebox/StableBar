import AppKit
import SwiftUI

class WidgetHostingView: NSView {
    private let hostingView: NSHostingView<AnyView>

    var rootView: AnyView {
        get { hostingView.rootView }
        set { hostingView.rootView = newValue; invalidateIntrinsicContentSize() }
    }

    init(rootView: AnyView, sizingOptions: NSHostingSizingOptions = .standardBounds) {
        hostingView = NSHostingView(rootView: rootView)
        hostingView.sizingOptions = sizingOptions
        super.init(frame: .zero)
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { hostingView.intrinsicContentSize }
    override var fittingSize: NSSize { hostingView.fittingSize }
}

extension NSViewRepresentableContext {
    /// The environment to hand a hosting view nested in this representable. SwiftUI calls `updateNSView` again only
    /// for the environment values it read, so reading the appearance here passes a switch to Light or Dark on.
    var nestedEnvironment: EnvironmentValues {
        let environment = self.environment
        _ = (environment.colorScheme, environment.colorSchemeContrast)
        return environment
    }
}

extension NSView {
    /// What this view draws in `rect`, a little larger and with a shadow, as a widget looks while it's dragged; nil when
    /// there's nothing to draw.
    func liftedImage(of rect: NSRect, cornerRadius: CGFloat = 0) -> NSImage? {
        guard rect.width > 0, rect.height > 0, let snapshot = bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        cacheDisplay(in: rect, to: snapshot)
        guard let cgImage = snapshot.cgImage else { return nil }
        let picture = NSImage(cgImage: cgImage, size: rect.size)
        let tile = cornerRadius == 0 ? picture : NSImage(size: rect.size, flipped: false) { bounds in
            NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).addClip()
            picture.draw(in: bounds)
            return true
        }
        let lift = BarEditDragSourceView.lift
        return NSImage(size: NSSize(width: rect.width * lift + 16, height: rect.height * lift + 16), flipped: false) { bounds in
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 6
            shadow.shadowOffset = NSSize(width: 0, height: -2)
            shadow.shadowColor = .black.withAlphaComponent(0.3)
            shadow.set()
            tile.draw(in: bounds.insetBy(dx: 8, dy: 8))
            return true
        }
    }
}

extension NSDraggingInfo {
    /// Glides a dropped widget's lifted `image` to `center` in `view`, down to the widget's own size.
    @MainActor func settle(_ image: NSImage?, at center: CGPoint, in view: NSView) {
        enumerateDraggingItems(for: view, classes: [NSPasteboardItem.self]) { item, _, _ in
            let size = NSSize(width: item.draggingFrame.width / BarEditDragSourceView.lift,
                              height: item.draggingFrame.height / BarEditDragSourceView.lift)
            item.setDraggingFrame(NSRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height),
                                  contents: image)
        }
    }
}

/// Both widget editors use the same native drag lifecycle and single-use payload.
class WidgetDragSourceView: WidgetHostingView, NSDraggingSource {
    static let pasteboardType = NSPasteboard.PasteboardType(WidgetDragSession.typeIdentifier)
    var dragSession: WidgetDragSession? { nil }
    var dragWidgetID: String? { nil }
    /// The group a drag carries as a whole, with `dragWidgetID` its first member.
    var dragGroupID: String? { nil }
    var name = ""
    private(set) var mouseDownPoint: NSPoint?
    private var drag: (session: WidgetDragSession, payload: WidgetDragSession.Payload)?

    override func mouseDown(with event: NSEvent) { mouseDownPoint = event.locationInWindow }
    override func mouseUp(with event: NSEvent) { mouseDownPoint = nil }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint, let widgetID = dragWidgetID, let session = dragSession,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= 4 else { return }
        mouseDownPoint = nil
        let payload = session.begin(widgetID, group: dragGroupID)
        guard let data = try? JSONEncoder().encode(payload) else { session.end(payload); return }
        drag = (session, payload)
        let item = NSPasteboardItem()
        item.setData(data, forType: Self.pasteboardType)
        let draggingItem = NSDraggingItem(pasteboardWriter: item)
        let image = dragImage()
        draggingItem.setDraggingFrame(NSRect(origin: convert(event.locationInWindow, from: nil), size: image.size), contents: image)
        beginWidgetDrag(with: draggingItem, event: event)
    }

    func beginWidgetDrag(with item: NSDraggingItem, event: NSEvent) {
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func dragImage() -> NSImage {
        let name = name
        return NSImage(size: NSSize(width: max(bounds.width, 120), height: 28), flipped: false) { rect in
            (name as NSString).draw(in: rect.insetBy(dx: 8, dy: 4), withAttributes: [.font: NSFont.systemFont(ofSize: 13)])
            return true
        }
    }

    func dragChip() -> NSImage {
        let name = name
        return NSImage(size: NSSize(width: 150, height: 28), flipped: false) { rect in
            NSColor.controlBackgroundColor.setFill()
            rect.fill()
            (name as NSString).draw(in: rect.insetBy(dx: 8, dy: 5), withAttributes: [.font: NSFont.systemFont(ofSize: 12),
                                                                                  .foregroundColor: NSColor.labelColor])
            return true
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        endWidgetDrag()
    }

    func endWidgetDrag() {
        if let drag, drag.session.accepts(drag.payload) {
            drag.session.end(drag.payload)
            didEndWidgetDrag()
        }
        drag = nil
        mouseDownPoint = nil
    }

    func didEndWidgetDrag() {}
}
