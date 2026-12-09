import AppKit
import Observation
import SwiftUI

/// The command palette's card, the whole cross of the search field and its arms, and the window padding around it. The
/// transparent panel leaves room around the card so drag banking, wall-impact squash, refusal shake, lifting shadow and
/// opening scale animate without clipping against the window edge. A small screen shrinks the card.
enum PaletteCardLayout {
    static let width: CGFloat = CruciformLayout.panel.width
    static let maxHeight: CGFloat = CruciformLayout.panel.height
    static let size = CGSize(width: width, height: maxHeight)
    /// The rows the selection motion measures its travel in.
    static let rowHeight: CGFloat = 44
    static let rowSpacing: CGFloat = 2
    static let listVerticalPadding: CGFloat = 6
    static let listHorizontalPadding: CGFloat = 8

    static let horizontalInset: CGFloat = 64
    static let topInset: CGFloat = 52
    static let bottomInset: CGFloat = 76

    static let panelSize = CGSize(width: width + horizontalInset * 2, height: maxHeight + topInset + bottomInset)

    /// Top and bottom Y coordinates of row `index` in a list of rows.
    static func rowFrame(at index: Int) -> (top: CGFloat, bottom: CGFloat) {
        let top = listVerticalPadding + CGFloat(index) * (rowHeight + rowSpacing)
        return (top, top + rowHeight)
    }

    /// The padded `NSPanel` frame that places the card at `cardFrame` in screen coordinates.
    static func windowFrame(for cardFrame: CGRect) -> CGRect {
        CGRect(x: cardFrame.minX - horizontalInset,
               y: cardFrame.minY - bottomInset,
               width: cardFrame.width + horizontalInset * 2,
               height: cardFrame.height + topInset + bottomInset)
    }

    /// The card frame in screen coordinates for a padded `NSPanel` frame.
    static func cardFrame(for windowFrame: CGRect) -> CGRect {
        CGRect(x: windowFrame.minX + horizontalInset,
               y: windowFrame.minY + bottomInset,
               width: windowFrame.width - horizontalInset * 2,
               height: windowFrame.height - topInset - bottomInset)
    }

    /// The full-size card's rectangle in AppKit window coordinates (origin bottom-left).
    static let cardRectInWindow = cardRect(inWindowOf: panelSize)

    /// The card's rectangle in AppKit window coordinates (origin bottom-left) in a padded window of `size`.
    static func cardRect(inWindowOf size: CGSize) -> CGRect {
        CGRect(x: horizontalInset, y: bottomInset, width: size.width - horizontalInset * 2, height: size.height - topInset - bottomInset)
    }
}

/// Which edge of the palette card just struck a screen boundary during a throw.
enum PaletteImpactEdge: Equatable, Sendable {
    case leading, trailing, top, bottom
}

/// Which edges of `visible` have another display immediately beyond them, so dragging glides across monitors without
/// hitting an artificial rubber-band wall at the interior seam.
struct PaletteOpenEdges: OptionSet, Equatable, Sendable {
    let rawValue: Int
    static let leading  = PaletteOpenEdges(rawValue: 1 << 0)
    static let trailing = PaletteOpenEdges(rawValue: 1 << 1)
    static let top      = PaletteOpenEdges(rawValue: 1 << 2)
    static let bottom   = PaletteOpenEdges(rawValue: 1 << 3)

    /// Computes which sides of `screen` border any other frame in `allScreens`.
    static func of(_ screen: CGRect, among allScreens: [CGRect]) -> PaletteOpenEdges {
        var open: PaletteOpenEdges = []
        let tolerance: CGFloat = 2
        for other in allScreens where other != screen {
            let overlapsY = other.maxY > screen.minY + tolerance && other.minY < screen.maxY - tolerance
            let overlapsX = other.maxX > screen.minX + tolerance && other.minX < screen.maxX - tolerance
            if overlapsY && abs(other.maxX - screen.minX) <= tolerance { open.insert(.leading) }
            if overlapsY && abs(other.minX - screen.maxX) <= tolerance { open.insert(.trailing) }
            if overlapsX && abs(other.minY - screen.maxY) <= tolerance { open.insert(.top) }
            if overlapsX && abs(other.maxY - screen.minY) <= tolerance { open.insert(.bottom) }
        }
        return open
    }
}

