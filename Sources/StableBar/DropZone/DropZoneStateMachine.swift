import Foundation

/// Where a drop can land: one of the overlay's targets, by its id, or a docked app's icon on the bar.
enum DropSlot: Hashable, Sendable {
    case target(String)
    case dockedApp(String)
}

/// What a drag over the top of the screen does: it arms the drop zone, whose overlay hangs under the bar with a slot per
/// target, highlights the slot under the pointer and runs the target dropped on; the shelf opens on its own, and
/// masking hides both, such as during a screen share. Its owner, `DropZone`, shows the overlay and the shelf, times the
/// grace before a drag that left disarms the zone, and runs the targets.
struct DropZoneStateMachine: StateMachine, Equatable {
    enum Mode: Equatable, Sendable {
        case idle
        /// A drag StableBar can take is over the bar or the overlay.
        case armed
        case hoveringSlot(DropSlot)
        /// Running the target dropped on.
        case processing(DropSlot)
        case shelfOpen
        /// Hidden, such as while the screen is shared: nothing arms the zone or opens the shelf.
        case masked
    }

    enum Event: Equatable {
        /// Whether the overlay shows during a drag. Docked app icons take drops either way.
        case configure(overlay: Bool)
        /// Whether the shelf currently holds items.
        case shelfItemsChanged(Bool)
        /// Whether edge tabs are suppressed—every visible bar already has a Shelf widget, or no bar is visible.
        case shelfWidgetChanged(Bool)
        case dragEntered
        /// The slot under the pointer, or none.
        case dragMoved(DropSlot?)
        /// The drag left the bar or the overlay, which it may reach next.
        case dragExited
        case graceEnded(Int)
        case dropped(DropSlot?)
        /// The drag ended without a drop here.
        case dragEnded
        case processingFinished
        /// A drop that put items on the shelf finished, so open the shelf right away.
        case shelfDropFinished
        case openShelf
        /// Items dropped on the edge tab finished going onto the shelf: open it now, or once a newer drag is done.
        case edgeTabDropAdded
        case closeShelf
        case toggleShelf
        /// The left button went down or up outside the shelf: a click closes it, but a press that became a drag, such
        /// as of a file in Finder, leaves it open to take the drop.
        case pressedOutside(CGPoint)
        case releasedOutside(CGPoint)
        case mask(Bool)
        /// A drag from another app is `distance` points from the bar's edge, before it reaches the bar.
        case dragApproached(distance: Double)
        /// The drag ended, or left the bar's reach or its ends.
        case dragWentAway
        /// Two fingers on the trackpad pull the bar out, from 0 to 1, whether or not the overlay shows during a drag.
        case pulled(Double)
        case pullEnded
    }

    enum Effect: Equatable {
        case showOverlay
        case hideOverlay
        case highlight(DropSlot?)
        case startGraceTimer(seconds: Double, Int)
        case run(DropSlot)
        case showShelf
        /// Opens the shelf where a drop landed: out of the overlay when it showed, otherwise at the bar dropped on.
        case showDroppedShelf(fromOverlay: Bool)
        case hideShelf
        case showEdgeTab
        case hideEdgeTab
        /// Swells the bar toward an approaching drag, from 0 at the edge of its reach to 1 at the bar, or with a pull.
        case bulge(Double)
        case flattenBulge
    }

    /// How long a drag can be away from the bar and the overlay, crossing between them, before the zone disarms.
    static let grace = 0.35
    /// How far from the bar's edge, in points, a drag starts swelling the bar.
    static let approachReach = 150.0

    private(set) var mode = Mode.idle
    private(set) var showsOverlay = false
    private(set) var hasShelfItems = false
    private(set) var hasShelfWidget = false
    private(set) var edgeTabOut = false
    private(set) var bulging = false
    private var overlayOut = false
    private var timers = 0
    /// The drop still running when the zone was masked, which unmasking waits for, so its end can't finish a later one.
    private var runningWhileMasked: DropSlot?
    private var pressedOutsideAt: CGPoint?
    /// An edge-tab drop finished while a newer drag held the zone; the shelf opens when the zone is idle again.
    private var opensShelfWhenIdle = false

