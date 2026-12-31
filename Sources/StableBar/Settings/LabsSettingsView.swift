import SwiftUI

struct LabsSettingsView: View {
    let editor: ConfigurationEditor

    var body: some View {
        VStack(spacing: 0) {
            if let feature = editor.labsFeature {
                FeaturePage(feature.title, parent: (CustomizationSection.labs.rawValue, { editor.labsFeature = nil })) {
                    switch feature {
                    case .autopilot: AutopilotSettings(editor: editor)
                    case .contextualHUD: ContextualHUDSettings(editor: editor)
                    case .sound: SoundSettings(editor: editor)
                    }
                }
                .id(feature)
            } else { list }
        }
        .animation(.easeOut(duration: 0.12), value: editor.labsFeature)
        .task(id: editor.searchTarget) {
            guard let target = LabsFeature.allCases.first(where: { $0.searchResult.id == editor.searchTarget }) else { return }
            editor.labsFeature = target
            editor.searchTarget = nil
        }
    }

    private var list: some View {
        VStack(spacing: 0) {
            SettingsPageHeader(CustomizationSection.labs.rawValue)
            Divider()
            SettingsScrollView { _ in
                VStack(alignment: .leading, spacing: 0) {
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
                .font(.system(size: 13))
                .padding(.bottom, 28)
            }
        }
    }
}

/// A page of one feature's settings.
struct FeaturePage<Content: View>: View {
    let title: String
    let parent: (title: String, open: () -> Void)?
    @ViewBuilder let content: Content

    init(_ title: String, parent: (title: String, open: () -> Void)? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.parent = parent
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsPageHeader(title, parent: parent)
            Divider()
            SettingsScrollView { _ in
                VStack(spacing: 0) { content }
                    .labeledContentStyle(GroupRowStyle())
                    .settingsCard()
                    .padding(.top, 20)
                    .font(.system(size: 13))
                    .padding(.bottom, 28)
            }
        }
    }
}

enum LabsFeature: CaseIterable {
    case autopilot, contextualHUD, sound

    var title: String { details.0 }
    var symbol: String { details.1 }
    var summary: String { details.2 }
    var searchResult: SettingsSearchResult { details.3 }

    private var details: (String, String, String, SettingsSearchResult) {
        switch self {
        case .autopilot: ("Autopilot", "wand.and.stars", "Changes your Mac while a call or a screen share lasts, then puts it back.", .autopilot)
        case .contextualHUD: ("Contextual HUD", "rectangle.split.3x1", "Buttons for the app in front, in calls, browsers and editors.", .contextualHUD)
        case .sound: ("Sound", "waveform.badge.minus", "Lowers music during calls and while an app uses the microphone.", .sound)
        }
    }

    /// Whether the feature is on in `configuration`. The Contextual HUD shows only through its widget, so it counts as on
    /// while that widget is turned on.
    func isOn(in configuration: Configuration) -> Bool {
        let autopilot = configuration.autopilot
        return switch self {
        case .autopilot: autopilot.enabled && !(autopilot.presets.isEmpty && autopilot.reflexes.isEmpty)
        case .contextualHUD: configuration.widgets.contains { $0.enabled && $0.content == .contextualHUD }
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
