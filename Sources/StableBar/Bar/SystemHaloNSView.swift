import AppKit
import QuartzCore
import SwiftUI

/// Animates `SystemHaloGlyph` wings, CPU dots, top numeral and Smart Strain emblem in Core Animation
/// so metric transitions stay smooth without ticking SwiftUI layout per frame. Under Reduce Motion,
/// movement swaps for a short opacity fade so state updates stay visible without motion.
struct SystemHaloLayer: NSViewRepresentable {
    let cpu: Int
    let disk: Int
    let memory: Int
    let textured: Bool
    let diameter: Double
    let foreground: Color
    let animation: WidgetAnimation
    let reduceMotion: Bool

    func makeNSView(context: Context) -> SystemHaloNSView {
        SystemHaloNSView()
    }

    func updateNSView(_ view: SystemHaloNSView, context: Context) {
        view.update(cpu: cpu, disk: disk, memory: memory, textured: textured, diameter: diameter,
                    palette: SystemHaloGlyph.Palette(foreground: foreground, in: context.environment),
                    animation: animation, reduceMotion: reduceMotion, scale: max(context.environment.displayScale, 1))
    }
}

@MainActor
final class SystemHaloNSView: NSView {
    struct Snapshot: Equatable {
        let cpu: Int
        let disk: Int
        let memory: Int
        let textured: Bool
        let diameter: Double
        let palette: SystemHaloGlyph.Palette
        let scale: CGFloat
    }

    private struct EmblemKey: Equatable {
        let channel: SystemHaloGlyph.Channel
        let band: SystemHaloGlyph.Band
    }

    @MainActor
    final class WingLayers {
        let trackLayer = CAShapeLayer()
        let groupLayer = CALayer()
        let smoothFillLayer = CAShapeLayer()
        let texturedHostLayer = CALayer()
        let texturedMaskLayer = CAShapeLayer()
        var displayedFraction: Double = 0
        var displayedBand: SystemHaloGlyph.Band = .normal
        var displayedTextured = false

        init() {
            trackLayer.fillColor = nil
            trackLayer.lineCap = .round
            trackLayer.actions = SystemHaloNSView.noActions
            groupLayer.actions = SystemHaloNSView.noActions
            smoothFillLayer.fillColor = nil
            smoothFillLayer.lineCap = .round
            smoothFillLayer.strokeStart = 0
            smoothFillLayer.strokeEnd = 0
            smoothFillLayer.actions = SystemHaloNSView.noActions
            texturedHostLayer.actions = SystemHaloNSView.noActions
            texturedMaskLayer.fillColor = nil
            texturedMaskLayer.lineCap = .round
            texturedMaskLayer.strokeColor = CGColor(gray: 1, alpha: 1)
            texturedMaskLayer.strokeStart = 0
            texturedMaskLayer.strokeEnd = 0
            texturedMaskLayer.actions = SystemHaloNSView.noActions
            texturedHostLayer.mask = texturedMaskLayer
            groupLayer.addSublayer(smoothFillLayer)
            groupLayer.addSublayer(texturedHostLayer)
        }
    }

    let leftWing = WingLayers()
    let rightWing = WingLayers()
    let dotLayers: [CALayer] = (0..<4).map { _ in
        let layer = CALayer()
        layer.actions = SystemHaloNSView.noActions
        return layer
    }
    let numeralClipLayer = CALayer()
    private(set) var numeralLayer = CALayer()
    let emblemContainer = CALayer()
    private(set) var emblemLayer = CALayer()
    private(set) var exitingNumeral: CALayer?
    private(set) var exitingEmblem: CALayer?

    private var presented: Snapshot?
    private var lastReduceMotion = false
    private var lastAnimationDuration: Double = 0
    private var dotSpecs: [SystemHaloGlyph.DotSpec] = []

