import SwiftUI

/// Compact two-line upload/download network readout (`↑ 240 K` over `↓ 1.2 M`) that reports one
/// line of text height so bars without fixed tile heights keep uniform pills, while reserving a
/// constant horizontal footprint across rates, proportional fonts and offline states.
struct NetworkRatesView: View {
    let uploadValue: String
    let uploadUnit: String
    let downloadValue: String
    let downloadUnit: String
    let offline: Bool
    let style: WidgetStyle
    let foreground: Color
    let accent: Color
    var transition: WidgetTransition = .none
    var animation = WidgetAnimation()

    @Environment(\.measuringBarWidths) private var measuring
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale

    private var baseSize: Double { style.fontSize ?? 13 }
    private var valueSize: Double { max(roundHalf(baseSize * 0.73), 8) }
    private var unitSize: Double { max(roundHalf(baseSize * 0.62), 7) }
    private var arrowSize: Double { max(roundHalf(baseSize * 0.54), 6.5) }
    private var rowHeight: Double { max(roundHalf(baseSize * 0.77), 8.5) }
    private var arrowSlotWidth: Double { max(roundHalf(baseSize * 0.62), 7) }
    private var columnGap: Double { baseSize <= 11 ? 2 : 2.5 }

    private var isSystemFont: Bool { style.fontName == nil || style.fontName == "system" }
    private var valueWeight: String { style.fontWeight ?? (isSystemFont ? "semibold" : "medium") }
    private var unitWeight: String { style.fontWeight ?? (isSystemFont ? "medium" : "regular") }

    private var valueFont: Font {
        WidgetFont.font(name: style.fontName ?? "system", size: valueSize, weight: valueWeight)
    }

    private var unitFont: Font {
        WidgetFont.font(name: style.fontName ?? "system", size: unitSize, weight: unitWeight)
    }

    private var valueFontSpec: RollingFontSpec {
        RollingFontSpec(name: style.fontName ?? "system", size: valueSize, weight: valueWeight, monospacedDigits: true)
    }

    /// Whether the rate is under the activity graph's floor. Read from the formatted rate, since the raw one
    /// changes with every sample and would redraw the widget each time. Only bits use a lowercase `"k"`.
    static func isIdle(value: String, unit: String) -> Bool {
        if unit == "k", let kilobits = Double(value) { return kilobits * 1000 / 8 < NativeMetrics.networkIdleThreshold }
        return unit == "B" || unit == "b" || value == "0" || value.isEmpty || value == "—"
    }

    /// VoiceOver summary used when `networkRates` stands on its own, such as in a popup or hover layout.
    static func accessibilitySummary(uploadValue: String, uploadUnit: String,
                                     downloadValue: String, downloadUnit: String, offline: Bool) -> String {
        if offline { return "Offline" }
        let up = uploadValue.isEmpty ? "—" : [uploadValue, uploadUnit].filter { !$0.isEmpty }.joined(separator: " ")
        let down = downloadValue.isEmpty ? "—" : [downloadValue, downloadUnit].filter { !$0.isEmpty }.joined(separator: " ")
        return "Upload \(up), download \(down)"
    }

    private var idleOpacity: Double { contrast == .increased ? 0.72 : 0.42 }
    private var unitOpacity: Double { contrast == .increased ? 0.85 : 0.66 }

