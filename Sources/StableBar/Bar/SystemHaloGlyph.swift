import AppKit
import CoreText
import QuartzCore
import SwiftUI

/// A circular Twin-Wing Halo system indicator: Disk on the left wing, Memory on the right wing,
/// four curved CPU dots along the bottom, a top percentage numeral and a center hardware emblem
/// that spotlights whichever channel is under strain. An opt-in hatch texture overlays diagonal
/// `///` stripes at 85–95% and bright cross-hatching at 96–100% for colorblind contrast.
struct SystemHaloGlyph: View {
    enum Band: Equatable, Sendable {
        case normal, orange, red
    }

    enum Channel: Equatable, Sendable {
        case cpu, disk, memory
    }

    enum DotKind: Equatable, Sendable {
        case dim, normal, orange, red
    }

    struct CPUDots: Equatable, Sendable {
        let band: Band
        let count: Int
    }

    struct Headline: Equatable, Sendable {
        let channel: Channel
        let percent: Int
    }

    struct Palette: Equatable {
        let darkSurface: Bool
        let foreground: Color.Resolved

        var green: CGColor {
            darkSurface
                ? CGColor(srgbRed: 48 / 255, green: 209 / 255, blue: 88 / 255, alpha: 1)
                : CGColor(srgbRed: 22 / 255, green: 163 / 255, blue: 74 / 255, alpha: 1)
        }

        var orange: CGColor {
            darkSurface
                ? CGColor(srgbRed: 255 / 255, green: 171 / 255, blue: 0 / 255, alpha: 1)
                : CGColor(srgbRed: 224 / 255, green: 123 / 255, blue: 0 / 255, alpha: 1)
        }

        var red: CGColor {
            darkSurface
                ? CGColor(srgbRed: 255 / 255, green: 69 / 255, blue: 58 / 255, alpha: 1)
                : CGColor(srgbRed: 220 / 255, green: 38 / 255, blue: 38 / 255, alpha: 1)
        }

        var trackOpacity: Double { darkSurface ? 0.24 : 0.18 }

        func wingColor(for band: Band) -> CGColor {
            switch band {
            case .normal: green
            case .orange: orange
            case .red: red
            }
        }
    }

    let cpu: Int
    let disk: Int
    let memory: Int
    let textured: Bool
    let diameter: Double
    let foreground: Color
    let animation: WidgetAnimation