    private static let noActions: [String: any CAAction] = [
        "bounds": NSNull(), "position": NSNull(), "path": NSNull(),
        "strokeEnd": NSNull(), "lineWidth": NSNull(), "strokeColor": NSNull(),
        "fillColor": NSNull(), "opacity": NSNull(), "transform": NSNull(),
        "contents": NSNull(), "contentsScale": NSNull(), "backgroundColor": NSNull(),
        "hidden": NSNull(), "mask": NSNull()
    ]

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        numeralClipLayer.masksToBounds = true
        numeralClipLayer.actions = Self.noActions
        numeralLayer.actions = Self.noActions
        emblemContainer.actions = Self.noActions
        emblemLayer.actions = Self.noActions
        ensureLayersAttached()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func ensureLayersAttached() {
        guard let root = layer else { return }
        if leftWing.trackLayer.superlayer == nil {
            root.addSublayer(leftWing.trackLayer)
            root.addSublayer(leftWing.groupLayer)
            root.addSublayer(rightWing.trackLayer)
            root.addSublayer(rightWing.groupLayer)
            root.addSublayer(numeralClipLayer)
            numeralClipLayer.addSublayer(numeralLayer)
            root.addSublayer(emblemContainer)
            emblemContainer.addSublayer(emblemLayer)
            for dot in dotLayers { root.addSublayer(dot) }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        ensureLayersAttached()
        if window == nil { clearExitingLayers() }
    }

    private func clearExitingLayers() {
        if let exitingNumeral {
            exitingNumeral.removeAllAnimations()
            exitingNumeral.removeFromSuperlayer()
            self.exitingNumeral = nil
        }
        if let exitingEmblem {
            exitingEmblem.removeAllAnimations()
            exitingEmblem.removeFromSuperlayer()
            self.exitingEmblem = nil
        }
    }

    func update(cpu: Int, disk: Int, memory: Int, textured: Bool, diameter: Double,
                palette: SystemHaloGlyph.Palette, animation: WidgetAnimation, reduceMotion: Bool, scale: CGFloat) {
        ensureLayersAttached()
        let next = Snapshot(cpu: min(max(cpu, 0), 100), disk: min(max(disk, 0), 100), memory: min(max(memory, 0), 100),
                            textured: textured, diameter: diameter, palette: palette, scale: scale)
        let motionDisabled = (reduceMotion && !lastReduceMotion) || (animation.duration <= 0 && lastAnimationDuration > 0)
        lastReduceMotion = reduceMotion
        lastAnimationDuration = animation.duration
        if motionDisabled, presented != nil {
            stopActiveMovement()
        }
        guard next != presented else { return }

        let previous = presented
        let geometryChanged = previous == nil || previous!.diameter != next.diameter || previous!.scale != next.scale
        let paletteChanged = previous == nil || previous!.palette != next.palette
        let textureFlagChanged = previous != nil && previous!.textured != next.textured
        let canAnimate = previous != nil && !geometryChanged && animation.duration > 0
        let reduceFadeDuration = min(animation.duration, 0.16)
        let drawing = SystemHaloDrawing(diameter: next.diameter, palette: next.palette, textured: next.textured)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        if geometryChanged {
            clearExitingLayers()
            syncGeometry(drawing, scale: next.scale)
        }
        if geometryChanged || paletteChanged {
            let trackColor = next.palette.foreground.cgColor
            for wing in [leftWing, rightWing] {
                wing.trackLayer.strokeColor = trackColor
                wing.trackLayer.opacity = Float(next.palette.trackOpacity)
            }
        }

        // Left Wing (Disk) & Right Wing (Memory)
        updateWing(leftWing, percent: next.disk, drawing: drawing, scale: next.scale, animation: animation,
                   reduceMotion: reduceMotion, reduceFadeDuration: reduceFadeDuration,
                   animate: canAnimate, forceVisualRefresh: geometryChanged || paletteChanged || textureFlagChanged)
        updateWing(rightWing, percent: next.memory, drawing: drawing, scale: next.scale, animation: animation,
                   reduceMotion: reduceMotion, reduceFadeDuration: reduceFadeDuration,
                   animate: canAnimate, forceVisualRefresh: geometryChanged || paletteChanged || textureFlagChanged)

        // Bottom 4 CPU dots
        updateDots(cpu: next.cpu, drawing: drawing, scale: next.scale, animation: animation, reduceMotion: reduceMotion,
                   reduceFadeDuration: reduceFadeDuration, animate: canAnimate,
                   forceRedraw: geometryChanged || paletteChanged || textureFlagChanged)

        // Top percentage numeral & Center Smart Strain emblem
        let nextHeadline = SystemHaloGlyph.headline(disk: next.disk, cpu: next.cpu, memory: next.memory)
        let prevHeadline = previous.map { SystemHaloGlyph.headline(disk: $0.disk, cpu: $0.cpu, memory: $0.memory) }

        updateNumeral(from: prevHeadline?.percent, to: nextHeadline.percent, drawing: drawing, scale: next.scale, animation: animation,
                      reduceMotion: reduceMotion, reduceFadeDuration: reduceFadeDuration,
                      animate: canAnimate, forceRedraw: geometryChanged || paletteChanged)

        let nextEmblem = emblemKey(for: nextHeadline.channel, cpu: next.cpu, disk: next.disk, memory: next.memory)
        let prevEmblem = previous.map {
            emblemKey(for: prevHeadline!.channel, cpu: $0.cpu, disk: $0.disk, memory: $0.memory)
        }
        updateEmblem(from: prevEmblem, to: nextEmblem, drawing: drawing, scale: next.scale, animation: animation, reduceMotion: reduceMotion,
                     reduceFadeDuration: reduceFadeDuration, animate: canAnimate,
                     forceRedraw: geometryChanged || paletteChanged)

        presented = next
        CATransaction.commit()
    }

    private func emblemKey(for channel: SystemHaloGlyph.Channel, cpu: Int, disk: Int, memory: Int) -> EmblemKey {
        let value = switch channel {
        case .cpu: cpu
        case .disk: disk
        case .memory: memory
        }
        return EmblemKey(channel: channel, band: SystemHaloGlyph.wingBand(for: value))
    }

    /// `rect` grown to whole pixels, so a layer's bitmap maps onto the screen without being resampled.
    private static func pixelAligned(_ rect: CGRect, scale: CGFloat) -> CGRect {
        let minX = floor(rect.minX * scale) / scale
        let minY = floor(rect.minY * scale) / scale
        return CGRect(x: minX, y: minY, width: ceil(rect.maxX * scale) / scale - minX, height: ceil(rect.maxY * scale) / scale - minY)
    }

    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    /// A bitmap of the pixel-aligned `rect` of the halo, for a layer placed there.
    private static func image(of rect: CGRect, scale: CGFloat, draw: (CGContext) -> Void) -> CGImage? {
        let width = max(Int((rect.width * scale).rounded()), 1)
        let height = max(Int((rect.height * scale).rounded()), 1)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -rect.minX, y: -rect.minY)
        draw(context)
        return context.makeImage()
    }

