import SwiftUI

/// Marks a tile on the bar so the bar can hand it the clicks beside it. A tile on the bar's left or right side lets the
/// space past that side's end reach the bar's outermost tile.
struct WidgetTile: NSViewRepresentable {
    let position: WidgetPosition
    /// The widget the tile is, or nil for a tile that isn't one of the bar's widgets.
    var widgetID: String?

    func makeNSView(context: Context) -> WidgetTileView { WidgetTileView() }

    func updateNSView(_ view: WidgetTileView, context: Context) {
        view.position = position
        view.widgetID = widgetID
    }
}

final class WidgetTileView: NSView {
    var position = WidgetPosition.left
    var widgetID: String?

    /// The part of the tile that shows, in the window. A widget squeezed on a crowded bar scrolls, so the rest of it can
    /// lie under its neighbors.
    var shownFrame: CGRect {
        // A view that doesn't clip counts what's around it as visible too.
        convert(visibleRect.intersection(bounds), to: nil)
    }
}

extension BarPanel {
    /// The point in the tile `point` lines up with, as the menu bar's edges reach its items: the tile whose column holds
    /// it, out to the strip's edges, or past the outermost tile on a side with widgets, that tile. Nil on a tile, between
    /// tiles and off the bar.
    func tilePoint(for point: CGPoint) -> CGPoint? {
        // The pointer on the display's top edge is at the window's maxY, which `CGRect.contains` leaves out.
        guard let contentView, NSMouseInRect(point, contentView.frame, false) else { return nil }
        let tiles = tiles(in: contentView).map { (position: $0.position, frame: $0.convert($0.bounds, to: nil)) }
        guard !tiles.contains(where: { $0.frame.contains(point) }) else { return nil }
        let left = tiles.contains { $0.position == .left } ? tiles.map(\.frame).min { $0.minX < $1.minX } : nil
        let right = tiles.contains { $0.position == .right } ? tiles.map(\.frame).max { $0.maxX < $1.maxX } : nil
        guard let frame = tiles.first(where: { $0.frame.minX <= point.x && point.x < $0.frame.maxX })?.frame
                ?? left.flatMap({ point.x < $0.minX ? $0 : nil }) ?? right.flatMap({ point.x >= $0.maxX ? $0 : nil }) else {
            return nil
        }
        return CGPoint(x: min(max(point.x, frame.minX + 1), frame.maxX - 1), y: frame.midY)
    }

    /// The widget a click at `point` goes to.
    func widgetID(at point: CGPoint) -> String? {
        guard let contentView else { return nil }
        let point = tilePoint(for: point) ?? point
        return tiles(in: contentView).first { $0.shownFrame.contains(point) }?.widgetID
    }

    /// The part of the bar the tiles of the widgets `ids` show in, in the window; null without any.
    func tileFrame(of ids: Set<String>) -> CGRect {
        guard let contentView else { return .null }
        return tiles(in: contentView).filter { $0.widgetID.map(ids.contains) == true }
            .reduce(.null) { $0.union($1.shownFrame) }
    }

    private func tiles(in view: NSView) -> [WidgetTileView] {
        view.subviews.flatMap { ($0 as? WidgetTileView).map { [$0] } ?? tiles(in: $0) }
    }
}

extension NSEvent {
    /// This mouse event at `point` in its window.
    func moved(to point: CGPoint) -> NSEvent {
        let moved = NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifierFlags, timestamp: timestamp,
                                       windowNumber: windowNumber, context: nil, eventNumber: eventNumber, clickCount: clickCount,
                                       pressure: pressure)!.cgEvent!
        // The factory leaves the button number at 0, which SwiftUI takes for a left click.
        moved.setIntegerValueField(.mouseEventButtonNumber, value: Int64(buttonNumber))
        return NSEvent(cgEvent: moved)!
    }
}

/// The bar's view. SwiftUI hovers what a move's location is over, so a move beside a widget goes into its tile, as a click
/// there does. The window hands a move it didn't get from macOS to no tracking area, so the view moves them instead.
class BarHostingView<Content: View>: NSHostingView<Content> {
    required init(rootView: Content) {
        super.init(rootView: rootView)
        // Suppress macOS Look Up on Force Click so stage-2 pressure events reach `BarTrackpadController`.
        pressureConfiguration = NSPressureConfiguration(pressureBehavior: .primaryDeepClick)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("BarHostingView is created programmatically.") }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: (window as? BarPanel)?.tilePoint(for: event.locationInWindow).map(event.moved(to:)) ?? event)
    }

    override func scrollWheel(with event: NSEvent) {
        (window as? BarPanel)?.trackpad.handleFallbackScroll(event)
    }
}