/// Pure screen-edge bounds, magnetic center alignment and rubber-band resistance for dragging and throwing the palette.
struct PaletteDragBounds: Equatable {
    static let edgeResistanceLimit = 30.0
    static let magnetRadius = 15.0
    static let snapEnterRadius = 6.0
    static let snapExitRadius = 11.0

    let minX: Double
    let maxX: Double
    let minY: Double
    let maxY: Double
    let centerX: Double
    let openEdges: PaletteOpenEdges

    /// Legal origins for a card of `card` size so it stays inside `visible`.
    init(visible: CGRect, openEdges: PaletteOpenEdges = [], card: CGSize = PaletteCardLayout.size) {
        let left = Double(visible.minX)
        let right = Double(max(visible.minX, visible.maxX - card.width))
        let topLimit = Double(visible.maxY - card.height)
        let bottomLimit = Double(visible.minY)
        minX = left
        maxX = right
        minY = min(bottomLimit, topLimit)
        maxY = topLimit
        centerX = min(max(Double(visible.midX - card.width / 2), left), right)
        self.openEdges = openEdges
    }

    func clamp(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(Double(point.x), minX), maxX),
                y: min(max(Double(point.y), minY), maxY))
    }

    /// Softens motion past any outer screen edge with rubber-band resistance instead of hard-clipping or vanishing offscreen.
    func rubberBanded(_ point: CGPoint, respectOpenEdges: Bool = false) -> CGPoint {
        let lowX = respectOpenEdges && openEdges.contains(.leading)
        let highX = respectOpenEdges && openEdges.contains(.trailing)
        let lowY = respectOpenEdges && openEdges.contains(.bottom)
        let highY = respectOpenEdges && openEdges.contains(.top)
        return CGPoint(x: Self.axis(Double(point.x), min: minX, max: maxX, openLow: lowX, openHigh: highX),
                       y: Self.axis(Double(point.y), min: minY, max: maxY, openLow: lowY, openHigh: highY))
    }

    /// Applies gentle magnetic attraction toward horizontal screen center while inside `magnetRadius`, rubber-banding
    /// outer walls while gliding freely across interior multi-display seams.
    func dragged(raw: CGPoint) -> CGPoint {
        let openLowX = openEdges.contains(.leading), openHighX = openEdges.contains(.trailing)
        let openLowY = openEdges.contains(.bottom), openHighY = openEdges.contains(.top)
        let x: Double
        if (!openLowX && Double(raw.x) < minX) || (!openHighX && Double(raw.x) > maxX) {
            x = Self.axis(Double(raw.x), min: minX, max: maxX, openLow: openLowX, openHigh: openHighX)
        } else {
            let dx = Double(raw.x) - centerX
            if abs(dx) < Self.magnetRadius {
                // The pull fades out toward the radius, where the card is back on the pointer with no jump.
                let ratio = abs(dx) / Self.magnetRadius
                let ease = ratio * ratio * (3 - 2 * ratio)
                x = centerX + dx * (pow(ratio, 1.8) * 0.42 * (1 - ease) + ease)
            } else {
                x = Double(raw.x)
            }
        }
        return CGPoint(x: x, y: Self.axis(Double(raw.y), min: minY, max: maxY, openLow: openLowY, openHigh: openHighY))
    }

    /// Which outer screen edge `point` crossed past `tolerance`, if any.
    func crossedEdge(_ point: CGPoint, tolerance: Double = 0) -> PaletteImpactEdge? {
        if Double(point.x) < minX - tolerance { return .leading }
        if Double(point.x) > maxX + tolerance { return .trailing }
        if Double(point.y) > maxY + tolerance { return .top }
        if Double(point.y) < minY - tolerance { return .bottom }
        return nil
    }

    private static func axis(_ value: Double, min low: Double, max high: Double,
                             openLow: Bool = false, openHigh: Bool = false) -> Double {
        if !openLow && value < low { return low + rubberBand(value - low, limit: edgeResistanceLimit) }
        if !openHigh && value > high { return high + rubberBand(value - high, limit: edgeResistanceLimit) }
        return value
    }
}

/// Snapshot kept visible while the palette animates out, so the chosen command confirms and departs cleanly instead of
/// flashing empty arms once the state machine clears its state.
struct PaletteDepartingSnapshot: Equatable {
    let scope: CommandPaletteStateMachine.Scope
    let query: String
    let results: [RankedPaletteCommand]
    let selection: Int?
    let chosenID: String?
    /// The whole search as it was, arms and focus included, which the cross draws while it leaves.
    var machine: CommandPaletteStateMachine?
}