    private func syncGeometry(_ drawing: SystemHaloDrawing, scale: CGFloat) {
        let bounds = Self.pixelAligned(drawing.bounds, scale: scale)
        layer?.contentsScale = scale

        for (wing, path) in [(leftWing, drawing.arc(of: .disk)), (rightWing, drawing.arc(of: .memory))] {
            for layer in [wing.trackLayer, wing.groupLayer, wing.smoothFillLayer, wing.texturedHostLayer, wing.texturedMaskLayer] {
                layer.frame = bounds
                layer.contentsScale = scale
            }
            for arc in [wing.trackLayer, wing.smoothFillLayer, wing.texturedMaskLayer] {
                arc.lineWidth = drawing.wingWidth
                arc.path = path
            }
        }

        for (index, dot) in dotLayers.enumerated() {
            let box = Self.pixelAligned(drawing.dotBounds(index), scale: scale)
            let center = drawing.dotCenter(index)
            dot.bounds = CGRect(origin: .zero, size: box.size)
            // Scales around the dot's center, which isn't the center of its pixel-aligned box.
            dot.anchorPoint = CGPoint(x: (center.x - box.minX) / box.width, y: (center.y - box.minY) / box.height)
            dot.position = center
            dot.contentsScale = scale
        }

        numeralClipLayer.frame = Self.pixelAligned(drawing.numeralBand, scale: scale)
        numeralClipLayer.contentsScale = scale
        emblemContainer.frame = bounds
        emblemContainer.contentsScale = scale
    }

