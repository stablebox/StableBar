import SwiftUI

struct BatteryEnergyModes: View {
    let fields: [String: String]
    let appearance: WidgetAppearance
    let refresh: () -> Void
    @Environment(\.offscreenSnapshot) private var offscreen
    @State private var selection = EnergyModeSelection()

    private var settings: EnergyModeSettings? {
        if offscreen {
            return EnergyModeSettings(source: fields["state"] == "battery" ? .battery : .adapter,
                                      setting: .powerMode, selected: .automatic, supported: EnergyMode.allCases)
        }
        return selection.settings
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let settings {
                HStack {
                    Text("Energy Mode").font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Text(settings.source.title).font(.system(size: 11)).opacity(0.6)
                }
                Picker("Energy Mode", selection: Binding(get: { settings.selected }, set: select)) {
                    ForEach(settings.supported, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .tint(appearance.accent)
                .labelsHidden()
                .controlSize(.small)
                .disabled(selection.isChanging)
                if selection.isChanging {
                    Text("Waiting for macOS approval…").font(.system(size: 11)).opacity(0.7)
                }
            }
            if case .failed(_, let message) = selection.mode {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11)).opacity(0.7)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: [fields["state"], fields["lowPower"]]) {
            guard !offscreen, !selection.isChanging else { return }
            do {
                let settings = try await EnergyModeSettings.read()
                try Task.checkCancellation()
                _ = selection.handle(.loaded(settings))
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled && !selection.isChanging { _ = selection.handle(.failed(errorMessage(error))) }
            }
        }
    }

    private func select(_ mode: EnergyMode) {
        guard !offscreen else { return }
        for effect in selection.handle(.selected(mode)) {
            switch effect {
            case .apply(let settings, let mode):
                Task {
                    do {
                        let current = try await EnergyModeSettings.read()
                        guard current == settings else {
                            _ = selection.handle(.applied(current))
                            return
                        }
                        try await settings.select(mode)
                        let updated = try await EnergyModeSettings.read()
                        _ = selection.handle(.applied(updated))
                        if let updated, updated.source == settings.source, updated.selected != mode {
                            _ = selection.handle(.failed("macOS kept \(updated.selected.title) mode."))
                        }
                        refresh()
                    } catch is CancellationError {
                        _ = selection.handle(.cancelled)
                        if let current = try? await EnergyModeSettings.read(), !selection.isChanging {
                            _ = selection.handle(.loaded(current))
                        }
                    } catch {
                        _ = selection.handle(.failed(errorMessage(error)))
                    }
                }
            }
        }
    }
}
