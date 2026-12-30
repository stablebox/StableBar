import SwiftUI

/// The line of the battery's charge history: each unbroken stretch is one smooth shape, since shapes drawn per
/// reading show seams where their antialiased edges meet.
struct BatteryChartCurve {
    struct Reading: Equatable {
        var point: CGPoint
        /// The state that starts here and lasts until the next reading.
        var state: BatterySample.Kind
    }

    struct Pause: Equatable {
        var start: CGPoint
        var end: CGPoint
    }

    /// Readings are whole percentages, whose steps are about 0.6 points tall on the chart. A line this close to
    /// them leaves the steps out and keeps every larger change.
    static let tolerance: CGFloat = 0.75
    /// How far from a corner its rounding starts.
    static let rounding: CGFloat = 3

    private(set) var stretches: [[Reading]] = []
    private(set) var pauses: [Pause] = []

    init(samples: [BatterySample], now: TimeInterval, window: TimeInterval = BatteryChartGeometry.window,
         endOffset: TimeInterval = 0, in plot: CGRect) {
        let end = now - endOffset
        let start = end - window
        var continues = false
        for (sample, next) in zip(samples, samples.dropFirst()) where next.timestamp >= start && sample.timestamp <= end {
            var first = sample
            var second = next
            let span = max(next.timestamp - sample.timestamp, 1)
            if first.timestamp < start {
                // The newest reading from before the window starts the line flush at the left edge.
                let elapsed = (start - sample.timestamp) / span
                first.percent += (next.percent - sample.percent) * elapsed
                first.timestamp = start
            }
            if second.timestamp > end {
                // Clip the last reading flush at the right edge when zoomed into earlier history.
                let elapsed = (end - sample.timestamp) / span
                second.percent = sample.percent + (next.percent - sample.percent) * elapsed
                second.timestamp = end
            }
            let from = BatteryChartGeometry.point(for: first, now: now, window: window, endOffset: endOffset, in: plot)
            let to = BatteryChartGeometry.point(for: second, now: now, window: window, endOffset: endOffset, in: plot)
            if next.gap, next.timestamp - sample.timestamp >= BatteryChartGeometry.dashedGapThreshold {
                pauses.append(Pause(start: from, end: to))
                continues = false
            } else {
                if !continues { stretches.append([Reading(point: from, state: sample.state)]) }
                stretches[stretches.count - 1].append(Reading(point: to, state: next.state))
                continues = true
            }
        }
    }

    static func line(through stretch: [Reading]) -> Path {
        let corners = simplified(stretch.map(\.point)[...])
        return Path { path in
            guard let first = corners.first, let last = corners.last else { return }
            path.move(to: first)
            for index in corners.indices.dropFirst().dropLast() {
                let corner = corners[index]
                path.addLine(to: point(near: corner, toward: corners[index - 1]))
                path.addQuadCurve(to: point(near: corner, toward: corners[index + 1]), control: corner)
            }
            path.addLine(to: last)
        }
    }

    static func area(under line: Path, of stretch: [Reading], to baseline: CGFloat) -> Path {
        guard let first = stretch.first, let last = stretch.last else { return Path() }
        var area = line
        area.addLine(to: CGPoint(x: last.point.x, y: baseline))
        area.addLine(to: CGPoint(x: first.point.x, y: baseline))
        area.closeSubpath()
        return area
    }

    /// Colors a stretch by state along its width.
    static func shading(of stretch: [Reading], color: (BatterySample.Kind) -> Color) -> GraphicsContext.Shading {
        guard let first = stretch.first, let last = stretch.last else { return .color(.clear) }
        let width = last.point.x - first.point.x
        let changes = zip(stretch, stretch.dropFirst()).filter { $0.state != $1.state }
        // A gradient without width draws nothing.
        guard width > 0.01, !changes.isEmpty else { return .color(color(first.state)) }
        var stops = [Gradient.Stop(color: color(first.state), location: 0)]
        for (before, after) in changes {
            let location = (after.point.x - first.point.x) / width
            stops.append(Gradient.Stop(color: color(before.state), location: location))
            stops.append(Gradient.Stop(color: color(after.state), location: location))
        }
        return .linearGradient(Gradient(stops: stops), startPoint: CGPoint(x: first.point.x, y: 0),
                               endPoint: CGPoint(x: last.point.x, y: 0))
    }

    /// The fewest of `points` whose straight lines stay within `tolerance` of all of them (Ramer–Douglas–Peucker).
    static func simplified(_ points: ArraySlice<CGPoint>) -> [CGPoint] {
        guard points.count > 2, let first = points.first, let last = points.last else { return Array(points) }
        let dx = last.x - first.x, dy = last.y - first.y
        let squaredLength = dx * dx + dy * dy
        var farthest = points.startIndex
        var distance: CGFloat = 0
        for index in points.indices.dropFirst().dropLast() {
            let x = points[index].x - first.x, y = points[index].y - first.y
            // Measured to the line between the ends, not past them: a steep line would otherwise swallow a spike beyond an end.
            let along = squaredLength > 0 ? min(max((x * dx + y * dy) / squaredLength, 0), 1) : 0
            let away = hypot(x - dx * along, y - dy * along)
            if away > distance { (farthest, distance) = (index, away) }
        }
        guard distance > tolerance else { return [first, last] }
        return simplified(points[...farthest]).dropLast() + simplified(points[farthest...])
    }

    private static func point(near corner: CGPoint, toward other: CGPoint) -> CGPoint {
        let length = hypot(other.x - corner.x, other.y - corner.y)
        guard length > 0 else { return corner }
        // Half a side at most, so the rounding of two close corners never overlaps.
        let share = min(rounding, length / 2) / length
        return CGPoint(x: corner.x + (other.x - corner.x) * share, y: corner.y + (other.y - corner.y) * share)
    }
}
