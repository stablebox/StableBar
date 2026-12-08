import SwiftUI

struct ProgressRule: View {
    let value: Double
    let target: Double?
    let animation: WidgetAnimation
    let color: Color
    let track: AnyShapeStyle
    let cornerRadius: Double
    @State private var fraction: Double?
    @State private var barWidth: CGFloat = 0
    /// The value and target the running animation started from, so a refresh that moves neither visibly keeps it.
    @State private var targetRun: TargetRun?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.measuringBarWidths) private var measuring

    private struct TargetRun: Equatable {
        var value: Double
        var target: Double
        var animation: WidgetAnimation
    }

    /// Whether moving from `current` to `next` across a `width`-point rule changes at least half a
    /// Retina pixel (or snaps to an exact 0/1 endpoint), so sub-pixel noise doesn't animate.
    static func isVisiblyDifferent(from current: Double, to next: Double, width: CGFloat) -> Bool {
        if current == next { return false }
        if next == 0 || next == 1 { return true }
        let threshold = width > 0 ? 0.25 / Double(width) : 0.005
        return abs(next - current) >= threshold
    }

    var body: some View {
        let still = reduceMotion || measuring
        let clamped = progressFraction(value)
        let clampedTarget = target.map(progressFraction)
        // A live rule fills from empty as it appears; the measuring copy and Reduce Motion draw the value at once.
        let displayed = fraction ?? (still ? clamped : 0)
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: cornerRadius).fill(track)
                RoundedRectangle(cornerRadius: cornerRadius).fill(color)
                    .frame(width: geometry.size.width * min(max(displayed, 0), 1))
            }
            .onAppear { barWidth = geometry.size.width }
            .onChange(of: geometry.size.width) { _, width in
                barWidth = width
                // A change too small to see on the narrower rule can show on the wider one.
                if target == nil, let current = fraction, Self.isVisiblyDifferent(from: current, to: clamped, width: width) {
                    fraction = clamped
                }
            }
        }
        .task(id: ProgressUpdate(value: clamped, target: clampedTarget, animation: animation, reduceMotion: still)) {
            if let clampedTarget, !still {
                if let run = targetRun, run.animation == animation,
                   !Self.isVisiblyDifferent(from: run.value, to: clamped, width: barWidth),
                   !Self.isVisiblyDifferent(from: run.target, to: clampedTarget, width: barWidth) { return }
                // Remembered only once its animation has started: a refresh that cancels it meanwhile starts over.
                targetRun = nil
                withAnimation(nil) { fraction = clamped }
                if clampedTarget != clamped {
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    withAnimation(animation.value) { fraction = clampedTarget }
                }
                targetRun = TargetRun(value: clamped, target: clampedTarget, animation: animation)
            } else if let current = fraction {
                targetRun = nil
                guard Self.isVisiblyDifferent(from: current, to: clamped, width: barWidth) else { return }
                withAnimation(still ? nil : animation.value) { fraction = clamped }
            } else {
                targetRun = nil
                withAnimation(still ? nil : animation.value) { fraction = clamped }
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

    var body: some View {
        // A step of 0.1% stays under a point along rings up to about a hundred points across.
        let fraction = quantizedProgress(value, step: 0.001)
        let arc = 1 - gap / 360
        ZStack {
            Circle().inset(by: lineWidth / 2).trim(from: 0, to: arc)
                .stroke(track, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            Circle().inset(by: lineWidth / 2).trim(from: 0, to: fraction * arc)
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .animation(reduceMotion || measuring ? nil : animation.value, value: fraction)
        }
        // A circle's path starts at three o'clock: turn its start to the top, or to the gap's left end.
        .rotationEffect(.degrees(gap > 0 ? 90 + gap / 2 : -90))
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue("\(Int(progressFraction(value) * 100)) percent")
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

private struct ProgressUpdate: Equatable {
    let value: Double
    let target: Double?
    let animation: WidgetAnimation
    let reduceMotion: Bool
}
