import Foundation
import SwiftUI
import Testing
@testable import StableBar

@Test func graphFillAndPointedAreOffUnlessSet() throws {
    func block(_ json: String) throws -> PopupBlock { try JSONDecoder().decode(PopupBlock.self, from: Data(json.utf8)) }
    guard case let .graph(_, _, _, _, fill, pointed) = try block(#"{"type":"graph","height":40}"#).content else {
        Issue.record("Not a graph")
        return
    }
    #expect(!fill && pointed == nil)
    guard case let .graph(_, _, _, _, filled, name) = try block(#"{"type":"graph","height":40,"fill":true,"pointed":"cpu"}"#).content else {
        Issue.record("Not a graph")
        return
    }
    #expect(filled && name == "cpu")
}

@Test func thePointerFindsTheNearestSample() {
    #expect(Sparkline.index(at: 0, width: 590, count: 60) == 0)
    #expect(Sparkline.index(at: 104, width: 590, count: 60) == 10)
    #expect(Sparkline.index(at: 106, width: 590, count: 60) == 11)
    #expect(Sparkline.index(at: 700, width: 590, count: 60) == 59)
    // Ten samples sit at the right edge.
    #expect(Sparkline.index(at: 590, width: 590, count: 10) == 9)
    #expect(Sparkline.index(at: 500, width: 590, count: 10) == 0)
    #expect(Sparkline.index(at: 480, width: 590, count: 10) == nil)
    #expect(Sparkline.index(at: 10, width: 590, count: 0) == nil)
    #expect(Sparkline.index(at: 10, width: 0, count: 60) == nil)
}

@Test func theFilledAreaLiesUnderTheLine() {
    let area = SparklineArea(samples: Array(repeating: 0.5, count: 30)).path(in: CGRect(x: 0, y: 0, width: 590, height: 40))
    #expect(area.contains(CGPoint(x: 500, y: 30)))
    #expect(!area.contains(CGPoint(x: 500, y: 10)))
    #expect(!area.contains(CGPoint(x: 200, y: 30)), "No samples there yet")
    #expect(SparklineArea(samples: [0.5]).path(in: CGRect(x: 0, y: 0, width: 590, height: 40)).isEmpty)
}

@Test @MainActor func aGraphReportsTheSampleUnderThePointer() throws {
    var reported: [[String: String]?] = []
    let view = PointedSparkline(samples: [0.2, 0.426, 0.8], accent: .blue, foreground: .white, pointerX: 199,
                                fields: { index, count in ["time": "\(index) of \(count)"] }, report: { reported.append($0) }) {
        Color.clear.frame(width: 200, height: 40)
    }
    let host = NSHostingView(rootView: view)
    host.frame = CGRect(x: 0, y: 0, width: 200, height: 40)
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    #expect(reported.last == ["percent": "80", "time": "2 of 3"])
}

@Test @MainActor func pointsFollowTheirSamplesWithoutUpdatingViews() async throws {
    let script = ScriptWidget()
    func output(from first: Int) throws -> ScriptOutput {
        let points = (first..<first + 70).map { #"{"time":"\#($0)"}"# }.joined(separator: ",")
        return try ScriptOutput.read(Data(#"{"text":"","value":0,"series":{"cpu":[0,0]},"points":{"cpu":[\#(points)]}}"#.utf8))
    }
    try script.accept(output(from: 0))
    #expect(script.points("cpu").count == 60)
    #expect(script.points("cpu").last == ["time": "69"])
    #expect(script.points("gpu").isEmpty)
    try await confirmation("A new time alone updates no view", expectedCount: 0) { changed in
        withObservationTracking { _ = script.output } onChange: { changed() }
        try script.accept(output(from: 1))
    }
    #expect(script.points("cpu").last == ["time": "70"])
    #expect(script.sampleTimes.count == script.samples.count)
}

@Test func networkPointsMatchTheirSamples() throws {
    let metrics = NativeMetrics()
    let start = ContinuousClock.now
    var output = ScriptOutput(text: "")
    for second in 0..<65 {
        let bytes = UInt64(second) * 1000
        output = metrics.networkRates(current: ["en0": NetworkCounters(received: bytes * bytes, sent: bytes)], now: start + .seconds(second * 2))
    }
    #expect(output.series?["downloadActivity"]?.count == 60)
    #expect(output.points?["downloadActivity"]?.count == 60)
    #expect(output.points?["downloadActivity"]?.last?["rate"] == output.fields?["downloadRate"])
    #expect(output.points?["uploadActivity"]?.last?["rate"] == output.fields?["uploadRate"])
    #expect(output.points?["uploadActivity"]?.last?["timestamp"]?.isEmpty == false)
}

@Test func aPointsTimeComesFromItsTimestamp() throws {
    let date = Date(timeIntervalSince1970: 1_798_735_238)
    let timestamp = pointTimestamp(date)
    #expect(try Date(timestamp, strategy: .iso8601) == date)
    let time = date.formatted(date: .omitted, time: .standard)
    #expect(withPointTime(["timestamp": timestamp, "rate": "1"]) == ["timestamp": timestamp, "rate": "1", "time": time])
    #expect(withPointTime(["timestamp": "2026-12-31T15:00:38Z"])["time"] != nil)
    #expect(withPointTime(["timestamp": timestamp, "time": "noon"])["time"] == "noon", "A time of its own stays")
    #expect(withPointTime(["timestamp": "yesterday"]) == ["timestamp": "yesterday"])
    #expect(withPointTime([:]).isEmpty)
}
