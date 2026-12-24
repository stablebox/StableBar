import SwiftUI

/// The values a slider sent while it moved, which its source reports back late when its command or data is slow. After
/// the slider is let go, an older one of them must not pull the knob back from where it landed.
struct SliderEcho: Equatable {
    private var passed: Set<Double> = []
    private(set) var last: Double?
    /// Counts the times the slider was let go; nil while it moves and once the source has caught up.
    private(set) var release: Int?
    private var releases = 0

    mutating func send(_ value: Double) {
        if let last { passed.insert(last) }
        last = value
        release = nil
    }

    mutating func letGo() {
        guard last != nil else { return }
        releases += 1
        release = releases
    }

    /// Whether `value`, which the source reports after the slider was let go, is one it only passed. A source may round
    /// what it was sent, so values within half a step are the same.
    func isOutdated(_ value: Double, step: Double) -> Bool {
        guard release != nil, let last else { return false }
        // An end stop can lie closer to the range than half a step, so the nearest value sent decides.
        return passed.contains { abs($0 - value) < min(step / 2, abs(last - value)) }
    }

    mutating func settle() {
        passed = []
        last = nil
        release = nil
    }
}

extension View {
    /// Runs `settle` when the source hasn't caught up two seconds after the slider was let go, such as after its command
    /// failed, so the slider shows the source's value again.
    func settlesSliderEcho(_ echo: SliderEcho, settle: @escaping @MainActor () -> Void) -> some View {
        task(id: echo.release) {
            guard echo.release != nil else { return }
            do { try await Task.sleep(for: .seconds(2), tolerance: .milliseconds(200)) } catch { return }
            settle()
        }
    }
}
