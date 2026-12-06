import AppKit
import SwiftUI

/// The icon of a docked app dragged out of its station, following the pointer above the bar: faint while the station
/// holds on to it, whole with a minus badge once it tears loose, and gone in a puff when it's let go there.
@MainActor
final class DockedAppDragToken {
    @MainActor @Observable
    final class Model {
        let icon: NSImage
        var pull = 0.0
        var torn = false
        var shown = false
        var puffing = false

        init(icon: NSImage) { self.icon = icon }
    }

    private static let size = CGSize(width: 80, height: 80)
    private let model: Model
    private let panel: NSPanel
    private var closing: Task<Void, Never>?

    init(icon: NSImage) {
        model = Model(icon: icon)
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.nonactivatingPanel, .borderless],
                        backing: .buffered, defer: true)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.setAccessibilityElement(false)
        let host = NSHostingView(rootView: DockedAppDragTokenView(model: model))
        host.sizingOptions = []
        panel.contentView = host
    }

    /// Centers the icon on `location`, in AppKit's screen coordinates, drawn as the drag stands.
    func move(to location: CGPoint, pull: Double, torn: Bool, shown: Bool, level: NSWindow.Level) {
        guard !model.puffing else { return }
        closing?.cancel()
        if panel.level != level { panel.level = level }
        panel.setFrameOrigin(CGPoint(x: (location.x - Self.size.width / 2).rounded(), y: (location.y - Self.size.height / 2).rounded()))
        model.pull = pull
        if model.torn != torn { model.torn = torn }
        if model.shown != shown { model.shown = shown }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    /// Fades the icon out, as it springs back into its station.
    func dismiss() {
        model.shown = false
        model.torn = false
        close(after: .milliseconds(200))
    }

    /// Puffs the icon away, as its app leaves the station.
    func puff() {
        model.puffing = true
        close(after: .milliseconds(450))
    }

    private func close(after delay: Duration) {
        closing?.cancel()
        closing = Task { [panel] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            panel.orderOut(nil)
        }
    }
}

private struct DockedAppDragTokenView: View {
    let model: DockedAppDragToken.Model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let torn = model.torn
        let puffing = model.puffing
        let opacity = puffing ? 0 : torn ? 1 : model.shown ? 0.22 + 0.38 * model.pull : 0
        let scale = reduceMotion ? 1 : puffing ? 1.45 : torn ? 1 : 0.78 + 0.12 * model.pull
        ZStack {
            if puffing && !reduceMotion { DockedAppPuff() }
            Image(nsImage: model.icon)
                .resizable()
                .interpolation(.high)
                .frame(width: 34, height: 34)
                .saturation(torn || puffing ? 1 : 0.35)
                .shadow(color: .black.opacity(torn ? 0.32 : 0), radius: 6, y: 3)
                .overlay(alignment: .topTrailing) {
                    // The badge tells that letting go here undocks the app.
                    Image(systemName: "minus")
                        .font(.system(size: 8, weight: .heavy))
                        .foregroundStyle(.white)
                        .frame(width: 15, height: 15)
                        .background(Circle().fill(Color(nsColor: .systemRed)))
                        .overlay(Circle().pixelBorder(.white.opacity(0.85), width: 1))
                        .offset(x: 5, y: -5)
                        .scaleEffect(reduceMotion ? 1 : torn && !puffing ? 1 : 0.2, anchor: .center)
                        .opacity(torn && !puffing ? 1 : 0)
                }
                .scaleEffect(scale)
                .opacity(opacity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.24, dampingFraction: 0.58), value: torn)
        .animation(.easeOut(duration: reduceMotion ? 0.12 : 0.2), value: puffing)
        .animation(.easeOut(duration: 0.12), value: model.shown)
    }
}

/// Wisps flung out from where an undocked app's icon was let go.
private struct DockedAppPuff: View {
    @State private var spread = false

    var body: some View {
        ZStack {
            ForEach(0..<9, id: \.self) { index in
                let angle = Double(index) / 9 * 2 * .pi + 0.3
                let reach = index.isMultiple(of: 2) ? 26.0 : 19.0
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.18), radius: 1.5)
                    .frame(width: index.isMultiple(of: 3) ? 9 : 6)
                    .scaleEffect(spread ? 0.3 : 1)
                    .offset(x: spread ? cos(angle) * reach : cos(angle) * 6, y: spread ? sin(angle) * reach : sin(angle) * 6)
                    .opacity(spread ? 0 : 0.95)
            }
        }
        .onAppear { withAnimation(.easeOut(duration: 0.4)) { spread = true } }
    }
}
