import AppKit
import QuartzCore

/// What the picture morph shows instead of both windows: a panel above the apps' windows and below the bar, where the
/// picture of the window that was out fades into the new one's while `DockedApps` springs their frames.
@MainActor
final class DockedAppMorphOverlay {
    private let panel: NSPanel
    private let bounds: CGRect
    private let container = CALayer()
    private let fromLayer = CALayer()
    private let toLayer = CALayer()

    /// `bounds`, in AppKit's screen coordinates, holds every frame the pictures take and their shadow.
    init(from: CGImage, to: CGImage, bounds: CGRect, screen: NSScreen) {
        self.bounds = bounds
        panel = NSPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        let view = NSView(frame: CGRect(origin: .zero, size: bounds.size))
        view.wantsLayer = true
        panel.contentView = view
        container.frame = CGRect(origin: .zero, size: bounds.size)
        container.shadowColor = NSColor.black.cgColor
        container.shadowOpacity = 0.35
        container.shadowRadius = 20
        container.shadowOffset = CGSize(width: 0, height: -8)
        for (layer, image) in [(fromLayer, from), (toLayer, to)] {
            layer.contents = image
            layer.contentsGravity = .resize
            layer.contentsScale = screen.backingScaleFactor
            container.addSublayer(layer)
        }
        view.layer?.addSublayer(container)
    }

    func show() { panel.orderFrontRegardless() }

    /// Puts each picture at its frame, in AppKit's screen coordinates. `fade` goes from the first picture, 0, to the
    /// new one, 1; both stay opaque through the middle of the fade, so the desktop never shows through.
    func apply(fromFrame: CGRect, toFrame: CGRect, fade: Double, opacity: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fromLayer.frame = fromFrame.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
        toLayer.frame = toFrame.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
        fromLayer.opacity = Float(min(1, 2 * (1 - fade)))
        toLayer.opacity = Float(min(1, 2 * fade))
        container.opacity = Float(opacity)
        CATransaction.commit()
    }

    /// Fades the pictures out onto the real window under them.
    func fadeOut(over seconds: Double) async {
        CATransaction.begin()
        CATransaction.setAnimationDuration(seconds)
        container.opacity = 0
        CATransaction.commit()
        try? await Task.sleep(for: .seconds(seconds))
    }

    func close() {
        panel.orderOut(nil)
        panel.close()
    }
}