    /// Whether a drop now lands on a slot.
    var slot: DropSlot? {
        if case let .hoveringSlot(slot) = mode { slot } else { nil }
    }

    private var wantsEdgeTab: Bool {
        hasShelfItems && !hasShelfWidget && !overlayOut && mode != .shelfOpen && mode != .masked
    }

    mutating func handle(_ event: Event) -> [Effect] {
        var effects = transition(event)
        syncEdgeTab(&effects)
        // Only an idle zone swells: once the drag arms it, or it's masked or showing the shelf, the bulge goes.
        if bulging, mode != .idle {
            bulging = false
            effects.insert(.flattenBulge, at: 0)
        }
        return effects
    }

    private mutating func transition(_ event: Event) -> [Effect] {
        switch event {
        case let .configure(overlay):
            showsOverlay = overlay
            guard !overlay else { return [] }
            guard overlayOut else { return flattenBulge() }
            overlayOut = false
            return [.hideOverlay]
        case let .shelfItemsChanged(hasItems):
            hasShelfItems = hasItems
            return []
        case let .shelfWidgetChanged(hasWidget):
            hasShelfWidget = hasWidget
            return []
        case .dragEntered:
            switch mode {
            case .idle:
                mode = .armed
                timers += 1
                guard showsOverlay else { return [] }
                overlayOut = true
                return [.showOverlay]
            case .armed, .hoveringSlot:
                // Back over the bar or the overlay before the grace ran out.
                timers += 1
                return []
            case .shelfOpen:
                // The overlay, with its own Shelf target, takes over where the open shelf hangs.
                mode = .idle
                return [.hideShelf] + transition(.dragEntered)
            case .processing, .masked:
                return []
            }
        case let .dragMoved(slot):
            switch mode {
            case .armed, .hoveringSlot:
                timers += 1
                let next: Mode = slot.map(Mode.hoveringSlot) ?? .armed
                guard next != mode else { return [] }
                mode = next
                return [.highlight(slot)]
            case .idle, .shelfOpen:
                return transition(.dragEntered) + transition(.dragMoved(slot))
            case .processing, .masked:
                return []
            }
        case .dragExited:
            guard mode == .armed || slot != nil else { return [] }
            timers += 1
            var effects: [Effect] = slot == nil ? [] : [.highlight(nil)]
            mode = .armed
            effects.append(.startGraceTimer(seconds: Self.grace, timers))
            return effects
        case let .graceEnded(timer):
            guard mode == .armed, timer == timers else { return [] }
            return disarm()
        case let .dropped(slot):
            guard mode == .armed || self.slot != nil else { return [] }
            guard let slot else { return disarm() }
            mode = .processing(slot)
            return [.run(slot)]
        case .dragEnded:
            guard mode == .armed || slot != nil else { return [] }
            return disarm()
        case .processingFinished:
            if mode == .masked {
                runningWhileMasked = nil
                return []
            }
            guard case .processing = mode else { return [] }
            return disarm()
        case .shelfDropFinished:
            if mode == .masked {
                runningWhileMasked = nil
                return []
            }
            guard case .processing = mode else { return [] }
            timers += 1
            let hadOverlay = overlayOut
            overlayOut = false
            opensShelfWhenIdle = false
            mode = .shelfOpen
            pressedOutsideAt = nil
            return [.showDroppedShelf(fromOverlay: hadOverlay)]
        case .edgeTabDropAdded:
            switch mode {
            case .idle: return transition(.openShelf)
            case .armed, .hoveringSlot, .processing: opensShelfWhenIdle = true
            case .shelfOpen, .masked: break
            }
            return []
        case .openShelf:
            guard mode == .idle else { return [] }
            opensShelfWhenIdle = false
            mode = .shelfOpen
            pressedOutsideAt = nil
            return [.showShelf]
        case .closeShelf:
            guard mode == .shelfOpen else { return [] }
            mode = .idle
            return [.hideShelf]
        case .toggleShelf:
            return transition(mode == .shelfOpen ? .closeShelf : .openShelf)
        case let .pressedOutside(point):
            pressedOutsideAt = mode == .shelfOpen ? point : nil
            return []
        case let .releasedOutside(point):
            defer { pressedOutsideAt = nil }
            guard let pressed = pressedOutsideAt, hypot(point.x - pressed.x, point.y - pressed.y) < 5 else { return [] }
            return transition(.closeShelf)
        case let .mask(masked):
            if masked {
                guard mode != .masked else { return [] }
                opensShelfWhenIdle = false
                var effects: [Effect] = []
                if overlayOut { effects.append(.hideOverlay) }
                if mode == .shelfOpen { effects.append(.hideShelf) }
                if case let .processing(slot) = mode { runningWhileMasked = slot }
                overlayOut = false
                timers += 1
                mode = .masked
                return effects
            }
            guard mode == .masked else { return [] }
            mode = runningWhileMasked.map(Mode.processing) ?? .idle
            runningWhileMasked = nil
            return []
        case let .dragApproached(distance):
            guard showsOverlay, mode == .idle, distance > 0, distance < Self.approachReach else { return flattenBulge() }
            bulging = true
            return [.bulge(1 - distance / Self.approachReach)]
        case .dragWentAway, .pullEnded:
            return flattenBulge()
        case let .pulled(progress):
            guard mode == .idle else { return [] }
            bulging = true
            return [.bulge(progress)]
        }
    }