    var body: some View {
        ZStack {
            // Keep the bar tile's natural single-line height and fixed horizontal width across all rates and fonts.
            Text(" ").hidden()
            widthTemplate
        }
        .overlay {
            if !measuring {
                if offline {
                    offlineContent
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        rateRow(symbol: "arrow.up", value: uploadValue, unit: uploadUnit,
                                activeArrowColor: foreground.opacity(contrast == .increased ? 1 : 0.86))
                        rateRow(symbol: "arrow.down", value: downloadValue, unit: downloadUnit,
                                activeArrowColor: accent)
                    }
                    .fixedSize()
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilitySummary(uploadValue: uploadValue, uploadUnit: uploadUnit,
                                                      downloadValue: downloadValue, downloadUnit: downloadUnit,
                                                      offline: offline))
    }

    private var widthTemplate: some View {
        HStack(spacing: columnGap) {
            Color.clear.frame(width: arrowSlotWidth, height: 1)
            HStack(alignment: .firstTextBaseline, spacing: columnGap) {
                Text("888").font(valueFont).monospacedDigit().hidden()
                Text("M").font(unitFont).hidden()
            }
        }
        .frame(height: 0)
    }

    private var offlineContent: some View {
        Image(systemName: "wifi.slash")
            .font(.system(size: max(baseSize * 0.85, 10), weight: .medium))
            .foregroundStyle(foreground.opacity(contrast == .increased ? 0.82 : 0.6))
    }

    private func rateRow(symbol: String, value: String, unit: String, activeArrowColor: Color) -> some View {
        let idle = Self.isIdle(value: value, unit: unit)
        let displayValue = value.isEmpty ? "—" : value
        return HStack(spacing: columnGap) {
            Image(systemName: symbol)
                .font(.system(size: arrowSize, weight: .bold))
                .foregroundStyle(idle ? foreground.opacity(0.6) : activeArrowColor)
                .frame(width: arrowSlotWidth, alignment: .center)
            HStack(alignment: .firstTextBaseline, spacing: columnGap) {
                ZStack(alignment: .trailing) {
                    Text("888").monospacedDigit().hidden()
                    if transition != .none {
                        RollingText(text: displayValue, fontSpec: valueFontSpec, foreground: foreground,
                                    alignment: .trailing, transition: transition, animation: animation)
                    } else {
                        Text(displayValue).monospacedDigit().lineLimit(1)
                    }
                }
                .font(valueFont)
                ZStack(alignment: .leading) {
                    Text("M").hidden()
                    Text(unit).lineLimit(1)
                        .foregroundStyle(foreground.opacity(unitOpacity))
                }
                .font(unitFont)
            }
        }
        .frame(height: rowHeight)
        .opacity(idle ? idleOpacity : 1)
    }

    private func roundHalf(_ value: Double) -> Double {
        (value * 2).rounded() / 2
    }
}

/// Dual-series activity wave split across a horizontal midline: `upperSamples` rises above the
/// midline in the foreground color and `lowerSamples` hangs below in the accent color.
struct MirroredSparkline: View {
    let lowerSamples: [Double]
    let upperSamples: [Double]
    let accent: Color
    let foreground: Color
    let lineWidth: Double

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let midY = size.height / 2
            let hairline = 1 / max(displayScale, 1)
            var axis = Path()
            axis.move(to: CGPoint(x: 0, y: midY))
            axis.addLine(to: CGPoint(x: size.width, y: midY))
            context.stroke(axis, with: .color(foreground.opacity(contrast == .increased ? 0.3 : 0.16)),
                           lineWidth: hairline)

            let halfHeight = max(midY - lineWidth * 0.75, 1)
            let gap = min(0.75, halfHeight * 0.15)
            let amplitude = max(halfHeight - gap, 0.5)

            if upperSamples.count >= 2 {
                let (line, fill) = mirroredPaths(samples: upperSamples, width: size.width,
                                                 baseY: midY - gap, direction: -1, amplitude: amplitude)
                context.fill(fill, with: .color(foreground.opacity(contrast == .increased ? 0.30 : 0.20)))
                context.stroke(line, with: .color(foreground.opacity(contrast == .increased ? 0.94 : 0.80)),
                               style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            }
            if lowerSamples.count >= 2 {
                let (line, fill) = mirroredPaths(samples: lowerSamples, width: size.width,
                                                 baseY: midY + gap, direction: 1, amplitude: amplitude)
                context.fill(fill, with: .color(accent.opacity(contrast == .increased ? 0.38 : 0.28)))
                context.stroke(line, with: .color(accent),
                               style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            }
        }
        .accessibilityLabel("History graph")
    }

    private func mirroredPaths(samples: [Double], width: CGFloat, baseY: CGFloat, direction: CGFloat,
                               amplitude: CGFloat) -> (line: Path, fill: Path) {
        var line = Path()
        var firstX: CGFloat = 0
        var lastX: CGFloat = 0
        for (index, raw) in samples.enumerated() {
            let clamped = raw.isFinite ? min(max(raw, 0), 1) : 0
            let x = width * Double(60 - samples.count + index) / 59
            let y = baseY + direction * amplitude * clamped
            if index == 0 {
                firstX = x
                line.move(to: CGPoint(x: x, y: y))
            } else {
                line.addLine(to: CGPoint(x: x, y: y))
            }
            lastX = x
        }
        var fill = line
        fill.addLine(to: CGPoint(x: lastX, y: baseY))
        fill.addLine(to: CGPoint(x: firstX, y: baseY))
        fill.closeSubpath()
        return (line, fill)
    }
}
