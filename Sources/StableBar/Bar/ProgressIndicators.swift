import AppKit
import QuartzCore
import SwiftUI

struct ProgressRule: View {
    let value: Double
    let target: Double?
    let animation: WidgetAnimation
    let color: Color
    let track: AnyShapeStyle
    let cornerRadius: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.measuringBarWidths) private var measuring
    @Environment(\.fixedDate) private var fixedDate
    @Environment(\.offscreenSnapshot) private var offscreen

    /// Whether moving from `current` to `next` across a `width`-point rule changes at least half a
    /// Retina pixel (or snaps to an exact 0/1 endpoint), so sub-pixel noise doesn't animate.
    static func isVisiblyDifferent(from current: Double, to next: Double, width: CGFloat) -> Bool {
        if current == next { return false }
        if next == 0 || next == 1 { return true }
        let threshold = width > 0 ? 0.25 / Double(width) : 0.005
        return abs(next - current) >= threshold
    }

    var body: some View {
        let clamped = progressFraction(value)
        let clampedTarget = target.map(progressFraction)
        Group {
            if reduceMotion || measuring || fixedDate != nil || offscreen {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: cornerRadius).fill(track)
                        RoundedRectangle(cornerRadius: cornerRadius).fill(color)
                            .frame(width: geometry.size.width * clamped)
                    }
                }
            } else {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(track)
                    .overlay {
                        ProgressRuleFillLayer(value: clamped, target: clampedTarget, animation: animation,
                                              color: color, cornerRadius: cornerRadius)
                    }
            }
        }
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int(clamped * 100)) percent")
    }
}

