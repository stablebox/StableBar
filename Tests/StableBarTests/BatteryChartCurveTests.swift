import Foundation
import Testing
@testable import StableBar

struct BatteryChartCurveTests {
    private let now: TimeInterval = 1_792_662_060
    /// One hour is 10 points wide and one percent 0.6 points tall, about as in the popup.
    private let plot = CGRect(x: 0, y: 0, width: 240, height: 60)

    private func sample(hoursAgo: Double, percent: Double, state: BatterySample.Kind = .battery, gap: Bool = false) -> BatterySample {
        BatterySample(timestamp: now - hoursAgo * 3600, percent: percent / 100, state: state, gap: gap)
    }

    private func curve(_ samples: [BatterySample]) -> BatteryChartCurve {
        BatteryChartCurve(samples: samples, now: now, in: plot)
    }

    /// A steady drain as it's recorded: a reading every 5 minutes, in whole percentages.
    private func drain(from: Double, to: Double, hours: Double) -> [BatterySample] {
        let count = Int(hours * 12)
        return (0...count).map { index in
            let share = Double(index) / Double(count)
            return sample(hoursAgo: hours * (1 - share), percent: (from + (to - from) * share).rounded())
        }
    }

    @Test func aSteadyDrainInWholePercentagesIsOneStraightLine() throws {
        for (percent, hours) in [(91.0, 1.4), (84, 1.5), (60, 3), (90, 6), (20, 2)] {
            let points = try #require(curve(drain(from: 100, to: percent, hours: hours)).stretches.first).map(\.point)
            #expect(BatteryChartCurve.simplified(points[...]) == [points[0], points[points.count - 1]],
                    "100 to \(percent)% in \(hours) hours")
        }
    }

    @Test func largerChangesStayWithinTheTolerance() throws {
        let samples = drain(from: 90, to: 40, hours: 6).map { reading in
            var reading = reading
            if reading.timestamp > now - 2 * 3600 { reading.percent += 0.3 }
            return reading
        }
        let points = try #require(curve(samples).stretches.first).map(\.point)
        let corners = BatteryChartCurve.simplified(points[...])
        #expect(corners.count >= 4 && corners.count < 10)
        for point in points {
            let away = zip(corners, corners.dropFirst()).map { distance(from: point, to: $0, $1) }.min()
            #expect(try #require(away) <= BatteryChartCurve.tolerance + 0.001)
        }
    }

    @Test func aSpikeWithinMinutesIsKept() throws {
        // The first and last readings are nearly above each other, so the spike lies past the end of the line between them.
        for (first, spike, last) in [(60.0, 68.0, 20.0), (28, 20, 68)] {
            let points = try #require(curve([sample(hoursAgo: 0.06, percent: first), sample(hoursAgo: 0.03, percent: spike),
                                             sample(hoursAgo: 0, percent: last)]).stretches.first).map(\.point)
            #expect(BatteryChartCurve.simplified(points[...]) == points, "\(first)% to \(spike)% to \(last)%")
        }
    }

    @Test func theLineStartsAndEndsOnItsReadingsAndStaysBetweenThem() throws {
        let stretch = try #require(curve([sample(hoursAgo: 8, percent: 80), sample(hoursAgo: 4, percent: 20, state: .charging),
                                          sample(hoursAgo: 0, percent: 90, state: .charging)]).stretches.first)
        let line = BatteryChartCurve.line(through: stretch)
        // A path keeps its coordinates with less precision than the readings.
        let end = try #require(line.currentPoint)
        #expect(hypot(end.x - stretch[2].point.x, end.y - stretch[2].point.y) < 0.001)
        let bounds = line.boundingRect
        #expect(abs(bounds.minX - stretch[0].point.x) < 0.001 && abs(bounds.minY - stretch[2].point.y) < 0.001)
        // The rounded corner may cut the lowest reading short, but never passes it.
        #expect(bounds.maxY < stretch[1].point.y + 0.001 && bounds.maxY > stretch[1].point.y - 2)
    }

    @Test func onlyALongPauseBreaksTheLine() {
        let paused = curve([sample(hoursAgo: 9, percent: 80), sample(hoursAgo: 8, percent: 75),
                            sample(hoursAgo: 3, percent: 60, state: .charging, gap: true), sample(hoursAgo: 0, percent: 90, state: .charging)])
        #expect(paused.stretches.map(\.count) == [2, 2])
        #expect(paused.pauses == [.init(start: CGPoint(x: 160, y: 15), end: CGPoint(x: 210, y: 24))])

        let short = curve([sample(hoursAgo: 2, percent: 80), sample(hoursAgo: 1.9, percent: 80, gap: true), sample(hoursAgo: 0, percent: 70)])
        #expect(short.stretches.map(\.count) == [3] && short.pauses.isEmpty)
    }

    @Test func aReadingFromBeforeTheWindowStartsTheLineAtTheLeftEdge() {
        let stretches = curve([sample(hoursAgo: 26, percent: 100), sample(hoursAgo: 22, percent: 50)]).stretches
        #expect(stretches == [[.init(point: CGPoint(x: 0, y: 15), state: .battery), .init(point: CGPoint(x: 20, y: 30), state: .battery)]])
    }

    private func distance(from point: CGPoint, to start: CGPoint, _ end: CGPoint) -> CGFloat {
        let dx = end.x - start.x, dy = end.y - start.y
        let along = min(max(((point.x - start.x) * dx + (point.y - start.y) * dy) / (dx * dx + dy * dy), 0), 1)
        return hypot(point.x - start.x - dx * along, point.y - start.y - dy * along)
    }
}
