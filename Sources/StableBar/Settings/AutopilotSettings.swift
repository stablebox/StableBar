import SwiftUI

/// Labs › Autopilot: whether reflexes run, a switch for each preset, each reflex's state with a button to run or stop
/// it, and whether the screen is shared.
struct AutopilotSettings: View {
    let editor: ConfigurationEditor
    private var store: BarStore { editor.store }
    private var autopilot: Autopilot { Autopilot.shared }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let fields = StyleFields(store: store, path: "autopilot",
                                 values: (try? store.effectiveDocument["autopilot"]?.decoded([String: ConfigurationValue].self)) ?? [:],
                                 set: { editor.change(ConfigurationEdit(action: .autopilot, properties: $0)) },
                                 unset: { editor.change(ConfigurationEdit(action: .unset, properties: ["autopilot": .object($0)])) })
        fields.toggle("Run reflexes", "enabled", default: true,
                      hint: "Reflexes change your Mac while something holds, such as a call, and put everything back after.")
        ForEach(AutopilotConfiguration.Preset.allCases, id: \.self) { preset in
            let replacement = autopilot.configuration.reflexes.first { $0.id == preset.rawValue }
            let reflex = replacement == nil ? autopilot.machine.reflexes.first { $0.id == preset.rawValue } : nil
            SettingRow(title: preset.reflex.title, hint: replacement.map { "Your reflex \($0.title) replaces it." } ?? summary(of: preset)) {
                HStack(spacing: 8) {
                    if let reflex { controls(for: reflex) }
                    Toggle(preset.reflex.title, isOn: Binding(get: { presets(fields).contains(preset) }, set: { on in
                        let chosen = AutopilotConfiguration.Preset.allCases.filter { $0 == preset ? on : presets(fields).contains($0) }
                        editor.change(ConfigurationEdit(action: .autopilot, properties: ["presets": .array(chosen.map { .string($0.rawValue) })]))
                    }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .disabled(replacement != nil)
                }
            }
        }
        // A reflex that replaces a preset is the person's own, which the preset's switch doesn't turn off.
        ForEach(autopilot.configuration.reflexes, id: \.id) { reflex in
            SettingRow(title: reflex.title, hint: state(of: reflex, running: autopilot.isRunning(reflex.id))) { controls(for: reflex) }
        }
        SettingRow(title: "Screen is shared", hint: "macOS doesn’t tell other apps when you share your screen. Turn this on, or run "
                   + "StableBar --sharing on, for reflexes that wait for screen sharing.") {
            Toggle("Screen is shared", isOn: Binding(get: { autopilot.screenSharing }, set: { autopilot.setScreenSharing($0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }

    /// Whether `reflex` runs, said by a dot and its state, with a button to run or stop it.
    private func controls(for reflex: AutopilotReflex) -> some View {
        let running = autopilot.isRunning(reflex.id)
        return HStack(spacing: 8) {
            Circle()
                .fill(running ? Color.green : Color.secondary.opacity(0.28))
                .frame(width: 7, height: 7)
                .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.2), value: running)
                .help(state(of: reflex, running: running))
            Button(running ? "Stop" : "Run") { autopilot.toggle(reflex.id) }
                .disabled(!autopilot.isOn)
        }
    }

    private func summary(of preset: AutopilotConfiguration.Preset) -> String {
        switch preset {
        case .inCall: "During a call, pauses music, ducks other apps, keeps the Mac awake and keeps the call’s last seconds for a replay."
        case .screenShield: "While you share your screen, hides desktop icons, docked apps and the shelf, and uses the presentation profile."
        case .desk: "On power with an external display, uses the profile named desk."
        case .portable: "On battery, uses the profile named portable and sets the built-in display to 70% brightness."
        }
    }

    private func presets(_ fields: StyleFields) -> [AutopilotConfiguration.Preset] {
        fields.values["presets"].flatMap { try? $0.decoded([AutopilotConfiguration.Preset].self) } ?? []
    }

    private func state(of reflex: AutopilotReflex, running: Bool) -> String {
        guard autopilot.isOn else { return "Off while Run reflexes is off." }
        return switch autopilot.machine.overrides[reflex.id] {
        case .on: "Running, turned on by hand."
        case .off: "Stopped by hand until its triggers change."
        case nil: running ? "Running." : reflex.when.isManual || !reflex.enabled ? "Runs only by hand." : "Waiting for its triggers."
        }
    }
}
