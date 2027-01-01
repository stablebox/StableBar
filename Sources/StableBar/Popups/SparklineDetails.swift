import SwiftUI

/// The area between a sparkline and the bottom edge.
struct SparklineArea: Shape {
    let samples: [Double]

    func path(in rect: CGRect) -> Path {
        guard samples.count > 1 else { return Path() }
        var path = Sparkline(samples: samples).path(in: rect)
        path.addLine(to: CGPoint(x: Sparkline.point(samples.count - 1, of: samples.count, value: 0, in: rect.size).x, y: rect.height))
        path.addLine(to: CGPoint(x: Sparkline.point(0, of: samples.count, value: 0, in: rect.size).x, y: rect.height))
        path.closeSubpath()
        return path
    }
}

/// A sparkline that marks the sample under the pointer and reports its fields, for the popup's other blocks to show.
struct PointedSparkline<Line: View>: View {
    let samples: [Double]
    let accent: Color
    let foreground: Color
    let fields: (_ index: Int, _ count: Int) -> [String: String]
    let report: ([String: String]?) -> Void
    let line: Line
    @State private var pointerX: CGFloat?
    @State private var width: CGFloat = 0

    /// `pointerX` starts the view with the pointer over it; tests use it, as drawing has no pointer.
    init(samples: [Double], accent: Color, foreground: Color, pointerX: CGFloat? = nil,
         fields: @escaping (_ index: Int, _ count: Int) -> [String: String], report: @escaping ([String: String]?) -> Void,
         @ViewBuilder line: () -> Line) {
        self.samples = samples
        self.accent = accent
        self.foreground = foreground
        self.fields = fields
        self.report = report
        self.line = line()
        _pointerX = State(initialValue: pointerX)
    }

    var body: some View {
        let index = pointerX.flatMap { Sparkline.index(at: $0, width: width, count: samples.count) }
        let point = index.map { index in
            fields(index, samples.count).merging(["percent": String(Int((min(max(samples[index], 0), 1) * 100).rounded()))]) { $1 }
        }
        line.overlay {
            Canvas { context, size in
                guard let index else { return }
                let point = Sparkline.point(index, of: samples.count, value: samples[index], in: size)
                var line = Path()
                line.move(to: CGPoint(x: point.x, y: 0))
                line.addLine(to: CGPoint(x: point.x, y: size.height))
                context.stroke(line, with: .color(foreground.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                context.fill(Path(ellipseIn: CGRect(x: point.x - 5.5, y: point.y - 5.5, width: 11, height: 11)),
                             with: .color(accent.opacity(0.24)))
                context.fill(Path(ellipseIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)), with: .color(accent))
            }
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .local) { phase in
                pointerX = if case let .active(location) = phase { location.x } else { nil }
            }
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
            .accessibilityHidden(true)
        }
        // New samples move the line under a resting pointer, so this follows the data too.
        .onChange(of: point) { report(point) }
        .onDisappear { report(nil) }
    }
}
