import AppKit
import SwiftUI

/// The view a popup opens from. It outlives the hosts SwiftUI makes and drops for it.
final class PopupAnchorView: NSView {
    /// Lazy because SwiftUI makes an anchor for every update of a widget and keeps only the first.
    fileprivate lazy var hosts = NSHashTable<PopupAnchorHost>.weakObjects()
}

struct PopupAnchor: NSViewRepresentable {
    let view: PopupAnchorView
    let popup: WidgetPopup
    var id: String?

    func makeNSView(context: Context) -> PopupAnchorHost {
        view.identifier = id.map { NSUserInterfaceItemIdentifier($0) }
        return PopupAnchorHost(view)
    }
    func updateNSView(_ host: PopupAnchorHost, context: Context) {}
    func makeCoordinator() -> WidgetPopup { popup }

    static func dismantleNSView(_ host: PopupAnchorHost, coordinator: WidgetPopup) {
        if !host.handOver() { coordinator.removeAnchor(host.anchor) }
    }
}

/// Holds an anchor in SwiftUI's view tree. An anchor that comes back during its removal animation briefly has two hosts, and
/// SwiftUI may drop either one, so a host that goes passes the anchor to the one that stays.
final class PopupAnchorHost: NSView {
    let anchor: PopupAnchorView

    init(_ anchor: PopupAnchorView) {
        self.anchor = anchor
        super.init(frame: .zero)
        anchor.hosts.add(self)
        adopt()
    }

    required init?(coder: NSCoder) { nil }

    /// Gives the anchor to another host. False when that leaves it in no window.
    func handOver() -> Bool {
        anchor.hosts.remove(self)
        if anchor.superview === self {
            let others = anchor.hosts.allObjects
            guard let next = others.first(where: { $0.window != nil }) ?? others.first else { return false }
            next.adopt()
        }
        return anchor.window != nil
    }

    private func adopt() {
        anchor.frame = bounds
        anchor.autoresizingMask = [.width, .height]
        addSubview(anchor)
    }
}
