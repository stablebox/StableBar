import SwiftUI

struct LabsSettingsView: View {
    let editor: ConfigurationEditor

    var body: some View {
        VStack(spacing: 0) {
            if editor.labsFeature == .describeWidget { DescribeWidgetView(editor: editor) } else { settings }
        }
        .animation(.easeOut(duration: 0.12), value: editor.labsFeature)
        .task(id: editor.searchTarget) {
            guard let target = LabsFeature.allCases.first(where: { $0.searchResult.id == editor.searchTarget }) else { return }
            editor.labsFeature = target
            editor.searchTarget = nil
        }
    }

    private var settings: some View {
        VStack(spacing: 0) {
            SettingsPageHeader(editor.labsFeature?.title ?? CustomizationSection.labs.rawValue,
                               parent: editor.labsFeature == nil ? nil : (CustomizationSection.labs.rawValue, { editor.labsFeature = nil }))
            Divider()
            SettingsScrollView { _ in
                VStack(alignment: .leading, spacing: 0) {
                    if let feature = editor.labsFeature {
                        VStack(spacing: 0) {
                            switch feature {
                            case .autopilot: AutopilotSettings(editor: editor)
                            case .agents: AgentsSettings(editor: editor)
                            case .commandPalette: CommandPaletteSettings(editor: editor)
                            case .contextualHUD: ContextualHUDSettings(editor: editor)
                            case .describeWidget: EmptyView()
                            case .dropZone: DropZoneSettings(editor: editor)
                            case .sound: SoundSettings(editor: editor)
                            }
                        }
                        .labeledContentStyle(GroupRowStyle())
                        .settingsCard()
                        .padding(.top, 20)
                    } else {
                        Text("Try experimental features. Each one stays off until you turn it on.")
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                            .padding(.top, 16)
                        SettingsGroup("Features") {
                            ForEach(LabsFeature.allCases, id: \.self) { feature in
                                Button { editor.labsFeature = feature } label: {
                                    LabeledContent {
                                        HStack(spacing: 8) {
                                            if let configuration = editor.store.configuration, feature.isOn(in: configuration) {
                                                Text("On").font(.callout).foregroundStyle(.secondary)
                                            }
                                            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                                        }
                                    } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: feature.symbol).foregroundStyle(Color.accentColor).frame(width: 20)
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(feature.title)
                                                Text(feature.summary).font(.caption).foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .font(.system(size: 13))
                .padding(.bottom, 28)
            }
            .id(editor.labsFeature)
        }
    }
}

enum LabsFeature: CaseIterable {
    case autopilot, agents, commandPalette, contextualHUD, describeWidget, dropZone, sound

    var title: String { details.0 }
    var symbol: String { details.1 }
    var summary: String { details.2 }
    var searchResult: SettingsSearchResult { details.3 }

    private var details: (String, String, String, SettingsSearchResult) {
        switch self {
        case .autopilot: ("Autopilot", "wand.and.stars", "Changes your Mac while a call or a screen share lasts, then puts it back.", .autopilot)
        case .agents: ("Coding agents", "sparkles", "Connects the coding agents on this Mac to the Agents widget.", .agents)
        case .commandPalette: ("Command palette", "command", "Searches menus, windows, apps, files and commands from the keyboard.", .commandPalette)
        case .contextualHUD: ("Contextual HUD", "rectangle.split.3x1", "Buttons for the app in front, in calls, browsers and editors.", .contextualHUD)
        case .describeWidget: ("Describe a widget", "text.bubble", "Say what it should show, and Claude Code, Codex or another assistant builds it.", .describeWidget)
        case .dropZone: ("Drop zone", "tray.and.arrow.down", "Drag files, links or text to the bar to share, convert or keep them.", .dropZone)
        case .sound: ("Sound", "waveform.badge.minus", "Lowers music during calls and while an app uses the microphone.", .sound)
        }
    }

    /// Whether the feature is on in `configuration`. Coding agents and the Contextual HUD show only through their widget,
    /// so they count as on while that widget is turned on. Describe a widget has nothing to turn on.
    func isOn(in configuration: Configuration) -> Bool {
        let autopilot = configuration.autopilot
        return switch self {
        case .autopilot: autopilot.enabled && !(autopilot.presets.isEmpty && autopilot.reflexes.isEmpty)
        case .agents: configuration.widgets.contains { $0.enabled && $0.content == .agents }
        case .commandPalette: configuration.commandPalette.enabled
        case .contextualHUD: configuration.widgets.contains { $0.enabled && $0.content == .contextualHUD }
        case .describeWidget: false
        case .dropZone: configuration.dropZone.enabled
        case .sound: configuration.audio.ducking.enabled
        }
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
