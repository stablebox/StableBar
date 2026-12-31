import AppKit

/// Trackpad gestures that move an open popup itself: pushing two fingers toward the bar tucks it back in, and swiping
/// sideways with three moves it on to the next widget's popup.
@MainActor
final class PopupTrackpadController {
    private weak var popup: WidgetPopup?
    private weak var store: BarStore?

    init(popup: WidgetPopup, store: BarStore) {
        self.popup = popup
        self.store = store
    }

    private var settings: TrackpadConfiguration? {
        guard let settings = store?.configuration?.trackpad, settings.enabled else { return nil }
        return settings
    }

    func push(of panel: PopupPanel) -> CardTrackpadGestures.Push? {
        guard let popup, let settings else { return nil }
        return .init(barAtBottom: panel.opensUpward, sensitivity: settings.sensitivity,
                     carry: { [weak popup] in popup?.push($0) }, close: { [weak popup] in popup?.close() })
    }

    func handleSwipe(_ event: NSEvent) {
        guard let popup, settings != nil else { return }
        popup.swipe(event.trackpadSwipeStep)
    }
}
