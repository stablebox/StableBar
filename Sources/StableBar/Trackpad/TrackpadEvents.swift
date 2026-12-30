import AppKit
import SwiftUI

extension NSEvent {
    /// Converts AppKit's `NSEvent.Phase` into the pure-Swift `TrackpadScrollPhase`.
    static func trackpadPhase(_ phase: NSEvent.Phase) -> TrackpadScrollPhase {
        if phase.contains(.cancelled) { return .cancelled }
        if phase.contains(.ended) { return .ended }
        if phase.contains(.began) { return .began }
        if phase.contains(.changed) { return .changed }
        if phase.contains(.mayBegin) { return .mayBegin }
        return .none
    }

    var trackpadScrollPhase: TrackpadScrollPhase { Self.trackpadPhase(phase) }
    var trackpadMomentumPhase: TrackpadScrollPhase { Self.trackpadPhase(momentumPhase) }

    /// Physical upward finger delta on the trackpad (positive = fingers moving up = increase volume or brightness),
    /// consistent regardless of the macOS Natural Scrolling setting.
    var trackpadPhysicalUpDelta: Double {
        let raw = Double(scrollingDeltaY)
        return isDirectionInvertedFromDevice ? -raw : raw
    }

    /// Physical pull delta away from the bar edge (downward for a top bar, upward for a bottom bar), consistent
    /// regardless of Natural Scrolling.
    func trackpadPullOutDelta(barAtBottom: Bool) -> Double {
        let down = isDirectionInvertedFromDevice ? Double(scrollingDeltaY) : -Double(scrollingDeltaY)
        return barAtBottom ? -down : down
    }

    /// Horizontal step delta aligned with macOS Spaces (Natural Scrolling ON: swipe fingers left → +1 next workspace).
    var trackpadWorkspaceHorizontalDelta: Double {
        -Double(scrollingDeltaX)
    }

    /// Clockwise rotation delta in degrees (AppKit's `rotation` is counter-clockwise positive).
    var trackpadClockwiseRotationDelta: Double {
        -Double(rotation)
    }
}

/// Captures scroll events over a widget without interfering with clicks, drags, hovers, or context menus.
struct TrackpadScrollCapture: NSViewRepresentable {
    var accepts: (NSEvent) -> Bool = { _ in true }
    let onScroll: (NSEvent) -> Void

    func makeNSView(context: Context) -> TrackpadScrollNSView {
        TrackpadScrollNSView(accepts: accepts, onScroll: onScroll)
    }

    func updateNSView(_ nsView: TrackpadScrollNSView, context: Context) {
        nsView.accepts = accepts
        nsView.onScroll = onScroll
    }
}

final class TrackpadScrollNSView: NSView {
    var accepts: (NSEvent) -> Bool
    var onScroll: (NSEvent) -> Void

    init(accepts: @escaping (NSEvent) -> Bool, onScroll: @escaping (NSEvent) -> Void) {
        self.accepts = accepts
        self.onScroll = onScroll
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard super.hitTest(point) != nil,
              let event = NSApp.currentEvent,
              event.type == .scrollWheel,
              (window as? BarPanel)?.trackpad.isPulling != true,
              accepts(event) else { return nil }
        return self
    }

    override func scrollWheel(with event: NSEvent) {
        if accepts(event) {
            onScroll(event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

/// Describes how a bar widget responds to a Force Touch deep press.
@MainActor
struct TrackpadPressureTarget {
    let behavior: TrackpadPressureStateMachine.Behavior
    /// Called with 0…1 stage-1 compression progress so only this widget scales under the finger.
    var onCompression: (Double) -> Void = { _ in }
    var onDeepClick: () -> Void = {}
    var onBeginPeek: () -> Void = {}
    var onPopPeek: () -> Void = {}
    var onEndPeek: () -> Void = {}
    /// Returns whether the pointer currently rests inside the peeked popup, promoting release to a pinned pop.
    var isPointerInsidePeek: () -> Bool = { false }
}

/// Passive anchor placed behind a Force-Touch-capable widget so `BarPanel` can locate it on press without intercepting
/// clicks, drags, or SwiftUI buttons.
struct TrackpadPressureAnchor: NSViewRepresentable {
    let target: TrackpadPressureTarget

    func makeNSView(context: Context) -> TrackpadPressureAnchorView {
        TrackpadPressureAnchorView(target: target)
    }

    func updateNSView(_ nsView: TrackpadPressureAnchorView, context: Context) {
        nsView.target = target
    }
}

final class TrackpadPressureAnchorView: NSView {
    var target: TrackpadPressureTarget

    init(target: TrackpadPressureTarget) {
        self.target = target
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension NSWindow {
    /// Returns the deepest `TrackpadPressureAnchorView` covering `point` in window coordinates, if any.
    func trackpadPressureAnchor(at point: CGPoint) -> TrackpadPressureAnchorView? {
        guard let contentView else { return nil }
        return findPressureAnchor(in: contentView, windowPoint: point)
    }

    private func findPressureAnchor(in view: NSView, windowPoint: CGPoint) -> TrackpadPressureAnchorView? {
        for subview in view.subviews.reversed() where !subview.isHidden {
            if let found = findPressureAnchor(in: subview, windowPoint: windowPoint) {
                return found
            }
            if let anchor = subview as? TrackpadPressureAnchorView {
                let local = anchor.convert(windowPoint, from: nil)
                if anchor.bounds.contains(local) {
                    return anchor
                }
            }
        }
        return nil
    }
}
