import SwiftUI

/// Labs › Command palette: the palette's shortcut and how many results it lists, and the contextual HUD's presets
/// and settle delay.
struct CommandPaletteSettings: View {
    let editor: ConfigurationEditor
    private var store: BarStore { editor.store }
    @State private var hotkey = ""
    @State private var invalid = false

    var body: some View {
        let palette = fields("commandPalette", action: .commandPalette)
        let hud = fields("contextualHUD", action: .contextualHUD)
        let hint: String = if invalid {
            "Use modifiers and a key, such as cmd+shift+space or ctrl+opt+p."
        } else if let conflict = CommandPalette.shared.hotkeyConflict {
            conflict
        } else {
            "Opens the palette in any app. Press Return to save, or leave blank to disable the global shortcut."
        }
        SettingRow(title: "Shortcut", hint: hint) {
            HStack(spacing: 6) {
                TextField("Shortcut", text: $hotkey, prompt: Text("None (cmd+shift+space)"))
                    .labelsHidden().frame(width: 196)
                    .onSubmit(saveHotkey)
                if !hotkey.isEmpty {
                    Button("Clear") {
                        hotkey = ""
                        saveHotkey()
                    }
                }
                Button("Open Palette") { CommandPalette.shared.open() }
            }
        }
        .onAppear { hotkey = palette.values["hotkey"].flatMap { try? $0.decoded(String.self) } ?? "" }
        palette.number("Results", "limit", default: 60, in: 5...500, step: 5, unit: "")
        SettingRow(title: "HUD strips", hint: "The Contextual HUD widget shows these for the app in front, after your own rules.") {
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

    private func fields(_ key: String, action: ConfigurationEdit.Action) -> StyleFields {
        StyleFields(store: store, path: key,
                    values: (try? store.effectiveDocument[key]?.decoded([String: ConfigurationValue].self)) ?? [:],
                    set: { editor.change(ConfigurationEdit(action: action, properties: $0)) },
                    unset: { editor.change(ConfigurationEdit(action: .unset, properties: [key: .object($0)])) })
    }

    private func presets(_ hud: StyleFields) -> [ContextualHUDConfiguration.Preset] {
        hud.values["presets"].flatMap { try? $0.decoded([ContextualHUDConfiguration.Preset].self) } ?? ContextualHUDConfiguration.Preset.allCases
    }

    private func saveHotkey() {
        let text = hotkey.trimmingCharacters(in: .whitespaces)
        guard text.isEmpty || HotKeyShortcut(text) != nil else {
            invalid = true
            return
        }
        invalid = false
        if text.isEmpty {
            editor.change(ConfigurationEdit(action: .unset, properties: ["commandPalette": .object(["hotkey": .null])]))
        } else {
            editor.change(ConfigurationEdit(action: .commandPalette, properties: ["hotkey": .string(text)]))
        }
    }
}
