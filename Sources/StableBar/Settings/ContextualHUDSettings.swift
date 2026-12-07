import SwiftUI

/// Labs › Contextual HUD: the built-in strips the Contextual HUD widget shows and how long an app stays in front first.
struct ContextualHUDSettings: View {
    let editor: ConfigurationEditor
    private var store: BarStore { editor.store }

    var body: some View {
        let hud = StyleFields(store: store, path: "contextualHUD",
                              values: (try? store.effectiveDocument["contextualHUD"]?.decoded([String: ConfigurationValue].self)) ?? [:],
                              set: { editor.change(ConfigurationEdit(action: .contextualHUD, properties: $0)) },
                              unset: { editor.change(ConfigurationEdit(action: .unset, properties: ["contextualHUD": .object($0)])) })
        SettingRow(title: "Strips", hint: "The Contextual HUD widget shows these for the app in front, after your own rules.") {
            HStack(spacing: 12) {
                ForEach(ContextualHUDConfiguration.Preset.allCases, id: \.self) { preset in
                    Toggle(preset.rawValue.capitalized, isOn: Binding(get: { presets(hud).contains(preset) }, set: { on in
                        let chosen = ContextualHUDConfiguration.Preset.allCases.filter { $0 == preset ? on : presets(hud).contains($0) }
                        editor.change(ConfigurationEdit(action: .contextualHUD, properties: ["presets": .array(chosen.map { .string($0.rawValue) })]))
                    }))
                    .toggleStyle(.checkbox)
                }
            }
        }
        hud.number("Settle delay", "settle", default: 0.3, in: 0...5, step: 0.1, unit: "s",
                   hint: "How long an app stays in front before its strip shows, so switching through apps doesn’t flash strips.")
    }

    private func presets(_ hud: StyleFields) -> [ContextualHUDConfiguration.Preset] {
        hud.values["presets"].flatMap { try? $0.decoded([ContextualHUDConfiguration.Preset].self) } ?? ContextualHUDConfiguration.Preset.allCases
    }
}
