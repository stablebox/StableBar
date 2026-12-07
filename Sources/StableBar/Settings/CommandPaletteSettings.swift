import AppKit
import SwiftUI

/// Labs › Command palette: the palette's shortcut, the modifier pressed twice that opens it and how many results it
/// lists, its clipboard history, and the contextual HUD's presets and settle delay.
struct CommandPaletteSettings: View {
    typealias Target = ShortcutRecorderStateMachine.Target

    let editor: ConfigurationEditor
    private var store: BarStore { editor.store }
    @State private var recorder = ShortcutRecorderStateMachine()
    @State private var keys: Any?
    @State private var icons = WorkspaceAppIcons()

    var body: some View {
        let palette = fields("commandPalette", action: .commandPalette)
        let clipboard = StyleFields(store: store, path: "commandPalette.clipboard",
                                    values: (try? palette.values["clipboard"]?.decoded([String: ConfigurationValue].self)) ?? [:],
                                    set: { editor.change(ConfigurationEdit(action: .commandPalette, properties: ["clipboard": .object($0)])) },
                                    unset: { editor.change(ConfigurationEdit(action: .unset,
                                                                             properties: ["commandPalette": .object(["clipboard": .object($0)])])) })
        let hud = fields("contextualHUD", action: .contextualHUD)
        shortcutRow(.palette, palette, hint: "Opens the palette in any app.", conflict: CommandPalette.shared.hotkeyConflict) {
            Button("Open Palette") { CommandPalette.shared.open() }
        }
        .onDisappear { record(.stop) }
        doublePressRow(.palette, palette, hint: "Press a modifier key twice on its own to open the palette.")
        palette.number("Results", "limit", default: 60, in: 5...500, step: 5, unit: "")
        clipboard.toggle("Clipboard history", "enabled", default: false,
                         hint: "Keeps the text and images you copy, in memory only, and forgets it when the screen locks. Leaves out what password managers copy and what you copy while macOS’s secure input is on.")
        if (try? clipboard.values["enabled"]?.decoded(Bool.self)) == true {
            clipboardRows(clipboard)
        }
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

    @ViewBuilder
    private func clipboardRows(_ clipboard: StyleFields) -> some View {
        shortcutRow(.clipboard, clipboard, hint: "Opens the clipboard history in any app.", conflict: CommandPalette.shared.clipboardHotkeyConflict) {
            Button("Open History") { CommandPalette.shared.open(.clipboard) }
        }
        .onDisappear { record(.removed(.clipboard)) }
        doublePressRow(.clipboard, clipboard, hint: "Press a modifier key twice on its own to open the clipboard history.",
                       conflict: CommandPalette.shared.clipboardDoublePressConflict)
        clipboard.number("Copies", "limit", default: 50, in: 5...500, step: 5, unit: "")
        clipboard.number("Keep for", "hours", default: 24, in: 1...168, step: 1, unit: "h")
        let ignored = clipboard.values["ignoreApps"].flatMap { try? $0.decoded([String].self) } ?? []
        SettingRow(title: "Ignored apps", hint: "What these apps copy isn’t kept, besides password managers, which are always left out.") {
            VStack(alignment: .trailing, spacing: 4) {
                ForEach(ignored, id: \.self) { bundle in
                    HStack(spacing: 6) {
                        if let icon = icons.image(for: bundle, size: NSSize(width: 16, height: 16), scale: 2) {
                            Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                        }
                        Text(Self.appName(bundle)).lineLimit(1)
                        Button {
                            saveIgnored(ignored.filter { $0 != bundle })
                        } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Keep what \(Self.appName(bundle)) copies")
                        .accessibilityLabel("Remove \(Self.appName(bundle))")
                    }
                }
                Button("Add App…") {
                    if let bundle = Self.chooseApp(), !ignored.contains(bundle) { saveIgnored(ignored + [bundle]) }
                }
            }
        }
        if ClipboardHistory.access != .allowed || ClipboardHistory.shared.machine.mode == .needsAccess {
            SettingRow(title: "Paste from other apps", hint: ClipboardHistory.access == .denied
                       ? "macOS doesn’t let StableBar read what you copy. Choose Always Allow for StableBar."
                       : "macOS asks before each read, so StableBar keeps nothing. Choose Always Allow for StableBar.") {
                Button("Open Privacy & Security") { NSWorkspace.shared.open(ClipboardHistory.privacyPane) }
            }
        }
    }

    private func saveIgnored(_ apps: [String]) {
        if apps.isEmpty {
            editor.change(ConfigurationEdit(action: .unset, properties: ["commandPalette": .object(["clipboard": .object(["ignoreApps": .null])])]))
        } else {
            editor.change(ConfigurationEdit(action: .commandPalette, properties: ["clipboard": .object(["ignoreApps": .array(apps.map(ConfigurationValue.string))])]))
        }
    }

    private static func appName(_ bundle: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)
            .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? bundle
    }

