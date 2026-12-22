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

    struct CPUDots: Equatable, Sendable {
        let band: Band
        let count: Int
    }

    struct Headline: Equatable, Sendable {
        let channel: Channel
        let percent: Int
    }

    let cpu: Int
    let disk: Int
    let memory: Int
    let textured: Bool
    let diameter: Double
    let foreground: Color

    @Environment(\.self) private var environment

    init(cpu: Int, disk: Int, memory: Int, textured: Bool = false, diameter: Double = 22, foreground: Color = .primary) {
        self.cpu = min(max(cpu, 0), 100)
        self.disk = min(max(disk, 0), 100)
        self.memory = min(max(memory, 0), 100)
        self.textured = textured
        self.diameter = diameter.isFinite ? max(diameter, 12) : 22
        self.foreground = foreground
    }

    init(cpuFraction: Double, diskFraction: Double, memoryFraction: Double, textured: Bool = false, diameter: Double = 22,
         foreground: Color = .primary) {
        self.init(cpu: Self.percent(from: cpuFraction),
                  disk: Self.percent(from: diskFraction),
                  memory: Self.percent(from: memoryFraction),
                  textured: textured,
                  diameter: diameter,
                  foreground: foreground)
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
        Canvas { context, _ in draw(in: &context) }
            .frame(width: diameter, height: diameter)
            .accessibilityElement()
            .accessibilityLabel(accessibilityLabel)
    }

    // MARK: - Palette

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

    // MARK: - Drawing (normalized to a 32×32 coordinate space)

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
        let angles: [Double] = [123, 101, 79, 57]
        let orbit = 12.2 * s

        for (index, degrees) in angles.enumerated() {
            let radians = degrees * .pi / 180
            let point = CGPoint(x: center.x + cos(radians) * orbit, y: center.y + sin(radians) * orbit)

            enum DotKind { case dim, normal, orange, red }
            let kind: DotKind
            let opacity: Double
            let radius: Double

            switch dots.band {
            case .normal:
                if index < dots.count {
                    kind = .normal; opacity = 1.0; radius = 1.50 * s
                } else {
                    kind = .dim; opacity = trackOpacity; radius = 1.36 * s
                }
            case .orange:
                if index < dots.count {
                    kind = .orange; opacity = 1.0; radius = 1.56 * s
                } else {
                    kind = .normal; opacity = 0.90; radius = 1.44 * s
                }
            case .red:
                if index < dots.count {
                    kind = .red; opacity = 1.0; radius = 1.60 * s
                } else {
                    kind = .orange; opacity = 0.96; radius = 1.48 * s
                }
            }

            let circle = Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius,
                                                width: radius * 2, height: radius * 2))
            switch kind {
            case .dim, .normal:
                var dotContext = context
                dotContext.opacity = opacity
                dotContext.fill(circle, with: .foreground)
            case .orange:
                if textured {
                    context.drawLayer { layer in
                        layer.opacity = opacity
                        layer.fill(circle, with: .color(orangeColor))
                        layer.blendMode = .destinationOut
                        var slash = Path()
                        slash.move(to: CGPoint(x: point.x - 1.5 * s, y: point.y + 1.5 * s))
                        slash.addLine(to: CGPoint(x: point.x + 1.5 * s, y: point.y - 1.5 * s))
                        layer.stroke(slash, with: .color(.black), style: StrokeStyle(lineWidth: 0.72 * s))
                    }
                } else {
                    var dotContext = context
                    dotContext.opacity = opacity
                    dotContext.fill(circle, with: .color(orangeColor))
                }
            case .red:
                if textured {
                    context.drawLayer { layer in
                        layer.clip(to: circle)
                        layer.opacity = opacity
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
                    dotContext.opacity = opacity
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
