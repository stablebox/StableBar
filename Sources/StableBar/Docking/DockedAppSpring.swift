import CoreGraphics

/// How a spring moves, with SwiftUI's parameters: `response` is the period of one undamped swing in seconds, and a
/// `dampingFraction` of 1 settles without overshooting.
struct SpringMotion: Equatable, Sendable {
    let response: Double
    let dampingFraction: Double

    /// How one docked app's window morphs into another's.
    static let switchMorph = SpringMotion(response: 0.3, dampingFraction: 1)
}

/// SwiftUI's spring model, stepped by the time that passed, so its owner can move its target mid-way and it carries on
/// from where it is, at the speed it has.
struct SpringValue: Equatable, Sendable {
    private(set) var value: Double
    private(set) var velocity: Double = 0
    var target: Double

    init(value: Double, target: Double) {
        self.value = value
        self.target = target
    }

    mutating func step(by seconds: Double, motion: SpringMotion) {
        let stiffness = pow(2 * .pi / motion.response, 2)
        let damping = 4 * .pi * motion.dampingFraction / motion.response
        // Small steps keep the integration stable however long the frame was.
        let steps = max(Int((seconds * 240).rounded(.up)), 1)
        let step = seconds / Double(steps)
        for _ in 0..<steps {
            velocity += (-stiffness * (value - target) - damping * velocity) * step
            value += velocity * step
        }
    }

    /// Whether it's within `tolerance` of its target and moving slower than ten tolerances a second, so a value from 0
    /// to 1 settles as a frame in points does.
    func isSettled(within tolerance: Double) -> Bool {
        abs(value - target) < tolerance && abs(velocity) < tolerance * 10
    }

    /// How far to step for a frame that took `elapsed` seconds: a stall, such as an app busy coming forward, counts as
    /// one `frame`, so the motion pauses instead of jumping.
    static func stepDuration(elapsed: Double, frame: Double) -> Double {
        elapsed > 0.05 ? frame : elapsed
    }
}

/// A window's frame on four springs, one for each of its edges' coordinates and its size.
struct FrameSpring: Equatable, Sendable {
    private var x: SpringValue
    private var y: SpringValue
    private var width: SpringValue
    private var height: SpringValue

    init(from: CGRect, to: CGRect) {
        x = SpringValue(value: from.minX, target: to.minX)
        y = SpringValue(value: from.minY, target: to.minY)
        width = SpringValue(value: from.width, target: to.width)
        height = SpringValue(value: from.height, target: to.height)
    }

    var frame: CGRect { CGRect(x: x.value, y: y.value, width: width.value, height: height.value) }

    var target: CGRect {
        get { CGRect(x: x.target, y: y.target, width: width.target, height: height.target) }
        set {
            x.target = newValue.minX
            y.target = newValue.minY
            width.target = newValue.width
            height.target = newValue.height
        }
    }

    mutating func step(by seconds: Double, motion: SpringMotion) {
        x.step(by: seconds, motion: motion)
        y.step(by: seconds, motion: motion)
        width.step(by: seconds, motion: motion)
        height.step(by: seconds, motion: motion)
    }

    var isSettled: Bool { [x, y, width, height].allSatisfy { $0.isSettled(within: 0.5) } }
}
