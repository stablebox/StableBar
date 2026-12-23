import SwiftUI

/// The Later widget's settings: what the bar shows, what happens when something is due, the times that words such as
/// tonight mean, how long History goes back, and whether Apple's on-device model reads what's typed.
struct LaterSettings: View {
    let editor: ConfigurationEditor
    @State private var clearing = false
    private var store: BarStore { editor.store }

    var body: some View {
        let configuration = store.configuration!.later, history = Later.shared.history
        let fields = StyleFields(store: store, path: "later",
                                 values: (try? store.effectiveDocument["later"]?.decoded([String: ConfigurationValue].self)) ?? [:],
                                 set: { editor.change(ConfigurationEdit(action: .later, properties: $0)) },
                                 unset: { editor.change(ConfigurationEdit(action: .unset, properties: ["later": .object($0)])) })
        VStack(spacing: 0) {
            menu("On the bar", configuration.shows, of: LaterConfiguration.Shown.allCases, title: \.title,
                 hint: "What it shows until something is due.") { fields.set(["shows": .string($0.rawValue)]) }
            fields.toggle("Sound", "sounds", default: true, hint: "Plays a sound when something is due.")
            fields.toggle("Open popup", "openPopup", default: true,
                          hint: "Opens the popup when something is due. Typing stays with the app you’re in.")
            menu("Snooze", configuration.snooze, of: [5, 10, 15, 30, 60], title: minutes, hint: "How long the snooze button puts off what’s due.") {
                fields.set(["snooze": .number(Double($0))])
            }
            menu("New timer", configuration.timer, of: [5, 10, 15, 25, 30, 45, 60], title: minutes, hint: "The length Timer starts at.") {
                fields.set(["timer": .number(Double($0))])
            }
            time("Morning", "morning", configuration.hours.morning, from: 5, hint: "What “tomorrow” and “friday” mean without a time.", fields)
            time("Afternoon", "afternoon", configuration.hours.afternoon, from: 12, hint: nil, fields)
            time("Evening", "evening", configuration.hours.evening, from: 17, hint: "What “tonight” means.", fields)
            menu("Keep history", configuration.historyDays, of: [0, 1, 7, 30, 90, 365], title: days, hint: "What’s done clears itself after this long.") {
                fields.set(["historyDays": .number(Double($0))])
            }
            SettingRow(title: "Clear history", hint: history.isEmpty ? "Nothing is in it." : "\(history.count) done.") {
                Button("Clear…") { clearing = true }.disabled(history.isEmpty)
            }
            .confirmationDialog("Clear everything in Later’s history?", isPresented: $clearing) {
                Button("Clear History", role: .destructive) { Later.shared.clearHistory() }
            }
            intelligence(fields, isOn: configuration.appleIntelligence)
        }
    }

    private func menu<Value: Hashable>(_ name: String, _ current: Value, of choices: [Value], title: @escaping (Value) -> String, hint: String?,
                                       set: @escaping (Value) -> Void) -> some View {
        SettingRow(title: name, hint: hint) {
            SettingsMenu(title: name, selectedTitle: title(current)) {
                Picker(name, selection: Binding(get: { current }, set: { set($0) })) {
                    ForEach(choices + (choices.contains(current) ? [] : [current]), id: \.self) { Text(title($0)).tag($0) }
                }
                .pickerStyle(.inline)
            }
        }
    }

    private func time(_ name: String, _ key: String, _ current: Int, from first: Int, hint: String?, _ fields: StyleFields) -> some View {
        menu(name, current, of: (0..<12).map { first * 60 + $0 * 30 }, title: LaterTime.time(minutes:), hint: hint) {
            fields.set([key: .string(String(format: "%02d:%02d", $0 / 60, $0 % 60))])
        }
    }

    private func minutes(_ minutes: Int) -> String { minutes == 1 ? "1 minute" : "\(minutes) minutes" }

    private func days(_ days: Int) -> String {
        switch days {
        case 0: "Off"
        case 1: "1 day"
        case 7: "1 week"
        case 30: "1 month"
        case 90: "3 months"
        case 365: "1 year"
        default: "\(days) days"
        }
    }

    private func intelligence(_ fields: StyleFields, isOn: Bool) -> some View {
        let status = LaterModel.status
        return SettingRow(title: "Apple Intelligence", hint: hint(status)) {
            if status == .turnedOff {
                Button("Turn On…") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension")!) }
            }
            Toggle("Apple Intelligence", isOn: Binding(get: { isOn }, set: { fields.set(["appleIntelligence": .bool($0)]) }))
                .toggleStyle(.switch).labelsHidden().controlSize(.small)
                .disabled(status == .unsupported)
        }
    }

    private func hint(_ status: LaterModel.Status) -> String {
        switch status {
        case .ready: "Finds the to-dos in a message, splits several things said in one breath, suggests times and knows that “the bill” is your invoice. Nothing leaves this Mac."
        case .turnedOff: "It’s off in System Settings. Later reads English and French times without it."
        case .downloading: "macOS is still downloading its model. Later reads English and French times without it."
        case .unsupported: "Needs macOS 26 on a Mac with Apple Intelligence. Later reads English and French times without it."
        }
    }
}
