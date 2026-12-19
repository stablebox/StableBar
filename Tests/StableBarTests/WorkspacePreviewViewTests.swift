import AppKit
import Observation
import SwiftUI
import Testing
@testable import StableBar

/// A preview grows open from a smaller scale, and a tile's drag source draws the tile in a hosting view of its own,
/// which rounds it to the screen's pixels where it sits. The card centers its tiles, so a tile sized by that rounding
/// moves and rounds differently, again and again, until AppKit throws.
@Test @MainActor func previewTilesKeepTheirSizeWhileTheCardGrowsOpen() throws {
    _ = NSApplication.shared
    let store = WorkspaceStore()
    defer { store.stop() }
    store.source = .aerospace
    let finder = WorkspaceApp(workspace: "1", name: "Finder", bundleID: "com.apple.finder")
    let preview = WorkspacePreview(workspace: Workspace(name: "1", isFocused: false, isVisible: false, monitor: 1, apps: [finder],
                                                       windows: [WorkspaceWindow(id: 73, title: "Document", app: finder)]))
    let growth = PreviewGrowth()
    var widths: [CGFloat] = []
    let card = WorkspacePreviewCard(preview: preview, style: WidgetStyle(), glass: GlassSettings(), accent: .blue, store: store,
                                    maxWidth: 600)
    let host = NSHostingView(rootView: GrowingPreviewCard(card: card, growth: growth) { widths.append($0) })
    let window = NSWindow(contentRect: CGRect(x: -9000, y: -6000, width: 400, height: 300), styleMask: [.borderless],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    for _ in 0..<5 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    #expect(workspacePreviewDragSources(host).count == 1)
    withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) { growth.scale = 1 }
    // Counted, not timed: the spring runs on the main run loop while the card is measured.
    for _ in 0..<30 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    let padding = CGFloat(WidgetAppearance(WidgetStyle(), defaults: WidgetStyle()).paddingHorizontal)
    #expect(!widths.isEmpty)
    #expect(widths.allSatisfy { $0 == WorkspacePreviewLayout.width(of: nil) + 2 * padding }, "\(widths)")
}

@MainActor @Observable private final class PreviewGrowth {
    var scale: CGFloat = 0.94
}

/// A card as its preview measures it, inside the scale it grows open with.
private struct GrowingPreviewCard: View {
    let card: WorkspacePreviewCard
    let growth: PreviewGrowth
    let measured: (CGFloat) -> Void

    var body: some View {
        card
            .fixedSize()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measured($0) }
            .scaleEffect(growth.scale)
    }
}

@MainActor private func workspacePreviewDragSources(_ view: NSView) -> [WorkspaceWindowDragSourceView] {
    (view as? WorkspaceWindowDragSourceView).map { [$0] } ?? view.subviews.flatMap(workspacePreviewDragSources)
}