    private static func chooseApp() -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.prompt = "Ignore"
        panel.message = "Choose an app whose copies the clipboard history leaves out."
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return Bundle(url: url)?.bundleIdentifier
    }

    private func shortcutRow(_ target: Target, _ fields: StyleFields, hint: String, conflict: String?,
                             @ViewBuilder button: () -> some View) -> some View {
        let shortcut = fields.values["hotkey"].flatMap { try? $0.decoded(String.self) }.flatMap(HotKeyShortcut.init)
        let hint: String = if recorder.mode == .recording(target, refused: true) {
            "Use ⌘, ⌃ or ⌥ with a key, or F1 to F12 alone."
        } else if recorder.isRecording(target) {
            "Press the keys, such as ⇧⌘Space. Escape stops, Delete removes the shortcut."
        } else {
            conflict ?? hint
        }
        return SettingRow(title: "Shortcut", hint: hint) {
            HStack(spacing: 6) {
                shortcutField(shortcut, target)
                button()
            }
        }
    }

    private func doublePressRow(_ target: Target, _ fields: StyleFields, hint: String, conflict: String? = nil) -> some View {
        let doublePress = fields.values["doublePress"].flatMap { try? $0.decoded(String.self) }.flatMap(DoublePressKey.init)
        return SettingRow(title: "Double-press", hint: conflict ?? (AXIsProcessTrusted() ? hint : hint + " Needs Accessibility access.")) {
            Picker("Double-press", selection: Binding(get: { doublePress?.text ?? "" }, set: { saveDoublePress($0, target) })) {
                Text("Off").tag("")
                Divider()
                ForEach(doublePressChoices(including: doublePress), id: \.text) { Text($0.title).tag($0.text) }
            }
            .labelsHidden()
            .frame(width: 196)
        }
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
    private func shortcutField(_ shortcut: HotKeyShortcut?, _ target: Target) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let recording = recorder.isRecording(target)
        return HStack(spacing: 6) {
            Button(action: { record(.toggle(target)) }) {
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
                    saveHotkey(nil, target)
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
            case let .save(text, target): saveHotkey(text, target)
            case .beep: NSSound.beep()
            }
        }
    }

    private static func modifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        (flags.contains(.command) ? HotKeyShortcut.command : 0) | (flags.contains(.shift) ? HotKeyShortcut.shift : 0)
            | (flags.contains(.option) ? HotKeyShortcut.option : 0) | (flags.contains(.control) ? HotKeyShortcut.control : 0)
    }

    private func saveHotkey(_ text: String?, _ target: Target) {
        save("hotkey", text, target)
    }

    /// None is saved as null, which also turns off a shortcut or double-press from an included file.
    private func save(_ key: String, _ text: String?, _ target: Target) {
        let properties: [String: ConfigurationValue] = [key: text.map(ConfigurationValue.string) ?? .null]
        editor.change(ConfigurationEdit(action: .commandPalette,
                                        properties: target == .palette ? properties : ["clipboard": .object(properties)]))
    }

    /// Either side of each modifier, then the right side alone, and the configuration's own choice if it's another.
    private func doublePressChoices(including current: DoublePressKey?) -> [DoublePressKey] {
        let choices = DoublePressKey.Modifier.allCases.map { DoublePressKey($0) }
            + [DoublePressKey.Modifier.command, .option, .control, .shift].map { DoublePressKey($0, side: .right) }
        return choices + (current.map { choices.contains($0) ? [] : [$0] } ?? [])
    }

    private func saveDoublePress(_ text: String, _ target: Target) {
        save("doublePress", text.isEmpty ? nil : text, target)
    }
}
