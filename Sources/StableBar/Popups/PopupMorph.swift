import CoreGraphics

/// How the two contents of a popup morph fade while the card travels from the old popup's box to the new one's.
struct MorphFade {
    /// How far the card has come: the mean progress of the edges that move more than 1 pt, each clamped to 0…1, or 1
    /// when none move.
    static func coverage(frame: CGRect, from: CGRect, to: CGRect) -> Double {
        let edges = [(frame.minX, from.minX, to.minX), (frame.minY, from.minY, to.minY),
                     (frame.maxX, from.maxX, to.maxX), (frame.maxY, from.maxY, to.maxY)]
        let progress = edges.filter { abs($0.2 - $0.1) > 1 }.map { min(1, max(0, Double(($0.0 - $0.1) / ($0.2 - $0.1)))) }
        return progress.isEmpty ? 1 : progress.reduce(0, +) / Double(progress.count)
    }

    /// The old content fades as soon as the card leaves, and the new one waits until the card mostly covers it.
    /// When `reduced`, nothing travels: the caller moves `frame` from `from` to `to` on the clock's time, and the two
    /// contents cross-fade evenly with it.
    static func opacities(frame: CGRect, from: CGRect, to: CGRect, reduced: Bool) -> (outgoing: Double, incoming: Double) {
        let coverage = coverage(frame: frame, from: from, to: to)
        if reduced { return (1 - coverage, coverage) }
        return (1 - smoothstep(coverage / 0.6), smoothstep((coverage - 0.35) / 0.5))
    }
}

/// A morphing card's corner radius, which follows the width's progress, the height's when the width stays, or else
/// the card's coverage. It never passes half the card's shorter side.
func morphCornerRadius(frame: CGRect, from: CGRect, to: CGRect, radii: (from: CGFloat, to: CGFloat)) -> CGFloat {
    let progress: CGFloat = if abs(to.width - from.width) > 1 {
        (frame.width - from.width) / (to.width - from.width)
    } else if abs(to.height - from.height) > 1 {
        (frame.height - from.height) / (to.height - from.height)
    } else {
        MorphFade.coverage(frame: frame, from: from, to: to)
    }
    let radius = radii.from + (radii.to - radii.from) * min(1, max(0, progress))
    return min(radius, min(frame.width, frame.height) / 2)
}
