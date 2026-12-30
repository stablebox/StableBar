import AppKit
import SwiftUI
import Testing
@testable import StableBar

private let display = BarDisplay(id: 4_000_001, isBuiltIn: false, isMain: true, notch: nil)

/// The view popup commands and clicks open widget `id`'s popup from, when it's on the bar in `panel`.
@MainActor private func anchor(_ id: String, in panel: NSPanel) -> NSView? {
    func find(_ view: NSView) -> NSView? {
        view.identifier?.rawValue == id ? view : view.subviews.lazy.compactMap(find).first
    }
    return panel.contentView.flatMap(find)
}

@Test(arguments: [false, true]) @MainActor func widgetsKeepTheirPopupsWhenEditingEndsWhileItStillAnimatesIn(animated: Bool) async throws {
    _ = NSApplication.shared
    let fixture = try ThemeGalleryFixture(#"""
    {"widgets":[{"id":"a","type":"text","text":"A","position":"right","style":{"width":40,"height":20}},
    {"id":"b","type":"text","text":"B","position":"right","style":{"width":60,"height":20}}]}
    """#)
    defer { fixture.close() }
    let store = try fixture.store()
    defer { store.stop() }
    let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 40), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    defer { panel.close() }
    let host = BarHostingView(rootView: BarView(store: store, display: display, nativeDecorations: true))
    host.sizingOptions = []
    panel.contentView = host
    func widths() -> [CGFloat?] {
        host.layoutSubtreeIfNeeded()
        return ["a", "b"].map { anchor($0, in: panel)?.frame.width }
    }
    try await awaitCondition { widths() == [40, 60] }

    withAnimation { store.barEditing.begin() }
    host.layoutSubtreeIfNeeded()
    if animated { withAnimation { store.barEditing.end() } } else { store.barEditing.end() }

    // SwiftUI drops the views it doesn't keep only once the animation is over.
    for _ in 0..<50 {
        try await Task.sleep(for: .milliseconds(20))
        _ = widths()
    }
    #expect(widths() == [40, 60])
}

@Test @MainActor func anAnchorStaysInItsWindowUntilItsLastHostGoes() {
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 40), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let anchor = PopupAnchorView()
    func host(width: CGFloat) -> PopupAnchorHost {
        let host = PopupAnchorHost(anchor)
        host.frame = CGRect(x: 0, y: 0, width: width, height: 20)
        window.contentView!.addSubview(host)
        return host
    }
    let first = host(width: 40), second = host(width: 60)
    #expect(anchor.superview === second && anchor.frame == second.bounds)

    #expect(second.handOver())
    #expect(anchor.superview === first && anchor.frame == first.bounds)

    let third = host(width: 80)
    #expect(first.handOver(), "The anchor is in the host that stays")
    #expect(anchor.superview === third && anchor.frame == third.bounds)

    #expect(!third.handOver(), "Hosts that went take no anchor back")
}