/// Drives the floating selection sled behind the palette's rows: its leading edge shoots ahead and its trailing edge
/// stretches behind with volume-preserving squeeze, ticking a detent on each row, thunking on wrap or dead-end
/// boundaries, and notifying its owner so the housing recoils by Newton's third law.
@Observable @MainActor
final class PaletteSelectionMotion {
    let top: Spring
    let bottom: Spring
    let opacity: Spring
    let bump: Spring
    let commit: Spring
    let rowPress: Spring
    private(set) var visibleIndex: Int?
    /// Fired when user-driven movement imparts vertical momentum (`down` / `wrapped`) so the card recoils subtly.
    @ObservationIgnored var onImpulse: ((_ down: Bool, _ wrapped: Bool) -> Void)?
    @ObservationIgnored private let clock: SpringClock

    init(clock: SpringClock = .shared) {
        self.clock = clock
        top = Spring(Double(PaletteCardLayout.listVerticalPadding), role: .snap, epsilon: 0.05, clock: clock)
        bottom = Spring(Double(PaletteCardLayout.listVerticalPadding + PaletteCardLayout.rowHeight), role: .snap, epsilon: 0.05, clock: clock)
        opacity = Spring(0, role: .quick, epsilon: 0.002, clock: clock, fades: true)
        bump = Spring(0, role: .press, epsilon: 0.02, clock: clock)
        commit = Spring(0, role: .press, epsilon: 0.002, clock: clock, fades: true)
        rowPress = Spring(0, role: .press, epsilon: 0.002, clock: clock, fades: true)
    }

    var pillHeight: CGFloat { max(14, CGFloat(bottom.value - top.value)) }
    var pillY: CGFloat { CGFloat(top.value + bump.value * clock.feel.travel) }

    /// Volume-preserving horizontal squeeze as the sled stretches rapidly across rows, plus press/commit compression.
    var pillScaleX: Double {
        let travel = clock.feel.travel
        let stretchRatio = max(0, (bottom.value - top.value) / Double(PaletteCardLayout.rowHeight) - 1)
        let elasticSqueeze = min(stretchRatio * 0.018, 0.026)
        let pressCompress = 0.014 * rowPress.value + 0.018 * commit.value
        return 1 - (elasticSqueeze + pressCompress) * travel
    }

    var pillScaleY: Double {
        let travel = clock.feel.travel
        return 1 - (0.024 * rowPress.value + 0.028 * commit.value) * travel
    }

    /// Moves the sled to `index`. User-driven moves stretch with `.lead`/`.trail` and tick a detent; a multi-row wrap
    /// lands softly from the opposite edge with a boundary thunk instead of streaking across the whole list.
    func move(to index: Int?, rowCount: Int, userDriven: Bool, wrapped: Bool = false) {
        guard let index, index >= 0, index < rowCount else {
            visibleIndex = nil
            opacity.to(0)
            return
        }
        let target = PaletteCardLayout.rowFrame(at: index)
        let targetTop = Double(target.top), targetBottom = Double(target.bottom)
        let previous = visibleIndex
        visibleIndex = index

        guard let previous, opacity.target > 0 else {
            top.jump(targetTop)
            bottom.jump(targetBottom)
            opacity.to(1)
            return
        }

        guard previous != index else {
            opacity.to(1)
            return
        }

        if wrapped && abs(index - previous) > 1 {
            let fromTop = index == 0
            let arrivalOffset = (fromTop ? -12.0 : 12.0) * clock.feel.travel
            top.role = .snap
            bottom.role = .snap
            top.jump(targetTop + arrivalOffset)
            bottom.jump(targetBottom + arrivalOffset)
            top.to(targetTop)
            bottom.to(targetBottom)
            opacity.to(1)
            if userDriven {
                Haptic.thunk(clock)
                onImpulse?(fromTop, true)
            }
            return
        }

        let movingDown = index > previous
        if userDriven {
            top.role = movingDown ? .trail : .lead
            bottom.role = movingDown ? .lead : .trail
            Haptic.detent(clock)
            onImpulse?(movingDown, false)
        } else {
            top.role = .snap
            bottom.role = .snap
        }
        top.to(targetTop)
        bottom.to(targetBottom)
        opacity.to(1)
    }

