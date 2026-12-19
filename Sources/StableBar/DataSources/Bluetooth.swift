import Foundation
import IOBluetooth

/// The connected Bluetooth devices with the battery macOS reports for each, and paired devices macOS lists without the
/// Bluetooth access that IOBluetooth needs.
enum Bluetooth {
    static func read() async throws -> ScriptOutput {
        async let profile = runCommand("/usr/sbin/system_profiler", arguments: ["SPBluetoothDataType", "-json"])
        async let accessories = (try? await runCommand("/usr/bin/pmset", arguments: ["-g", "accps"])) ?? Data()
        return try output(json: await profile, accessoryBatteries: accessoryBatteries(from: await accessories))
    }

    /// Reads accessory battery percentages from `pmset -g accps`, which reports HFP headsets that `system_profiler` omits.
    static func accessoryBatteries(from output: Data) -> [String: Int] {
        guard let text = String(data: output, encoding: .utf8) else { return [:] }
        var batteries: [String: Int] = [:]
        var ambiguous: Set<String> = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("-"), let idRange = line.range(of: " (id=") else { continue }
            let name = String(line[line.index(after: line.startIndex)..<idRange.lowerBound])
            guard !name.isEmpty, !name.hasPrefix("InternalBattery"),
                  let afterID = line.range(of: ")", range: idRange.upperBound..<line.endIndex),
                  let percentRange = line.range(of: #"\b([0-9]{1,3})%"#, options: .regularExpression,
                                                range: afterID.upperBound..<line.endIndex),
                  let level = Int(line[percentRange].dropLast()), (0...100).contains(level) else { continue }
            if batteries[name] != nil {
                ambiguous.insert(name)
            } else {
                batteries[name] = level
            }
        }
        // `pmset` carries no Bluetooth address, so drop names shared by multiple entries rather than guessing.
        for name in ambiguous { batteries.removeValue(forKey: name) }
        return batteries
    }

    /// The output for `system_profiler`'s JSON. Apple doesn't document its keys, so a device without the
    /// expected ones is still listed, with no battery.
    static func output(json: Data, accessoryBatteries: [String: Int] = [:]) throws -> ScriptOutput {
        let report = try JSONSerialization.jsonObject(with: json) as? [String: Any]
        let controllers = report?["SPBluetoothDataType"] as? [[String: Any]] ?? []
        var rows: [[String: String]] = []
        var pairedRows: [[String: String]] = []
        var summary: [String] = []
        var lowest: Int?

        let connectedEntries = controllers.flatMap { $0["device_connected"] as? [[String: [String: Any]]] ?? [] }.flatMap { $0 }
        var connectedNameCounts: [String: Int] = [:]
        for (name, _) in connectedEntries {
            connectedNameCounts[name, default: 0] += 1
        }
        for (name, properties) in connectedEntries {
            let minorType = properties["device_minorType"] as? String ?? ""
            let (kind, icon) = kindAndIcon(minorType: minorType, name: name)
            let address = (properties["device_address"] as? String).map(BluetoothDevice.normalize(address:)) ?? ""
            let id = address.isEmpty ? name : address
            let parts = batteryParts(properties: properties, name: name, accessoryBatteries: accessoryBatteries,
                                     allowAccessoryFallback: connectedNameCounts[name] == 1)
            let level = parts.map(\.level).min()
            let battery = parts.map { "\($0.level)%" }.joined(separator: " · ")
            let batteryDetail = parts.map { "\($0.label)\($0.level)%" }.joined(separator: " · ")
            let levelText = level.map(String.init) ?? ""
            let fractionText = level.map { String(Double($0) / 100) } ?? ""
            rows.append(["name": name, "kind": kind, "icon": icon, "battery": battery,
                         "level": levelText, "fraction": fractionText])
            pairedRows.append(["id": id, "address": address, "name": name, "kind": kind, "icon": icon,
                               "connected": "true", "battery": battery, "batteryDetail": batteryDetail,
                               "level": levelText, "fraction": fractionText])
            if let level {
                summary.append("\(name) \(level)%")
                lowest = min(lowest ?? level, level)
            }
        }

        for (name, properties) in controllers.flatMap({ $0["device_not_connected"] as? [[String: [String: Any]]] ?? [] }).flatMap({ $0 }) {
            let minorType = properties["device_minorType"] as? String ?? ""
            let (kind, icon) = kindAndIcon(minorType: minorType, name: name)
            let address = (properties["device_address"] as? String).map(BluetoothDevice.normalize(address:)) ?? ""
            let id = address.isEmpty ? name : address
            pairedRows.append(["id": id, "address": address, "name": name, "kind": kind, "icon": icon,
                               "connected": "false", "battery": "", "batteryDetail": "", "level": "", "fraction": ""])
        }

        var fields = ["summary": summary.joined(separator: " · ")]
        if let state = (controllers.first?["controller_properties"] as? [String: Any])?["controller_state"] as? String {
            fields["power"] = state == "attrib_on" ? "on" : "off"
        }
        return ScriptOutput(text: rows.isEmpty ? "" : String(rows.count), fields: fields,
                            lists: ["devices": rows, "paired": pairedRows],
                            values: lowest.map { ["lowestBattery": Double($0) / 100] })
    }

    static func devices(from output: ScriptOutput?) -> [BluetoothDevice] {
        if let paired = output?.lists?["paired"] {
            return paired.map { row in
                let rawAddress = row["address"] ?? ""
                let address = rawAddress.isEmpty ? nil : BluetoothDevice.normalize(address: rawAddress)
                let name = row["name"] ?? ""
                let rawID = row["id"] ?? ""
                let id = !rawID.isEmpty ? rawID : (address ?? name)
                let battery = row["battery"] ?? ""
                let batteryDetail = row["batteryDetail"].flatMap { $0.isEmpty ? nil : $0 } ?? battery
                return BluetoothDevice(
                    id: id,
                    address: address,
                    name: name,
                    icon: row["icon"].flatMap { $0.isEmpty ? nil : $0 } ?? BluetoothDevice.genericIcon,
                    connected: row["connected"] == "true",
                    battery: battery,
                    batteryDetail: batteryDetail,
                    level: row["level"].flatMap(Int.init),
                    lastUsed: row["lastUsed"].flatMap(Double.init)
                )
            }
        }
        return (output?.lists?["devices"] ?? []).map { row in
            let name = row["name"] ?? ""
            let battery = row["battery"] ?? ""
            return BluetoothDevice(
                id: name,
                address: nil,
                name: name,
                icon: row["icon"].flatMap { $0.isEmpty ? nil : $0 } ?? BluetoothDevice.genericIcon,
                connected: true,
                battery: battery,
                batteryDetail: battery,
                level: row["level"].flatMap(Int.init),
                lastUsed: nil
            )
        }
    }

    static func kindAndIcon(minorType: String, name: String) -> (kind: String, icon: String) {
        if minorType.localizedCaseInsensitiveContains("keyboard") { return ("keyboard", "keyboard") }
        if minorType.localizedCaseInsensitiveContains("mouse") { return ("mouse", "computermouse") }
        if minorType.localizedCaseInsensitiveContains("trackpad") { return ("trackpad", "rectangle.and.hand.point.up.left") }
        if minorType.localizedCaseInsensitiveContains("headphone") || minorType.localizedCaseInsensitiveContains("headset") {
            return ("headphones", audioIcon(name: name, fallback: "headphones"))
        }
        if minorType.localizedCaseInsensitiveContains("speaker") { return ("speaker", "hifispeaker.fill") }
        if minorType.localizedCaseInsensitiveContains("gamepad") || minorType.localizedCaseInsensitiveContains("joystick") {
            return ("gamepad", "gamecontroller")
        }
        return ("other", BluetoothDevice.genericIcon)
    }

    /// Fallback SF Symbol for an `IOBluetoothDevice` when `system_profiler` didn't give a `device_minorType`.
    static func icon(majorClass: BluetoothDeviceClassMajor, minorClass: BluetoothDeviceClassMinor, name: String) -> String {
        switch majorClass {
        case UInt32(kBluetoothDeviceClassMajorAudio):
            switch minorClass {
            case UInt32(kBluetoothDeviceClassMinorAudioLoudspeaker):
                return "hifispeaker.fill"
            case UInt32(kBluetoothDeviceClassMinorAudioHeadset),
                 UInt32(kBluetoothDeviceClassMinorAudioHandsFree),
                 UInt32(kBluetoothDeviceClassMinorAudioHeadphones),
                 UInt32(kBluetoothDeviceClassMinorAudioPortable):
                return audioIcon(name: name, fallback: "headphones")
            default:
                return audioIcon(name: name, fallback: "headphones")
            }
        case UInt32(kBluetoothDeviceClassMajorPeripheral):
            if minorClass & UInt32(kBluetoothDeviceClassMinorPeripheral1Keyboard) != 0 { return "keyboard" }
            if minorClass & UInt32(kBluetoothDeviceClassMinorPeripheral1Pointing) != 0 { return "computermouse" }
            let lower = minorClass & 0x0F
            if lower == UInt32(kBluetoothDeviceClassMinorPeripheral2Joystick) || lower == UInt32(kBluetoothDeviceClassMinorPeripheral2Gamepad) {
                return "gamecontroller"
            }
            return BluetoothDevice.genericIcon
        case UInt32(kBluetoothDeviceClassMajorComputer):
            return "laptopcomputer"
        case UInt32(kBluetoothDeviceClassMajorPhone):
            return "iphone"
        default:
            return BluetoothDevice.genericIcon
        }
    }

    private static func audioIcon(name: String, fallback: String) -> String {
        let lower = name.lowercased()
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods pro") { return "airpodspro" }
        if lower.contains("airpods") { return "airpods" }
        return fallback
    }

    private static func batteryParts(properties: [String: Any], name: String,
                                     accessoryBatteries: [String: Int],
                                     allowAccessoryFallback: Bool) -> [(label: String, level: Int)] {
        let parts: [(label: String, level: Int)] = [("Main", ""), ("Left", "L "), ("Right", "R "), ("Case", "Case ")]
            .compactMap { part, label in
                guard let level = (properties["device_batteryLevel\(part)"] as? String)
                    .flatMap({ Int($0.replacing("%", with: "")) }) else { return nil }
                return (label, level)
            }
        if !parts.isEmpty { return parts }
        if allowAccessoryFallback, let level = accessoryBatteries[name] { return [("", level)] }
        return []
    }
}
