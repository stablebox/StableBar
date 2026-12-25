import SwiftUI

/// The Battery widget's details popup: charge percentage, live watt flow, negotiated adapter rating,
/// a scrubbable 24-hour charge history chart, health and cycle count, and Battery settings.
struct BatteryDetails: View {
    let fields: [String: String]
    let context: BlockContext
    let appearance: WidgetAppearance
    @Environment(\.fixedDate) private var fixedDate
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let scrubTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    private var present: Bool { fields["present"] != "false" }
    private var percent: Double { context.values["percent"] ?? 0 }
    private var batteryWatts: Double? { context.values["batteryWatts"] }
    private var powerIn: Double? { context.values["powerIn"] }
    private var adapterWatts: Double? { context.values["adapterWatts"] }
    private var acDrain: PowerRateTracker.ACDrain? { fields["acDrain"].flatMap(PowerRateTracker.ACDrain.init(rawValue:)) }
    private var warningColor: Color { context.stateAccents["warning"] ?? .orange }

    private var stateSubtitle: String {
        switch acDrain {
        case .slow: return "Slow charger"
        case .load: return "Plugged in · Draining"
        case nil: break
        }
        return switch fields["state"] {
        case "charging": "Charging"
        case "charged", "ac": "Connected to power"
        default: "On battery power"
        }
    }

    private var rateSymbol: String? {
        if acDrain != nil { return "powerplug.fill" }
        return switch fields["state"] {
        case "charging": "bolt.fill"
        case "charged", "ac": "powerplug.fill"
        default: nil
        }
    }

    private var rateColor: Color {
        if acDrain != nil { return warningColor }
        guard let watts = batteryWatts else { return appearance.foreground }
        if watts > 0.05 { return .green }
        if fields["state"] == "battery" { return appearance.accent }
        return appearance.foreground.opacity(0.75)
    }

    var rateSubtitle: String? {
        if let adapterWatts, adapterWatts > 0 { return "\(Int(adapterWatts.rounded())) W adapter" }
        return batteryWatts != nil && fields["state"] == "battery" ? "Discharge" : nil
    }

    var showsRateColumn: Bool {
        present && (batteryWatts != nil || rateSubtitle != nil)
    }

    private var currentSampleKind: BatterySample.Kind {
        if acDrain != nil { return .weak }
        return switch fields["state"] {
        case "charging": .charging
        case "charged", "ac": .charged
        default: .battery
        }
    }