    // `ImageRenderer` evaluates views synchronously without running async `.task`s and draws a
    // placeholder for any `NSViewRepresentable` in its tree, so mount the live Core Animation
    // host only once mounted in a window.
    @State private var live = false
    @Environment(\.self) private var environment
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.measuringBarWidths) private var measuring
    @Environment(\.fixedDate) private var fixedDate
    @Environment(\.offscreenSnapshot) private var offscreen

    init(cpu: Int, disk: Int, memory: Int, textured: Bool = false, diameter: Double = 22,
         foreground: Color = .primary, animation: WidgetAnimation = WidgetAnimation()) {
        self.cpu = min(max(cpu, 0), 100)
        self.disk = min(max(disk, 0), 100)
        self.memory = min(max(memory, 0), 100)
        self.textured = textured
        self.diameter = diameter.isFinite ? max(diameter, 12) : 22
        self.foreground = foreground
        self.animation = animation
    }

    init(cpuFraction: Double, diskFraction: Double, memoryFraction: Double, textured: Bool = false, diameter: Double = 22,
         foreground: Color = .primary, animation: WidgetAnimation = WidgetAnimation()) {
        self.init(cpu: Self.percent(from: cpuFraction),
                  disk: Self.percent(from: diskFraction),
                  memory: Self.percent(from: memoryFraction),
                  textured: textured,
                  diameter: diameter,
                  foreground: foreground,
                  animation: animation)
    }

    var size: CGSize { CGSize(width: diameter, height: diameter) }

    /// Converts a 0…1 fraction into a clamped 0…100 whole percentage.
    nonisolated static func percent(from fraction: Double) -> Int {
        guard fraction.isFinite else { return 0 }
        return Int((min(max(fraction, 0), 1) * 100).rounded())
    }

    /// Band for a wing arc (Disk or Memory): calm 0–84%, orange 85–95%, red 96–100%.
    nonisolated static func wingBand(for percent: Int) -> Band {
        if percent >= 96 { return .red }
        if percent >= 85 { return .orange }
        return .normal
    }

    /// Four-dot CPU progression across three bands:
    /// - 0–84%: white dots (<5% = 0, 5–21 = 1, 22–42 = 2, 43–63 = 3, 64–84 = 4)
    /// - 85–95%: orange dots (85–87 = 1, 88–90 = 2, 91–93 = 3, 94–95 = 4)
    /// - 96–100%: red dots (96 = 1, 97 = 2, 98 = 3, 99–100 = 4)
    nonisolated static func cpuDots(for cpuPercent: Int) -> CPUDots {
        let v = min(max(cpuPercent, 0), 100)
        if v >= 96 { return CPUDots(band: .red, count: min(max(v - 95, 1), 4)) }
        if v >= 85 {
            switch v {
            case ...87: return CPUDots(band: .orange, count: 1)
            case ...90: return CPUDots(band: .orange, count: 2)
            case ...93: return CPUDots(band: .orange, count: 3)
            default: return CPUDots(band: .orange, count: 4)
            }
        }
        if v < 5 { return CPUDots(band: .normal, count: 0) }
        if v <= 21 { return CPUDots(band: .normal, count: 1) }
        if v <= 42 { return CPUDots(band: .normal, count: 2) }
        if v <= 63 { return CPUDots(band: .normal, count: 3) }
        return CPUDots(band: .normal, count: 4)
    }

    /// Tracks CPU while calm; spotlights Disk or Memory once one crosses 85% and outranks CPU.
    nonisolated static func headline(disk: Int, cpu: Int, memory: Int) -> Headline {
        let diskStrain = disk >= 85 ? disk : -1
        let memStrain = memory >= 85 ? memory : -1
        let cpuStrain = cpu >= 85 ? cpu : -1
        if diskStrain > cpuStrain && diskStrain >= memStrain { return Headline(channel: .disk, percent: disk) }
        if memStrain > cpuStrain && memStrain > diskStrain { return Headline(channel: .memory, percent: memory) }
        return Headline(channel: .cpu, percent: cpu)
    }

    nonisolated static func accessibilityLabel(cpu: Int, disk: Int, memory: Int) -> String {
        let cpu = min(max(cpu, 0), 100)
        let disk = min(max(disk, 0), 100)
        let memory = min(max(memory, 0), 100)
        func describe(_ name: String, _ value: Int) -> String {
            let suffix = value >= 96 ? " critical" : value >= 85 ? " high" : ""
            return "\(name) \(value) percent\(suffix)"
        }
        return "System status, \(describe("CPU", cpu)), \(describe("Memory", memory)), \(describe("Disk", disk))"
    }

    var accessibilityLabel: String {
        Self.accessibilityLabel(cpu: cpu, disk: disk, memory: memory)
    }

    var body: some View {
        let canvas = Canvas { context, _ in draw(in: &context) }
            .frame(width: diameter, height: diameter)
        Group {
            if measuring || fixedDate != nil || offscreen {
                canvas
            } else {
                canvas
                    .opacity(live ? 0 : 1)
                    .overlay {
                        if live {
                            SystemHaloLayer(cpu: cpu, disk: disk, memory: memory, textured: textured,
                                            diameter: diameter, foreground: foreground,
                                            animation: animation, reduceMotion: reduceMotion)
                        }
                    }
                    .task {
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        live = true
                    }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(accessibilityLabel)
    }

    // MARK: - Shared Geometry & Palette

    fileprivate static let dotAngles: [Double] = [123, 101, 79, 57]

    fileprivate struct DotSpec: Equatable {
        let kind: DotKind
        let opacity: Double
        let radiusFactor: Double
    }

    fileprivate static func dotSpec(index: Int, dots: CPUDots, trackOpacity: Double) -> DotSpec {
        switch dots.band {
        case .normal:
            if index < dots.count {
                return DotSpec(kind: .normal, opacity: 1.0, radiusFactor: 1.50)
            }
            return DotSpec(kind: .dim, opacity: trackOpacity, radiusFactor: 1.36)
        case .orange:
            if index < dots.count {
                return DotSpec(kind: .orange, opacity: 1.0, radiusFactor: 1.56)
            }
            return DotSpec(kind: .normal, opacity: 0.90, radiusFactor: 1.44)
        case .red:
            if index < dots.count {
                return DotSpec(kind: .red, opacity: 1.0, radiusFactor: 1.60)
            }
            return DotSpec(kind: .orange, opacity: 0.96, radiusFactor: 1.48)
        }
    }

    /// Matches the bar's actual surface polarity (via the resolved foreground ink) rather than the
    /// system appearance alone, so dark bars in light mode keep the bright dark-surface palette.
    private var usesDarkSurfacePalette: Bool {
        readsLight(foreground.resolve(in: environment), in: environment.colorScheme)
    }

    private var greenColor: Color {
        usesDarkSurfacePalette
            ? Color(.sRGB, red: 48 / 255, green: 209 / 255, blue: 88 / 255, opacity: 1)
            : Color(.sRGB, red: 22 / 255, green: 163 / 255, blue: 74 / 255, opacity: 1)
    }

    private var orangeColor: Color {
        usesDarkSurfacePalette
            ? Color(.sRGB, red: 255 / 255, green: 171 / 255, blue: 0 / 255, opacity: 1)
            : Color(.sRGB, red: 224 / 255, green: 123 / 255, blue: 0 / 255, opacity: 1)
    }

    private var redColor: Color {
        usesDarkSurfacePalette
            ? Color(.sRGB, red: 255 / 255, green: 69 / 255, blue: 58 / 255, opacity: 1)
            : Color(.sRGB, red: 220 / 255, green: 38 / 255, blue: 38 / 255, opacity: 1)
    }

    private var trackOpacity: Double { usesDarkSurfacePalette ? 0.24 : 0.18 }

    private func wingColor(for band: Band) -> Color {
        switch band {
        case .normal: greenColor
        case .orange: orangeColor
        case .red: redColor
        }
    }

    private func cpuAccentShading(for band: Band) -> GraphicsContext.Shading {
        switch band {
        case .normal: .foreground
        case .orange: .color(orangeColor)
        case .red: .color(redColor)
        }
    }

    // MARK: - Static Canvas Drawing (normalized to a 32×32 coordinate space)

    private func draw(in context: inout GraphicsContext) {
        let s = diameter / 32
        let center = CGPoint(x: 16 * s, y: 16 * s)
        let ringRadius = 12.4 * s
        let wingWidth = 2.6 * s

        // Left Wing: Disk (bottom-left 144° sweeping clockwise up to top-left 232°).
        let leftTrack = arcPath(center: center, radius: ringRadius, startDegrees: 144, endDegrees: 232, clockwise: false)
        strokeTrack(leftTrack, lineWidth: wingWidth, in: &context)
        if disk >= 2 {
            let fill = arcPath(center: center, radius: ringRadius, startDegrees: 144,
                               endDegrees: 144 + 88 * Double(disk) / 100, clockwise: false)
            drawWing(fill, band: Self.wingBand(for: disk), lineWidth: wingWidth, scale: s, in: &context)
        }

        // Right Wing: Memory (bottom-right 36° sweeping counter-clockwise up to top-right -52° / 308°).
        let rightTrack = arcPath(center: center, radius: ringRadius, startDegrees: 36, endDegrees: -52, clockwise: true)
        strokeTrack(rightTrack, lineWidth: wingWidth, in: &context)
        if memory >= 2 {
            let fill = arcPath(center: center, radius: ringRadius, startDegrees: 36,
                               endDegrees: 36 - 88 * Double(memory) / 100, clockwise: true)
            drawWing(fill, band: Self.wingBand(for: memory), lineWidth: wingWidth, scale: s, in: &context)
        }

        let headline = Self.headline(disk: disk, cpu: cpu, memory: memory)

        // Top numeral nestled in the ring break, kept in foreground ink for clean legibility.
        let numeral = String(headline.percent)
        let fontSize = (numeral.count >= 3 ? 6.6 : 8.0) * s
        let text = Text(numeral)
            .font(.system(size: fontSize, weight: .heavy, design: .rounded).monospacedDigit())
        let resolved = context.resolve(text)
        context.draw(resolved, at: CGPoint(x: 16 * s, y: 4.8 * s), anchor: .center)

        // Center emblem (Smart Strain).
        drawCenterEmblem(for: headline.channel, scale: s, in: &context)

        // Bottom 4 curved CPU dots (left-to-right across bottom arc).
        drawCPUDots(center: center, scale: s, in: &context)
    }

    private func strokeTrack(_ path: Path, lineWidth: Double, in context: inout GraphicsContext) {
        var track = context
        track.opacity = trackOpacity
        track.stroke(path, with: .foreground, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
    }

    private func drawWing(_ path: Path, band: Band, lineWidth: Double, scale s: Double, in context: inout GraphicsContext) {
        let color = wingColor(for: band)
        guard textured, band != .normal else {
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            return
        }
        switch band {
        case .normal:
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
        case .orange:
            // Isolated layer lets .destinationOut cut /// stripes through the orange arc without erasing the track below.
            context.drawLayer { layer in
                layer.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                layer.blendMode = .destinationOut
                layer.stroke(diagonalLines(spacing: 2.5 * s, slopeDown: false),
                             with: .color(.black), style: StrokeStyle(lineWidth: 0.92 * s))
            }
        case .red:
            let shape = path.strokedPath(StrokeStyle(lineWidth: lineWidth + 0.15 * s, lineCap: .round))
            context.drawLayer { layer in
                layer.clip(to: shape)
                layer.fill(shape, with: .color(color))
                layer.stroke(diagonalLines(spacing: 2.5 * s, slopeDown: false),
                             with: .color(.white.opacity(0.94)), style: StrokeStyle(lineWidth: 0.72 * s))
                layer.stroke(diagonalLines(spacing: 2.5 * s, slopeDown: true),
                             with: .color(.white.opacity(0.78)), style: StrokeStyle(lineWidth: 0.62 * s))
            }
        }
    }

    private func drawCenterEmblem(for channel: Channel, scale s: Double, in context: inout GraphicsContext) {
        switch channel {
        case .cpu:
            let band = Self.wingBand(for: cpu)
            let frameShading: GraphicsContext.Shading = band == .red ? .color(redColor) : .foreground
            let coreShading = cpuAccentShading(for: band)
            let body = CGRect(x: 12.2 * s, y: 13.0 * s, width: 7.6 * s, height: 7.6 * s)
            context.stroke(Path(roundedRect: body, cornerRadius: 1.6 * s),
                           with: frameShading, style: StrokeStyle(lineWidth: 1.45 * s))
            let core = CGRect(x: 14.3 * s, y: 15.1 * s, width: 3.4 * s, height: 3.4 * s)
            context.fill(Path(roundedRect: core, cornerRadius: 0.7 * s), with: coreShading)
            var pins = Path()
            for p in [14.3, 17.7] {
                pins.move(to: CGPoint(x: p * s, y: 11.4 * s))
                pins.addLine(to: CGPoint(x: p * s, y: 12.7 * s))
                pins.move(to: CGPoint(x: p * s, y: 20.9 * s))
                pins.addLine(to: CGPoint(x: p * s, y: 22.2 * s))
                pins.move(to: CGPoint(x: 10.6 * s, y: (p + 0.8) * s))
                pins.addLine(to: CGPoint(x: 11.9 * s, y: (p + 0.8) * s))
                pins.move(to: CGPoint(x: 20.1 * s, y: (p + 0.8) * s))
                pins.addLine(to: CGPoint(x: 21.4 * s, y: (p + 0.8) * s))
            }
            context.stroke(pins, with: frameShading, style: StrokeStyle(lineWidth: 1.2 * s, lineCap: .round))

        case .memory:
            let shading = GraphicsContext.Shading.color(wingColor(for: Self.wingBand(for: memory)))
            let module = CGRect(x: 11.0 * s, y: 14.2 * s, width: 10.0 * s, height: 5.2 * s)
            context.stroke(Path(roundedRect: module, cornerRadius: 1.2 * s),
                           with: shading, style: StrokeStyle(lineWidth: 1.45 * s))
            context.fill(Path(roundedRect: CGRect(x: 12.9 * s, y: 15.8 * s, width: 2.2 * s, height: 2.0 * s), cornerRadius: 0.4 * s),
                         with: shading)
            context.fill(Path(roundedRect: CGRect(x: 16.9 * s, y: 15.8 * s, width: 2.2 * s, height: 2.0 * s), cornerRadius: 0.4 * s),
                         with: shading)
            var pins = Path()
            for p in [13.0, 16.0, 19.0] {
                pins.move(to: CGPoint(x: p * s, y: 12.6 * s))
                pins.addLine(to: CGPoint(x: p * s, y: 13.8 * s))
                pins.move(to: CGPoint(x: p * s, y: 19.8 * s))
                pins.addLine(to: CGPoint(x: p * s, y: 21.0 * s))
            }
            context.stroke(pins, with: shading, style: StrokeStyle(lineWidth: 1.2 * s, lineCap: .round))

        case .disk:
            let shading = GraphicsContext.Shading.color(wingColor(for: Self.wingBand(for: disk)))
            let drive = CGRect(x: 10.8 * s, y: 14.0 * s, width: 10.4 * s, height: 5.8 * s)
            context.stroke(Path(roundedRect: drive, cornerRadius: 1.6 * s),
                           with: shading, style: StrokeStyle(lineWidth: 1.45 * s))
            let ledRadius = 1.05 * s
            context.fill(Path(ellipseIn: CGRect(x: 18.6 * s - ledRadius, y: 16.9 * s - ledRadius,
                                                width: ledRadius * 2, height: ledRadius * 2)),
                         with: shading)
            var slot = Path()
            slot.move(to: CGPoint(x: 12.8 * s, y: 16.9 * s))
            slot.addLine(to: CGPoint(x: 15.6 * s, y: 16.9 * s))
            context.stroke(slot, with: shading, style: StrokeStyle(lineWidth: 1.35 * s, lineCap: .round))
        }
    }

    private func drawCPUDots(center: CGPoint, scale s: Double, in context: inout GraphicsContext) {
        let dots = Self.cpuDots(for: cpu)
        let orbit = 12.2 * s

        for (index, degrees) in Self.dotAngles.enumerated() {
            let radians = degrees * .pi / 180
            let point = CGPoint(x: center.x + cos(radians) * orbit, y: center.y + sin(radians) * orbit)
            let spec = Self.dotSpec(index: index, dots: dots, trackOpacity: trackOpacity)
            let radius = spec.radiusFactor * s
            let circle = Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius,
                                                width: radius * 2, height: radius * 2))
            switch spec.kind {
            case .dim, .normal:
                var dotContext = context
                dotContext.opacity = spec.opacity
                dotContext.fill(circle, with: .foreground)
            case .orange:
                if textured {
                    context.drawLayer { layer in
                        layer.opacity = spec.opacity
                        layer.fill(circle, with: .color(orangeColor))
                        layer.blendMode = .destinationOut
                        var slash = Path()
                        slash.move(to: CGPoint(x: point.x - 1.5 * s, y: point.y + 1.5 * s))
                        slash.addLine(to: CGPoint(x: point.x + 1.5 * s, y: point.y - 1.5 * s))
                        layer.stroke(slash, with: .color(.black), style: StrokeStyle(lineWidth: 0.72 * s))
                    }
                } else {
                    var dotContext = context
                    dotContext.opacity = spec.opacity
                    dotContext.fill(circle, with: .color(orangeColor))
                }
            case .red:
                if textured {
                    context.drawLayer { layer in
                        layer.clip(to: circle)
                        layer.opacity = spec.opacity
                        layer.fill(circle, with: .color(redColor))
                        var cross = Path()
                        cross.move(to: CGPoint(x: point.x - 1.5 * s, y: point.y + 1.5 * s))
                        cross.addLine(to: CGPoint(x: point.x + 1.5 * s, y: point.y - 1.5 * s))
                        cross.move(to: CGPoint(x: point.x - 1.5 * s, y: point.y - 1.5 * s))
                        cross.addLine(to: CGPoint(x: point.x + 1.5 * s, y: point.y + 1.5 * s))
                        layer.stroke(cross, with: .color(.white.opacity(0.95)), style: StrokeStyle(lineWidth: 0.50 * s))
                    }
                } else {
                    var dotContext = context
                    dotContext.opacity = spec.opacity
                    dotContext.fill(circle, with: .color(redColor))
                }
            }
        }
    }

    private func arcPath(center: CGPoint, radius: Double, startDegrees: Double, endDegrees: Double, clockwise: Bool) -> Path {
        var path = Path()
        path.addArc(center: center, radius: radius, startAngle: .degrees(startDegrees),
                    endAngle: .degrees(endDegrees), clockwise: clockwise)
        return path
    }

    /// Parallel 45° diagonal lines covering the full square canvas.
    /// `slopeDown == false` draws `/` slashes (bottom-left to top-right); `true` draws `\` slashes.
    private func diagonalLines(spacing: Double, slopeDown: Bool) -> Path {
        let step = spacing * 2.squareRoot()
        let span = diameter
        var path = Path()
        var offset = -span
        while offset <= span * 2 {
            if slopeDown {
                path.move(to: CGPoint(x: offset, y: 0))
                path.addLine(to: CGPoint(x: offset + span, y: span))
            } else {
                path.move(to: CGPoint(x: offset, y: span))
                path.addLine(to: CGPoint(x: offset + span, y: 0))
            }
            offset += step
        }
        return path
    }
}

