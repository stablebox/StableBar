import AppKit
import SwiftUI

/// Live 2-finger trackpad rotation state for a Shelf image or PDF item.
struct ShelfRotationPreview: Equatable {
    let itemID: UUID
    let displayDegrees: Double
    let snappedDegrees: Int
}

/// Live 2-finger pinch scale preview for a Shelf file item triggering Quick Look.
struct ShelfPinchPreview: Equatable {
    let itemID: UUID
    let scale: Double
}

/// Live 2-finger horizontal swipe state for a Shelf row (right to pin/unpin, left to remove).
struct ShelfRowSwipeState: Equatable {
    let itemID: UUID
    let offset: Double
    let armed: TrackpadRowSwipeMachine.Direction?
}

/// Captures 2-finger pinch-out (open Quick Look) and pinch-in (close Quick Look) on a Shelf file row.
@MainActor
final class ShelfPinchQuickLookController {
    private static let threshold = 0.14
    private var accumulated = 0.0
    private var triggered = false

    func handle(
        _ magnification: Double,
        phase: TrackpadScrollPhase,
        itemID: UUID,
        onPreview: (ShelfPinchPreview?) -> Void,
        onOpen: () -> Void,
        onClose: () -> Void
    ) {
        if phase == .began {
            accumulated = 0
            triggered = false
        }
        if phase == .ended || phase == .cancelled {
            accumulated = 0
            triggered = false
            onPreview(nil)
            return
        }
        accumulated += magnification
        let clampedScale = min(max(1 + accumulated * 0.7, 0.88), 1.24)
        onPreview(ShelfPinchPreview(itemID: itemID, scale: clampedScale))
        guard !triggered else { return }
        if accumulated >= Self.threshold {
            triggered = true
            Haptic.pop()
            onOpen()
        } else if accumulated <= -Self.threshold {
            triggered = true
            Haptic.detent()
            onClose()
        }
    }
}

/// Captures 2-finger horizontal swipe on a Shelf row without intercepting vertical list scrolling.
@MainActor
final class ShelfRowSwipeController {
    private var machine = TrackpadRowSwipeMachine()
    private var activeID: UUID?

    func accepts(_ event: NSEvent, itemID: UUID) -> Bool {
        guard event.hasPreciseScrollingDeltas else { return false }
        if activeID == itemID && machine.isHorizontal { return true }
        return abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) * 1.3
    }

    func handle(
        _ event: NSEvent,
        itemID: UUID,
        onUpdate: (ShelfRowSwipeState?) -> Void,
        onPin: () -> Void,
        onRemove: () -> Void
    ) {
        if activeID != itemID {
            _ = machine.handle(.cancel)
            activeID = itemID
        }
        let effects = machine.handle(.scroll(
            deltaX: event.trackpadPhysicalRightDelta,
            deltaY: event.trackpadPhysicalUpDelta,
            precise: event.hasPreciseScrollingDeltas,
            phase: event.trackpadScrollPhase,
            momentum: event.trackpadMomentumPhase
        ))
        for effect in effects {
            switch effect {
            case let .update(offset, armed):
                if abs(offset) < 0.5 && armed == nil {
                    onUpdate(nil)
                    if machine.mode == .idle { activeID = nil }
                } else {
                    onUpdate(ShelfRowSwipeState(itemID: itemID, offset: offset, armed: armed))
                }
            case .armedTick:
                Haptic.detent()
            case let .commit(direction):
                Haptic.pop()
                switch direction {
                case .right: onPin()
                case .left: onRemove()
                }
            }
        }
    }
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
            self.downPoint = nil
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
        if !effects.contains(.swallowClick), inside, downPoint != nil {
            onToggleQuickLook()
        }
        downPoint = nil
    }
}
