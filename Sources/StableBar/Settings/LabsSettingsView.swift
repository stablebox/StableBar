import SwiftUI

/// Experimental features (Autopilot, Coding agents, Command palette, Contextual HUD, Drop zone, and Sound ducking).
struct LabsSettingsView: View {
    let editor: ConfigurationEditor

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 0) {
                    banner
                        .padding(.top, 16)
                        .padding(.bottom, 4)
                    SettingsGroup("Autopilot") {
                        AutopilotSettings(editor: editor)
                    }
                    .id(SettingsSearchResult.autopilot.id)
                    SettingsGroup("Coding agents") {
                        AgentsSettings(editor: editor)
                    }
                    .id(SettingsSearchResult.agents.id)
                    SettingsGroup("Command palette") {
                        CommandPaletteSettings(editor: editor)
                    }
                    .id(SettingsSearchResult.commandPalette.id)
                    SettingsGroup("Contextual HUD") {
                        ContextualHUDSettings(editor: editor)
                    }
                    .id(SettingsSearchResult.contextualHUD.id)
                    SettingsGroup("Drop zone") {
                        DropZoneSettings(editor: editor)
                    }
                    .id(SettingsSearchResult.dropZone.id)
                    SettingsGroup("Sound") {
                        SoundSettings(editor: editor)
                    }
                    .id(SettingsSearchResult.sound.id)
                }
                .font(.system(size: 13))
                .frame(maxWidth: 720)
                .padding(.horizontal, 24)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity)
            }
            .task(id: editor.searchTarget) {
                if let target = editor.searchTarget {
                    await Task.yield()
                    if Task.isCancelled { return }
                    scroll.scrollTo(target, anchor: .top)
                    editor.searchTarget = nil
                }
            }
        }
    }

    private var banner: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(0.16))
                Image(systemName: "flask.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text("Experimental features")
                    .font(.system(size: 12.5, weight: .semibold))
                Text("These features are in Labs and may change as they mature. Everything here is off or opt-in until you turn it on.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(SettingsPalette.group, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).pixelBorder(Color.accentColor.opacity(0.22)))
    }
}

/// Labs › Sound: when the mixer ducks music under calls and other apps.
struct SoundSettings: View {
    let editor: ConfigurationEditor
    private var store: BarStore { editor.store }

    var body: some View {
        let audio = (try? store.effectiveDocument["audio"]?.decoded([String: ConfigurationValue].self)) ?? [:]
        let ducking = StyleFields(store: store, path: "audio.ducking",
                                  values: (try? audio["ducking"]?.decoded([String: ConfigurationValue].self)) ?? [:],
                                  set: { values in
                                      editor.change(ConfigurationEdit(action: .audio, properties: ["ducking": .object(values)]))
                                      // A configuration file never asks for the permission, so turning ducking on here does.
                                      if values["enabled"] == .bool(true) { AudioMixer.shared.requestPermission() }
                                  },
                                  unset: { editor.change(ConfigurationEdit(action: .unset, properties: ["audio": .object(["ducking": .object($0)])])) })
        ducking.toggle("Duck music", "enabled", default: false,
                       hint: "Lowers music apps while a call app plays or an app uses the microphone. It needs System Audio Recording.")
        // The mixer clamps these as `DuckingRule` decodes them, so the controls show what it applies.
        ducking.percentage("Ducked volume", "level", default: 0.15, clamped: true)
        ducking.number("Fade", "fade", default: 0.4, in: DuckingRule.fades, step: 0.1, unit: "s",
                       hint: "How long the music takes to go down and to come back.", clamped: true)
        ducking.toggle("Duck for the microphone", "microphone", default: true)
        ducking.number("Wait before coming back", "hold", default: 1.5, in: DuckingRule.holds, step: 0.5, unit: "s",
                       hint: "So a pause in a conversation doesn’t bring the music back.", clamped: true)
    }
}
