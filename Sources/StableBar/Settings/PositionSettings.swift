import SwiftUI

struct PositionSettings<Global: View>: View {
    let editor: ConfigurationEditor
    @Binding var screen: ScreenKind?
    @ViewBuilder let global: Global

    private var store: BarStore { editor.store }

    var body: some View {
        let bar = editor.fields(["bar"], on: screen, values: editor.values("bar", on: screen))
        let position = (screen.map { store.configuration?.bar(on: $0) } ?? store.configuration?.bar)?.position ?? .top
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroup("Position") {
                bar.row("Edge", "position") { _ in
                    SettingsSegments(selection: bar.stringBinding("position", default: BarPosition.top.rawValue),
                                     options: BarPosition.allCases.map { ($0.rawValue, $0.rawValue.capitalized) }, stretches: false)
                }
                if position == .top {
                    bar.toggle("Below the menu bar", "belowMenuBar", default: false,
                               hint: "Starts the bar under each display's macOS menu bar. Where the menu bar hides, the bar stays on the top edge.")
                    bar.number("Offset from top", "offset", default: 0, in: 0...200,
                               hint: "Below the menu bar, the offset counts from the bottom of the menu bar.")
                } else {
                    bar.number("Offset from bottom", "offset", default: 0, in: 0...200,
                               hint: "Counts from the bottom edge of the display, under the Dock if it shows there.")
                }
            }
            if screen == nil, editor.editingProfile == nil {
                global
            } else {
                SettingsGroup("Bar visibility") {
                    if screen == nil { bar.autoHideStableBar() }
                    bar.showOnFullScreen()
                }
                .id(SettingsSearchResult.barVisibility.id)
            }
        }
    }
}