    /// Nudges the sled and housing against a dead-end boundary (such as pressing arrows on a one-item list).
    func bumpBoundary(down: Bool) {
        Haptic.thunk(clock)
        onImpulse?(down, true)
        guard !clock.feel.reduced else { return }
        bump.kick(down ? 58 : -58)
    }

    /// Tactile pop when a command is executed by Return or click.
    func triggerCommit() {
        Haptic.pop(clock)
        rowPress.to(0)
        commit.jump(1)
        commit.to(0)
    }

    func setPressed(_ pressed: Bool) {
        rowPress.to(pressed ? 1 : 0)
    }

    func reset() {
        visibleIndex = nil
        opacity.jump(0)
        bump.jump(0)
        commit.jump(0)
        rowPress.jump(0)
    }
}

/// Complete physical simulation for the command palette: spring arrival and commit departure, pendulum-banked drag
/// and throw with volume-preserving wall-impact squash and rim glow, Newton's third-law recoil, magnetic center
/// alignment, refusal shake, scope-flip squeeze, specular rim light and mechanical footer keycaps.
@Observable @MainActor
final class PaletteMotion {
    enum KeyHint { case nav, submit, escape }

    let selection: PaletteSelectionMotion
    let reveal: Spring
    let lift: Spring
    let shake: Spring
    let x: Spring
    let y: Spring
    let recoilX: Spring
    let recoilY: Spring
    let bankZ: Spring
    let flipSqueeze: Spring
    let squashX: Spring
    let squashY: Spring
    let impactGlow: Spring
    let refusalGlow: Spring
    let lightX: Spring
    let keyNav: Spring
    let keyReturn: Spring
    let keyEscape: Spring

    private(set) var isDragging = false
    private(set) var snappedToCenter = false
    private(set) var closingForCommand = false
    private(set) var opensFromBottom = false
    private(set) var impactEdge: PaletteImpactEdge?
    private(set) var departing: PaletteDepartingSnapshot?

    @ObservationIgnored var onPositionUpdate: ((CGPoint) -> Void)?
    @ObservationIgnored var onPositionSettle: ((CGPoint) -> Void)?
    @ObservationIgnored var onHidden: (() -> Void)?

    @ObservationIgnored private let clock: SpringClock
    @ObservationIgnored private var visibilityGeneration = 0
    @ObservationIgnored private var isHiding = false
    @ObservationIgnored private var dragStartMouse = CGPoint.zero
    @ObservationIgnored private var dragStartOrigin = CGPoint.zero
    /// Horizontal lever arm from the card's center to where the user grabbed it (-1 left edge ... +1 right edge).
    @ObservationIgnored private var grabArmX = 0.0
    @ObservationIgnored private var dragBounds: PaletteDragBounds?
    /// The card's size on the screen it opened on, which a small screen shrinks.
    @ObservationIgnored private(set) var cardSize = PaletteCardLayout.size
    @ObservationIgnored private var saveOnSettle = false
    @ObservationIgnored private var edgeImpactPending = false
    @ObservationIgnored private var tiltDecayTimer: Int?
    @ObservationIgnored private var velocityX: PointerVelocity
    @ObservationIgnored private var velocityY: PointerVelocity

    private static let maxThrowSpeed = 2800.0
    private static let throwProjection = 0.11
    private static let throwVelocityScale = 0.62

