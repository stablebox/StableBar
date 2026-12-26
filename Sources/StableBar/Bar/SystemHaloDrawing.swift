import AppKit
import CoreText
import SwiftUI

/// Draws the System halo with Core Graphics, in points with y down, on a 32×32 grid scaled to `diameter`.
/// The bar's live layers and the still canvas share it, so a rendered scene shows what the bar shows.
@MainActor
struct SystemHaloDrawing {
    enum Wing: CaseIterable {
        case disk, memory
    }

    let diameter: Double
    let palette: SystemHaloGlyph.Palette
    let textured: Bool

    private var unit: Double { diameter / 32 }
    private var center: CGPoint { CGPoint(x: diameter / 2, y: diameter / 2) }
    var bounds: CGRect { CGRect(x: 0, y: 0, width: diameter, height: diameter) }
    var wingWidth: Double { 2.6 * unit }
    /// The top of the halo, where the numeral sits in the ring's break.
    var numeralBand: CGRect { CGRect(x: 0, y: 0, width: diameter, height: 10.2 * unit) }

    // MARK: Whole halo

    func draw(cpu: Int, disk: Int, memory: Int, in context: CGContext) {
        for (wing, percent) in [(Wing.disk, disk), (.memory, memory)] {
            context.saveGState()
            context.setAlpha(palette.trackOpacity)
            stroke(arc(of: wing), color: palette.foreground.cgColor, in: context)
            context.restoreGState()
            drawFill(of: wing, percent: percent, in: context)
        }

        let headline = SystemHaloGlyph.headline(disk: disk, cpu: cpu, memory: memory)
        drawNumeral(headline.percent, in: context)
        let strained = switch headline.channel {
        case .cpu: cpu
        case .disk: disk
        case .memory: memory
        }
        drawEmblem(headline.channel, band: SystemHaloGlyph.wingBand(for: strained), in: context)

        let dots = SystemHaloGlyph.cpuDots(for: cpu)
        for index in SystemHaloGlyph.dotAngles.indices {
            let spec = SystemHaloGlyph.dotSpec(index: index, dots: dots, trackOpacity: palette.trackOpacity)
            context.saveGState()
            context.setAlpha(spec.opacity)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            drawDot(index, spec: spec, in: context)
            context.endTransparencyLayer()
            context.restoreGState()
        }
    }

    // MARK: Wings

    /// How much of a wing `percent` fills. The round cap alone would read as more than 1 %.
    static func wingFraction(for percent: Int) -> Double { percent >= 2 ? Double(percent) / 100 : 0 }

    /// A wing's arc from its lower end up: Disk along the left side, Memory along the right.
    func arc(of wing: Wing, fraction: Double = 1) -> CGPath {
        let (start, sweep): (Double, Double) = switch wing {
        case .disk: (144, 88)
        case .memory: (36, -88)
        }
        let path = CGMutablePath()
        path.addArc(center: center, radius: 12.4 * unit, startAngle: start * .pi / 180,
                    endAngle: (start + sweep * fraction) * .pi / 180, clockwise: sweep < 0)
        return path
    }

    private func drawFill(of wing: Wing, percent: Int, in context: CGContext) {
        let fraction = Self.wingFraction(for: percent)
        guard fraction > 0 else { return }
        let band = SystemHaloGlyph.wingBand(for: percent)
        let path = arc(of: wing, fraction: fraction)
        guard textured, band != .normal else {
            stroke(path, color: palette.wingColor(for: band), in: context)
            return
        }
        context.saveGState()
        context.addPath(path.copy(strokingWithWidth: wingWidth, lineCap: .round, lineJoin: .round, miterLimit: 10))
        context.clip()
        // The stripes are cut out of the fill, not of the track below it.
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        drawTexture(band: band, in: context)
        context.endTransparencyLayer()
        context.restoreGState()
    }

    private func stroke(_ path: CGPath, color: CGColor, in context: CGContext) {
        context.setStrokeColor(color)
        context.setLineWidth(wingWidth)
        context.setLineCap(.round)
        context.addPath(path)
        context.strokePath()
    }