    private func updateWing(_ wing: WingLayers, percent: Int, drawing: SystemHaloDrawing, scale: CGFloat, animation: WidgetAnimation,
                            reduceMotion: Bool, reduceFadeDuration: Double, animate: Bool, forceVisualRefresh: Bool) {
        let fraction = SystemHaloDrawing.wingFraction(for: percent)
        let band = SystemHaloGlyph.wingBand(for: percent)
        let useTextured = drawing.textured && band != .normal
        let prevFraction = wing.displayedFraction
        let prevBand = wing.displayedBand
        let prevUseTextured = wing.displayedTextured && prevBand != .normal
        let fractionChanged = fraction != prevFraction
        let bandChanged = band != prevBand
        let modeChanged = useTextured != prevUseTextured

        if !forceVisualRefresh && !fractionChanged && !bandChanged && !modeChanged { return }

        let color = drawing.palette.wingColor(for: band)
        let prevColor = wing.smoothFillLayer.presentation()?.strokeColor ?? wing.smoothFillLayer.strokeColor

        wing.smoothFillLayer.isHidden = useTextured
        wing.texturedHostLayer.isHidden = !useTextured

        if useTextured {
            if forceVisualRefresh || bandChanged || modeChanged {
                wing.texturedHostLayer.contents = Self.image(of: wing.texturedHostLayer.bounds, scale: scale) {
                    drawing.drawTexture(band: band, in: $0)
                }
            }
        } else {
            wing.smoothFillLayer.strokeColor = color
        }

        let targetArc = useTextured ? wing.texturedMaskLayer : wing.smoothFillLayer
        let inactiveArc = useTextured ? wing.smoothFillLayer : wing.texturedMaskLayer

        if !animate {
            wing.smoothFillLayer.removeAllAnimations()
            wing.texturedMaskLayer.removeAllAnimations()
            wing.groupLayer.removeAllAnimations()
            wing.smoothFillLayer.strokeEnd = fraction
            wing.smoothFillLayer.opacity = fraction > 0 ? 1 : 0
            wing.texturedMaskLayer.strokeEnd = fraction
            wing.texturedMaskLayer.opacity = fraction > 0 ? 1 : 0
        } else if reduceMotion {
            wing.smoothFillLayer.removeAllAnimations()
            wing.texturedMaskLayer.removeAllAnimations()
            wing.smoothFillLayer.strokeEnd = fraction
            wing.smoothFillLayer.opacity = fraction > 0 ? 1 : 0
            wing.texturedMaskLayer.strokeEnd = fraction
            wing.texturedMaskLayer.opacity = fraction > 0 ? 1 : 0
            if fractionChanged || bandChanged || modeChanged {
                addFadeTransition(to: wing.groupLayer, duration: reduceFadeDuration)
            }
        } else {
            let fromArc = prevUseTextured ? wing.texturedMaskLayer : wing.smoothFillLayer
            let liveFraction = fromArc.presentation().map { Double($0.strokeEnd) } ?? prevFraction

            inactiveArc.removeAllAnimations()
            inactiveArc.strokeEnd = fraction
            inactiveArc.opacity = fraction > 0 ? 1 : 0

            if fractionChanged {
                targetArc.removeAnimation(forKey: "wingStroke")
                targetArc.removeAnimation(forKey: "wingOpacity")
                targetArc.strokeEnd = fraction
                let stroke = animation.layerAnimation(keyPath: "strokeEnd")
                stroke.fromValue = liveFraction
                stroke.toValue = fraction
                targetArc.add(stroke, forKey: "wingStroke")

                if fraction <= 0, liveFraction > 0 {
                    // Hide the round cap once the arc finishes retracting to zero.
                    targetArc.opacity = 0
                    let fade = CAKeyframeAnimation(keyPath: "opacity")
                    fade.values = [1, 1, 0]
                    fade.keyTimes = [0, 0.92, 1]
                    fade.duration = stroke.duration
                    targetArc.add(fade, forKey: "wingOpacity")
                } else {
                    targetArc.opacity = fraction > 0 ? 1 : 0
                }
            } else {
                targetArc.strokeEnd = fraction
                targetArc.opacity = fraction > 0 ? 1 : 0
            }

            if modeChanged || (useTextured && bandChanged) {
                addFadeTransition(to: wing.groupLayer, duration: animation.duration)
            } else if bandChanged, !useTextured, let prevColor {
                let colorAnim = CABasicAnimation(keyPath: "strokeColor")
                colorAnim.fromValue = prevColor
                colorAnim.toValue = color
                colorAnim.duration = animation.duration
                colorAnim.timingFunction = animation.timingFunction
                wing.smoothFillLayer.add(colorAnim, forKey: "wingColor")
            }
        }

        wing.displayedFraction = fraction
        wing.displayedBand = band
        wing.displayedTextured = drawing.textured
    }

