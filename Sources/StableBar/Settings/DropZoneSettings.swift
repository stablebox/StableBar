import SwiftUI

/// Settings › Drop zone: whether dragging to the top of the screen opens the overlay, and defaults for image, PDF, video
/// and shelf behavior.
struct DropZoneSettings: View {
    let editor: ConfigurationEditor
    private var store: BarStore { editor.store }

    var body: some View {
        let values = (try? store.effectiveDocument["dropZone"]?.decoded([String: ConfigurationValue].self)) ?? [:]
        let zone = StyleFields(store: store, path: "dropZone", values: values,
                               set: { editor.change(ConfigurationEdit(action: .dropZone, properties: $0)) },
                               unset: { editor.change(ConfigurationEdit(action: .unset, properties: ["dropZone": .object($0)])) })
        let image = StyleFields(store: store, path: "dropZone.image",
                                values: (try? values["image"]?.decoded([String: ConfigurationValue].self)) ?? [:],
                                set: { editor.change(ConfigurationEdit(action: .dropZone, properties: ["image": .object($0)])) },
                                unset: { editor.change(ConfigurationEdit(action: .unset, properties: ["dropZone": .object(["image": .object($0)])])) })
        let shelf = StyleFields(store: store, path: "dropZone.shelf",
                                values: (try? values["shelf"]?.decoded([String: ConfigurationValue].self)) ?? [:],
                                set: { editor.change(ConfigurationEdit(action: .dropZone, properties: ["shelf": .object($0)])) },
                                unset: { editor.change(ConfigurationEdit(action: .unset, properties: ["dropZone": .object(["shelf": .object($0)])])) })
        zone.toggle("Open at the top of the screen", "enabled", default: false,
                    hint: "Dragging files, images, links or text from another app to the bar opens matching targets under it, such as Shelf, Remove BG, Reduce PDF, Read Text, Compress, Zip, Save image, Copy, Share and AirDrop.")
        let currentFormat = (try? image.values["format"]?.decoded(DropImageSettings.Format.self)) ?? .jpeg
        let supported = DropImageSettings.Format.allCases.filter { DropImageConverter.canWrite($0) || $0 == currentFormat }
        let formatHint = DropImageConverter.canWrite(currentFormat) ? nil : "This Mac’s ImageIO encoder can’t write \(currentFormat.displayName) images."
        SettingRow(title: "Image format", hint: formatHint) {
            SettingsMenu(title: "Image format", selectedTitle: currentFormat.displayName) {
                Picker("Image format", selection: Binding(get: { currentFormat }, set: { format in
                    editor.change(ConfigurationEdit(action: .dropZone, properties: ["image": .object(["format": .string(format.rawValue)])]))
                })) {
                    ForEach(supported, id: \.self) { format in
                        Text(format.displayName).tag(format)
                    }
                }
                .pickerStyle(.inline)
            }
        }
        image.percentage("Image quality", "quality", default: 0.8, in: 0.1...1, clamped: true)
        image.number("Longest side", "maxSize", default: 2400, in: 16...20000, step: 100, unit: "px",
                     hint: "Larger images shrink to this. Converted images never keep their metadata, such as where a photo was taken.")
        let currentPDF = (try? shelf.values["pdfQuality"]?.decoded(DropShelfSettings.PDFQuality.self)) ?? .balanced
        SettingRow(title: "PDF compression") {
            Picker("PDF compression", selection: Binding(get: { currentPDF }, set: { preset in
                editor.change(ConfigurationEdit(action: .dropZone, properties: ["shelf": .object(["pdfQuality": .string(preset.rawValue)])]))
            })) {
                ForEach(DropShelfSettings.PDFQuality.allCases, id: \.self) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }
            .labelsHidden()
            .frame(width: 110)
        }
        let currentVideo = (try? shelf.values["videoPreset"]?.decoded(DropShelfSettings.VideoPreset.self)) ?? .hd1080
        SettingRow(title: "Video compression") {
            Picker("Video compression", selection: Binding(get: { currentVideo }, set: { preset in
                editor.change(ConfigurationEdit(action: .dropZone, properties: ["shelf": .object(["videoPreset": .string(preset.rawValue)])]))
            })) {
                ForEach(DropShelfSettings.VideoPreset.allCases, id: \.self) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }
            .labelsHidden()
            .frame(width: 110)
        }
        let screenshotHint = DropZone.shared.screenshotWatcherError
            ?? "Adds new macOS screenshots to the shelf automatically so you can drag them out, remove backgrounds or optimize them. macOS asks once for access to your screenshot folder (Desktop by default)."
        shelf.toggle("Catch new screenshots", "autoCatchScreenshots", default: false,
                     hint: screenshotHint)
        let persistenceHint = DropShelfStore.shared.persistenceError
            ?? "Pinned shelf items stay when you clear the shelf and come back the next time StableBar opens."
        shelf.toggle("Keep pinned items across restarts", "persistPinned", default: true,
                     hint: persistenceHint)
        shelf.toggle("Remove after dragging out", "autoRemoveAfterDrag", default: false,
                     hint: "Clears unpinned items from the shelf once you drop them into another app.")
    }
}