    private mutating func flattenBulge() -> [Effect] {
        guard bulging else { return [] }
        bulging = false
        return [.flattenBulge]
    }

    private mutating func syncEdgeTab(_ effects: inout [Effect]) {
        guard wantsEdgeTab != edgeTabOut else { return }
        edgeTabOut = wantsEdgeTab
        effects.append(edgeTabOut ? .showEdgeTab : .hideEdgeTab)
    }

    private mutating func disarm() -> [Effect] {
        timers += 1
        mode = .idle
        var effects: [Effect] = []
        if overlayOut {
            overlayOut = false
            effects.append(.hideOverlay)
        }
        return opensShelfWhenIdle ? effects + transition(.openShelf) : effects
    }
}

/// Where the overlay's slots sit, in its own coordinates with the origin at the bottom left.
enum DropZoneLayout {
    static let slotSize = CGSize(width: 92, height: 76)
    static let gap: CGFloat = 8
    static let padding: CGFloat = 10

    static func size(slots: Int) -> CGSize {
        let count = CGFloat(max(slots, 1))
        return CGSize(width: padding * 2 + count * slotSize.width + (count - 1) * gap, height: padding * 2 + slotSize.height)
    }

    static func frame(ofSlot index: Int) -> CGRect {
        CGRect(x: padding + CGFloat(index) * (slotSize.width + gap), y: padding, width: slotSize.width, height: slotSize.height)
    }

    /// The slot under `point`, if any, among `slots`.
    static func slot(at point: CGPoint, slots: Int) -> Int? {
        (0..<slots).first { frame(ofSlot: $0).contains(point) }
    }
}

/// Where the tucked shelf tab sits relative to the bar and screen (AppKit coordinates, origin bottom-left).
struct DropShelfEdgeTabPlacement: Equatable, Sendable {
    enum Style: Equatable, Sendable {
        /// Seamless extension descending directly from a notched display's camera housing.
        case underNotch
        /// Flush against a top-edge bar.
        case topAttached
        /// Flush against a bottom-edge bar.
        case bottomAttached
        /// Detached pill near a floating bar (for example, transparent or island setups).
        case floating
    }

    let frame: CGRect
    let style: Style
    let atBottom: Bool
    /// Top padding covered by the hardware notch so content sits cleanly below it.
    let topInset: CGFloat
}

/// One connected screen's bar and Shelf widget state, used to decide where tucked edge tabs appear.
struct DropShelfScreen: Equatable, Sendable {
    let id: UInt32
    let hasVisibleBar: Bool
    let hasShelfWidget: Bool
}

enum DropShelfEdgeTabLayout {
    static let height: CGFloat = 26
    static let minWidth: CGFloat = 84
    static let maxWidth: CGFloat = 128
    static let floatingGap: CGFloat = 4
    static let edgeInset: CGFloat = 12