// MARK: - Live Core Animation Host

/// Animates `SystemHaloGlyph` wings, CPU dots, top numeral and Smart Strain emblem in Core Animation
/// so metric transitions stay smooth without ticking SwiftUI layout per frame. Under Reduce Motion,
/// movement swaps for a short opacity fade so state updates stay visible without motion.
private struct SystemHaloLayer: NSViewRepresentable {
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
        let resolved = foreground.resolve(in: context.environment)
        let palette = SystemHaloGlyph.Palette(
            darkSurface: readsLight(resolved, in: context.environment.colorScheme),
            foreground: resolved
        )
        let scale = max(context.environment.displayScale, 1)
        view.update(cpu: cpu, disk: disk, memory: memory, textured: textured, diameter: diameter,
                    palette: palette, animation: animation, reduceMotion: reduceMotion, scale: scale)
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

        var activeArcLayer: CAShapeLayer {
            displayedTextured && displayedBand != .normal ? texturedMaskLayer : smoothFillLayer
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
    private var wingTextureCache: [SystemHaloGlyph.Band: CGImage] = [:]
    private var wingTextureCacheScale: CGFloat = 0
    private var wingTextureCacheDiameter: Double = 0
    private var wingTextureCacheDarkSurface = false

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

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        if geometryChanged {
            clearExitingLayers()
            syncGeometry(diameter: next.diameter, scale: next.scale)
        }
        if geometryChanged || paletteChanged {
            wingTextureCache.removeAll()
            let trackColor = next.palette.foreground.cgColor
            for wing in [leftWing, rightWing] {
                wing.trackLayer.strokeColor = trackColor
                wing.trackLayer.opacity = Float(next.palette.trackOpacity)
            }
        }

        // Left Wing (Disk) & Right Wing (Memory)
        updateWing(leftWing, percent: next.disk, textured: next.textured, diameter: next.diameter,
                   palette: next.palette, scale: next.scale, animation: animation,
                   reduceMotion: reduceMotion, reduceFadeDuration: reduceFadeDuration,
                   animate: canAnimate, forceVisualRefresh: geometryChanged || paletteChanged || textureFlagChanged)
        updateWing(rightWing, percent: next.memory, textured: next.textured, diameter: next.diameter,
                   palette: next.palette, scale: next.scale, animation: animation,
                   reduceMotion: reduceMotion, reduceFadeDuration: reduceFadeDuration,
                   animate: canAnimate, forceVisualRefresh: geometryChanged || paletteChanged || textureFlagChanged)

        // Bottom 4 CPU dots
        updateDots(cpu: next.cpu, textured: next.textured, diameter: next.diameter, palette: next.palette,
                   scale: next.scale, animation: animation, reduceMotion: reduceMotion,
                   reduceFadeDuration: reduceFadeDuration, animate: canAnimate,
                   forceRedraw: geometryChanged || paletteChanged || textureFlagChanged)

        // Top percentage numeral & Center Smart Strain emblem
        let nextHeadline = SystemHaloGlyph.headline(disk: next.disk, cpu: next.cpu, memory: next.memory)
        let prevHeadline = previous.map { SystemHaloGlyph.headline(disk: $0.disk, cpu: $0.cpu, memory: $0.memory) }

        updateNumeral(from: prevHeadline?.percent, to: nextHeadline.percent, diameter: next.diameter,
                      palette: next.palette, scale: next.scale, animation: animation,
                      reduceMotion: reduceMotion, reduceFadeDuration: reduceFadeDuration,
                      animate: canAnimate, forceRedraw: geometryChanged || paletteChanged)

        let nextEmblem = emblemKey(for: nextHeadline.channel, cpu: next.cpu, disk: next.disk, memory: next.memory)
        let prevEmblem = previous.map {
            emblemKey(for: prevHeadline!.channel, cpu: $0.cpu, disk: $0.disk, memory: $0.memory)
        }
        updateEmblem(from: prevEmblem, to: nextEmblem, diameter: next.diameter, palette: next.palette,
                     scale: next.scale, animation: animation, reduceMotion: reduceMotion,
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

    private func syncGeometry(diameter: Double, scale: CGFloat) {
        let s = diameter / 32
        let size = CGSize(width: diameter, height: diameter)
        let bounds = CGRect(origin: .zero, size: size)
        let center = CGPoint(x: 16 * s, y: 16 * s)
        let ringRadius = 12.4 * s
        let wingWidth = 2.6 * s

        layer?.contentsScale = scale

        let leftPath = Self.arcCGPath(center: center, radius: ringRadius, startDegrees: 144, endDegrees: 232, clockwise: false)
        let rightPath = Self.arcCGPath(center: center, radius: ringRadius, startDegrees: 36, endDegrees: -52, clockwise: true)

        for (wing, path) in [(leftWing, leftPath), (rightWing, rightPath)] {
            wing.trackLayer.frame = bounds
            wing.trackLayer.contentsScale = scale
            wing.trackLayer.lineWidth = wingWidth
            wing.trackLayer.path = path

            wing.groupLayer.frame = bounds
            wing.groupLayer.contentsScale = scale

            wing.smoothFillLayer.frame = bounds
            wing.smoothFillLayer.contentsScale = scale
            wing.smoothFillLayer.lineWidth = wingWidth
            wing.smoothFillLayer.path = path

            wing.texturedHostLayer.frame = bounds
            wing.texturedHostLayer.contentsScale = scale
            wing.texturedMaskLayer.frame = bounds
            wing.texturedMaskLayer.contentsScale = scale
            wing.texturedMaskLayer.lineWidth = wingWidth
            wing.texturedMaskLayer.path = path
        }

        let orbit = 12.2 * s
        let dotBox = ceil(4.4 * s)
        for (index, degrees) in SystemHaloGlyph.dotAngles.enumerated() {
            let radians = degrees * .pi / 180
            let point = CGPoint(x: center.x + cos(radians) * orbit, y: center.y + sin(radians) * orbit)
            let dot = dotLayers[index]
            dot.bounds = CGRect(x: 0, y: 0, width: dotBox, height: dotBox)
            dot.position = point
            dot.contentsScale = scale
        }

        numeralClipLayer.frame = CGRect(x: 0, y: 0, width: diameter, height: 10.2 * s)
        numeralClipLayer.contentsScale = scale
        emblemContainer.frame = bounds
        emblemContainer.contentsScale = scale
        emblemLayer.frame = bounds
        emblemLayer.contentsScale = scale
    }

    private func updateWing(_ wing: WingLayers, percent: Int, textured: Bool, diameter: Double,
                            palette: SystemHaloGlyph.Palette, scale: CGFloat, animation: WidgetAnimation,
                            reduceMotion: Bool, reduceFadeDuration: Double, animate: Bool, forceVisualRefresh: Bool) {
        let fraction = percent >= 2 ? Double(percent) / 100 : 0
        let band = SystemHaloGlyph.wingBand(for: percent)
        let useTextured = textured && band != .normal
        let prevFraction = wing.displayedFraction
        let prevBand = wing.displayedBand
        let prevUseTextured = wing.displayedTextured && prevBand != .normal
        let fractionChanged = fraction != prevFraction
        let bandChanged = band != prevBand
        let modeChanged = useTextured != prevUseTextured

        if !forceVisualRefresh && !fractionChanged && !bandChanged && !modeChanged { return }

        let color = palette.wingColor(for: band)
        let prevColor = wing.smoothFillLayer.presentation()?.strokeColor ?? wing.smoothFillLayer.strokeColor

        wing.smoothFillLayer.isHidden = useTextured
        wing.texturedHostLayer.isHidden = !useTextured

        if useTextured {
            wing.texturedHostLayer.contents = wingTextureImage(band: band, diameter: diameter, palette: palette, scale: scale)
            wing.texturedHostLayer.contentsScale = scale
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
        wing.displayedTextured = textured
    }

    private func updateDots(cpu: Int, textured: Bool, diameter: Double, palette: SystemHaloGlyph.Palette,
                            scale: CGFloat, animation: WidgetAnimation, reduceMotion: Bool,
                            reduceFadeDuration: Double, animate: Bool, forceRedraw: Bool) {
        let dots = SystemHaloGlyph.cpuDots(for: cpu)
        let s = diameter / 32
        let dotBox = ceil(4.4 * s)
        var nextSpecs: [SystemHaloGlyph.DotSpec] = []
        nextSpecs.reserveCapacity(4)

        for index in 0..<4 {
            let spec = SystemHaloGlyph.dotSpec(index: index, dots: dots, trackOpacity: palette.trackOpacity)
            nextSpecs.append(spec)
            let prev = index < dotSpecs.count ? dotSpecs[index] : nil
            let layer = dotLayers[index]
            let contentChanged = forceRedraw || prev == nil || prev!.kind != spec.kind || prev!.radiusFactor != spec.radiusFactor
            let opacityChanged = prev == nil || prev!.opacity != spec.opacity

            if contentChanged {
                layer.contents = Self.drawDotImage(spec: spec, textured: textured, boxSize: dotBox,
                                                   scaleFactor: s, palette: palette, scale: scale)
                layer.contentsScale = scale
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

    private func updateNumeral(from oldPercent: Int?, to newPercent: Int, diameter: Double,
                               palette: SystemHaloGlyph.Palette, scale: CGFloat, animation: WidgetAnimation,
                               reduceMotion: Bool, reduceFadeDuration: Double, animate: Bool, forceRedraw: Bool) {
        let changed = oldPercent != nil && oldPercent != newPercent
        guard forceRedraw || oldPercent == nil || changed else { return }

        let s = diameter / 32
        let center = CGPoint(x: 16 * s, y: 4.8 * s)
        let image = Self.drawNumeralImage(percent: newPercent, scaleFactor: s, palette: palette, scale: scale)

        if !animate || !changed {
            if let exitingNumeral {
                exitingNumeral.removeAllAnimations()
                exitingNumeral.removeFromSuperlayer()
                self.exitingNumeral = nil
            }
            numeralLayer.removeAllAnimations()
            numeralLayer.contents = image.cgImage
            numeralLayer.contentsScale = scale
            numeralLayer.bounds = CGRect(origin: .zero, size: image.size)
            numeralLayer.position = center
            numeralLayer.opacity = 1
            numeralLayer.transform = CATransform3DIdentity
            return
        }

        let oldLayer = numeralLayer
        let nextLayer = CALayer()
        nextLayer.actions = Self.noActions
        nextLayer.contents = image.cgImage
        nextLayer.contentsScale = scale
        nextLayer.bounds = CGRect(origin: .zero, size: image.size)
        nextLayer.position = center
        nextLayer.opacity = 1
        nextLayer.transform = CATransform3DIdentity
        numeralClipLayer.addSublayer(nextLayer)
        numeralLayer = nextLayer

        let liveY = oldLayer.presentation()?.position.y ?? oldLayer.position.y
        let liveOpacity = oldLayer.presentation()?.opacity ?? oldLayer.opacity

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
            let travel = 3.6 * s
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
                outScale.fromValue = 1.0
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

    private func updateEmblem(from oldKey: EmblemKey?, to newKey: EmblemKey, diameter: Double,
                              palette: SystemHaloGlyph.Palette, scale: CGFloat, animation: WidgetAnimation,
                              reduceMotion: Bool, reduceFadeDuration: Double, animate: Bool, forceRedraw: Bool) {
        let changed = oldKey != nil && oldKey != newKey
        guard forceRedraw || oldKey == nil || changed else { return }

        let bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        let image = Self.drawEmblemImage(channel: newKey.channel, band: newKey.band,
                                         diameter: diameter, palette: palette, scale: scale)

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
                outScale.fromValue = 1.0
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

    // MARK: - Core Graphics Layer Bitmaps

    private static let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    private static func makeFlippedContext(width: Double, height: Double, scale: CGFloat) -> CGContext? {
        let pw = max(Int(ceil(width * Double(scale))), 1)
        let ph = max(Int(ceil(height * Double(scale))), 1)
        guard let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: srgbSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(ph))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        return ctx
    }

    private static func arcCGPath(center: CGPoint, radius: Double, startDegrees: Double, endDegrees: Double, clockwise: Bool) -> CGPath {
        let path = CGMutablePath()
        // In flipped coordinates (y down), clockwise: false sweeps visually clockwise, matching SwiftUI Path.addArc.
        path.addArc(center: center, radius: radius, startAngle: startDegrees * .pi / 180,
                    endAngle: endDegrees * .pi / 180, clockwise: clockwise)
        return path
    }

    private func wingTextureImage(band: SystemHaloGlyph.Band, diameter: Double,
                                  palette: SystemHaloGlyph.Palette, scale: CGFloat) -> CGImage? {
        if wingTextureCacheDiameter == diameter, wingTextureCacheScale == scale,
           wingTextureCacheDarkSurface == palette.darkSurface, let cached = wingTextureCache[band] {
            return cached
        }
        if wingTextureCacheDiameter != diameter || wingTextureCacheScale != scale
            || wingTextureCacheDarkSurface != palette.darkSurface {
            wingTextureCache.removeAll()
            wingTextureCacheDiameter = diameter
            wingTextureCacheScale = scale
            wingTextureCacheDarkSurface = palette.darkSurface
        }
        guard let ctx = Self.makeFlippedContext(width: diameter, height: diameter, scale: scale) else { return nil }
        let s = diameter / 32
        let full = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        ctx.setFillColor(palette.wingColor(for: band))
        ctx.fill(full)

        let step = 2.5 * s * 2.squareRoot()
        func strokeDiagonals(slopeDown: Bool, lineWidth: Double, color: CGColor, blendMode: CGBlendMode = .normal) {
            ctx.saveGState()
            ctx.setBlendMode(blendMode)
            ctx.setStrokeColor(color)
            ctx.setLineWidth(lineWidth)
            var offset = -diameter
            while offset <= diameter * 2 {
                if slopeDown {
                    ctx.move(to: CGPoint(x: offset, y: 0))
                    ctx.addLine(to: CGPoint(x: offset + diameter, y: diameter))
                } else {
                    ctx.move(to: CGPoint(x: offset, y: diameter))
                    ctx.addLine(to: CGPoint(x: offset + diameter, y: 0))
                }
                offset += step
            }
            ctx.strokePath()
            ctx.restoreGState()
        }

        switch band {
        case .normal:
            break
        case .orange:
            strokeDiagonals(slopeDown: false, lineWidth: 0.92 * s,
                            color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1), blendMode: .clear)
        case .red:
            strokeDiagonals(slopeDown: false, lineWidth: 0.72 * s,
                            color: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.94))
            strokeDiagonals(slopeDown: true, lineWidth: 0.62 * s,
                            color: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.78))
        }
        let image = ctx.makeImage()
        if let image { wingTextureCache[band] = image }
        return image
    }

    private static func drawDotImage(spec: SystemHaloGlyph.DotSpec, textured: Bool, boxSize: Double,
                                     scaleFactor s: Double, palette: SystemHaloGlyph.Palette, scale: CGFloat) -> CGImage? {
        guard let ctx = makeFlippedContext(width: boxSize, height: boxSize, scale: scale) else { return nil }
        let center = CGPoint(x: boxSize / 2, y: boxSize / 2)
        let radius = spec.radiusFactor * s
        let circle = CGPath(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                              width: radius * 2, height: radius * 2), transform: nil)
        switch spec.kind {
        case .dim, .normal:
            ctx.setFillColor(palette.foreground.cgColor)
            ctx.addPath(circle)
            ctx.fillPath()
        case .orange:
            ctx.setFillColor(palette.orange)
            ctx.addPath(circle)
            ctx.fillPath()
            if textured {
                ctx.setBlendMode(.clear)
                ctx.setLineWidth(0.72 * s)
                ctx.move(to: CGPoint(x: center.x - 1.5 * s, y: center.y + 1.5 * s))
                ctx.addLine(to: CGPoint(x: center.x + 1.5 * s, y: center.y - 1.5 * s))
                ctx.strokePath()
            }
        case .red:
            ctx.addPath(circle)
            ctx.clip()
            ctx.setFillColor(palette.red)
            ctx.fill(CGRect(x: 0, y: 0, width: boxSize, height: boxSize))
            if textured {
                ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.95))
                ctx.setLineWidth(0.50 * s)
                ctx.move(to: CGPoint(x: center.x - 1.5 * s, y: center.y + 1.5 * s))
                ctx.addLine(to: CGPoint(x: center.x + 1.5 * s, y: center.y - 1.5 * s))
                ctx.move(to: CGPoint(x: center.x - 1.5 * s, y: center.y - 1.5 * s))
                ctx.addLine(to: CGPoint(x: center.x + 1.5 * s, y: center.y + 1.5 * s))
                ctx.strokePath()
            }
        }
        return ctx.makeImage()
    }

    private static func numeralFont(size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: .heavy)
        let rounded = base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
        let mono = rounded.addingAttributes([
            .featureSettings: [[
                NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector
            ]]
        ])
        return NSFont(descriptor: mono, size: size) ?? base
    }