    init(clock: SpringClock = .shared) {
        self.clock = clock
        selection = PaletteSelectionMotion(clock: clock)
        reveal = Spring(0, role: .snap, epsilon: 0.002, clock: clock, fades: true)
        lift = Spring(0, role: .press, epsilon: 0.002, clock: clock, fades: true)
        shake = Spring(0, role: .shake, epsilon: 0.05, clock: clock)
        x = Spring(0, role: .snap, epsilon: 0.2, clock: clock)
        y = Spring(0, role: .snap, epsilon: 0.2, clock: clock)
        recoilX = Spring(0, role: .press, epsilon: 0.02, clock: clock)
        recoilY = Spring(0, role: .press, epsilon: 0.02, clock: clock)
        bankZ = Spring(0, role: .press, epsilon: 0.01, clock: clock)
        flipSqueeze = Spring(0, role: .snap, epsilon: 0.02, clock: clock)
        squashX = Spring(0, role: .snap, epsilon: 0.001, clock: clock)
        squashY = Spring(0, role: .snap, epsilon: 0.001, clock: clock)
        impactGlow = Spring(0, role: .press, epsilon: 0.005, clock: clock, fades: true)
        refusalGlow = Spring(0, role: .press, epsilon: 0.005, clock: clock, fades: true)
        lightX = Spring(0.5, role: .follow, epsilon: 0.002, clock: clock)
        keyNav = Spring(0, role: .press, epsilon: 0.002, clock: clock, fades: true)
        keyReturn = Spring(0, role: .press, epsilon: 0.002, clock: clock, fades: true)
        keyEscape = Spring(0, role: .press, epsilon: 0.002, clock: clock, fades: true)
        velocityX = PointerVelocity(clock: clock)
        velocityY = PointerVelocity(clock: clock)

        x.onUpdate = { [weak self] in self?.positionMoved() }
        y.onUpdate = { [weak self] in self?.positionMoved() }
        x.onSettle = { [weak self] in self?.positionSettled() }
        y.onSettle = { [weak self] in self?.positionSettled() }
        selection.onImpulse = { [weak self] down, wrapped in self?.applySledRecoil(down: down, wrapped: wrapped) }
    }

    var feel: SpringFeel { clock.feel }

    /// Current card origin as drawn on screen, applying rubber-band resistance whenever a throw overshoots an edge.
    var drawnCardOrigin: CGPoint {
        let raw = CGPoint(x: x.value, y: y.value)
        guard !isDragging, let dragBounds else { return raw }
        return dragBounds.rubberBanded(raw)
    }

    /// Physical 2D affine transform and optical state of the palette card on the current frame.
    struct CardPose {
        let opacity: Double
        let scaleX: Double
        let scaleY: Double
        let scaleAnchor: UnitPoint
        let offsetX: Double
        let offsetY: Double
        let bankZ: Double
        let shadowOpacity: Double
        let shadowRadius: Double
        let shadowY: Double
        let specularX: Double
    }

    var cardPose: CardPose {
        let r = min(max(reveal.value, 0), 1)
        let travel = clock.feel.travel
        let opacity = isHiding ? r : smoothstep(r / 0.52)

        let revealScale: Double
        if isHiding {
            revealScale = closingForCommand ? (0.94 + 0.06 * r) : (0.965 + 0.035 * r)
        } else {
            revealScale = 0.935 + 0.065 * reveal.value
        }
        let liftScale = 1 + 0.022 * lift.value
        let commitScale = 1 - 0.016 * selection.commit.value
        let baseScale = 1 + (revealScale * liftScale * commitScale - 1) * travel

        // Volume-preserving impact squash + scope-flip squeeze (pure 2D affine so NSVisualEffectView never blanks).
        let sx = clampValue(squashX.value + abs(flipSqueeze.value) * 0.004, -0.055, 0.055) * travel
        let sy = clampValue(squashY.value, -0.055, 0.055) * travel
        let scaleX = baseScale * (1 - sx + sy * 0.45)
        let scaleY = baseScale * (1 - sy + sx * 0.45)

        let scaleAnchor: UnitPoint
        if impactGlow.value > 0.05, let impactEdge {
            scaleAnchor = switch impactEdge {
            case .leading: .leading
            case .trailing: .trailing
            case .top: .top
            case .bottom: .bottom
            }
        } else if isDragging || lift.value > 0.05 {
            scaleAnchor = .center
        } else {
            scaleAnchor = opensFromBottom ? .bottom : .top
        }

        let dir = opensFromBottom ? 1.0 : -1.0
        let dropDistance = isHiding ? (closingForCommand ? 10.0 : 12.0) * dir : 18.0 * dir
        let offsetX = (shake.value + rubberBand(recoilX.value, limit: 4.5)) * travel
        let clampedRecoil = rubberBand(recoilY.value, limit: 4.5)
        let offsetY = ((1 - reveal.value) * dropDistance - 4.0 * lift.value + clampedRecoil) * travel

        let bank = rubberBand(bankZ.value, limit: 5.5) * travel
        let shadowOpacity = 0.26 + 0.10 * lift.value
        let shadowRadius = 24.0 + 16.0 * lift.value * travel
        let shadowY = 12.0 + 10.0 * lift.value * travel
        let specularX = clampValue(lightX.value + (flipSqueeze.value * 0.02 + bank * 0.025) * travel, 0.08, 0.92)

        return CardPose(opacity: opacity, scaleX: scaleX, scaleY: scaleY, scaleAnchor: scaleAnchor,
                        offsetX: offsetX, offsetY: offsetY, bankZ: bank, shadowOpacity: shadowOpacity,
                        shadowRadius: shadowRadius, shadowY: shadowY, specularX: specularX)
    }

