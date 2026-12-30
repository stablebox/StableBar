import AppKit

/// Gives two fingers over a card that hangs from the bar, such as a popup or the Shelf, to what they move.
@MainActor
final class CardTrackpadGestures {
    /// How a card goes back into the bar.
    struct Push {
        let barAtBottom: Bool
        let sensitivity: Double
        /// Whether a mouse's wheel pushes it too.
        var takesWheel = false
        /// Moves the card by the push's progress, 1 where letting go closes it, or lets it go back for nil.
        let carry: (Double?) -> Void
        let close: () -> Void
    }

    private var machine = TrackpadCardStateMachine()
    private let pushBack = TrackpadPushBack()
    private var controls: [TrackpadScrollNSView] = []
    private var control: TrackpadScrollNSView?
    private var start: NSEvent?
    private weak var pinched: TrackpadMagnifyNSView?
    private weak var twisted: ShelfRotateNSView?

    /// Handles a scroll over the card's `window`. `scroll` sends an event on to the window, as if nothing had held it.
    func handle(_ event: NSEvent, in window: NSWindow, push: Push?, scroll: (NSEvent) -> Void) {
        guard event.isFromFingers else {
            if let push, push.takesWheel, !window.scrolls(at: event.locationInWindow) {
                pushBack.handle(event, push: push)
            } else {
                scroll(event)
            }
            return
        }
        let effects: [TrackpadCardStateMachine.Effect]
        switch event.phase {
        case .mayBegin, .began:
            controls = window.trackpadCaptures(TrackpadScrollNSView.self, at: event.locationInWindow)
            control = nil
            start = event
            pushBack.cancel()
            effects = machine.handle(.landed(onControl: !controls.isEmpty, scrolls: window.scrolls(at: event.locationInWindow)))
        case .changed:
            // Chosen again until the fingers' way is clear, since their first point can stray sideways.
            if case .undecided = machine.mode { control = controls.first { $0.accepts(event) } }
            effects = machine.handle(.moved(x: event.scrollingDeltaX, y: event.scrollingDeltaY, taken: control != nil))
        default:
            effects = machine.handle(.released)
        }
        for effect in effects {
            switch effect {
            case .replayStart: scroll(start!)
            case .moveControl: control!.onScroll(event)
            case .scrollWindow: scroll(event)
            case .grabCard: if push != nil { pushBack.grab() }
            case .moveCard: if let push { pushBack.handle(event, push: push) }
            }
        }
    }

    /// Gives a pinch or a twist to what captures it where it began, even once rows move under the fingers. SwiftUI
    /// hit-tests its own shapes over a view in a background, so AppKit never finds it. False when nothing there does.
    func takes(_ event: NSEvent, in window: NSWindow) -> Bool {
        switch event.type {
        case .magnify:
            if event.phase == .began {
                pinched = window.trackpadCaptures(TrackpadMagnifyNSView.self, at: event.locationInWindow).first(where: \.enabled)
            }
            pinched?.magnify(with: event)
            return pinched != nil
        case .rotate:
            if event.phase == .began {
                twisted = window.trackpadCaptures(ShelfRotateNSView.self, at: event.locationInWindow).first
            }
            twisted?.rotate(with: event)
            return twisted != nil
        default:
            return false
        }
    }
}

extension NSWindow {
    /// The views of type `Capture` under `point`, in window coordinates, the topmost first.
    func trackpadCaptures<Capture: NSView>(_: Capture.Type, at point: NSPoint) -> [Capture] {
        func captures(in view: NSView) -> [Capture] {
            guard !view.isHidden else { return [] }
            // A view that doesn't clip counts all its window shows as its visible rect.
            let own = (view as? Capture).flatMap { $0.visibleRect.intersection($0.bounds).contains($0.convert(point, from: nil)) ? $0 : nil }
            return view.subviews.reversed().flatMap(captures) + (own.map { [$0] } ?? [])
        }
        return captures(in: contentView!)
    }

    /// Whether a scroll view under `point` has more to show above or below.
    fileprivate func scrolls(at point: NSPoint) -> Bool {
        trackpadCaptures(NSScrollView.self, at: point).contains {
            ($0.documentView?.bounds.height ?? 0) > $0.contentView.bounds.height + 2
        }
    }
}
