import AppKit
import SwiftUI

/// Live 2-finger trackpad rotation state for a Shelf image or PDF item.
struct ShelfRotationPreview: Equatable {
    let itemID: UUID
    let displayDegrees: Double
    let snappedDegrees: Int
}

/// Captures 2-finger trackpad rotation events over a Shelf row without intercepting clicks, drags, scroll, or menus.
struct ShelfRotateCapture: NSViewRepresentable {
    let itemID: UUID
    let onPreview: (ShelfRotationPreview) -> Void
    let onCommit: (Int) -> Void
    let onReset: () -> Void

    func makeNSView(context: Context) -> ShelfRotateNSView {
        ShelfRotateNSView(itemID: itemID, onPreview: onPreview, onCommit: onCommit, onReset: onReset)
    }

    func updateNSView(_ nsView: ShelfRotateNSView, context: Context) {
        nsView.itemID = itemID
        nsView.onPreview = onPreview
        nsView.onCommit = onCommit
        nsView.onReset = onReset
    }
}

final class ShelfRotateNSView: NSView {
    var itemID: UUID
    var onPreview: (ShelfRotationPreview) -> Void
    var onCommit: (Int) -> Void
    var onReset: () -> Void
    private var machine = TrackpadRotateStateMachine()

    init(itemID: UUID, onPreview: @escaping (ShelfRotationPreview) -> Void,
         onCommit: @escaping (Int) -> Void, onReset: @escaping () -> Void) {
        self.itemID = itemID
        self.onPreview = onPreview
        self.onCommit = onCommit
        self.onReset = onReset
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard super.hitTest(point) != nil,
              let event = NSApp.currentEvent,
              event.type == .rotate else { return nil }
        return self
    }

    override func rotate(with event: NSEvent) {
        let effects = machine.handle(.changed(
            clockwiseDelta: event.trackpadClockwiseRotationDelta,
            phase: event.trackpadScrollPhase
        ))
        for effect in effects {
            switch effect {
            case .snappedTick:
                Haptic.detent()
            case let .preview(displayDegrees, snappedDegrees):
                onPreview(ShelfRotationPreview(itemID: itemID, displayDegrees: displayDegrees, snappedDegrees: snappedDegrees))
            case let .commit(quarterTurns):
                Haptic.pop()
                onCommit(quarterTurns)
            case .reset:
                onReset()
            }
        }
    }
}

/// Supports both light tap and Force Touch Quick Look on a Shelf thumbnail without double-firing on mouseUp.
struct ShelfThumbnailClickOverlay: NSViewRepresentable {
    let enabled: Bool
    var allowForceClick = true
    let onToggleQuickLook: () -> Void

    func makeNSView(context: Context) -> ShelfThumbnailClickNSView {
        ShelfThumbnailClickNSView(enabled: enabled, allowForceClick: allowForceClick, onToggleQuickLook: onToggleQuickLook)
    }

    func updateNSView(_ nsView: ShelfThumbnailClickNSView, context: Context) {
        nsView.enabled = enabled
        nsView.allowForceClick = allowForceClick
        nsView.onToggleQuickLook = onToggleQuickLook
    }
}

final class ShelfThumbnailClickNSView: NSView {
    var enabled: Bool
    var allowForceClick: Bool
    var onToggleQuickLook: () -> Void
    private var machine = TrackpadPressureStateMachine()
    private var downPoint: CGPoint?

    init(enabled: Bool, allowForceClick: Bool = true, onToggleQuickLook: @escaping () -> Void) {
        self.enabled = enabled
        self.allowForceClick = allowForceClick
        self.onToggleQuickLook = onToggleQuickLook
        super.init(frame: .zero)
        pressureConfiguration = NSPressureConfiguration(pressureBehavior: .primaryDeepClick)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard enabled else { return nil }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        guard enabled else { return super.mouseDown(with: event) }
        downPoint = event.locationInWindow
        if allowForceClick {
            _ = machine.handle(.mouseDown(.deepClick))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if let downPoint, hypot(event.locationInWindow.x - downPoint.x, event.locationInWindow.y - downPoint.y) >= 4 {
            _ = machine.handle(.dragged)
        }
    }

    override func pressureChange(with event: NSEvent) {
        guard allowForceClick else { return super.pressureChange(with: event) }
        let effects = machine.handle(.pressure(stage: event.stage, pressure: Double(event.pressure)))
        for effect in effects where effect == .triggerDeepClick {
            Haptic.pop()
            onToggleQuickLook()
        }
    }

    override func mouseUp(with event: NSEvent) {
        let effects = machine.handle(.mouseUp(pointerInsidePeek: false))
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        downPoint = nil
        if !effects.contains(.swallowClick), inside {
            onToggleQuickLook()
        }
    }
}

/// Dismisses the open Shelf when the user pushes two fingers back toward the bar edge over the Shelf header.
@MainActor
final class ShelfHeaderDismissController {
    private var machine = TrackpadPullStateMachine(configuration: .init(deadzone: 4, armDistance: 34, commitDistance: 62))

    func accepts(_ event: NSEvent) -> Bool {
        event.hasPreciseScrollingDeltas
    }

    func handle(_ event: NSEvent, atBottom: Bool, dismiss: () -> Void) {
        // Pushing toward the bar is the opposite direction of pulling out from the bar.
        let pushDelta = -event.trackpadPullOutDelta(barAtBottom: atBottom)
        let effects = machine.handle(.scroll(
            pullDelta: pushDelta,
            crossDelta: Double(event.scrollingDeltaX),
            precise: event.hasPreciseScrollingDeltas,
            phase: event.trackpadScrollPhase,
            momentum: event.trackpadMomentumPhase
        ))
        for effect in effects {
            switch effect {
            case .armedTick:
                Haptic.detent()
            case .commit:
                Haptic.pop()
                dismiss()
            case .updateProgress, .retract:
                break
            }
        }
    }
}