    /// Puts the card at rest, fully shown in place, for a palette drawn offscreen without a panel.
    func settleOpen() {
        reveal.jump(1)
    }

    func show(cardFrame: CGRect, visible: CGRect, fromBottom: Bool = false) {
        visibilityGeneration += 1
        isHiding = false
        closingForCommand = false
        opensFromBottom = fromBottom
        departing = nil
        isDragging = false
        snappedToCenter = false
        saveOnSettle = false
        edgeImpactPending = false
        impactEdge = nil
        clock.cancel(tiltDecayTimer)
        tiltDecayTimer = nil
        selection.reset()
        cardSize = cardFrame.size
        dragBounds = PaletteDragBounds(visible: visible, card: cardSize)
        lift.jump(0)
        shake.jump(0)
        recoilX.jump(0)
        recoilY.jump(0)
        bankZ.jump(0)
        flipSqueeze.jump(0)
        squashX.jump(0)
        squashY.jump(0)
        impactGlow.jump(0)
        refusalGlow.jump(0)
        x.jump(Double(cardFrame.origin.x))
        y.jump(Double(cardFrame.origin.y))
        onPositionUpdate?(cardFrame.origin)
        reveal.onSettle = nil
        reveal.role = .snap
        reveal.to(1)
    }

    func hide(forCommand: Bool, snapshot: PaletteDepartingSnapshot?) {
        visibilityGeneration += 1
        let token = visibilityGeneration
        isHiding = true
        closingForCommand = forCommand
        if let snapshot { departing = snapshot }
        if isDragging { cancelDrag() }
        reveal.role = .quick
        reveal.onSettle = { [weak self] in
            guard let self, self.isHiding, self.visibilityGeneration == token else { return }
            self.isHiding = false
            self.departing = nil
            self.selection.reset()
            self.onHidden?()
        }
        reveal.to(0, velocity: forCommand ? -4.2 : 0)
    }

    /// Horizontal shake, warm border flash and low thunk for disabled commands or empty submit.
    func refuse() {
        Haptic.thunk(clock)
        refusalGlow.jump(1)
        refusalGlow.to(0)
        guard !clock.feel.reduced else { return }
        shake.kick(190)
    }

    /// A detent as the focus or the selection moves a step.
    func detent() { Haptic.detent(clock) }

    /// A click as a switch flips in place.
    func click() { Haptic.pop(clock) }

    /// The focus pushed against the end of an arm: a low thunk, and the cross gives a little the way it was pushed, in
    /// points, before springing back.
    func pushBack(x: Double, y: Double) {
        Haptic.thunk(clock)
        guard !clock.feel.reduced else { return }
        recoilX.kick(x * 9)
        recoilY.kick(y * 9)
    }

    /// Elastic squeeze pulse when switching between Everything and Clipboard while open.
    func flipScope(toClipboard: Bool) {
        Haptic.pop(clock)
        guard !clock.feel.reduced else { return }
        flipSqueeze.kick(toClipboard ? 115 : -115)
    }

    /// Updates the pointer-tracked glass specular highlight along the card's top rim (normalized 0...1).
    func hoverLight(normalizedX: Double?) {
        lightX.to(normalizedX.map { clampValue($0, 0.05, 0.95) } ?? 0.5)
    }

    /// Brief tactile depression on the matching footer keycap when the user presses a navigation, submit or close key.
    func keyPulse(_ hint: KeyHint) {
        let spring: Spring = switch hint {
        case .nav: keyNav
        case .submit: keyReturn
        case .escape: keyEscape
        }
        spring.jump(1)
        spring.to(0)
    }

    /// Newton's third law: the sled launching down recoils the housing microscopically upward; wrapping around the list
    /// gives a firmer carousel-drum thump.
    private func applySledRecoil(down: Bool, wrapped: Bool) {
        guard !clock.feel.reduced else { return }
        recoilY.kick(wrapped ? (down ? 40 : -40) : (down ? -16 : 16))
    }