    var body: some View {
        let now = (fixedDate ?? Date()).timeIntervalSince1970
        let historyLoaded = context.lists["history"] != nil
        let samples = BatterySample.parse(rows: context.lists["history"] ?? [])

        VStack(alignment: .leading, spacing: 14) {
            header
            if present {
                BatteryHistorySection(samples: samples, historyLoaded: historyLoaded, now: now,
                                      currentPercent: percent, currentKind: currentSampleKind,
                                      currentWatts: batteryWatts,
                                      appearance: appearance, warningColor: warningColor,
                                      formatTime: Self.formatScrubTime)
                details
            }
            Divider().overlay(appearance.foreground.opacity(0.12))
            footer
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            HStack(spacing: 10) {
                if present {
                    BatteryGlyph(level: percent, fields: fields, iconSize: 26)
                } else {
                    Image(systemName: "powerplug.fill").font(.system(size: 26)).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(present ? "\(fields["percent"] ?? "—")%" : "Power adapter")
                        .font(.system(size: 28, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text(stateSubtitle).font(.system(size: 12)).opacity(0.6).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if showsRateColumn {
                VStack(alignment: .trailing, spacing: 2) {
                    if let watts = batteryWatts {
                        HStack(spacing: 3) {
                            if let rateSymbol {
                                Image(systemName: rateSymbol).font(.system(size: 10, weight: .semibold))
                            }
                            RollingText(text: Self.displaySignedWatts(watts),
                                        fontSpec: RollingFontSpec(name: "system", size: 15, weight: "semibold", monospacedDigits: true),
                                        foreground: rateColor, alignment: .trailing,
                                        transition: reduceMotion ? .none : .numeric,
                                        animation: WidgetAnimation(curve: .snappy, duration: 0.25))
                                .font(.system(size: 15, weight: .semibold)).monospacedDigit()
                        }
                        .foregroundStyle(rateColor)
                    }
                    if let rateSubtitle {
                        Text(rateSubtitle).font(.system(size: 10.5)).monospacedDigit().opacity(0.6).lineLimit(1)
                    }
                }
            }
        }
    }

    private var details: some View {
        VStack(spacing: 7) {
            if fields["state"] != "battery", let powerIn {
                HStack(spacing: 8) {
                    Text("Power in").opacity(0.6)
                    Spacer(minLength: 4)
                    HStack(spacing: 3) {
                        Text(PowerMonitor.formatWatts(powerIn))
                        if let adapterWatts, adapterWatts > 0 {
                            Text("/ \(Int(adapterWatts.rounded())) W").opacity(0.5)
                        }
                    }
                    .monospacedDigit().lineLimit(1)
                }
                .font(.system(size: 11))
            }
            if let minutes = fields["timeRemaining"].flatMap(Int.init), minutes > 0 {
                let label = fields["state"] == "charging" && acDrain == nil ? "Until full" : "Time remaining"
                detail(label, Self.formatDuration(minutes))
            }
            if let health = fields["health"] {
                let condition = health == "service" ? "Service recommended" : "Normal"
                let value = fields["capacity"].map { "\(condition) · \($0)%" } ?? condition
                detail("Battery health", value)
            }
            if fields["lowPower"] == "true" {
                detail("Low Power Mode", "On")
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button { context.open(OpenTarget("x-apple.systempreferences:com.apple.preference.battery")!) } label: {
                Label("Battery settings", systemImage: "battery.100percent")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(appearance.accent)
                    .padding(.vertical, 3).contentShape(Rectangle())
            }
            .buttonStyle(PressButtonStyle())
            .modifier(FocusRing(cornerRadius: appearance.cornerRadius))
            Spacer(minLength: 8)
            if present, let cycles = fields["cycles"], !cycles.isEmpty {
                Text("\(cycles) cycles").font(.system(size: 11)).monospacedDigit().opacity(0.55).lineLimit(1)
            }
        }
    }

    private func detail(_ title: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Text(title).opacity(0.6)
            Spacer(minLength: 4)
            Text(value).monospacedDigit().lineLimit(1)
        }
        .font(.system(size: 11))
    }

    /// Formats signed watts for display using a typographic minus sign (`−`), such as `+58.4 W`, `−12.8 W`, `0.0 W`.
    nonisolated static func displaySignedWatts(_ watts: Double) -> String {
        if abs(watts) < 0.05 { return "0.0 W" }
        return String(format: "%@%.1f W", watts > 0 ? "+" : "−", abs(watts))
    }

    nonisolated static func formatDuration(_ minutes: Int) -> String {
        let hours = minutes / 60, remainder = minutes % 60
        if hours == 0 { return "\(remainder)m" }
        if remainder == 0 { return "\(hours)h" }
        return "\(hours)h \(remainder)m"
    }

    private static func formatScrubTime(_ timestamp: TimeInterval) -> String {
        scrubTimeFormatter.string(from: Date(timeIntervalSince1970: timestamp))
    }

    /// Extends the series to `now` when the newest recorded sample is older than a minute, using the live
    /// rate rather than the previous sample's watts, and ensures at least the live point at `now` is present.
    nonisolated static func plottedSamples(from samples: [BatterySample], now: TimeInterval,
                                           currentPercent: Double, currentKind: BatterySample.Kind,
                                           currentWatts: Double?) -> [BatterySample] {
        guard let last = samples.last else {
            return [BatterySample(timestamp: now, percent: currentPercent, state: currentKind, watts: currentWatts)]
        }
        if now - last.timestamp > 60 {
            return samples + [BatterySample(timestamp: now, percent: currentPercent, state: currentKind, watts: currentWatts, gap: false)]
        }
        return samples
    }
}

/// 24-hour charge history section with a static equatable chart canvas and an independent hover scrub overlay
/// so pointer motion never redraws the chart itself.
private struct BatteryHistorySection: View {
    let samples: [BatterySample]
    let historyLoaded: Bool
    let now: TimeInterval
    let currentPercent: Double
    let currentKind: BatterySample.Kind
    let currentWatts: Double?
    let appearance: WidgetAppearance
    let warningColor: Color
    let formatTime: (TimeInterval) -> String

    @State private var hoveredIndex: Int?

    private var plotted: [BatterySample] {
        BatteryDetails.plottedSamples(from: samples, now: now, currentPercent: currentPercent,
                                      currentKind: currentKind, currentWatts: currentWatts)
    }

    var body: some View {
        let points = plotted
        let hovered = hoveredIndex.flatMap { points.indices.contains($0) ? points[$0] : nil }
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text("Charge history · 24h").font(.system(size: 11, weight: .medium)).opacity(0.6)
                Spacer(minLength: 4)
                readout(for: hovered)
            }
            .frame(minHeight: 15)

            BatteryChartCanvas(samples: points, now: now, foreground: appearance.foreground,
                               accent: appearance.accent, warning: warningColor)
                .equatable()
                .frame(height: BatteryChartGeometry.height)
                .overlay {
                    BatteryChartScrubOverlay(samples: points, now: now, hoveredIndex: $hoveredIndex,
                                             foreground: appearance.foreground, accent: appearance.accent,
                                             warning: warningColor)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilitySummary(for: points))
        }
    }

    @ViewBuilder
    private func readout(for hovered: BatterySample?) -> some View {
        if let hovered {
            let pct = Int((hovered.percent * 100).rounded())
            HStack(spacing: 4) {
                Text("\(formatTime(hovered.timestamp)) ·").opacity(0.6)
                Text("\(pct)%").fontWeight(.semibold)
                if let watts = hovered.watts {
                    Text("·").opacity(0.45)
                    Text(BatteryDetails.displaySignedWatts(watts))
                        .foregroundStyle(BatteryChartGeometry.color(for: hovered.state, accent: appearance.accent, warning: warningColor))
                }
            }
            .font(.system(size: 10.5)).monospacedDigit().lineLimit(1)
        } else if samples.count >= 2 {
            HStack(spacing: 3) {
                Text("\(Int((currentPercent * 100).rounded()))%").fontWeight(.semibold)
                Text("now").opacity(0.6)
            }
            .font(.system(size: 10.5)).monospacedDigit().lineLimit(1)
        } else if historyLoaded {
            Text("Collecting history").font(.system(size: 10.5)).opacity(0.55).lineLimit(1)
        }
    }

    private func accessibilitySummary(for points: [BatterySample]) -> String {
        let current = Int((currentPercent * 100).rounded())
        guard points.count >= 2 else { return "Charge history over the last 24 hours, currently \(current) percent" }
        let low = Int(((points.map(\.percent).min() ?? currentPercent) * 100).rounded())
        let high = Int(((points.map(\.percent).max() ?? currentPercent) * 100).rounded())
        return "Charge history over the last 24 hours, from \(low) to \(high) percent, currently \(current) percent"
    }
}

private enum BatteryChartGeometry {
    static let height: CGFloat = 88
    static let padTop: CGFloat = 8
    static let padBottom: CGFloat = 18
    static let padLeading: CGFloat = 2
    static let padTrailing: CGFloat = 28
    static let window: TimeInterval = BatteryHistory.window
    /// Only dash a run-start transition when the unrecorded pause is at least 10 minutes.
    static let dashedGapThreshold: TimeInterval = 10 * 60

    static func plotRect(in size: CGSize) -> CGRect {
        CGRect(x: padLeading, y: padTop,
               width: max(size.width - padLeading - padTrailing, 1),
               height: max(size.height - padTop - padBottom, 1))
    }

    static func point(for sample: BatterySample, now: TimeInterval, in plot: CGRect) -> CGPoint {
        let start = now - window
        let fraction = (sample.timestamp - start) / window
        let x = plot.minX + plot.width * CGFloat(fraction)
        let y = plot.minY + plot.height * CGFloat(1 - min(max(sample.percent, 0), 1))
        return CGPoint(x: x, y: y)
    }

    static func color(for kind: BatterySample.Kind, accent: Color, warning: Color) -> Color {
        switch kind {
        case .charging, .charged: .green
        case .weak: warning
        case .battery: accent
        }
    }
}

private struct BatteryChartCanvas: View, Equatable {
    let samples: [BatterySample]
    let now: TimeInterval
    let foreground: Color
    let accent: Color
    let warning: Color

    var body: some View {
        Canvas { context, size in
            let plot = BatteryChartGeometry.plotRect(in: size)
            let start = now - BatteryChartGeometry.window

            // Horizontal percentage guides (100%, 50%, 0%) and right-aligned labels.
            for (level, label, dashed) in [(1.0, "100%", false), (0.5, "50%", true), (0.0, "0%", false)] {
                let y = plot.minY + plot.height * CGFloat(1 - level)
                var guide = Path()
                guide.move(to: CGPoint(x: plot.minX, y: y))
                guide.addLine(to: CGPoint(x: plot.maxX, y: y))
                let style = dashed ? StrokeStyle(lineWidth: 0.75, dash: [2, 3]) : StrokeStyle(lineWidth: 0.75)
                context.stroke(guide, with: .color(foreground.opacity(dashed ? 0.1 : 0.08)), style: style)

                let text = context.resolve(Text(label).font(.system(size: 8.8)).monospacedDigit()
                    .foregroundStyle(foreground.opacity(0.42)))
                context.draw(text, at: CGPoint(x: size.width, y: y), anchor: .trailing)
            }

            // X-axis ticks aligned directly underneath the plot area.
            let tickY = size.height - 5
            let ticks: [(Double, String, UnitPoint)] = [
                (0.0, "24h", .leading),
                (0.25, "18h", .center),
                (0.5, "12h", .center),
                (0.75, "6h", .center),
                (1.0, "Now", .trailing),
            ]
            for (fraction, label, anchor) in ticks {
                let x = plot.minX + plot.width * CGFloat(fraction)
                let text = context.resolve(Text(label).font(.system(size: 9)).monospacedDigit()
                    .foregroundStyle(foreground.opacity(0.44)))
                context.draw(text, at: CGPoint(x: x, y: tickY), anchor: anchor)
            }

            // Segments clipped to `[start, now]` so a pre-24h anchor starts flush at the left edge.
            if samples.count >= 2 {
                for index in 0..<(samples.count - 1) {
                    let a = samples[index], b = samples[index + 1]
                    guard b.timestamp >= start, a.timestamp <= now else { continue }
                    let p1: CGPoint
                    if a.timestamp < start {
                        let span = max(b.timestamp - a.timestamp, 1)
                        let t = (start - a.timestamp) / span
                        let interpolated = a.percent + (b.percent - a.percent) * t
                        p1 = CGPoint(x: plot.minX, y: plot.minY + plot.height * CGFloat(1 - min(max(interpolated, 0), 1)))
                    } else {
                        p1 = BatteryChartGeometry.point(for: a, now: now, in: plot)
                    }
                    let p2 = BatteryChartGeometry.point(for: b, now: now, in: plot)
                    let isUnrecordedGap = b.gap && (b.timestamp - a.timestamp) >= BatteryChartGeometry.dashedGapThreshold

                    if isUnrecordedGap {
                        var dashed = Path()
                        dashed.move(to: p1)
                        dashed.addLine(to: p2)
                        context.stroke(dashed, with: .color(foreground.opacity(0.45)),
                                       style: StrokeStyle(lineWidth: 1.25, lineCap: .round, dash: [2.5, 3]))
                    } else {
                        // Samples mark when a state starts, so the interval [a, b] belongs to `a.state`.
                        let color = BatteryChartGeometry.color(for: a.state, accent: accent, warning: warning)
                        let fillOpacity: Double = a.state == .battery ? 0.11 : 0.16
                        var area = Path()
                        area.move(to: p1)
                        area.addLine(to: p2)
                        area.addLine(to: CGPoint(x: p2.x, y: plot.maxY))
                        area.addLine(to: CGPoint(x: p1.x, y: plot.maxY))
                        area.closeSubpath()
                        context.fill(area, with: .color(color.opacity(fillOpacity)))

                        var stroke = Path()
                        stroke.move(to: p1)
                        stroke.addLine(to: p2)
                        context.stroke(stroke, with: .color(color), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                    }
                }
            }

            // Live indicator dot at the newest point.
            if let last = samples.last, last.timestamp >= start {
                let point = BatteryChartGeometry.point(for: last, now: now, in: plot)
                let color = BatteryChartGeometry.color(for: last.state, accent: accent, warning: warning)
                context.fill(Path(ellipseIn: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10)),
                             with: .color(color.opacity(0.22)))
                context.fill(Path(ellipseIn: CGRect(x: point.x - 2.6, y: point.y - 2.6, width: 5.2, height: 5.2)),
                             with: .color(color))
            }
        }
    }
}

private struct BatteryChartScrubOverlay: View {
    let samples: [BatterySample]
    let now: TimeInterval
    @Binding var hoveredIndex: Int?
    let foreground: Color
    let accent: Color
    let warning: Color

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let plot = BatteryChartGeometry.plotRect(in: size)
            Canvas { context, _ in
                guard let hoveredIndex, samples.indices.contains(hoveredIndex) else { return }
                let sample = samples[hoveredIndex]
                let point = BatteryChartGeometry.point(for: sample, now: now, in: plot)
                guard point.x >= plot.minX - 1, point.x <= plot.maxX + 1 else { return }
                let color = BatteryChartGeometry.color(for: sample.state, accent: accent, warning: warning)

                var line = Path()
                line.move(to: CGPoint(x: point.x, y: plot.minY))
                line.addLine(to: CGPoint(x: point.x, y: plot.maxY))
                context.stroke(line, with: .color(foreground.opacity(0.35)),
                               style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                context.fill(Path(ellipseIn: CGRect(x: point.x - 5.5, y: point.y - 5.5, width: 11, height: 11)),
                             with: .color(color.opacity(0.24)))
                context.fill(Path(ellipseIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)),
                             with: .color(color))
            }
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case let .active(location):
                    hoveredIndex = nearestIndex(at: location.x, plot: plot)
                case .ended:
                    hoveredIndex = nil
                }
            }
        }
    }

    private func nearestIndex(at x: CGFloat, plot: CGRect) -> Int? {
        guard x >= plot.minX - 6, x <= plot.maxX + 6 else { return nil }
        let start = now - BatteryChartGeometry.window
        var bestIndex: Int?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for (index, sample) in samples.enumerated() where sample.timestamp >= start && sample.timestamp <= now {
            let sx = BatteryChartGeometry.point(for: sample, now: now, in: plot).x
            let distance = abs(sx - x)
            if distance < bestDistance {
                bestDistance = distance
                bestIndex = index
            }
        }
        return bestIndex
    }
}