    private func updateDots(cpu: Int, drawing: SystemHaloDrawing, scale: CGFloat, animation: WidgetAnimation, reduceMotion: Bool,
                            reduceFadeDuration: Double, animate: Bool, forceRedraw: Bool) {
        let dots = SystemHaloGlyph.cpuDots(for: cpu)
        var nextSpecs: [SystemHaloGlyph.DotSpec] = []
        nextSpecs.reserveCapacity(4)

        for index in 0..<4 {
            let spec = SystemHaloGlyph.dotSpec(index: index, dots: dots, trackOpacity: drawing.palette.trackOpacity)
            nextSpecs.append(spec)
            let prev = index < dotSpecs.count ? dotSpecs[index] : nil
            let layer = dotLayers[index]
            let contentChanged = forceRedraw || prev == nil || prev!.kind != spec.kind || prev!.radiusFactor != spec.radiusFactor
            let opacityChanged = prev == nil || prev!.opacity != spec.opacity

            if contentChanged {
                layer.contents = Self.image(of: Self.pixelAligned(drawing.dotBounds(index), scale: scale), scale: scale) {
                    drawing.drawDot(index, spec: spec, in: $0)
                }
            }
            if !animate {
                layer.removeAllAnimations()
                layer.opacity = Float(spec.opacity)
                layer.transform = CATransform3DIdentity
                continue
            }
            guard let prev, prev != spec || forceRedraw else { continue }

            let liveOpacity = layer.presentation()?.opacity ?? layer.opacity
            layer.opacity = Float(spec.opacity)

            if reduceMotion {
                layer.removeAnimation(forKey: "dotScale")
                layer.transform = CATransform3DIdentity
                if opacityChanged {
                    let fade = CABasicAnimation(keyPath: "opacity")
                    fade.fromValue = liveOpacity
                    fade.toValue = Float(spec.opacity)
                    fade.duration = reduceFadeDuration
                    fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    layer.add(fade, forKey: "dotOpacity")
                } else if contentChanged {
                    addFadeTransition(to: layer, duration: reduceFadeDuration)
                }
            } else {
                if opacityChanged {
                    let fade = CABasicAnimation(keyPath: "opacity")
                    fade.fromValue = liveOpacity
                    fade.toValue = Float(spec.opacity)
                    fade.duration = animation.duration
                    fade.timingFunction = animation.timingFunction
                    layer.add(fade, forKey: "dotOpacity")
                }
                if prev.kind != spec.kind {
                    addFadeTransition(to: layer, duration: animation.duration)
                    let startScale: CGFloat = Self.dotRank(spec.kind) >= Self.dotRank(prev.kind) ? 0.76 : 1.12
                    let pop = animation.layerAnimation(keyPath: "transform.scale")
                    pop.fromValue = startScale
                    pop.toValue = 1.0
                    layer.transform = CATransform3DIdentity
                    layer.add(pop, forKey: "dotScale")
                }
            }
        }
        dotSpecs = nextSpecs
    }

    private static func dotRank(_ kind: SystemHaloGlyph.DotKind) -> Int {
        switch kind {
        case .dim: 0
        case .normal: 1
        case .orange: 2
        case .red: 3
        }
    }

