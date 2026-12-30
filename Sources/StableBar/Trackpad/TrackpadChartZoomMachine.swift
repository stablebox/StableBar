import Foundation

/// Drives 2-finger pinch-to-zoom and horizontal panning on a time-series chart such as Battery's 24-hour charge history.
/// Zooming anchors on the pointer's horizontal fraction so the inspected timestamp stays under the fingers, and zooming
/// back out near the full range snaps cleanly to `.full` with a haptic tick.
struct TrackpadChartZoomMachine: StateMachine, Equatable, Sendable {
    struct Configuration: Equatable, Sendable {
        var minWindow: Double = 3600
        var maxWindow: Double = 24 * 3600
        var zoomSpeed: Double = 1.6
        var fullSnapRatio: Double = 0.96
    }

    enum Mode: Equatable, Sendable {
        case full
        case zoomed(window: Double, endOffset: Double, hitEdge: Bool)
    }

    enum Event: Equatable, Sendable {
        /// `delta` is the incremental trackpad magnification (positive zooms in); `anchorFraction` is 0…1 across the plot.
        case magnify(delta: Double, anchorFraction: Double, phase: TrackpadScrollPhase)
        /// `deltaX` is the physical rightward finger delta on the trackpad (dragging fingers right reveals earlier history).
        case pan(deltaX: Double, plotWidth: Double, precise: Bool, phase: TrackpadScrollPhase,
                 momentum: TrackpadScrollPhase)
        case reset
    }

    enum Effect: Equatable, Sendable {
        case changed(window: Double, endOffset: Double)
        case snappedToFull
        case hitEdge
    }

    var configuration: Configuration
    private(set) var mode: Mode = .full

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    var isZoomed: Bool { mode != .full }

    var window: Double {
        switch mode {
        case .full: configuration.maxWindow
        case let .zoomed(window, _, _): window
        }
    }

    /// Seconds before `now` at which the right edge of the visible window sits (0 = live edge).
    var endOffset: Double {
        switch mode {
        case .full: 0
        case let .zoomed(_, endOffset, _): endOffset
        }
    }

    /// Short human-readable duration for the visible window, such as `"24h"`, `"6h"`, or `"90m"`.
    var windowLabel: String {
        let seconds = window
        if seconds >= 7200 {
            return "\(Int((seconds / 3600).rounded()))h"
        }
        let minutes = Int((seconds / 60).rounded())
        if minutes % 60 == 0 {
            return "\(minutes / 60)h"
        }
        return "\(minutes)m"
    }

    mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .reset:
            guard mode != .full else { return [] }
            mode = .full
            return [.snappedToFull, .changed(window: configuration.maxWindow, endOffset: 0)]

        case let .magnify(delta, anchorFraction, phase):
            guard delta.isFinite, anchorFraction.isFinite else { return [] }
            let clampedAnchor = min(max(anchorFraction, 0), 1)
            let maxWindow = max(configuration.maxWindow, configuration.minWindow)
            let minWindow = max(min(configuration.minWindow, maxWindow), 60)

            if phase == .ended || phase == .cancelled {
                if case let .zoomed(currentWindow, _, _) = mode,
                   currentWindow >= maxWindow * configuration.fullSnapRatio {
                    mode = .full
                    return [.snappedToFull, .changed(window: maxWindow, endOffset: 0)]
                }
                return []
            }
            if phase == .mayBegin { return [] }

            let currentWindow = window
            let currentOffset = endOffset
            let factor = exp(-delta * configuration.zoomSpeed)
            let proposedWindow = min(max(currentWindow * factor, minWindow), maxWindow)

            if delta < 0, proposedWindow >= maxWindow * configuration.fullSnapRatio {
                guard mode != .full else { return [] }
                mode = .full
                return [.snappedToFull, .changed(window: maxWindow, endOffset: 0)]
            }

            if mode == .full, delta <= 0 {
                return []
            }

            let maxOffset = max(maxWindow - proposedWindow, 0)
            let proposedOffset = min(max(currentOffset + (1 - clampedAnchor) * (currentWindow - proposedWindow), 0), maxOffset)

            if proposedWindow >= maxWindow - 1 {
                guard mode != .full else { return [] }
                mode = .full
                return [.snappedToFull, .changed(window: maxWindow, endOffset: 0)]
            }

            let wasChanged = abs(proposedWindow - currentWindow) > 0.5 || abs(proposedOffset - currentOffset) > 0.5 || mode == .full
            mode = .zoomed(window: proposedWindow, endOffset: proposedOffset, hitEdge: false)
            return wasChanged ? [.changed(window: proposedWindow, endOffset: proposedOffset)] : []

        case let .pan(deltaX, plotWidth, precise, phase, momentum):
            guard case let .zoomed(currentWindow, currentOffset, alreadyHitEdge) = mode else { return [] }
            guard deltaX.isFinite, plotWidth > 0 else { return [] }
            if phase == .ended || phase == .cancelled || momentum == .ended || momentum == .cancelled {
                if alreadyHitEdge {
                    mode = .zoomed(window: currentWindow, endOffset: currentOffset, hitEdge: false)
                }
                return []
            }
            if phase == .mayBegin { return [] }
            guard deltaX != 0 else { return [] }

            let maxOffset = max(configuration.maxWindow - currentWindow, 0)
            guard maxOffset > 0 else { return [] }

            let stepSeconds = precise ? (deltaX / plotWidth) * currentWindow : (deltaX > 0 ? 1 : -1) * currentWindow * 0.15
            let proposed = currentOffset + stepSeconds
            let clamped = min(max(proposed, 0), maxOffset)
            let pushedPast = proposed < 0 || proposed > maxOffset
            let isMomentum = momentum != .none
            let resetHit = phase == .began ? false : alreadyHitEdge

            var effects: [Effect] = []
            if pushedPast {
                if !resetHit && !isMomentum {
                    effects.append(.hitEdge)
                }
                mode = .zoomed(window: currentWindow, endOffset: clamped, hitEdge: true)
            } else {
                mode = .zoomed(window: currentWindow, endOffset: clamped, hitEdge: false)
            }
            if abs(clamped - currentOffset) > 0.5 {
                effects.append(.changed(window: currentWindow, endOffset: clamped))
            }
            return effects
        }
    }
}