    /// Screens with a visible bar that lack a Shelf widget, so each gets a tucked edge tab.
    static func displays(in screens: [DropShelfScreen]) -> [UInt32] {
        screens.filter { $0.hasVisibleBar && !$0.hasShelfWidget }.map(\.id)
    }

    /// Keeps `x` only when it falls on `screenFrame`, so a drop from another display doesn't pin the shelf to an edge.
    static func horizontalCoordinate(_ x: CGFloat?, on screenFrame: CGRect) -> CGFloat? {
        guard let x, x >= screenFrame.minX, x <= screenFrame.maxX else { return nil }
        return x
    }

    static func style(screenFrame: CGRect, barFrame: CGRect?, notch: ClosedRange<CGFloat>?,
                      barIsFloating: Bool) -> DropShelfEdgeTabPlacement.Style {
        let atBottom = barFrame.map { $0.midY < screenFrame.midY } ?? false
        if !atBottom, let notch, notch.upperBound > notch.lowerBound { return .underNotch }
        if atBottom {
            let flush = !barIsFloating && (barFrame.map { $0.minY <= screenFrame.minY + 1 } ?? true)
            return flush ? .bottomAttached : .floating
        }
        let flush = !barIsFloating && (barFrame.map { $0.maxY >= screenFrame.maxY - 1 } ?? true)
        return flush ? .topAttached : .floating
    }

    static func place(size: CGSize, screenFrame: CGRect, visibleFrame: CGRect, barFrame: CGRect?,
                      notch: ClosedRange<CGFloat>?, notchHeight: CGFloat,
                      barIsFloating: Bool) -> DropShelfEdgeTabPlacement {
        let style = style(screenFrame: screenFrame, barFrame: barFrame, notch: notch, barIsFloating: barIsFloating)
        let atBottom = barFrame.map { $0.midY < screenFrame.midY } ?? false
        let height = max(size.height, Self.height)

        if style == .underNotch, let notch {
            // Match the hardware notch width and start at the top of the screen so the tab fuses with it without a seam.
            let notchWidth = notch.upperBound - notch.lowerBound
            let finalWidth = max(min(max(size.width, minWidth), maxWidth), notchWidth)
            let notchCenterX = screenFrame.minX + (notch.lowerBound + notch.upperBound) / 2
            let x = clampX(notchCenterX - finalWidth / 2, width: finalWidth, in: screenFrame)
            let topInset = max(notchHeight, 0)
            let totalHeight = topInset + height
            return DropShelfEdgeTabPlacement(
                frame: CGRect(x: x.rounded(), y: (screenFrame.maxY - totalHeight).rounded(),
                              width: finalWidth.rounded(.up), height: totalHeight.rounded(.up)),
                style: .underNotch,
                atBottom: false,
                topInset: topInset.rounded()
            )
        }

        let width = min(max(size.width, minWidth), maxWidth)
        let x = clampX(screenFrame.midX - width / 2, width: width, in: visibleFrame)

        if atBottom {
            let barTop = barFrame?.maxY ?? visibleFrame.minY
            let y = style == .bottomAttached ? barTop : barTop + floatingGap
            return DropShelfEdgeTabPlacement(
                frame: CGRect(x: x.rounded(), y: y.rounded(), width: width.rounded(.up), height: height.rounded(.up)),
                style: style,
                atBottom: true,
                topInset: 0
            )
        }

        let barBottom = barFrame?.minY ?? screenFrame.maxY
        let y = style == .topAttached ? barBottom - height : barBottom - floatingGap - height
        return DropShelfEdgeTabPlacement(
            frame: CGRect(x: x.rounded(), y: y.rounded(), width: width.rounded(.up), height: height.rounded(.up)),
            style: style,
            atBottom: false,
            topInset: 0
        )
    }

    private static func clampX(_ rawX: CGFloat, width: CGFloat, in bounds: CGRect) -> CGFloat {
        let minX = bounds.minX + edgeInset
        let maxX = max(minX, bounds.maxX - width - edgeInset)
        return min(max(rawX, minX), maxX)
    }
}