    private func updateNumeral(from oldPercent: Int?, to newPercent: Int, drawing: SystemHaloDrawing, scale: CGFloat, animation: WidgetAnimation,
                               reduceMotion: Bool, reduceFadeDuration: Double, animate: Bool, forceRedraw: Bool) {
        let changed = oldPercent != nil && oldPercent != newPercent
        guard forceRedraw || oldPercent == nil || changed else { return }

        let frame = numeralClipLayer.bounds
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let image = Self.image(of: frame, scale: scale) { drawing.drawNumeral(newPercent, in: $0) }

        if !animate || !changed {
            if let exitingNumeral {
                exitingNumeral.removeAllAnimations()
                exitingNumeral.removeFromSuperlayer()
                self.exitingNumeral = nil
            }
            numeralLayer.removeAllAnimations()
            numeralLayer.contents = image
            numeralLayer.contentsScale = scale
            numeralLayer.bounds = frame
            numeralLayer.position = center
            numeralLayer.opacity = 1
            numeralLayer.transform = CATransform3DIdentity
            return
        }

        let oldLayer = numeralLayer
        let nextLayer = CALayer()
        nextLayer.actions = Self.noActions
        nextLayer.contents = image
        nextLayer.contentsScale = scale
        nextLayer.bounds = frame
        nextLayer.position = center
        nextLayer.opacity = 1
        nextLayer.transform = CATransform3DIdentity
        numeralClipLayer.addSublayer(nextLayer)
        numeralLayer = nextLayer

        let liveY = oldLayer.presentation()?.position.y ?? oldLayer.position.y
        let liveOpacity = oldLayer.presentation()?.opacity ?? oldLayer.opacity
        let liveScale = (oldLayer.presentation() ?? oldLayer).value(forKeyPath: "transform.scale")

        if reduceMotion {
            retire(oldLayer, storingIn: &exitingNumeral) {
                oldLayer.removeAllAnimations()
                oldLayer.opacity = 0
                let outFade = CABasicAnimation(keyPath: "opacity")
                outFade.fromValue = liveOpacity
                outFade.toValue = 0
                outFade.duration = reduceFadeDuration
                outFade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                oldLayer.add(outFade, forKey: "opacity")
            }
            let inFade = CABasicAnimation(keyPath: "opacity")
            inFade.fromValue = 0
            inFade.toValue = 1
            inFade.duration = reduceFadeDuration
            inFade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            nextLayer.add(inFade, forKey: "opacity")
        } else {
            let direction: CGFloat = newPercent > (oldPercent ?? newPercent) ? 1 : -1
            let travel = 3.6 * drawing.diameter / 32
            retire(oldLayer, storingIn: &exitingNumeral) {
                oldLayer.removeAllAnimations()
                oldLayer.position = CGPoint(x: center.x, y: center.y - direction * travel)
                oldLayer.opacity = 0
                oldLayer.transform = CATransform3DMakeScale(0.88, 0.88, 1)

                let outPos = animation.layerAnimation(keyPath: "position.y")
                outPos.fromValue = liveY
                outPos.toValue = center.y - direction * travel
                oldLayer.add(outPos, forKey: "position.y")

                let outScale = animation.layerAnimation(keyPath: "transform.scale")
                outScale.fromValue = liveScale
                outScale.toValue = 0.88
                oldLayer.add(outScale, forKey: "transform.scale")

                let outFade = CABasicAnimation(keyPath: "opacity")
                outFade.fromValue = liveOpacity
                outFade.toValue = 0
                outFade.duration = max(animation.duration * 0.85, 0.05)
                outFade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                oldLayer.add(outFade, forKey: "opacity")
            }

            let inPos = animation.layerAnimation(keyPath: "position.y")
            inPos.fromValue = center.y + direction * travel
            inPos.toValue = center.y
            nextLayer.add(inPos, forKey: "position.y")

            let inScale = animation.layerAnimation(keyPath: "transform.scale")
            inScale.fromValue = 0.88
            inScale.toValue = 1.0
            nextLayer.add(inScale, forKey: "transform.scale")

            let inFade = CABasicAnimation(keyPath: "opacity")
            inFade.fromValue = 0
            inFade.toValue = 1
            inFade.duration = max(animation.duration * 0.85, 0.05)
            inFade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            nextLayer.add(inFade, forKey: "opacity")
        }
    }

