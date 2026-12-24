import SwiftUI

/// How the corners of workspace cells are drawn.
enum WorkspaceCorners: String, Decodable, CaseIterable, Sendable {
    case round, stepped
}

/// The outline of a workspace cell, its highlight or its border.
struct WorkspaceCellShape: InsettableShape {
    /// How wide a step is, in points: the same pixel that app icons drawn as pixel art have.
    static let step: CGFloat = 2

    private var cornerRadius: CGFloat
    private let corners: WorkspaceCorners
    private var inset: CGFloat = 0

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(cornerRadius, inset) }
        set { (cornerRadius, inset) = (newValue.first, newValue.second) }
    }

    init(cornerRadius: CGFloat, corners: WorkspaceCorners?) {
        self.cornerRadius = cornerRadius
        self.corners = corners ?? .round
    }

    func inset(by amount: CGFloat) -> WorkspaceCellShape {
        var shape = self
        shape.inset += amount
        return shape
    }

    func path(in rect: CGRect) -> Path {
        guard corners == .stepped else {
            return RoundedRectangle(cornerRadius: cornerRadius).inset(by: inset).path(in: rect)
        }
        let rect = rect.insetBy(dx: inset, dy: inset)
        guard rect.width > 0, rect.height > 0 else { return Path() }
        // Inset, the outline keeps its steps: moving each edge of a corner inward moves the whole corner.
        let steps = Self.steps(radius: min(cornerRadius, (min(rect.width, rect.height) + 2 * inset) / 2))
        // One corner, from the top edge to the side, as distances from the corner.
        let reach = steps.enumerated().flatMap { row, indent in
            [CGPoint(x: CGFloat(indent) * Self.step, y: CGFloat(row) * Self.step),
             CGPoint(x: CGFloat(indent) * Self.step, y: CGFloat(row + 1) * Self.step)]
        } + [CGPoint(x: 0, y: CGFloat(steps.count) * Self.step)]
        // Where the inset leaves less room than the steps take, they end at the middle.
        let corner = reach.map { CGPoint(x: min($0.x, rect.width / 2), y: min($0.y, rect.height / 2)) }
        let left = corner.map { CGPoint(x: rect.minX + $0.x, y: rect.minY + $0.y) }
            + corner.reversed().map { CGPoint(x: rect.minX + $0.x, y: rect.maxY - $0.y) }
        let right = corner.map { CGPoint(x: rect.maxX - $0.x, y: rect.maxY - $0.y) }
            + corner.reversed().map { CGPoint(x: rect.maxX - $0.x, y: rect.minY + $0.y) }
        var path = Path()
        path.addLines(left + right)
        path.closeSubpath()
        return path
    }

    /// How many steps each row of a corner is indented by, from the top: a quarter circle drawn in square pixels.
    static func steps(radius: CGFloat) -> [Int] {
        // Past the size of any cell, a larger radius changes nothing.
        let count = min(radius / step, 128).rounded(.down)
        guard count >= 1 else { return [] }
        let indents = (0..<Int(count)).map { row in
            let rise = count - CGFloat(row) - 0.5
            return Int((count - (count * count - rise * rise).squareRoot()).rounded())
        }
        return Array(indents.prefix { $0 > 0 })
    }
}