    /// A square of a band's color with its hatching: `///` cut out of orange, bright crossed lines over red.
    func drawTexture(band: SystemHaloGlyph.Band, in context: CGContext) {
        // One pixel more than the halo, for a bitmap rounded up to whole pixels.
        context.setFillColor(palette.wingColor(for: band))
        context.fill(bounds.insetBy(dx: -1, dy: -1))
        switch band {
        case .normal:
            break
        case .orange:
            drawDiagonals(rising: true, lineWidth: 0.92 * unit, color: .black, blendMode: .clear, in: context)
        case .red:
            drawDiagonals(rising: true, lineWidth: 0.72 * unit, color: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.94), in: context)
            drawDiagonals(rising: false, lineWidth: 0.62 * unit, color: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.78), in: context)
        }
    }

    private func drawDiagonals(rising: Bool, lineWidth: Double, color: CGColor, blendMode: CGBlendMode = .normal, in context: CGContext) {
        context.saveGState()
        context.setBlendMode(blendMode)
        context.setStrokeColor(color)
        context.setLineWidth(lineWidth)
        for x in stride(from: -diameter, through: diameter, by: 2.5 * unit * 2.squareRoot()) {
            context.move(to: CGPoint(x: x, y: rising ? diameter : 0))
            context.addLine(to: CGPoint(x: x + diameter, y: rising ? 0 : diameter))
        }
        context.strokePath()
        context.restoreGState()
    }

    // MARK: CPU dots

    func dotCenter(_ index: Int) -> CGPoint {
        let radians = SystemHaloGlyph.dotAngles[index] * .pi / 180
        return CGPoint(x: center.x + cos(radians) * 12.2 * unit, y: center.y + sin(radians) * 12.2 * unit)
    }

    /// The square that holds a dot at its largest.
    func dotBounds(_ index: Int) -> CGRect {
        CGRect(origin: dotCenter(index), size: .zero).insetBy(dx: -1.8 * unit, dy: -1.8 * unit)
    }

    /// A dot at full opacity; whoever places it applies `spec.opacity`. Needs a bitmap or transparency layer of its own.
    func drawDot(_ index: Int, spec: SystemHaloGlyph.DotSpec, in context: CGContext) {
        let center = dotCenter(index)
        let radius = spec.radiusFactor * unit
        let reach = 1.5 * unit
        context.saveGState()
        defer { context.restoreGState() }
        let color = switch spec.kind {
        case .dim, .normal: palette.foreground.cgColor
        case .orange: palette.orange
        case .red: palette.red
        }
        context.setFillColor(color)
        let circle = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        context.fillEllipse(in: circle)
        guard textured, spec.kind == .orange || spec.kind == .red else { return }

        context.move(to: CGPoint(x: center.x - reach, y: center.y + reach))
        context.addLine(to: CGPoint(x: center.x + reach, y: center.y - reach))
        if spec.kind == .orange {
            context.setBlendMode(.clear)
            context.setLineWidth(0.72 * unit)
        } else {
            context.move(to: CGPoint(x: center.x - reach, y: center.y - reach))
            context.addLine(to: CGPoint(x: center.x + reach, y: center.y + reach))
            context.setBlendMode(.sourceAtop)
            context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.95))
            context.setLineWidth(0.5 * unit)
        }
        context.strokePath()
    }

    // MARK: Numeral

    func drawNumeral(_ percent: Int, in context: CGContext) {
        let numeral = String(percent)
        let font = Self.numeralFont(size: (numeral.count >= 3 ? 6.6 : 8) * unit)
        let line = RollingGlyphCache.ctLine(for: numeral, font: font, color: palette.foreground.cgColor)
        // Centered by advance and cap height, not by ink, so digits don't shift as the number changes.
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        context.saveGState()
        context.setAllowsFontSubpixelPositioning(true)
        context.setShouldSubpixelPositionFonts(true)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        // A baseline on a whole pixel keeps digits this small readable on a 1x screen.
        var baseline = context.convertToDeviceSpace(CGPoint(x: center.x - width / 2, y: 4.8 * unit + font.capHeight / 2))
        baseline.y.round()
        context.textPosition = context.convertToUserSpace(baseline)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    private static func numeralFont(size: Double) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: .heavy)
        let descriptor = (base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor).addingAttributes([
            .featureSettings: [[
                NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector
            ]]
        ])
        return NSFont(descriptor: descriptor, size: size) ?? base
    }

    // MARK: Center emblem

    func drawEmblem(_ channel: SystemHaloGlyph.Channel, band: SystemHaloGlyph.Band, in context: CGContext) {
        context.saveGState()
        context.scaleBy(x: unit, y: unit)
        context.setLineCap(.round)
        switch channel {
        case .cpu: drawChip(band: band, in: context)
        case .disk: drawDrive(color: palette.wingColor(for: band), in: context)
        case .memory: drawMemoryModule(color: palette.wingColor(for: band), in: context)
        }
        context.restoreGState()
    }

    private func drawChip(band: SystemHaloGlyph.Band, in context: CGContext) {
        let ink = palette.foreground.cgColor
        let frame = band == .red ? palette.red : ink
        addBox(CGRect(x: 12.2, y: 13, width: 7.6, height: 7.6), radius: 1.6, in: context)
        fillStroke(1.45, color: frame, in: context)
        for pin in [14.3, 17.7] {
            addLine(from: CGPoint(x: pin, y: 11.4), to: CGPoint(x: pin, y: 12.7), in: context)
            addLine(from: CGPoint(x: pin, y: 20.9), to: CGPoint(x: pin, y: 22.2), in: context)
            addLine(from: CGPoint(x: 10.6, y: pin + 0.8), to: CGPoint(x: 11.9, y: pin + 0.8), in: context)
            addLine(from: CGPoint(x: 20.1, y: pin + 0.8), to: CGPoint(x: 21.4, y: pin + 0.8), in: context)
        }
        fillStroke(1.2, color: frame, in: context)
        addBox(CGRect(x: 14.3, y: 15.1, width: 3.4, height: 3.4), radius: 0.7, in: context)
        context.setFillColor(band == .normal ? ink : palette.wingColor(for: band))
        context.fillPath()
    }

    private func drawMemoryModule(color: CGColor, in context: CGContext) {
        addBox(CGRect(x: 11, y: 14.2, width: 10, height: 5.2), radius: 1.2, in: context)
        fillStroke(1.45, color: color, in: context)
        for pin in [13.0, 16.0, 19.0] {
            addLine(from: CGPoint(x: pin, y: 12.6), to: CGPoint(x: pin, y: 13.8), in: context)
            addLine(from: CGPoint(x: pin, y: 19.8), to: CGPoint(x: pin, y: 21), in: context)
        }
        fillStroke(1.2, color: color, in: context)
        for x in [12.9, 16.9] { addBox(CGRect(x: x, y: 15.8, width: 2.2, height: 2), radius: 0.4, in: context) }
        context.fillPath()
    }

    private func drawDrive(color: CGColor, in context: CGContext) {
        addBox(CGRect(x: 10.8, y: 14, width: 10.4, height: 5.8), radius: 1.6, in: context)
        fillStroke(1.45, color: color, in: context)
        addLine(from: CGPoint(x: 12.8, y: 16.9), to: CGPoint(x: 15.6, y: 16.9), in: context)
        fillStroke(1.35, color: color, in: context)
        context.fillEllipse(in: CGRect(x: 17.55, y: 15.85, width: 2.1, height: 2.1))
    }

    private func addBox(_ rect: CGRect, radius: Double, in context: CGContext) {
        context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
    }

    private func addLine(from start: CGPoint, to end: CGPoint, in context: CGContext) {
        context.move(to: start)
        context.addLine(to: end)
    }

    /// Strokes the current path by filling its outline: SwiftUI's context moves straight strokes onto pixels and a bitmap's
    /// doesn't, so a plain stroke would differ between the still halo and the live one.
    private func fillStroke(_ width: Double, color: CGColor, in context: CGContext) {
        context.setLineWidth(width)
        context.setFillColor(color)
        context.replacePathWithStrokedPath()
        context.fillPath()
    }
}
