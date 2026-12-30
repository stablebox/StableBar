import AppKit
import SwiftUI

extension EnvironmentValues {
    /// Trackpad gesture settings propagated from the active bar or popup so nested controls (sliders, calendar, charts)
    /// respect the user's preferences without holding a reference to `BarStore`.
    @Entry var trackpadSettings = TrackpadConfiguration()
}

extension TrackpadScrubAxis {
    mutating func travel(of event: NSEvent) -> Double {
        travel(right: event.trackpadPhysicalRightDelta, up: event.trackpadPhysicalUpDelta,
               phase: event.trackpadScrollPhase, momentum: event.trackpadMomentumPhase)
    }
}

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

    /// Physical rightward finger delta on the trackpad (positive = fingers moving right = increase horizontal slider),
    /// consistent regardless of the macOS Natural Scrolling setting.
    var trackpadPhysicalRightDelta: Double {
        let raw = Double(scrollingDeltaX)
        return isDirectionInvertedFromDevice ? raw : -raw
    }

    /// Physical pull delta away from the bar edge (downward for a top bar, upward for a bottom bar), consistent
    /// regardless of Natural Scrolling.
    func trackpadPullOutDelta(barAtBottom: Bool) -> Double {
        let down = isDirectionInvertedFromDevice ? Double(scrollingDeltaY) : -Double(scrollingDeltaY)
        return barAtBottom ? -down : down
    }

    /// Whether fingers scrolled, on a trackpad or a Magic Mouse. A wheel has no phases, even one that scrolls smoothly.
    var isFromFingers: Bool { !phase.isEmpty || !momentumPhase.isEmpty }

    /// What the event does to a pull that it moves by `delta` points.
    func trackpadPull(_ delta: Double) -> TrackpadPullStateMachine.Event {
        guard isFromFingers else {
            if abs(scrollingDeltaX) > abs(scrollingDeltaY) { return .wheel(pullDelta: 0) }
            // Without smooth scrolling, a wheel counts lines.
            return .wheel(pullDelta: hasPreciseScrollingDeltas ? delta : delta * 20)
        }
        return .scroll(pullDelta: delta, crossDelta: Double(scrollingDeltaX), precise: hasPreciseScrollingDeltas,
                       phase: trackpadScrollPhase, momentum: trackpadMomentumPhase)
    }

    /// Whether a wheel or fingers scroll, rather than fingers that only rest, lift or have let go.
    var isScrolling: Bool { momentumPhase.isEmpty && phase.isDisjoint(with: [.mayBegin, .ended, .cancelled]) }

    /// Which way three fingers swiped sideways: 1 to the right, -1 to the left, or 0 for a swipe up or down. macOS sends
    /// swipes only while its Swipe between pages is set to three fingers.
    var trackpadSwipeStep: Int {
        let right = isDirectionInvertedFromDevice ? deltaX : -deltaX
        return right == 0 ? 0 : right > 0 ? 1 : -1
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

/// Captures 2-finger trackpad pinch (`magnify`) events over a view without interfering with clicks, drags, hovers,
/// scroll, or menus.
struct TrackpadMagnifyCapture: NSViewRepresentable {
    var enabled = true
    let onMagnify: (_ magnification: Double, _ location: CGPoint, _ size: CGSize, _ phase: TrackpadScrollPhase) -> Void

    func makeNSView(context: Context) -> TrackpadMagnifyNSView {
        TrackpadMagnifyNSView(enabled: enabled, onMagnify: onMagnify)
    }

    func updateNSView(_ nsView: TrackpadMagnifyNSView, context: Context) {
        nsView.enabled = enabled
        nsView.onMagnify = onMagnify
    }
}

final class TrackpadMagnifyNSView: NSView {
    var enabled: Bool
    var onMagnify: (_ magnification: Double, _ location: CGPoint, _ size: CGSize, _ phase: TrackpadScrollPhase) -> Void

    init(enabled: Bool, onMagnify: @escaping (_ magnification: Double, _ location: CGPoint, _ size: CGSize, _ phase: TrackpadScrollPhase) -> Void) {
        self.enabled = enabled
        self.onMagnify = onMagnify
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard enabled,
              super.hitTest(point) != nil,
              let event = NSApp.currentEvent,
              event.type == .magnify else { return nil }
        return self
    }

    override func magnify(with event: NSEvent) {
        guard enabled else { return super.magnify(with: event) }
        let local = convert(event.locationInWindow, from: nil)
        onMagnify(Double(event.magnification), local, bounds.size, event.trackpadScrollPhase)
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