    private static func drawNumeralImage(percent: Int, scaleFactor s: Double,
                                         palette: SystemHaloGlyph.Palette, scale: CGFloat) -> (cgImage: CGImage?, size: CGSize) {
        let numeral = String(percent)
        let fontSize = CGFloat((numeral.count >= 3 ? 6.6 : 8.0) * s)
        let font = numeralFont(size: fontSize)
        // Pair CGColor with Core Text's kCTForegroundColorAttributeName; AppKit's .foregroundColor expects NSColor.
        let line = RollingGlyphCache.ctLine(for: numeral, font: font, color: palette.foreground.cgColor)
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let pad: CGFloat = 2
        let width = max(ceil(ink.width) + pad * 2, 1)
        let height = max(ceil(ink.height) + pad * 2, 1)
        let pw = max(Int(ceil(width * scale)), 1)
        let ph = max(Int(ceil(height * scale)), 1)
        guard let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: srgbSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return (nil, CGSize(width: width, height: height))
        }
        ctx.scaleBy(x: scale, y: scale)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(true)
        ctx.setShouldSmoothFonts(true)
        ctx.setAllowsFontSubpixelPositioning(true)
        ctx.setShouldSubpixelPositionFonts(true)
        ctx.textPosition = CGPoint(x: (width - ink.width) / 2 - ink.minX,
                                   y: (height - ink.height) / 2 - ink.minY)
        CTLineDraw(line, ctx)
        return (ctx.makeImage(), CGSize(width: width, height: height))
    }

    private static func drawEmblemImage(channel: SystemHaloGlyph.Channel, band: SystemHaloGlyph.Band,
                                        diameter: Double, palette: SystemHaloGlyph.Palette, scale: CGFloat) -> CGImage? {
        guard let ctx = makeFlippedContext(width: diameter, height: diameter, scale: scale) else { return nil }
        let s = diameter / 32
        let fg = palette.foreground.cgColor

        switch channel {
        case .cpu:
            let frameColor = band == .red ? palette.red : fg
            let coreColor: CGColor = switch band {
            case .normal: fg
            case .orange: palette.orange
            case .red: palette.red
            }
            ctx.setStrokeColor(frameColor)
            ctx.setLineWidth(1.45 * s)
            let body = CGPath(roundedRect: CGRect(x: 12.2 * s, y: 13.0 * s, width: 7.6 * s, height: 7.6 * s),
                              cornerWidth: 1.6 * s, cornerHeight: 1.6 * s, transform: nil)
            ctx.addPath(body)
            ctx.strokePath()

            ctx.setFillColor(coreColor)
            let core = CGPath(roundedRect: CGRect(x: 14.3 * s, y: 15.1 * s, width: 3.4 * s, height: 3.4 * s),
                              cornerWidth: 0.7 * s, cornerHeight: 0.7 * s, transform: nil)
            ctx.addPath(core)
            ctx.fillPath()

            ctx.setStrokeColor(frameColor)
            ctx.setLineWidth(1.2 * s)
            ctx.setLineCap(.round)
            for p in [14.3, 17.7] {
                ctx.move(to: CGPoint(x: p * s, y: 11.4 * s))
                ctx.addLine(to: CGPoint(x: p * s, y: 12.7 * s))
                ctx.move(to: CGPoint(x: p * s, y: 20.9 * s))
                ctx.addLine(to: CGPoint(x: p * s, y: 22.2 * s))
                ctx.move(to: CGPoint(x: 10.6 * s, y: (p + 0.8) * s))
                ctx.addLine(to: CGPoint(x: 11.9 * s, y: (p + 0.8) * s))
                ctx.move(to: CGPoint(x: 20.1 * s, y: (p + 0.8) * s))
                ctx.addLine(to: CGPoint(x: 21.4 * s, y: (p + 0.8) * s))
            }
            ctx.strokePath()

        case .memory:
            let color = palette.wingColor(for: band)
            ctx.setStrokeColor(color)
            ctx.setLineWidth(1.45 * s)
            let module = CGPath(roundedRect: CGRect(x: 11.0 * s, y: 14.2 * s, width: 10.0 * s, height: 5.2 * s),
                                cornerWidth: 1.2 * s, cornerHeight: 1.2 * s, transform: nil)
            ctx.addPath(module)
            ctx.strokePath()

            ctx.setFillColor(color)
            for x in [12.9, 16.9] {
                let chip = CGPath(roundedRect: CGRect(x: x * s, y: 15.8 * s, width: 2.2 * s, height: 2.0 * s),
                                  cornerWidth: 0.4 * s, cornerHeight: 0.4 * s, transform: nil)
                ctx.addPath(chip)
                ctx.fillPath()
            }

            ctx.setLineWidth(1.2 * s)
            ctx.setLineCap(.round)
            for p in [13.0, 16.0, 19.0] {
                ctx.move(to: CGPoint(x: p * s, y: 12.6 * s))
                ctx.addLine(to: CGPoint(x: p * s, y: 13.8 * s))
                ctx.move(to: CGPoint(x: p * s, y: 19.8 * s))
                ctx.addLine(to: CGPoint(x: p * s, y: 21.0 * s))
            }
            ctx.strokePath()

        case .disk:
            let color = palette.wingColor(for: band)
            ctx.setStrokeColor(color)
            ctx.setLineWidth(1.45 * s)
            let drive = CGPath(roundedRect: CGRect(x: 10.8 * s, y: 14.0 * s, width: 10.4 * s, height: 5.8 * s),
                               cornerWidth: 1.6 * s, cornerHeight: 1.6 * s, transform: nil)
            ctx.addPath(drive)
            ctx.strokePath()

            ctx.setFillColor(color)
            let ledRadius = 1.05 * s
            ctx.fillEllipse(in: CGRect(x: 18.6 * s - ledRadius, y: 16.9 * s - ledRadius,
                                       width: ledRadius * 2, height: ledRadius * 2))

            ctx.setLineWidth(1.35 * s)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: 12.8 * s, y: 16.9 * s))
            ctx.addLine(to: CGPoint(x: 15.6 * s, y: 16.9 * s))
            ctx.strokePath()
        }
        return ctx.makeImage()
    }
}
