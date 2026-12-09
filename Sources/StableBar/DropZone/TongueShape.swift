import SwiftUI

/// A tongue of the bar's surface: it hangs `depth` points from the edge it's attached to, and widens into that edge
/// through curved flares, so the bar seems to stretch rather than gain a separate shape. Centred in its rect, attached
/// at the rect's top edge, or at its bottom edge when `upward`.
struct TongueShape: Shape {
    var width: CGFloat
    var depth: CGFloat
    var flare: CGFloat
    var radius: CGFloat
    var upward = false

    func path(in rect: CGRect) -> Path {
        // A flare deeper than about half the tongue would meet its rounded end, and a corner can't be wider than half the
        // tongue or deeper than what the flare leaves.
        let f = max(0, min(flare, depth * 0.45, 30))
        let r = max(0, min(radius, width / 2, depth - f))
        let left = rect.midX - width / 2, right = rect.midX + width / 2
        let top = rect.minY, bottom = rect.minY + depth
        // The distance from a quarter circle's ends to its Bézier control points, per point of radius.
        let k = 0.5523
        // Drawn hanging down, then flipped about the rect's middle when it grows upward.
        let y: (CGFloat) -> CGFloat = upward ? { rect.maxY - ($0 - rect.minY) } : { $0 }
        func point(_ x: CGFloat, _ y0: CGFloat) -> CGPoint { CGPoint(x: x, y: y(y0)) }
        var path = Path()
        path.move(to: point(left - f, top))
        path.addCurve(to: point(left, top + f), control1: point(left - f + f * k, top), control2: point(left, top + f - f * k))
        path.addLine(to: point(left, bottom - r))
        path.addCurve(to: point(left + r, bottom), control1: point(left, bottom - r + r * k), control2: point(left + r - r * k, bottom))
        path.addLine(to: point(right - r, bottom))
        path.addCurve(to: point(right, bottom - r), control1: point(right - r + r * k, bottom), control2: point(right, bottom - r + r * k))
        path.addLine(to: point(right, top + f))
        path.addCurve(to: point(right + f, top), control1: point(right, top + f - f * k), control2: point(right + f - f * k, top))
        path.closeSubpath()
        return path
    }
}
