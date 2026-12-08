import AppKit
import QuartzCore
import SwiftUI

/// Smoothly reveals and dismisses borderless `NSPanel` windows with an ease-in-out cubic curve (`0.65, 0, 0.35, 1`),
/// respecting Reduce Motion and guarding completions with a generation counter so rapid toggles never leave a panel
/// stuck or hide a reopened one.
@MainActor
final class PanelMotion {
    private var generation = 0
    /// How long showing and hiding fade, without moving, while Reduce Motion is on; 0 shows and hides at once.
    private let reducedMotionFade: Double

    init(reducedMotionFade: Double = 0) {
        self.reducedMotionFade = reducedMotionFade
    }

    /// Slides `panel` into `targetFrame` from `travel` points away (positive moves downward into place, negative moves
    /// upward) while fading its alpha in.
    func show(_ panel: NSPanel, frame targetFrame: NSRect, travel: CGFloat = 8, duration: Double = 0.2,
              makeKey: Bool = false) {
        generation += 1
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let travel = reduceMotion ? 0 : travel
        let duration = reduceMotion ? reducedMotionFade : duration
        if duration <= 0 {
            panel.setFrame(targetFrame, display: true)
            panel.alphaValue = 1
            if makeKey { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
            return
        }
        var startFrame = targetFrame
        startFrame.origin.y += travel
        panel.setFrame(startFrame, display: false)
        // A fade that replaced the slide continues from where an interrupted hide left the alpha.
        if !(reduceMotion && panel.isVisible) { panel.alphaValue = 0 }
        if makeKey { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = .easeInOutCubic
            panel.animator().setFrame(targetFrame, display: true)
            panel.animator().alphaValue = 1
        }
    }

    /// Moves `panel`, showing or still fading out, to `targetFrame` at full alpha, so a hide under way never orders it out.
    func move(_ panel: NSPanel, to targetFrame: NSRect, duration: Double = 0.18) {
        generation += 1
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || duration <= 0 {
            panel.setFrame(targetFrame, display: true)
            panel.alphaValue = 1
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = .easeInOutCubic
            panel.animator().setFrame(targetFrame, display: true)
            panel.animator().alphaValue = 1
        }
    }

    /// Slides `panel` out by `travel` points and fades its alpha to zero, then orders it out unless a newer `show` ran.
    /// `completion` learns whether it was ordered out.
    func hide(_ panel: NSPanel, travel: CGFloat = 6, duration: Double = 0.15,
              completion: (@MainActor @Sendable (Bool) -> Void)? = nil) {
        generation += 1
        let token = generation
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let travel = reduceMotion ? 0 : travel
        let duration = reduceMotion ? reducedMotionFade : duration
        guard panel.isVisible else {
            panel.orderOut(nil)
            completion?(true)
            return
        }
        if duration <= 0 {
            panel.alphaValue = 0
            panel.orderOut(nil)
            completion?(true)
            return
        }
        var endFrame = panel.frame
        endFrame.origin.y += travel
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = .easeInOutCubic
            panel.animator().setFrame(endFrame, display: false)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self, weak panel] in
            Task { @MainActor in
                let current = self?.generation == token
                if current {
                    panel?.orderOut(nil)
                    panel?.alphaValue = 1
                }
                completion?(current)
            }
        })
    }
}

/// A brief, non-activating status pill under the bar that confirms actions from Autopilot, Drop Zone, Docked Apps,
/// Audio Superpowers and the Command Palette without stealing keyboard focus.
@MainActor @Observable
final class FeedbackToast {
    enum Tone: Equatable, Sendable {
        case neutral, positive, warning
    }

    struct Message: Equatable, Sendable {
        let symbol: String
        let title: String
        var detail: String?
        var tone: Tone = .neutral
    }

    static var shared = FeedbackToast()
    @ObservationIgnored weak var store: BarStore?

    private(set) var current: Message?
    @ObservationIgnored private var panel: FeedbackToastPanel?
    @ObservationIgnored private let motion = PanelMotion()
    @ObservationIgnored private var dismissTask: Task<Void, Never>?

    /// Shows a short confirmation pill under the bar on the active screen for `duration` seconds.
    func show(_ title: String, detail: String? = nil, symbol: String = "checkmark.circle.fill",
              tone: Tone = .positive, duration: Double = 1.9, bar: NSWindow? = nil) {
        // Avoid spawning panels in headless unit tests.
        guard NSApp != nil, !NSScreen.screens.isEmpty else { return }
        current = Message(symbol: symbol, title: title, detail: detail, tone: tone)
        dismissTask?.cancel()
        let panel = panel ?? FeedbackToastPanel(toast: self)
        self.panel = panel
        let hosting = panel.contentView as? NSHostingView<FeedbackToastView>
        hosting?.layoutSubtreeIfNeeded()
        let fitting = hosting?.fittingSize ?? CGSize(width: 220, height: 34)
        let size = CGSize(width: min(max(fitting.width, 140), 380).rounded(.up), height: max(fitting.height, 34).rounded(.up))
        let mouse = NSEvent.mouseLocation
        guard let screen = bar?.screen ?? NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
        let resolvedBar: NSWindow? = bar ?? store?.barPanel(BarDisplay(screen: screen).id)
        let barFrame = resolvedBar?.frame
        let atBottom = barFrame.map { $0.midY < screen.frame.midY } ?? false
        let x = (screen.visibleFrame.midX - size.width / 2).rounded()
        let y: CGFloat = if let barFrame {
            atBottom ? barFrame.maxY + 8 : barFrame.minY - 8 - size.height
        } else {
            screen.visibleFrame.maxY - 8 - size.height
        }
        let target = NSRect(x: x, y: y.rounded(), width: size.width, height: size.height)
        panel.level = (resolvedBar?.level).map { NSWindow.Level($0.rawValue + 2) } ?? .statusBar
        if panel.isVisible {
            motion.move(panel, to: target)
        } else {
            motion.show(panel, frame: target, travel: atBottom ? -8 : 8, duration: 0.22)
        }
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled, let self else { return }
            self.dismiss(atBottom: atBottom)
        }
    }

    func dismiss(atBottom: Bool = false) {
        dismissTask?.cancel()
        dismissTask = nil
        guard let panel else { return }
        motion.hide(panel, travel: atBottom ? -6 : 6, duration: 0.18)
    }
}

private final class FeedbackToastPanel: NSPanel {
    init(toast: FeedbackToast) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 220, height: 34),
                   styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        contentView = NSHostingView(rootView: FeedbackToastView(toast: toast))
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct FeedbackToastView: View {
    let toast: FeedbackToast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let message = toast.current {
            HStack(spacing: 8) {
                Image(systemName: message.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint(message.tone))
                    .contentTransition(.symbolEffect(.replace))
                VStack(alignment: .leading, spacing: 1) {
                    Text(message.title)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    if let detail = message.detail, !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().pixelBorder(tint(message.tone).opacity(0.28)))
            .animation(reduceMotion ? .easeOut(duration: 0.12) : .easeInOutCubic(duration: 0.2), value: message)
            // Text wider than the toast's widest truncates rather than run past its edges.
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func tint(_ tone: FeedbackToast.Tone) -> Color {
        switch tone {
        case .neutral: .accentColor
        case .positive: .green
        case .warning: .orange
        }
    }
}