    // MARK: Drag, pendulum banking, throw, wall impact and spring home

    func beginDrag(mouse: CGPoint, cardOrigin: CGPoint, visible: CGRect,
                   openEdges: PaletteOpenEdges = [], grabOffsetX: Double = 0) {
        let bounds = PaletteDragBounds(visible: visible, openEdges: openEdges, card: cardSize)
        dragBounds = bounds
        saveOnSettle = false
        edgeImpactPending = false
        clock.cancel(tiltDecayTimer)
        tiltDecayTimer = nil
        x.jump(Double(cardOrigin.x))
        y.jump(Double(cardOrigin.y))
        dragStartMouse = mouse
        dragStartOrigin = cardOrigin
        grabArmX = clampValue(grabOffsetX / Double(cardSize.width / 2), -1, 1)
        isDragging = true
        snappedToCenter = abs(Double(cardOrigin.x) - bounds.centerX) <= PaletteDragBounds.snapEnterRadius
        velocityX.reset(Double(mouse.x))
        velocityY.reset(Double(mouse.y))
        lift.to(1)
    }

    func drag(mouse: CGPoint, visible: CGRect, openEdges: PaletteOpenEdges = []) {
        guard isDragging else { return }
        let bounds = PaletteDragBounds(visible: visible, openEdges: openEdges, card: cardSize)
        dragBounds = bounds
        velocityX.push(Double(mouse.x))
        velocityY.push(Double(mouse.y))
        let raw = CGPoint(x: dragStartOrigin.x + mouse.x - dragStartMouse.x,
                          y: dragStartOrigin.y + mouse.y - dragStartMouse.y)
        let dxCenter = abs(Double(raw.x) - bounds.centerX)
        if !snappedToCenter && dxCenter <= PaletteDragBounds.snapEnterRadius {
            snappedToCenter = true
            Haptic.detent(clock)
        } else if snappedToCenter && dxCenter > PaletteDragBounds.snapExitRadius {
            snappedToCenter = false
        }
        let drawn = bounds.dragged(raw: raw)
        x.jump(Double(drawn.x))
        y.jump(Double(drawn.y))
        onPositionUpdate?(drawn)

        if !clock.feel.reduced {
            let vx = clampValue(velocityX.value, -Self.maxThrowSpeed, Self.maxThrowSpeed)
            let vy = clampValue(velocityY.value, -Self.maxThrowSpeed, Self.maxThrowSpeed)
            applyFlightBank(vx: vx, vy: vy, arm: grabArmX)
            clock.cancel(tiltDecayTimer)
            tiltDecayTimer = clock.after(0.055) { [weak self] in
                guard let self, self.isDragging else { return }
                self.bankZ.to(0)
            }
        }
    }

    /// Releases an active drag, carrying pointer momentum onto X/Y springs that bank through the air, bounce off
    /// screen walls with impact squash + glow, or settle into the horizontal center detent.
    @discardableResult
    func endDrag(visible: CGRect) -> Bool {
        guard isDragging else { return false }
        let bounds = PaletteDragBounds(visible: visible, card: cardSize)
        dragBounds = bounds
        isDragging = false
        clock.cancel(tiltDecayTimer)
        tiltDecayTimer = nil
        lift.to(0)

        let vx = clampValue(velocityX.value, -Self.maxThrowSpeed, Self.maxThrowSpeed)
        let vy = clampValue(velocityY.value, -Self.maxThrowSpeed, Self.maxThrowSpeed)
        let current = CGPoint(x: x.value, y: y.value)
        let wasSnapped = snappedToCenter
        snappedToCenter = false

        if clock.feel.reduced {
            bankZ.to(0)
            var target = bounds.clamp(current)
            if wasSnapped { target.x = bounds.centerX }
            x.jump(Double(target.x))
            y.jump(Double(target.y))
            onPositionUpdate?(target)
            let moved = target != dragStartOrigin
            if moved { onPositionSettle?(target) }
            return moved
        }

        let projected = CGPoint(x: Double(current.x) + vx * Self.throwProjection,
                                y: Double(current.y) + vy * Self.throwProjection)
        var target = bounds.clamp(projected)
        if wasSnapped && abs(vx) < 180 {
            target.x = bounds.centerX
        }

        if let startedEdge = bounds.crossedEdge(current, tolerance: 0.5) {
            triggerWallImpact(edge: startedEdge, speed: max(abs(vx), abs(vy), 450))
            edgeImpactPending = false
        } else {
            edgeImpactPending = bounds.crossedEdge(projected, tolerance: 4) != nil
        }

        let moved = abs(Double(target.x - dragStartOrigin.x)) > 0.5 || abs(Double(target.y - dragStartOrigin.y)) > 0.5
        saveOnSettle = moved
        x.role = .snap
        y.role = .snap
        let needsMove = abs(Double(target.x) - x.value) > 0.2 || abs(Double(target.y) - y.value) > 0.2
            || abs(vx) > 20 || abs(vy) > 20
        if needsMove {
            x.to(Double(target.x), velocity: vx * Self.throwVelocityScale)
            y.to(Double(target.y), velocity: vy * Self.throwVelocityScale)
        } else {
            bankZ.to(0)
            x.jump(Double(target.x))
            y.jump(Double(target.y))
            onPositionUpdate?(target)
            if saveOnSettle {
                saveOnSettle = false
                onPositionSettle?(target)
            }
        }
        return moved
    }