    private func updateEmblem(from oldKey: EmblemKey?, to newKey: EmblemKey, drawing: SystemHaloDrawing, scale: CGFloat, animation: WidgetAnimation,
                              reduceMotion: Bool, reduceFadeDuration: Double, animate: Bool, forceRedraw: Bool) {
        let changed = oldKey != nil && oldKey != newKey
        guard forceRedraw || oldKey == nil || changed else { return }

        let bounds = emblemContainer.bounds
        let image = Self.image(of: bounds, scale: scale) { drawing.drawEmblem(newKey.channel, band: newKey.band, in: $0) }

        if !animate || !changed {
            if let exitingEmblem {
                exitingEmblem.removeAllAnimations()
                exitingEmblem.removeFromSuperlayer()
                self.exitingEmblem = nil
            }
            emblemLayer.removeAllAnimations()
            emblemLayer.frame = bounds
            emblemLayer.contents = image
            emblemLayer.contentsScale = scale
            emblemLayer.opacity = 1
            emblemLayer.transform = CATransform3DIdentity
            return
        }

        let oldLayer = emblemLayer
        let nextLayer = CALayer()
        nextLayer.actions = Self.noActions
        nextLayer.frame = bounds
        nextLayer.contents = image
        nextLayer.contentsScale = scale
        nextLayer.opacity = 1
        nextLayer.transform = CATransform3DIdentity
        emblemContainer.addSublayer(nextLayer)
        emblemLayer = nextLayer

        let liveOpacity = oldLayer.presentation()?.opacity ?? oldLayer.opacity
        let liveScale = (oldLayer.presentation() ?? oldLayer).value(forKeyPath: "transform.scale")
        let channelChanged = oldKey?.channel != newKey.channel

        if reduceMotion {
            retire(oldLayer, storingIn: &exitingEmblem) {
                oldLayer.removeAllAnimations()
                oldLayer.opacity = 0
                let outFade = CABasicAnimation(keyPath: "opacity")
                outFade.fromValue = liveOpacity
                outFade.toValue = 0
                outFade.duration = reduceFadeDuration
                outFade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                oldLayer.add(outFade, forKey: "opacity")
            }
            let inFade = CABasicAnimation(keyPath: "opacity")
            inFade.fromValue = 0
            inFade.toValue = 1
            inFade.duration = reduceFadeDuration
            inFade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            nextLayer.add(inFade, forKey: "opacity")
        } else {
            let exitScale: CGFloat = channelChanged ? 0.78 : 0.92
            let enterScale: CGFloat = channelChanged ? 0.78 : 0.90
            retire(oldLayer, storingIn: &exitingEmblem) {
                oldLayer.removeAllAnimations()
                oldLayer.opacity = 0
                oldLayer.transform = CATransform3DMakeScale(exitScale, exitScale, 1)

                let outFade = CABasicAnimation(keyPath: "opacity")
                outFade.fromValue = liveOpacity
                outFade.toValue = 0
                outFade.duration = animation.duration
                outFade.timingFunction = animation.timingFunction
                oldLayer.add(outFade, forKey: "opacity")

                let outScale = animation.layerAnimation(keyPath: "transform.scale")
                outScale.fromValue = liveScale
                outScale.toValue = exitScale
                oldLayer.add(outScale, forKey: "transform.scale")
            }
            let inFade = CABasicAnimation(keyPath: "opacity")
            inFade.fromValue = 0
            inFade.toValue = 1
            inFade.duration = animation.duration
            inFade.timingFunction = animation.timingFunction
            nextLayer.add(inFade, forKey: "opacity")

            let inScale = animation.layerAnimation(keyPath: "transform.scale")
            inScale.fromValue = enterScale
            inScale.toValue = 1.0
            nextLayer.add(inScale, forKey: "transform.scale")
        }
    }

    private func retire(_ old: CALayer, storingIn slot: inout CALayer?, animations: () -> Void) {
        if let stale = slot {
            stale.removeAllAnimations()
            stale.removeFromSuperlayer()
            slot = nil
        }
        slot = old
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self, weak old] in
            guard let old else { return }
            old.removeFromSuperlayer()
            if self?.exitingNumeral === old { self?.exitingNumeral = nil }
            if self?.exitingEmblem === old { self?.exitingEmblem = nil }
        }
        animations()
        CATransaction.commit()
    }

    private func stopActiveMovement() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for wing in [leftWing, rightWing] {
            for arc in [wing.smoothFillLayer, wing.texturedMaskLayer] {
                arc.removeAnimation(forKey: "wingStroke")
                arc.removeAnimation(forKey: "wingOpacity")
                arc.strokeEnd = wing.displayedFraction
                arc.opacity = wing.displayedFraction > 0 ? 1 : 0
            }
        }
        for dot in dotLayers {
            dot.removeAnimation(forKey: "dotScale")
            dot.transform = CATransform3DIdentity
        }
        numeralLayer.removeAnimation(forKey: "position.y")
        numeralLayer.removeAnimation(forKey: "transform.scale")
        numeralLayer.transform = CATransform3DIdentity
        if let exitingNumeral {
            exitingNumeral.removeAnimation(forKey: "position.y")
            exitingNumeral.removeAnimation(forKey: "transform.scale")
            exitingNumeral.position = numeralLayer.position
            exitingNumeral.transform = CATransform3DIdentity
        }
        emblemLayer.removeAnimation(forKey: "transform.scale")
        emblemLayer.transform = CATransform3DIdentity
        if let exitingEmblem {
            exitingEmblem.removeAnimation(forKey: "transform.scale")
            exitingEmblem.transform = CATransform3DIdentity
        }
        CATransaction.commit()
    }

    private func addFadeTransition(to layer: CALayer, duration: Double) {
        let fade = CATransition()
        fade.type = .fade
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        // QuartzCore always files CATransition animations under kCATransition ("transition").
        layer.add(fade, forKey: kCATransition)
    }
}
