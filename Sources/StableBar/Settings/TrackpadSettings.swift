import SwiftUI

/// Hover & motion › Trackpad gestures: toggles, empty-bar actions and scroll sensitivity for bar and shelf gestures.
struct TrackpadSettings: View {
    let editor: ConfigurationEditor
    private var store: BarStore { editor.store }

    var body: some View {
        let values = (try? store.effectiveDocument["trackpad"]?.decoded([String: ConfigurationValue].self)) ?? [:]
        let trackpad = StyleFields(
            store: store,
            path: "trackpad",
            values: values,
            set: { editor.change(ConfigurationEdit(action: .trackpad, properties: $0)) },
            unset: { editor.change(ConfigurationEdit(action: .unset, properties: ["trackpad": .object($0)])) }
        )
        let isEnabled = (try? values["enabled"]?.decoded(Bool.self)) ?? true

        trackpad.toggle("Enable trackpad gestures", "enabled", default: true,
                        hint: "Two-finger scroll, pull, rotation and Force Touch gestures on the bar and the Shelf.")
        if isEnabled {
            trackpad.toggle("Scroll on widgets", "widgetScroll", default: true,
                            hint: "Two-finger scroll on Sound (volume, Option for app boost), Quick toggles (display brightness, Option for Night Shift) and Workspaces.")
            trackpad.toggle("Force Touch", "forceClick", default: true,
                            hint: "Deep press Sound to mute, popup widgets to peek (slide in to keep open), and Shelf files for Quick Look.")
            trackpad.toggle("Rotate images and PDFs in Shelf", "shelfRotate", default: true,
                            hint: "Twist two fingers over an image or PDF in the Shelf to rotate it in 90° steps.")
            trackpad.choice("Pull from empty bar", "barPull",
                            choices: TrackpadConfiguration.PullAction.allCases.map(\.rawValue),
                            default: TrackpadConfiguration.PullAction.auto.rawValue,
                            hint: "Two-finger swipe away from empty bar space or the notch. Automatic opens Shelf when active, otherwise Quick toggles or Command palette.",
                            name: { TrackpadConfiguration.PullAction(rawValue: $0)?.title ?? $0.capitalized })
            trackpad.choice("Scroll on empty bar", "emptyBarScroll",
                            choices: TrackpadConfiguration.EmptyBarScrollAction.allCases.map(\.rawValue),
                            default: TrackpadConfiguration.EmptyBarScrollAction.none.rawValue,
                            hint: "Assign two-finger scrolling over empty bar space directly to brightness, volume or workspaces.",
                            name: { TrackpadConfiguration.EmptyBarScrollAction(rawValue: $0)?.title ?? $0.capitalized })
            trackpad.choice("Force Click on empty bar", "emptyBarForceClick",
                            choices: TrackpadConfiguration.EmptyBarForceClickAction.allCases.map(\.rawValue),
                            default: TrackpadConfiguration.EmptyBarForceClickAction.editBar.rawValue,
                            hint: "Deep press empty space on the bar.",
                            name: { TrackpadConfiguration.EmptyBarForceClickAction(rawValue: $0)?.title ?? $0.capitalized })
            trackpad.percentage("Scroll sensitivity", "sensitivity", default: 1.0,
                                in: TrackpadConfiguration.sensitivityRange, clamped: true)
        }
    }
}