struct ProgressRing: View {
    let value: Double
    let animation: WidgetAnimation
    let color: Color
    let track: AnyShapeStyle
    let lineWidth: Double
    let gap: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.measuringBarWidths) private var measuring
    @Environment(\.fixedDate) private var fixedDate
    @Environment(\.offscreenSnapshot) private var offscreen

    var body: some View {
        // A step of 0.1% stays under a point along rings up to about a hundred points across.
        let fraction = quantizedProgress(value, step: 0.001)
        let arc = 1 - gap / 360
        let startDegrees = gap > 0 ? 90 + gap / 2 : -90
        Group {
            if reduceMotion || measuring || fixedDate != nil || offscreen {
                ZStack {
                    Circle().inset(by: lineWidth / 2).trim(from: 0, to: arc)
                        .stroke(track, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    Circle().inset(by: lineWidth / 2).trim(from: 0, to: fraction * arc)
                        .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                }
                // A circle's path starts at three o'clock: turn its start to the top, or to the gap's left end.
                .rotationEffect(.degrees(startDegrees))
            } else {
                ZStack {
                    Circle().inset(by: lineWidth / 2).trim(from: 0, to: arc)
                        .stroke(track, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                        .rotationEffect(.degrees(startDegrees))
                    ProgressRingArcLayer(fraction: fraction, arc: arc, startDegrees: startDegrees,
                                         lineWidth: lineWidth, animation: animation, color: color)
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int(progressFraction(value) * 100)) percent")
    }
}

/// Animates `ProgressRule`'s fill width in Core Animation so linear sweeps (meeting countdowns,
/// playback progress) and periodic metric updates drive zero SwiftUI layout passes per frame.
private struct ProgressRuleFillLayer: NSViewRepresentable {
    let value: Double
    let target: Double?
    let animation: WidgetAnimation
    let color: Color
    let cornerRadius: Double

    func makeNSView(context: Context) -> ProgressRuleFillNSView {
        ProgressRuleFillNSView()
    }

    func updateNSView(_ view: ProgressRuleFillNSView, context: Context) {
        view.update(value: value, target: target, animation: animation,
                    color: color.resolve(in: context.environment), cornerRadius: cornerRadius)
    }
}

private final class ProgressRuleFillNSView: NSView {
    private struct TargetRun: Equatable {
        var value: Double
        var target: Double
        var animation: WidgetAnimation
        var startTime: CFTimeInterval
    }

    private let clipLayer = CALayer()
    private let fillLayer = CALayer()
    private var hasPresented = false
    private var displayedFraction = 0.0
    private var latestValue = 0.0
    private var latestTarget: Double?
    private var latestAnimation = WidgetAnimation()
    private var latestColor: Color.Resolved?
    private var latestCornerRadius = 0.0
    private var targetRun: TargetRun?
    private var valueRun: (startTime: CFTimeInterval, animation: WidgetAnimation)?
    private var lastBounds: CGRect = .zero

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipLayer.actions = Self.noActions
        clipLayer.cornerCurve = .circular
        clipLayer.masksToBounds = true
        fillLayer.anchorPoint = CGPoint(x: 0, y: 0)
        fillLayer.position = .zero
        fillLayer.cornerCurve = .circular
        fillLayer.actions = Self.noActions
        clipLayer.addSublayer(fillLayer)
        ensureLayerAttached()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static let noActions: [String: any CAAction] = [
        "bounds": NSNull(), "position": NSNull(), "cornerRadius": NSNull(),
        "backgroundColor": NSNull(), "opacity": NSNull(), "contentsScale": NSNull()
    ]

    private func ensureLayerAttached() {
        if clipLayer.superlayer == nil {
            layer?.addSublayer(clipLayer)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        ensureLayerAttached()
        updateScale()
        syncLayout()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateScale()
    }

    private func updateScale() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        clipLayer.contentsScale = scale
        fillLayer.contentsScale = scale
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncLayout()
    }

    func update(value: Double, target: Double?, animation: WidgetAnimation, color: Color.Resolved, cornerRadius: Double) {
        latestValue = value
        latestTarget = target
        latestAnimation = animation
        if latestColor != color {
            latestColor = color
            fillLayer.backgroundColor = color.cgColor
        }
        if latestCornerRadius != cornerRadius {
            latestCornerRadius = cornerRadius
        }
        ensureLayerAttached()
        guard bounds.width > 0 else {
            needsLayout = true
            return
        }
        applyState(width: bounds.width, height: bounds.height)
    }

    /// Core Animation doesn't clamp `cornerRadius` to half the layer's height/width the way SwiftUI's
    /// `RoundedRectangle` does, so an inherited theme radius on a thin rule would pinch both ends.
    private func applyCornerRadius(width: CGFloat, height: CGFloat, fillWidth: CGFloat) {
        let clamped = max(latestCornerRadius, 0)
        clipLayer.frame = CGRect(x: 0, y: 0, width: width, height: height)
        clipLayer.cornerRadius = min(clamped, min(width, height) / 2)
        let fillLimit = fillWidth > 0 ? min(fillWidth, height) / 2 : height / 2
        fillLayer.cornerRadius = min(clamped, fillLimit)
    }

    override func layout() {
        super.layout()
        syncLayout()
    }

    private func syncLayout() {
        ensureLayerAttached()
        guard bounds != lastBounds else { return }
        let previousWidth = lastBounds.width
        lastBounds = bounds
        let width = bounds.width
        let height = bounds.height
        guard width > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fillLayer.bounds.size.height = height
        if !hasPresented {
            applyState(width: width, height: height)
        } else if previousWidth != width {
            rescale(fromWidth: previousWidth, toWidth: width)
        }
        applyCornerRadius(width: width, height: height, fillWidth: fillLayer.bounds.size.width)
        CATransaction.commit()
    }

    private func applyState(width: CGFloat, height: CGFloat) {
        ensureLayerAttached()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fillLayer.bounds.size.height = height
        if let target = latestTarget {
            valueRun = nil
            if let run = targetRun, run.animation == latestAnimation,
               !ProgressRule.isVisiblyDifferent(from: run.value, to: latestValue, width: width),
               !ProgressRule.isVisiblyDifferent(from: run.target, to: target, width: width) {
                applyCornerRadius(width: width, height: height, fillWidth: fillLayer.bounds.size.width)
                CATransaction.commit()
                return
            }
            hasPresented = true
            fillLayer.removeAnimation(forKey: "progressWidth")
            displayedFraction = target
            fillLayer.bounds.size.width = width * target
            applyCornerRadius(width: width, height: height, fillWidth: width * target)
            if target != latestValue, latestAnimation.duration > 0 {
                let anim = latestAnimation.layerAnimation(keyPath: "bounds.size.width")
                anim.fromValue = width * latestValue
                anim.toValue = width * target
                fillLayer.add(anim, forKey: "progressWidth")
            }
            targetRun = TargetRun(value: latestValue, target: target, animation: latestAnimation, startTime: CACurrentMediaTime())
        } else if hasPresented {
            targetRun = nil
            guard ProgressRule.isVisiblyDifferent(from: displayedFraction, to: latestValue, width: width) else {
                applyCornerRadius(width: width, height: height, fillWidth: fillLayer.bounds.size.width)
                CATransaction.commit()
                return
            }
            let fromWidth = fillLayer.presentation()?.bounds.width ?? fillLayer.bounds.width
            displayedFraction = latestValue
            fillLayer.removeAnimation(forKey: "progressWidth")
            fillLayer.bounds.size.width = width * latestValue
            applyCornerRadius(width: width, height: height, fillWidth: width * latestValue)
            if latestAnimation.duration > 0 {
                let anim = latestAnimation.layerAnimation(keyPath: "bounds.size.width")
                anim.fromValue = fromWidth
                anim.toValue = width * latestValue
                fillLayer.add(anim, forKey: "progressWidth")
                valueRun = (startTime: CACurrentMediaTime(), animation: latestAnimation)
            } else {
                valueRun = nil
            }
        } else {
            // A live rule fills from empty as it appears.
            hasPresented = true
            targetRun = nil
            displayedFraction = latestValue
            fillLayer.removeAnimation(forKey: "progressWidth")
            fillLayer.bounds.size.width = width * latestValue
            applyCornerRadius(width: width, height: height, fillWidth: width * latestValue)
            if latestValue > 0, latestAnimation.duration > 0 {
                let anim = latestAnimation.layerAnimation(keyPath: "bounds.size.width")
                anim.fromValue = CGFloat(0)
                anim.toValue = width * latestValue
                fillLayer.add(anim, forKey: "progressWidth")
                valueRun = (startTime: CACurrentMediaTime(), animation: latestAnimation)
            } else {
                valueRun = nil
            }
        }
        CATransaction.commit()
    }

    private func rescale(fromWidth previousWidth: CGFloat, toWidth width: CGFloat) {
        let ratio = previousWidth > 0 ? width / previousWidth : 1
        if let run = targetRun, fillLayer.animation(forKey: "progressWidth") != nil, run.animation.duration > 0 {
            let elapsed = max(0, CACurrentMediaTime() - run.startTime)
            let remaining = run.animation.duration - elapsed
            let currentWidth = (fillLayer.presentation()?.bounds.width ?? fillLayer.bounds.width) * ratio
            fillLayer.removeAnimation(forKey: "progressWidth")
            fillLayer.bounds.size.width = width * run.target
            if remaining > 0.01 {
                var resumed = run.animation
                resumed.duration = remaining
                let anim = resumed.layerAnimation(keyPath: "bounds.size.width")
                anim.fromValue = currentWidth
                anim.toValue = width * run.target
                fillLayer.add(anim, forKey: "progressWidth")
            }
            return
        }
        // A change too small to see on the narrower rule can show on the wider one.
        if latestTarget == nil, ProgressRule.isVisiblyDifferent(from: displayedFraction, to: latestValue, width: width) {
            displayedFraction = latestValue
        }
        if let run = valueRun, fillLayer.animation(forKey: "progressWidth") != nil, run.animation.duration > 0 {
            let elapsed = max(0, CACurrentMediaTime() - run.startTime)
            let remaining = run.animation.duration - elapsed
            let currentWidth = (fillLayer.presentation()?.bounds.width ?? fillLayer.bounds.width) * ratio
            fillLayer.removeAnimation(forKey: "progressWidth")
            fillLayer.bounds.size.width = width * displayedFraction
            if remaining > 0.01 {
                var resumed = run.animation
                resumed.duration = remaining
                let anim = resumed.layerAnimation(keyPath: "bounds.size.width")
                anim.fromValue = currentWidth
                anim.toValue = width * displayedFraction
                fillLayer.add(anim, forKey: "progressWidth")
            } else {
                valueRun = nil
            }
            return
        }
        valueRun = nil
        fillLayer.removeAnimation(forKey: "progressWidth")
        fillLayer.bounds.size.width = width * displayedFraction
    }
}

/// Animates `ProgressRing`'s arc in Core Animation via `CAShapeLayer.strokeEnd` so ring updates
/// never rebuild SwiftUI paths or re-run `NSHostingView.layout()` per frame.
private struct ProgressRingArcLayer: NSViewRepresentable {
    let fraction: Double
    let arc: Double
    let startDegrees: Double
    let lineWidth: Double
    let animation: WidgetAnimation
    let color: Color

    func makeNSView(context: Context) -> ProgressRingArcNSView {
        ProgressRingArcNSView()
    }

    func updateNSView(_ view: ProgressRingArcNSView, context: Context) {
        view.update(fraction: fraction, arc: arc, startDegrees: startDegrees, lineWidth: lineWidth,
                    animation: animation, color: color.resolve(in: context.environment))
    }
}

private final class ProgressRingArcNSView: NSView {
    private let arcLayer = CAShapeLayer()
    private var hasPresented = false
    private var hasGeometry = false
    private var displayedFraction = 0.0
    private var arc = 1.0
    private var startDegrees = -90.0
    private var lineWidth = 2.0
    private var lastColor: Color.Resolved?
    private var lastBounds: CGRect = .zero

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        arcLayer.fillColor = nil
        arcLayer.lineCap = .round
        arcLayer.strokeStart = 0
        arcLayer.strokeEnd = 0
        arcLayer.actions = Self.noActions
        ensureLayerAttached()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static let noActions: [String: any CAAction] = [
        "bounds": NSNull(), "position": NSNull(), "path": NSNull(),
        "strokeEnd": NSNull(), "lineWidth": NSNull(), "strokeColor": NSNull(),
        "opacity": NSNull(), "contentsScale": NSNull()
    ]

    private func ensureLayerAttached() {
        if arcLayer.superlayer == nil {
            layer?.addSublayer(arcLayer)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        ensureLayerAttached()
        updateScale()
        syncLayout()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateScale()
    }

    private func updateScale() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        layer?.contentsScale = scale
        arcLayer.contentsScale = scale
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncLayout()
    }

    func update(fraction: Double, arc: Double, startDegrees: Double, lineWidth: Double,
                animation: WidgetAnimation, color: Color.Resolved) {
        ensureLayerAttached()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if lastColor != color {
            lastColor = color
            arcLayer.strokeColor = color.cgColor
        }
        let geometryChanged = !hasGeometry || self.arc != arc || self.startDegrees != startDegrees || self.lineWidth != lineWidth
        if geometryChanged {
            hasGeometry = true
            self.arc = arc
            self.startDegrees = startDegrees
            self.lineWidth = lineWidth
            arcLayer.lineWidth = lineWidth
            rebuildPath()
        }
        if !hasPresented {
            hasPresented = true
            displayedFraction = fraction
            arcLayer.strokeEnd = fraction
            arcLayer.opacity = fraction > 0 ? 1 : 0
        } else if fraction != displayedFraction {
            let from = arcLayer.presentation()?.strokeEnd ?? arcLayer.strokeEnd
            displayedFraction = fraction
            arcLayer.removeAnimation(forKey: "progressStroke")
            arcLayer.removeAnimation(forKey: "progressOpacity")
            arcLayer.strokeEnd = fraction
            if animation.duration > 0 {
                let anim = animation.layerAnimation(keyPath: "strokeEnd")
                anim.fromValue = from
                anim.toValue = fraction
                arcLayer.add(anim, forKey: "progressStroke")
                if fraction <= 0, from > 0 {
                    // Hide the round cap once the arc finishes retracting to zero.
                    arcLayer.opacity = 0
                    let fade = CAKeyframeAnimation(keyPath: "opacity")
                    fade.values = [1, 1, 0]
                    fade.keyTimes = [0, 0.92, 1]
                    fade.duration = anim.duration
                    arcLayer.add(fade, forKey: "progressOpacity")
                } else {
                    arcLayer.opacity = fraction > 0 ? 1 : 0
                }
            } else {
                arcLayer.opacity = fraction > 0 ? 1 : 0
            }
        }
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        syncLayout()
    }

    private func syncLayout() {
        ensureLayerAttached()
        guard bounds != lastBounds else { return }
        lastBounds = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arcLayer.frame = bounds
        rebuildPath()
        CATransaction.commit()
    }

    private func rebuildPath() {
        let radius = max(0, min(bounds.width, bounds.height) / 2 - lineWidth / 2)
        guard radius > 0 else {
            arcLayer.path = nil
            return
        }
        let path = CGMutablePath()
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let start = startDegrees * .pi / 180
        let end = (startDegrees + arc * 360) * .pi / 180
        // In flipped coordinates (y down), clockwise: false sweeps visually clockwise, matching SwiftUI Circle.trim.
        path.addArc(center: center, radius: radius, startAngle: start, endAngle: end, clockwise: false)
        arcLayer.path = path
    }
}

struct ProgressSegments: View {
    let value: Double
    let count: Int
    let color: Color
    let track: AnyShapeStyle
    let spacing: Double
    let cornerRadius: Double

    var body: some View {
        let lit = litSegments(value, of: count)
        HStack(spacing: spacing) {
            ForEach(0..<count, id: \.self) { index in
                RoundedRectangle(cornerRadius: cornerRadius).fill(index < lit ? AnyShapeStyle(color) : track)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int(progressFraction(value) * 100)) percent")
    }
}

/// `ceil(value × count)`, compared piece by piece so that 0.3 of 10 lights 3 pieces: 0.3 × 10 is just over 3 in floating point.
func litSegments(_ value: Double, of count: Int) -> Int {
    let fraction = progressFraction(value)
    return (0..<count).count { fraction > Double($0) / Double(count) }
}

func progressFraction(_ value: Double) -> Double {
    value.isFinite ? min(max(value, 0), 1) : 0
}

/// Rounds `value` to `step` while keeping exact 0 and 1 endpoints, so sub-pixel noise doesn't animate a ring.
func quantizedProgress(_ value: Double, step: Double = 0.005) -> Double {
    let clamped = progressFraction(value)
    if clamped <= 0 { return 0 }
    if clamped >= 1 { return 1 }
    return (clamped / step).rounded() * step
}
