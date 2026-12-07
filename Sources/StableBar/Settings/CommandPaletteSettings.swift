import AppKit
import SwiftUI

/// Labs › Command palette: the palette's shortcut, the modifier pressed twice that opens it and how many results it
/// lists, and the contextual HUD's presets and settle delay.
struct CommandPaletteSettings: View {
    let editor: ConfigurationEditor
    private var store: BarStore { editor.store }
    @State private var recorder = ShortcutRecorderStateMachine()
    @State private var keys: Any?

    var body: some View {
        let palette = fields("commandPalette", action: .commandPalette)
        let hud = fields("contextualHUD", action: .contextualHUD)
        let shortcut = palette.values["hotkey"].flatMap { try? $0.decoded(String.self) }.flatMap(HotKeyShortcut.init)
        let doublePress = palette.values["doublePress"].flatMap { try? $0.decoded(String.self) }.flatMap(DoublePressKey.init)
        let hint: String = if recorder.mode == .recording(refused: true) {
            "Use ⌘, ⌃ or ⌥ with a key, or F1 to F12 alone."
        } else if recorder.isRecording {
            "Press the keys, such as ⇧⌘Space. Escape stops, Delete removes the shortcut."
        } else if let conflict = CommandPalette.shared.hotkeyConflict {
            conflict
        } else {
            "Opens the palette in any app."
        }
        SettingRow(title: "Shortcut", hint: hint) {
            HStack(spacing: 6) {
                shortcutField(shortcut)
                Button("Open Palette") { CommandPalette.shared.open() }
            }
        }
        .onDisappear { record(.stop) }
        SettingRow(title: "Double-press", hint: AXIsProcessTrusted()
                   ? "Press a modifier key twice on its own to open the palette."
                   : "Press a modifier key twice on its own to open the palette. Needs Accessibility access.") {
            Picker("Double-press", selection: Binding(get: { doublePress?.text ?? "" }, set: { saveDoublePress($0) })) {
                Text("Off").tag("")
                Divider()
                ForEach(doublePressChoices(including: doublePress), id: \.text) { Text($0.title).tag($0.text) }
            }
            .labelsHidden()
            .frame(width: 196)
        }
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

    /// A field that records the next shortcut typed.
    private func shortcutField(_ shortcut: HotKeyShortcut?) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let recording = recorder.isRecording
        return HStack(spacing: 6) {
            Button(action: { record(.toggle) }) {
                HStack(spacing: 6) {
                    Image(systemName: recording ? "record.circle" : "keyboard")
                        .foregroundStyle(recording ? Color.accentColor : .secondary)
                    Text(recording ? "Type a shortcut…" : shortcut?.display ?? "Record Shortcut")
                        .foregroundStyle(recording || shortcut == nil ? .secondary : .primary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .frame(width: shortcut != nil && !recording ? 136 : 162, height: 22)
                .background(SettingsPalette.field, in: shape)
                .overlay(shape.strokeBorder(recording ? Color.accentColor : SettingsPalette.groupBorder, lineWidth: recording ? 1.5 : 1))
                .contentShape(shape)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Shortcut")
            .accessibilityValue(recording ? "Recording" : shortcut?.display ?? "None")
            if shortcut != nil && !recording {
                Button {
                    saveHotkey(nil)
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .frame(width: 20)
                .help("Remove the shortcut")
                .accessibilityLabel("Remove the shortcut")
            }
        }
    }

    private func record(_ event: ShortcutRecorderStateMachine.Event) {
        for effect in recorder.handle(event) {
            switch effect {
            case .listen:
                CommandPalette.shared.pauseShortcuts(true)
                keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    let keyCode = event.keyCode
                    let flags = event.modifierFlags
                    MainActor.assumeIsolated { record(.keyDown(keyCode: keyCode, modifiers: Self.modifiers(flags))) }
                    return nil
                }
            case .stopListening:
                if let keys { NSEvent.removeMonitor(keys) }
                keys = nil
                CommandPalette.shared.pauseShortcuts(false)
            case let .save(text): saveHotkey(text)
            case .beep: NSSound.beep()
            }
        }
    }

    private static func modifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        (flags.contains(.command) ? HotKeyShortcut.command : 0) | (flags.contains(.shift) ? HotKeyShortcut.shift : 0)
            | (flags.contains(.option) ? HotKeyShortcut.option : 0) | (flags.contains(.control) ? HotKeyShortcut.control : 0)
    }

    /// No shortcut is saved as null, which also turns off one from an included file.
    private func saveHotkey(_ text: String?) {
        editor.change(ConfigurationEdit(action: .commandPalette, properties: ["hotkey": text.map(ConfigurationValue.string) ?? .null]))
    }

    /// Either side of each modifier, then the right side alone, and the configuration's own choice if it's another.
    private func doublePressChoices(including current: DoublePressKey?) -> [DoublePressKey] {
        let choices = DoublePressKey.Modifier.allCases.map { DoublePressKey($0) }
            + [DoublePressKey.Modifier.command, .option, .control, .shift].map { DoublePressKey($0, side: .right) }
        return choices + (current.map { choices.contains($0) ? [] : [$0] } ?? [])
    }

    /// Off is saved as null, which also turns off a double-press from an included file.
    private func saveDoublePress(_ text: String) {
        editor.change(ConfigurationEdit(action: .commandPalette, properties: ["doublePress": text.isEmpty ? .null : .string(text)]))
    }
}
