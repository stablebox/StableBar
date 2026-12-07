import SwiftUI

/// Labs › Drop zone: whether dragging to the top of the screen opens the overlay, and what its image target makes.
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
        zone.toggle("Open at the top of the screen", "enabled", default: false,
                    hint: "Dragging files, images, links or text from another app to the bar opens targets under it: Shelf, Copy, Save as image, Share and AirDrop.")
        let currentFormat = (try? image.values["format"]?.decoded(DropImageSettings.Format.self)) ?? .jpeg
        let supported = DropImageSettings.Format.allCases.filter { DropImageConverter.canWrite($0) || $0 == currentFormat }
        let formatHint = DropImageConverter.canWrite(currentFormat) ? nil : "This Mac’s ImageIO encoder can’t write \(currentFormat.displayName) images."
        SettingRow(title: "Image format", hint: formatHint) {
            Picker("Image format", selection: Binding(get: { currentFormat }, set: { format in
                editor.change(ConfigurationEdit(action: .dropZone, properties: ["image": .object(["format": .string(format.rawValue)])]))
            })) {
                ForEach(supported, id: \.self) { format in
                    Text(format.displayName).tag(format)
                }
            }
            .labelsHidden()
            .frame(width: 110)
        }
        image.percentage("Image quality", "quality", default: 0.8, in: 0.1...1, clamped: true)
        image.number("Longest side", "maxSize", default: 2400, in: 16...20000, step: 100, unit: "px",
                     hint: "Larger images shrink to this. Converted images never keep their metadata, such as where a photo was taken.")
    }
}
