import SwiftUI

/// Labs › Autopilot: whether reflexes run, which presets to use, each reflex's state with a button to run or stop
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
        SettingRow(title: "Presets", hint: "In a Call pauses music, ducks and keeps the call’s last seconds; Screen Share Shield hides "
                   + "private things; At the Desk and On the Go switch to the profiles named desk and portable.") {
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 6) {
                ForEach(AutopilotConfiguration.Preset.allCases, id: \.self) { preset in
                    Toggle(preset.reflex.title, isOn: Binding(get: { presets(fields).contains(preset) }, set: { on in
                        let chosen = AutopilotConfiguration.Preset.allCases.filter { $0 == preset ? on : presets(fields).contains($0) }
                        editor.change(ConfigurationEdit(action: .autopilot, properties: ["presets": .array(chosen.map { .string($0.rawValue) })]))
                    }))
                    .toggleStyle(.checkbox)
                }
            }
        }
        ForEach(autopilot.machine.reflexes, id: \.id) { reflex in
            let running = autopilot.isRunning(reflex.id)
            SettingRow(title: reflex.title, hint: state(of: reflex, running: running)) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(running ? Color.green : Color.secondary.opacity(0.28))
                        .frame(width: 7, height: 7)
                        .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.2), value: running)
                    Button(running ? "Stop" : "Run") { autopilot.toggle(reflex.id) }
                }
            }
        }
        SettingRow(title: "Screen is shared", hint: "macOS doesn’t tell other apps when you share your screen. Turn this on, or run "
                   + "StableBar --sharing on, for reflexes that wait for screen sharing.") {
            Toggle("Screen is shared", isOn: Binding(get: { autopilot.screenSharing }, set: { autopilot.setScreenSharing($0) }))
                .labelsHidden().toggleStyle(.switch)
        }
    }

    private func presets(_ fields: StyleFields) -> [AutopilotConfiguration.Preset] {
        fields.values["presets"].flatMap { try? $0.decoded([AutopilotConfiguration.Preset].self) } ?? []
    }

    private func state(of reflex: AutopilotReflex, running: Bool) -> String {
        switch autopilot.machine.overrides[reflex.id] {
        case .on: "Running, turned on by hand."
        case .off: "Stopped by hand until its triggers change."
        case nil: running ? "Running." : reflex.when.isManual || !reflex.enabled ? "Runs only by hand." : "Waiting for its triggers."
        }
    }
}