    /// Cancels a drag interrupted by losing focus without launching a throw.
    func cancelDrag() {
        guard isDragging else { return }
        isDragging = false
        snappedToCenter = false
        clock.cancel(tiltDecayTimer)
        tiltDecayTimer = nil
        lift.to(0)
        bankZ.to(0)
        guard let bounds = dragBounds else { return }
        let clamped = bounds.clamp(CGPoint(x: x.value, y: y.value))
        saveOnSettle = false
        x.role = .snap
        y.role = .snap
        x.to(Double(clamped.x))
        y.to(Double(clamped.y))
    }

    /// Boomerangs the palette back to its default home position on double-click, interruptible if grabbed mid-flight.
    func springHome(to homeOrigin: CGPoint, visible: CGRect) {
        isDragging = false
        snappedToCenter = false
        saveOnSettle = false
        edgeImpactPending = false
        clock.cancel(tiltDecayTimer)
        tiltDecayTimer = nil
        dragBounds = PaletteDragBounds(visible: visible, card: cardSize)
        lift.to(0)
        Haptic.detent(clock)
        x.role = .snap
        y.role = .snap
        x.to(Double(homeOrigin.x))
        y.to(Double(homeOrigin.y))
    }

    private func applyFlightBank(vx: Double, vy: Double, arm: Double) {
        bankZ.to(clampValue(-vx * 0.0022 - arm * vy * 0.0014, -4.5, 4.5))
    }

    private func triggerWallImpact(edge: PaletteImpactEdge, speed: Double) {
        impactEdge = edge
        let strength = clampValue(speed / 1200, 0.35, 1.0)
        Haptic.thunk(clock)
        impactGlow.jump(strength)
        impactGlow.to(0)
        guard !clock.feel.reduced else { return }
        switch edge {
        case .leading, .trailing:
            squashX.kick(0.38 * strength)
        case .top, .bottom:
            squashY.kick(0.38 * strength)
        }
    }

    private func positionMoved() {
        guard !isDragging else { return }
        if !clock.feel.reduced {
            applyFlightBank(vx: x.velocity * 0.65, vy: y.velocity * 0.65, arm: 0)
        }
        if edgeImpactPending, let bounds = dragBounds,
           let edge = bounds.crossedEdge(CGPoint(x: x.value, y: y.value), tolerance: 0.5) {
            edgeImpactPending = false
            let speed = (edge == .leading || edge == .trailing) ? abs(x.velocity) : abs(y.velocity)
            triggerWallImpact(edge: edge, speed: max(speed, 400))
        }
        clock.afterSprings(of: self) { [weak self] in
            guard let self else { return }
            self.onPositionUpdate?(self.drawnCardOrigin)
        }
    }

    private func positionSettled() {
        guard !x.isMoving, !y.isMoving else { return }
        edgeImpactPending = false
        bankZ.to(0)
        let finalOrigin = CGPoint(x: x.value, y: y.value)
        onPositionUpdate?(finalOrigin)
        if saveOnSettle {
            saveOnSettle = false
            onPositionSettle?(finalOrigin)
        }
    }

    private func clampValue(_ value: Double, _ low: Double, _ high: Double) -> Double {
        min(max(value, low), high)
    }
}
