import AppKit
import Foundation
import IOKit.ps
import os
import SwiftUI
import Testing
@testable import StableBar

/// An internal battery's description as IOKit gives it, with `extra` keys over a battery at 62 %
/// on battery power with 3:20 left.
private func battery(_ extra: [String: Any] = [:]) -> [String: Any] {
    var description: [String: Any] = [
        kIOPSTypeKey: kIOPSInternalBatteryType, kIOPSCurrentCapacityKey: NSNumber(value: 62), kIOPSMaxCapacityKey: NSNumber(value: 100),
        kIOPSIsChargingKey: NSNumber(value: false), kIOPSIsChargedKey: NSNumber(value: false), kIOPSPowerSourceStateKey: kIOPSBatteryPowerValue,
        kIOPSTimeToEmptyKey: NSNumber(value: 200), kIOPSTimeToFullChargeKey: NSNumber(value: 0),
        kIOPSBatteryHealthKey: kIOPSGoodValue, kIOPSBatteryHealthConditionKey: ""
    ]
    description.merge(extra) { $1 }
    return description
}

@Test func batteryOutputShowsTheChargeInItsIconAndTheRestInItsTooltip() throws {
    let discharging = try #require(PowerMonitor.output(battery: battery()))
    #expect(discharging.text == "62%" && discharging.icon == "battery.50percent" && discharging.tooltip == "62%, 3:20 left")
    #expect(discharging.fields == ["state": "battery", "present": "true", "percent": "62", "health": "normal", "timeRemaining": "200"])
    #expect(discharging.values == ["percent": 0.62] && discharging.value == 0.62)

    let charging = try #require(PowerMonitor.output(battery: battery([kIOPSIsChargingKey: NSNumber(value: true), kIOPSPowerSourceStateKey: kIOPSACPowerValue,
                                                                     kIOPSCurrentCapacityKey: NSNumber(value: 45), kIOPSTimeToFullChargeKey: NSNumber(value: 65)])))
    #expect(charging.icon == "battery.100percent.bolt" && charging.tooltip == "45%, charging, full in 1:05" && charging.fields?["state"] == "charging")

    let held = try #require(PowerMonitor.output(battery: battery([kIOPSPowerSourceStateKey: kIOPSACPowerValue, kIOPSCurrentCapacityKey: NSNumber(value: 80)])))
    #expect(held.icon == "battery.75percent" && held.tooltip == "80%, plugged in, not charging" && held.fields?["state"] == "charged")
    let full = try #require(PowerMonitor.output(battery: battery([kIOPSPowerSourceStateKey: kIOPSACPowerValue, kIOPSIsChargedKey: NSNumber(value: true),
                                                                 kIOPSCurrentCapacityKey: NSNumber(value: 100)])))
    #expect(full.icon == "battery.100percent" && full.tooltip == "100%, charged")

    let estimating = try #require(PowerMonitor.output(battery: battery([kIOPSTimeToEmptyKey: NSNumber(value: -1), kIOPSCurrentCapacityKey: NSNumber(value: 8)])))
    #expect(estimating.icon == "battery.0percent" && estimating.tooltip == "8%" && estimating.fields?["timeRemaining"] == nil)
    #expect(PowerMonitor.output(battery: battery([kIOPSTypeKey: kIOPSUPSType])) == nil)
}

@Test func batteryHealthFollowsTheConditionSystemSettingsShows() throws {
    // A Mac whose System Settings shows a Normal condition reads "Check Battery" here.
    let normal = try #require(PowerMonitor.output(battery: battery([kIOPSBatteryHealthKey: kIOPSCheckBatteryValue])))
    #expect(normal.fields?["health"] == "normal" && normal.tooltip == "62%, 3:20 left")
    for extra: [String: Any] in [[kIOPSBatteryHealthConditionKey: kIOPSCheckBatteryValue], [kIOPSBatteryHealthConditionKey: kIOPSPermanentFailureValue],
                                 [kIOPSBatteryHealthKey: kIOPSPoorValue]] {
        let worn = try #require(PowerMonitor.output(battery: battery(extra)))
        #expect(worn.fields?["health"] == "service", "\(extra)")
        #expect(worn.tooltip == "62%, 3:20 left\nService recommended", "\(extra)")
    }
}

@Test func batteryConditionReadsTheCycleCountAndMaximumCapacityWhereverMacOSKeepsThem() {
    // The figures of a battery that System Settings shows at 389 cycles and 90 %.
    let capacities: [String: Any] = ["DesignCapacity": NSNumber(value: 6249), "NominalChargeCapacity": NSNumber(value: 5577)]
    let expected = ["cycles": "389", "capacity": "90"]
    #expect(PowerMonitor.fields(smartBattery: ["CycleCount": NSNumber(value: 389), "BatteryData": capacities]) == expected)
    #expect(PowerMonitor.fields(smartBattery: capacities.merging(["CycleCount": NSNumber(value: 389)]) { $1 }) == expected)
    #expect(PowerMonitor.fields(smartBattery: ["DesignCapacity": NSNumber(value: 5000), "NominalChargeCapacity": NSNumber(value: 4500)]) == ["capacity": "90"])
    #expect(PowerMonitor.fields(smartBattery: [:]).isEmpty)
}

@Test func bluetoothListsTheConnectedDevicesWithTheirKindAndBattery() throws {
    // Trimmed from `system_profiler SPBluetoothDataType -json`, with a speaker whose battery key is renamed.
    let output = try Bluetooth.output(json: Data(#"""
    {"SPBluetoothDataType": [{
      "controller_properties": {"controller_state": "attrib_on"},
      "device_connected": [
        {"Air75 V3 ISO-1": {"device_batteryLevelMain": "100%", "device_minorType": "Keyboard", "device_services": "0x400020 < HID BLE >"}},
        {"AirPods Pro": {"device_batteryLevelLeft": "76%", "device_batteryLevelRight": "77%", "device_batteryLevelCase": "40%",
                         "device_minorType": "Headphones"}},
        {"LIFT": {"device_minorType": "Mouse"}},
        {"Magic Trackpad": {"device_batteryLevelMain": "55%", "device_minorType": "Magic Trackpad"}},
        {"Speaker": {"device_batteryPercent": "30%"}}
      ],
      "device_not_connected": [{"MX Keys Mini": {"device_batteryLevelMain": "5%", "device_minorType": "Keyboard"}}]
    }]}
    """#.utf8))
    #expect(output.text == "5")
    #expect(output.lists?["devices"] == [
        ["name": "Air75 V3 ISO-1", "kind": "keyboard", "icon": "keyboard", "battery": "100%", "level": "100", "fraction": "1.0"],
        ["name": "AirPods Pro", "kind": "headphones", "icon": "airpodspro", "battery": "76% · 77% · 40%", "level": "40", "fraction": "0.4"],
        ["name": "LIFT", "kind": "mouse", "icon": "computermouse", "battery": "", "level": "", "fraction": ""],
        ["name": "Magic Trackpad", "kind": "trackpad", "icon": "rectangle.and.hand.point.up.left", "battery": "55%", "level": "55", "fraction": "0.55"],
        ["name": "Speaker", "kind": "other", "icon": "dot.radiowaves.left.and.right", "battery": "", "level": "", "fraction": ""]
    ])
    #expect(output.fields?["summary"] == "Air75 V3 ISO-1 100% · AirPods Pro 40% · Magic Trackpad 55%")
    #expect(output.fields?["power"] == "on")
    #expect(output.values == ["lowestBattery": 0.4])

    let off = try Bluetooth.output(json: Data(#"{"SPBluetoothDataType": [{"controller_properties": {"controller_state": "attrib_off"}}]}"#.utf8))
    #expect(off.text == "" && off.lists?["devices"] == [] && off.fields?["summary"] == "" && off.values == nil)
    #expect(off.fields?["power"] == "off")
    #expect(try Bluetooth.output(json: Data(#"{"SPBluetoothDataType": [{}]}"#.utf8)).fields?["power"] == nil)
}

@Test func bluetoothMergesPmsetAccessoryBatteriesAndPairedDevices() throws {
    let pmset = Data("""
    Now drawing from 'AC Power'
     -InternalBattery-0 (id=23658595)\t100%; charged; 0:00 remaining present: true
     -MX Vertical (id=45290562)\t100%; 
     -Dark Star (id=26940484)\t40%; discharging present: true
     -Shared Headset (id=111)\t15%; discharging present: true
     -Shared Headset (id=222)\t90%; discharging present: true
    """.utf8)
    #expect(Bluetooth.accessoryBatteries(from: pmset) == ["MX Vertical": 100, "Dark Star": 40])

    let output = try Bluetooth.output(json: Data(#"""
    {"SPBluetoothDataType": [{
      "controller_properties": {"controller_state": "attrib_on"},
      "device_connected": [
        {"Dark Star": {"device_address": "bc-87-fa-48-4a-ae", "device_minorType": "Headset"}},
        {"MX Vertical": {"device_address": "ED:1A:8E:22:B1:72", "device_batteryLevelMain": "85%", "device_minorType": "Mouse"}},
        {"AirPods Pro": {"device_address": "AA:BB:CC:DD:EE:01", "device_batteryLevelLeft": "76%", "device_batteryLevelRight": "77%", "device_batteryLevelCase": "40%", "device_minorType": "Headphones"}},
        {"Case Only": {"device_address": "AA:BB:CC:DD:EE:02", "device_batteryLevelCase": "40%", "device_minorType": "Headphones"}},
        {"Duplicate": {"device_address": "11:11:11:11:11:11", "device_minorType": "Headset"}},
        {"Duplicate": {"device_address": "22:22:22:22:22:22", "device_batteryLevelMain": "80%", "device_minorType": "Headset"}},
        {"Studio Speaker": {"device_minorType": "Speaker"}}
      ],
      "device_not_connected": [
        {"MX Keys Mini": {"device_address": "c6:5f:d8:ac:b2:01", "device_batteryLevelMain": "5%", "device_minorType": "Keyboard"}}
      ]
    }]}
    """#.utf8), accessoryBatteries: Bluetooth.accessoryBatteries(from: pmset).merging(["Duplicate": 15]) { a, _ in a })

    #expect(output.lists?["devices"] == [
        ["name": "Dark Star", "kind": "headphones", "icon": "headphones", "battery": "40%", "level": "40", "fraction": "0.4"],
        ["name": "MX Vertical", "kind": "mouse", "icon": "computermouse", "battery": "85%", "level": "85", "fraction": "0.85"],
        ["name": "AirPods Pro", "kind": "headphones", "icon": "airpodspro", "battery": "76% · 77% · 40%", "level": "40", "fraction": "0.4"],
        ["name": "Case Only", "kind": "headphones", "icon": "headphones", "battery": "40%", "level": "40", "fraction": "0.4"],
        ["name": "Duplicate", "kind": "headphones", "icon": "headphones", "battery": "", "level": "", "fraction": ""],
        ["name": "Duplicate", "kind": "headphones", "icon": "headphones", "battery": "80%", "level": "80", "fraction": "0.8"],
        ["name": "Studio Speaker", "kind": "speaker", "icon": "hifispeaker.fill", "battery": "", "level": "", "fraction": ""]
    ])
    #expect(output.lists?["paired"] == [
        ["id": "BC:87:FA:48:4A:AE", "address": "BC:87:FA:48:4A:AE", "name": "Dark Star", "kind": "headphones", "icon": "headphones",
         "connected": "true", "battery": "40%", "batteryDetail": "40%", "level": "40", "fraction": "0.4"],
        ["id": "ED:1A:8E:22:B1:72", "address": "ED:1A:8E:22:B1:72", "name": "MX Vertical", "kind": "mouse", "icon": "computermouse",
         "connected": "true", "battery": "85%", "batteryDetail": "85%", "level": "85", "fraction": "0.85"],
        ["id": "AA:BB:CC:DD:EE:01", "address": "AA:BB:CC:DD:EE:01", "name": "AirPods Pro", "kind": "headphones", "icon": "airpodspro",
         "connected": "true", "battery": "76% · 77% · 40%", "batteryDetail": "L 76% · R 77% · Case 40%", "level": "40", "fraction": "0.4"],
        ["id": "AA:BB:CC:DD:EE:02", "address": "AA:BB:CC:DD:EE:02", "name": "Case Only", "kind": "headphones", "icon": "headphones",
         "connected": "true", "battery": "40%", "batteryDetail": "Case 40%", "level": "40", "fraction": "0.4"],
        ["id": "11:11:11:11:11:11", "address": "11:11:11:11:11:11", "name": "Duplicate", "kind": "headphones", "icon": "headphones",
         "connected": "true", "battery": "", "batteryDetail": "", "level": "", "fraction": ""],
        ["id": "22:22:22:22:22:22", "address": "22:22:22:22:22:22", "name": "Duplicate", "kind": "headphones", "icon": "headphones",
         "connected": "true", "battery": "80%", "batteryDetail": "80%", "level": "80", "fraction": "0.8"],
        ["id": "Studio Speaker", "address": "", "name": "Studio Speaker", "kind": "speaker", "icon": "hifispeaker.fill",
         "connected": "true", "battery": "", "batteryDetail": "", "level": "", "fraction": ""],
        ["id": "C6:5F:D8:AC:B2:01", "address": "C6:5F:D8:AC:B2:01", "name": "MX Keys Mini", "kind": "keyboard", "icon": "keyboard",
         "connected": "false", "battery": "", "batteryDetail": "", "level": "", "fraction": ""]
    ])
    #expect(output.values == ["lowestBattery": 0.4])

    let legacyOutput = ScriptOutput(text: "1", lists: ["devices": [
        ["name": "Magic Mouse", "icon": "computermouse", "battery": "62%", "level": "62", "fraction": "0.62"]
    ]])
    #expect(Bluetooth.devices(from: legacyOutput) == [
        BluetoothDevice(id: "Magic Mouse", address: nil, name: "Magic Mouse", icon: "computermouse",
                        connected: true, battery: "62%", batteryDetail: "62%", level: 62, lastUsed: nil)
    ])
}

@Test func batteryBlocksReadTheChargeFromTheirSource() throws {
    func source(_ json: String) throws -> String? {
        guard case let .battery(source) = try JSONDecoder().decode(PopupBlock.self, from: Data(json.utf8)).content else { return nil }
        return source
    }
    #expect(try source(#"{"type":"battery"}"#) == "percent")
    #expect(try source(#"{"type":"battery","source":"left"}"#) == "left")
    let url = FileManager.default.temporaryDirectory.appending(path: "battery.json")
    var loader = ConfigurationLoader()
    let json = #"{"widgets":[{"id":"power","type":"battery","position":"right","layout":{"type":"battery","transition":"fade"}}]}"#
    let error = #expect(throws: (any Error).self) { try loader.load(url, data: Data(json.utf8)) }
    #expect(error.map(errorMessage) == "widgets.power: layout.transition: Transitions apply to text, field, symbol and networkRates blocks.")
}

@Test func batteryWidgetsDrawOnlyTheirBatteryUnlessTheMacHasNone() throws {
    for named in [false, true] {
        let provider = named ? #""type":"provider","provider":"power""# : #""type":"battery""#
        let widget = try JSONDecoder().decode(StableBar.WidgetConfiguration.self, from: Data(#"{"id":"w",\#(provider),"position":"right"}"#.utf8))
        let output = try #require(PowerMonitor.output(battery: battery()))
        let layout = widget.defaultLayout(widget.label(output: output, activeApp: nil, date: .now), output: output, appIcon: false,
                                          providerType: named ? "battery" : nil)
        guard case let .row(children)? = layout?.content, children.count == 1, case .battery("percent") = children[0].content else {
            Issue.record("Expected only a battery, named: \(named)")
            continue
        }
        #expect(layout?.keepsLineHeight == true)

        let desktop = ScriptOutput(text: "AC", icon: "powerplug", fields: ["state": "ac", "present": "false"])
        let plug = widget.defaultLayout(widget.label(output: desktop, activeApp: nil, date: .now), output: desktop, appIcon: false,
                                        providerType: named ? "battery" : nil)
        guard case let .row(parts)? = plug?.content, case .row(let label) = parts.last?.content, label.count == 2,
              case .symbol = label[0].content, case .field("text") = label[1].content else {
            Issue.record("Expected the plug and AC, named: \(named)")
            continue
        }
    }
}

@Test func batteryDisplayStartsWithTheBatteryAloneAndUsesItAsTheIcon() {
    #expect(WidgetMetricDisplay.choices(for: "percent") == [.icon, .standard, .value, .meter, .labelValueMeter, .ring, .graph, .custom])
    #expect(WidgetMetricDisplay.icon.layout(for: ["percent"]) == .null)
    #expect(WidgetMetricDisplay.current(nil, sources: ["percent"]) == .icon)
    let battery: ConfigurationValue = .object(["type": .string("battery")])
    let text: ConfigurationValue = .object(["type": .string("field"), "field": .string("text")])
    #expect(WidgetMetricDisplay.standard.layout(for: ["percent"]) == .object(["type": .string("row"), "children": .array([battery, text])]))
    for choice in WidgetMetricDisplay.choices(for: "percent") where choice != .custom {
        #expect(WidgetMetricDisplay.current(choice.layout(for: ["percent"]), sources: ["percent"]) == choice)
    }
}

/// The colors `glyph` draws at 2×, as RGBA bytes.
@MainActor private func pixels(_ glyph: BatteryGlyph) throws -> [(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8)] {
    let renderer = ImageRenderer(content: glyph.foregroundStyle(.white))
    renderer.scale = 2
    let image = try #require(renderer.cgImage)
    let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let bytes = UnsafeRawBufferPointer(start: try #require(context.data), count: image.width * image.height * 4)
    return stride(from: 0, to: bytes.count, by: 4).map { (bytes[$0], bytes[$0 + 1], bytes[$0 + 2], bytes[$0 + 3]) }
}

@Test @MainActor func batteryGlyphsFillWithTheChargeAndMarkPowerLowChargeAndService() throws {
    func lit(_ glyph: BatteryGlyph) throws -> Int { try pixels(glyph).filter { $0.alpha > 200 }.count }
    func red(_ glyph: BatteryGlyph) throws -> Int { try pixels(glyph).filter { $0.alpha > 200 && $0.red > 200 && $0.green < 120 && $0.blue < 120 }.count }
    func orange(_ glyph: BatteryGlyph) throws -> Int {
        try pixels(glyph).filter { $0.alpha > 200 && $0.red > 200 && (120...200).contains($0.green) && $0.blue < 100 }.count
    }
    let glyph = { (level: Double, power: BatteryGlyph.Power, service: Bool) in BatteryGlyph(level: level, power: power, needsService: service, iconSize: 13) }

    #expect(try lit(glyph(0.2, .battery, false)) < lit(glyph(0.6, .battery, false)))
    #expect(try lit(glyph(0.6, .battery, false)) < lit(glyph(1, .battery, false)))
    #expect(try red(glyph(0.08, .battery, false)) > 0, "A low battery fills red")
    #expect(try red(glyph(0.08, .charging, false)) == 0 && red(glyph(0.08, .plugged, false)) == 0, "Not while it has power")
    #expect(try red(glyph(0.5, .battery, false)) == 0)
    #expect(try orange(glyph(0.5, .battery, true)) > 0 && orange(glyph(0.5, .battery, false)) == 0, "Only a battery that needs service has a badge")

    let plain = try pixels(glyph(1, .battery, false)).map(\.alpha)
    let charging = try pixels(glyph(1, .charging, false)).map(\.alpha)
    let plugged = try pixels(glyph(1, .plugged, false)).map(\.alpha)
    #expect(plain.count == charging.count && plain.count == plugged.count, "Power doesn't change the glyph's size")
    #expect(plain != charging && plain != plugged && charging != plugged)
    #expect(glyph(1, .battery, true).size == glyph(1, .battery, false).size)

    let fields = BatteryGlyph(level: 0.4, fields: ["state": "charging", "health": "service"], iconSize: 13)
    #expect(fields.power == .charging && fields.needsService)
    #expect(fields.accessibilityLabel == "Battery 40 percent, charging, service recommended")
    #expect(BatteryGlyph(level: 0.4, fields: ["state": "charged"], iconSize: 13).power == .plugged)
    #expect(BatteryGlyph(level: 2, fields: [:], iconSize: 13).level == 1)
}

/// A Mac mini, Mac Studio, iMac or Mac Pro has no internal battery, at most a UPS, so Battery would only show "AC".
@Test func onlyAnInternalBatteryCountsAsTheMacsBattery() {
    #expect(PowerMonitor.hasInternalBattery(in: [[kIOPSTypeKey: kIOPSInternalBatteryType]]))
    #expect(!PowerMonitor.hasInternalBattery(in: [[kIOPSTypeKey: kIOPSUPSType]]))
    #expect(!PowerMonitor.hasInternalBattery(in: []))
}

@Test func smartBatteryTelemetryPrefersBatteryPowerAndFallsBackToVoltageTimesAmperage() throws {
    // Apple Silicon `PowerTelemetryData` is preferred over V × I, and documented adapter details win over registry.
    let telemetryProps: [String: Any] = [
        "UpdateTime": NSNumber(value: 1_700_000_000),
        "Voltage": NSNumber(value: 12_800),
        "InstantAmperage": NSNumber(value: 4_000), // 51.2 W via V × I
        "PowerTelemetryData": [
            "BatteryPower": NSNumber(value: 58_400),
            "SystemPowerIn": NSNumber(value: 76_200),
            "SystemLoad": NSNumber(value: 17_800),
        ] as [String: Any],
        "AdapterDetails": ["Watts": NSNumber(value: 67)] as [String: Any],
    ]
    let charging = SmartBatteryTelemetry.parse(
        smartBattery: telemetryProps,
        adapterDetails: [kIOPSPowerAdapterWattsKey: NSNumber(value: 96)],
        onAC: true
    )
    #expect(charging.batteryWatts == 58.4)
    #expect(charging.powerIn == 76.2)
    #expect(charging.systemWatts == 17.8)
    #expect(charging.adapterWatts == 96)
    #expect(charging.updateTime == 1_700_000_000)

    // Without `PowerTelemetryData` (e.g. Intel), fall back to `Voltage × InstantAmperage` and derive system draw on battery.
    let intelProps: [String: Any] = [
        "Voltage": NSNumber(value: 11_500),
        "InstantAmperage": NSNumber(value: Int64(-1_200)),
        "AdapterDetails": ["Watts": NSNumber(value: 67)] as [String: Any],
    ]
    let discharging = SmartBatteryTelemetry.parse(smartBattery: intelProps, onAC: false)
    #expect(discharging.batteryWatts == -13.8)
    #expect(discharging.systemWatts == 13.8)
    #expect(discharging.powerIn == nil && discharging.adapterWatts == nil)

    // Tiny noise snaps to 0.0 W, and corrupt out-of-range readings are ignored.
    let quiet = SmartBatteryTelemetry.parse(smartBattery: ["PowerTelemetryData": ["BatteryPower": NSNumber(value: -30)]], onAC: true)
    #expect(quiet.batteryWatts == 0)
    let corrupt = SmartBatteryTelemetry.parse(smartBattery: ["PowerTelemetryData": ["BatteryPower": NSNumber(value: 900_000)]], onAC: true)
    #expect(corrupt.batteryWatts == nil)
}

@Test func powerRateTrackerWithholdsStaleReadingsAndRequiresTwoUpdatesForACDrain() throws {
    var tracker = PowerRateTracker()

    // Discharging on battery at update 100.
    let onBattery = SmartBatteryTelemetry(updateTime: 100, batteryWatts: -22.0, systemWatts: 22.0)
    #expect(tracker.process(onBattery, onAC: false).batteryWatts == -22.0)

    // Plugged in immediately: adapter updates via USB-PD, but registry `UpdateTime` is still 100 -> withhold stale watts.
    let staleAfterPlug = SmartBatteryTelemetry(updateTime: 100, batteryWatts: -22.0, powerIn: 0, systemWatts: 22.0, adapterWatts: 96)
    let withheld = tracker.process(staleAfterPlug, onAC: true)
    #expect(withheld.batteryWatts == nil && withheld.powerIn == nil && withheld.systemWatts == nil && withheld.acDrain == nil)
    #expect(withheld.adapterWatts == 96)

    // Once `UpdateTime` advances, fresh readings flow through.
    let freshCharge = SmartBatteryTelemetry(updateTime: 130, batteryWatts: 58.4, powerIn: 76.2, systemWatts: 17.8, adapterWatts: 96)
    let active = tracker.process(freshCharge, onAC: true)
    #expect(active.batteryWatts == 58.4 && active.powerIn == 76.2 && active.acDrain == nil)

    // One draining update on a 20 W charger does not flag `acDrain` yet.
    let weak1 = SmartBatteryTelemetry(updateTime: 160, batteryWatts: -6.4, powerIn: 19.2, systemWatts: 25.6, adapterWatts: 20)
    #expect(tracker.process(weak1, onAC: true).acDrain == nil)
    // Repeating the same `UpdateTime` still counts as one update.
    #expect(tracker.process(weak1, onAC: true).acDrain == nil)
    // Second distinct update confirms slow charger (`powerIn >= 85%` of `adapterWatts`).
    let weak2 = SmartBatteryTelemetry(updateTime: 190, batteryWatts: -6.1, powerIn: 19.0, systemWatts: 25.1, adapterWatts: 20)
    #expect(tracker.process(weak2, onAC: true).acDrain == .slow)

    // On a 96 W charger not near its ceiling, confirmed drain reports `.load` rather than `.slow`.
    let load1 = SmartBatteryTelemetry(updateTime: 220, batteryWatts: -4.2, powerIn: 45.0, systemWatts: 49.2, adapterWatts: 96)
    #expect(tracker.process(load1, onAC: true).acDrain == .load)

    // Mild flicker (-0.5 W) clears AC drain and resets the consecutive counter.
    let holdFlicker = SmartBatteryTelemetry(updateTime: 250, batteryWatts: -0.5, powerIn: 15.0, systemWatts: 15.5, adapterWatts: 96)
    #expect(tracker.process(holdFlicker, onAC: true).acDrain == nil)
    #expect(tracker.process(SmartBatteryTelemetry(updateTime: 280, batteryWatts: -2.0, powerIn: 19.0, systemWatts: 21.0, adapterWatts: 20), onAC: true).acDrain == nil)

    // Applying to `ScriptOutput` formats ASCII-signed strings in `fields` and raw numbers in `values`.
    var output = try #require(PowerMonitor.output(battery: battery([kIOPSPowerSourceStateKey: kIOPSACPowerValue])))
    PowerMonitor.apply(telemetry: SmartBatteryTelemetry(cycles: 389, capacity: 92), filtered: tracker.process(weak2, onAC: true), to: &output)
    #expect(output.fields?["batteryWatts"] == "-6.1 W")
    #expect(output.fields?["powerIn"] == "19.0 W")
    #expect(output.fields?["adapterWatts"] == "20 W")
    #expect(output.fields?["systemWatts"] == "25.1 W")
    #expect(output.fields?["acDrain"] == "slow")
    #expect(output.values?["batteryWatts"] == -6.1 && output.values?["adapterWatts"] == 20)

    // Unplugging also withholds stale positive charging watts even if `UpdateTime` moved silently beforehand.
    let silentBeforeUnplug = SmartBatteryTelemetry(updateTime: 320, batteryWatts: 42.0, systemWatts: 18.0)
    let unpluggedStale = tracker.process(silentBeforeUnplug, onAC: false)
    #expect(unpluggedStale.batteryWatts == nil && unpluggedStale.adapterWatts == nil)
    #expect(tracker.process(SmartBatteryTelemetry(updateTime: 350, batteryWatts: -14.0, systemWatts: 14.0), onAC: false).batteryWatts == -14.0)

    // Plugging in after a silent `UpdateTime` advance still withholds stale negative watts and doesn't count them toward `acDrain`.
    let silentBeforePlug = SmartBatteryTelemetry(updateTime: 380, batteryWatts: -16.0, powerIn: 0, systemWatts: 16.0, adapterWatts: 20)
    let pluggedStale = tracker.process(silentBeforePlug, onAC: true)
    #expect(pluggedStale.batteryWatts == nil && pluggedStale.acDrain == nil && pluggedStale.adapterWatts == 20)
    let postPlug1 = SmartBatteryTelemetry(updateTime: 410, batteryWatts: -5.5, powerIn: 19.0, systemWatts: 24.5, adapterWatts: 20)
    #expect(tracker.process(postPlug1, onAC: true).acDrain == nil)
    let postPlug2 = SmartBatteryTelemetry(updateTime: 440, batteryWatts: -5.8, powerIn: 19.1, systemWatts: 24.9, adapterWatts: 20)
    #expect(tracker.process(postPlug2, onAC: true).acDrain == .slow)
}

@Test func powerMonitorPreservesRateTrackingAcrossMonitorRestartsAndCacheInvalidation() throws {
    let base = Date(timeIntervalSince1970: 1_792_662_060)
    let history = BatteryHistory(clock: { base })

    // Run 1 ends on battery power before the screen locks.
    let run1 = PowerMonitor(history: history)
    history.beginRun()
    var out1 = try #require(PowerMonitor.output(battery: battery()))
    run1.process(battery: &out1, telemetry: SmartBatteryTelemetry(updateTime: 100, batteryWatts: -22.0, systemWatts: 22.0),
                 onAC: false, at: base.addingTimeInterval(-300))
    history.endRun(at: base.addingTimeInterval(-200))

    // Run 2 starts on a fresh PowerMonitor after plugging in while paused; `invalidateCache()` must not clear state.
    let run2 = PowerMonitor(history: history)
    run2.invalidateCache()
    history.beginRun()
    var out2 = try #require(PowerMonitor.output(battery: battery([kIOPSIsChargingKey: NSNumber(value: true), kIOPSPowerSourceStateKey: kIOPSACPowerValue])))
    run2.process(battery: &out2, telemetry: SmartBatteryTelemetry(updateTime: 120, batteryWatts: -22.0, powerIn: 0, systemWatts: 22.0, adapterWatts: 96),
                 onAC: true, at: base.addingTimeInterval(-100))
    #expect(out2.values?["batteryWatts"] == nil && out2.values?["adapterWatts"] == 96 && out2.fields?["acDrain"] == nil)
    #expect(history.samples(at: base).last?.watts == nil)

    // Once `UpdateTime` advances, fresh charging watts flow through and backfill the run-start sample.
    var out3 = try #require(PowerMonitor.output(battery: battery([kIOPSIsChargingKey: NSNumber(value: true), kIOPSPowerSourceStateKey: kIOPSACPowerValue])))
    run2.process(battery: &out3, telemetry: SmartBatteryTelemetry(updateTime: 150, batteryWatts: 58.4, powerIn: 76.2, systemWatts: 17.8, adapterWatts: 96),
                 onAC: true, at: base.addingTimeInterval(-60))
    #expect(out3.values?["batteryWatts"] == 58.4)
    #expect(history.samples(at: base).last?.watts == 58.4)

    // Confirm a slow charger on run 2, then verify a fresh run 3 keeps the `.slow` state on its very first read.
    let slowA = SmartBatteryTelemetry(updateTime: 180, batteryWatts: -6.0, powerIn: 19.0, systemWatts: 25.0, adapterWatts: 20)
    let slowB = SmartBatteryTelemetry(updateTime: 210, batteryWatts: -6.2, powerIn: 19.1, systemWatts: 25.3, adapterWatts: 20)
    var out4 = try #require(PowerMonitor.output(battery: battery([kIOPSPowerSourceStateKey: kIOPSACPowerValue])))
    run2.process(battery: &out4, telemetry: slowA, onAC: true, at: base.addingTimeInterval(-40))
    var out5 = try #require(PowerMonitor.output(battery: battery([kIOPSPowerSourceStateKey: kIOPSACPowerValue])))
    run2.process(battery: &out5, telemetry: slowB, onAC: true, at: base.addingTimeInterval(-20))
    #expect(out5.fields?["acDrain"] == "slow")
    history.endRun(at: base.addingTimeInterval(-10))

    let run3 = PowerMonitor(history: history)
    history.beginRun()
    var out6 = try #require(PowerMonitor.output(battery: battery([kIOPSPowerSourceStateKey: kIOPSACPowerValue])))
    run3.process(battery: &out6, telemetry: slowB, onAC: true, at: base)
    #expect(out6.fields?["acDrain"] == "slow")
    #expect(history.samples(at: base).last?.state == .weak)
}

@Test func batteryHistoryRecordsGapsKeepsOnePre24hAnchorAndPersistsSafely() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "battery-history-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = BatteryHistoryFile(configuration: dir.appending(path: "config.json"), root: dir.appending(path: "Battery"))
    let base = Date(timeIntervalSince1970: 1_792_662_060)

    let history = BatteryHistory(file: file, clock: { base })
    history.beginRun()
    history.record(percent: 0.90, state: .charged, watts: 0, at: base.addingTimeInterval(-30 * 3600))
    history.record(percent: 0.95, state: .charged, watts: 0, at: base.addingTimeInterval(-25 * 3600))
    history.record(percent: 0.80, state: .battery, watts: -12.0, at: base.addingTimeInterval(-20 * 3600))
    history.endRun(at: base.addingTimeInterval(-20 * 3600))

    // New run after a pause marks the next sample as `gap: true`.
    history.beginRun()
    history.record(percent: 0.72, state: .battery, watts: -11.5, at: base.addingTimeInterval(-10 * 3600))
    // Same state and same whole percent within 5 min doesn't append a duplicate point.
    history.record(percent: 0.72, state: .battery, watts: -13.0, at: base.addingTimeInterval(-10 * 3600 + 60))
    history.record(percent: 0.64, state: .charging, watts: 58.4, at: base)
    history.endRun(at: base)
    history.flushForTesting()

    let kept = history.samples(at: base)
    // Only the nearest pre-24h anchor (-25h) survives; -30h is pruned.
    #expect(kept.count == 4)
    #expect(kept[0].timestamp == base.addingTimeInterval(-25 * 3600).timeIntervalSince1970)
    #expect(kept[2].gap == true)
    #expect(kept[3].watts == 58.4)

    // File permissions are private (0700 dir, 0600 file), and a fresh instance reloads it while dropping future timestamps.
    let fileAttrs = try FileManager.default.attributesOfItem(atPath: file.url.path)
    #expect((fileAttrs[.posixPermissions] as? Int) == 0o600)
    let dirAttrs = try FileManager.default.attributesOfItem(atPath: file.url.deletingLastPathComponent().path)
    #expect((dirAttrs[.posixPermissions] as? Int) == 0o700)

    let reloaded = BatteryHistory(file: file, clock: { base })
    #expect(reloaded.samples(at: base) == kept)

    // Round-trip `row` and `parse(rows:)`, including 0%, 1%, and 100% edge cases and sub-second floor rounding.
    #expect(BatterySample.parse(rows: kept.map(\.row)) == kept)
    let edgePercents = [0.0, 0.01, 0.02, 0.50, 1.0].enumerated().map { index, level in
        BatterySample(timestamp: base.timeIntervalSince1970 + Double(index), percent: level, state: .battery, watts: -10.0)
    }
    #expect(BatterySample.parse(rows: edgePercents.map(\.row)) == edgePercents)
    let fractional = BatterySample(timestamp: 1_792_662_060.85, percent: 0.64, state: .charging, watts: 58.4)
    #expect(fractional.row["time"] == "1792662060")

    // Corrupt file fails open to empty, and future samples are dropped on load.
    try Data("not-json".utf8).write(to: file.url)
    #expect(BatteryHistory(file: file, clock: { base }).samples(at: base).isEmpty)

    try file.save([BatterySample(timestamp: base.addingTimeInterval(-600).timeIntervalSince1970, percent: 0.5, state: .battery),
                   BatterySample(timestamp: base.addingTimeInterval(3600).timeIntervalSince1970, percent: 0.9, state: .charging)])
    let filtered = BatteryHistory(file: file, clock: { base }).samples(at: base)
    #expect(filtered.count == 1 && filtered[0].percent == 0.5)
}

@Test func batteryHistoryStampsClosingSampleOnEndRunAndPreservesGenuinePercentagePoints() {
    let base = Date(timeIntervalSince1970: 1_792_662_060)
    let history = BatteryHistory(clock: { base })

    // Three idle hours on AC followed by a 10-second screen lock: closing sample keeps the 3h plateau solid,
    // and the 10-second pause is under the dashed-gap threshold.
    history.beginRun()
    history.record(percent: 1.0, state: .charged, watts: 0, at: base.addingTimeInterval(-5 * 3600))
    history.endRun(at: base.addingTimeInterval(-2 * 3600))
    history.beginRun()
    history.record(percent: 1.0, state: .charged, watts: 0, at: base.addingTimeInterval(-2 * 3600 + 10))
    // A 30-minute real pause after that is cleanly bounded by its closing sample and resume sample.
    history.endRun(at: base.addingTimeInterval(-3600))
    history.beginRun()
    history.record(percent: 0.96, state: .battery, watts: -12.0, at: base.addingTimeInterval(-1800))

    let afterGaps = history.samples(at: base)
    #expect(afterGaps.count == 5)
    #expect(afterGaps[1].timestamp == base.addingTimeInterval(-2 * 3600).timeIntervalSince1970)
    #expect(afterGaps[1].gap == false)
    #expect(afterGaps[2].gap == true && afterGaps[2].timestamp - afterGaps[1].timestamp == 10)
    #expect(afterGaps[3].gap == false && afterGaps[3].timestamp == base.addingTimeInterval(-3600).timeIntervalSince1970)
    #expect(afterGaps[4].gap == true && afterGaps[4].timestamp - afterGaps[3].timestamp == 1800)

    // A quick state change (< 5s) after a percentage drop appends rather than overwriting the percentage sample,
    // while a subsequent pure state flip (< 5s) replaces only the prior state-change sample.
    history.record(percent: 0.95, state: .battery, watts: -12.0, at: base.addingTimeInterval(-60))
    history.record(percent: 0.95, state: .charged, watts: nil, at: base.addingTimeInterval(-58))
    history.record(percent: 0.95, state: .charging, watts: 42.0, at: base.addingTimeInterval(-57))

    let tail = Array(history.samples(at: base).suffix(2))
    #expect(tail[0].timestamp == base.addingTimeInterval(-60).timeIntervalSince1970 && tail[0].state == .battery)
    #expect(tail[1].timestamp == base.addingTimeInterval(-57).timeIntervalSince1970 && tail[1].state == .charging)
}

@Test func batteryHistoryRunLastsUntilItsLastMonitorStops() {
    let base = Date(timeIntervalSince1970: 1_792_662_060)
    let history = BatteryHistory(clock: { base })

    history.beginRun()
    history.record(percent: 1.0, state: .charged, watts: 0, at: base.addingTimeInterval(-4 * 3600))
    // A second battery provider starts while the first one still listens, then stops before it.
    history.beginRun()
    history.record(percent: 0.99, state: .battery, watts: -12.0, at: base.addingTimeInterval(-3 * 3600))
    history.endRun(at: base.addingTimeInterval(-2 * 3600))
    history.endRun(at: base.addingTimeInterval(-3600))

    let samples = history.samples(at: base)
    #expect(samples.map(\.gap) == [false, false, false])
    #expect(samples.last?.timestamp == base.addingTimeInterval(-3600).timeIntervalSince1970)

    // The next monitor starts a new run, as nothing recorded in between.
    history.beginRun()
    history.record(percent: 0.90, state: .battery, watts: -12.0, at: base)
    #expect(history.samples(at: base).last?.gap == true)
}

@Test func batteryHistoryIgnoresAReadingThatFinishesAfterItsMonitorStopped() {
    let base = Date(timeIntervalSince1970: 1_792_662_060)
    let history = BatteryHistory(clock: { base })

    history.beginRun()
    history.record(percent: 0.80, state: .battery, watts: -12.0, at: base.addingTimeInterval(-3 * 3600))
    history.endRun(at: base.addingTimeInterval(-2 * 3600))
    // A background read that was under way when the Mac went to sleep ends as it wakes.
    history.record(percent: 0.80, state: .battery, watts: -12.0, at: base.addingTimeInterval(-3601))
    history.beginRun()
    history.record(percent: 0.78, state: .battery, watts: -12.0, at: base.addingTimeInterval(-3600))

    let samples = history.samples(at: base)
    #expect(samples.map(\.gap) == [false, false, true])
    #expect(samples[1].timestamp == base.addingTimeInterval(-2 * 3600).timeIntervalSince1970)
}

@Test func batteryHistoryRetriesAFailedSaveWithTheNextReading() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "battery-retry-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let root = dir.appending(path: "Battery")
    let file = BatteryHistoryFile(configuration: dir.appending(path: "config.json"), root: root)
    let base = Date(timeIntervalSince1970: 1_792_662_060)
    let history = BatteryHistory(file: file, clock: { base })

    // A file where the folder belongs makes every save fail.
    try Data().write(to: root)
    history.beginRun()
    history.record(percent: 0.70, state: .battery, watts: -12.0, at: base.addingTimeInterval(-120))
    history.flushForTesting()
    try FileManager.default.removeItem(at: root)

    // The retry doesn't wait for a reading that adds a sample.
    history.record(percent: 0.70, state: .battery, watts: -12.0, at: base.addingTimeInterval(-60))
    history.flushForTesting()
    #expect(try file.load().map(\.percent) == [0.70])
}

@Test @MainActor func batteryHistorySavesStateChangesImmediatelyAndWaitsInFinishSaving() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "battery-quit-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = BatteryHistoryFile(configuration: dir.appending(path: "config.json"), root: dir.appending(path: "Battery"))
    let nowBox = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_792_662_060))
    let history = BatteryHistory(file: file, clock: { nowBox.withLock { $0 } })

    // Idle history has nothing to wait for on quit.
    #expect(history.finishSaving(done: {}) == false)

    let t0 = Date(timeIntervalSince1970: 1_792_662_060)
    nowBox.withLock { $0 = t0 }
    history.beginRun()
    history.record(percent: 0.70, state: .battery, watts: -12.0, at: t0)
    history.flushForTesting()
    #expect(try file.load().count == 1)

    // Same-state percentage drop inside the 5-minute save interval stays buffered in memory.
    history.record(percent: 0.69, state: .battery, watts: -12.0, at: t0.addingTimeInterval(60))
    history.flushForTesting()
    #expect(try file.load().count == 1)

    // A state change bypasses the 5-minute throttle and saves right away.
    history.record(percent: 0.69, state: .charging, watts: 48.0, at: t0.addingTimeInterval(90))
    history.flushForTesting()
    #expect(try file.load().count == 3)
    #expect(try file.load().last?.state == .charging)

    // Buffered changes plus the closing sample at quit are already on disk when `finishSaving` calls `done`.
    history.record(percent: 0.70, state: .charging, watts: 52.0, at: t0.addingTimeInterval(150))
    nowBox.withLock { $0 = t0.addingTimeInterval(210) }
    var finished = false
    let waited = history.finishSaving { finished = true }
    if waited { try await awaitCondition { finished } }
    let onDisk = try file.load()
    #expect(onDisk.count == 5)
    #expect(onDisk.last?.timestamp == t0.addingTimeInterval(210).timeIntervalSince1970)
    #expect(onDisk.last?.percent == 0.70 && onDisk.last?.state == .charging)
}

@Test @MainActor func batteryDetailsFormattingPlottedSamplesAndRateColumnVisibility() {
    #expect(BatteryDetails.displaySignedWatts(58.4) == "+58.4 W")
    #expect(BatteryDetails.displaySignedWatts(-12.8) == "−12.8 W")
    #expect(BatteryDetails.displaySignedWatts(-0.02) == "0.0 W")
    #expect(BatteryDetails.formatDuration(38) == "38m")
    #expect(BatteryDetails.formatDuration(120) == "2h")
    #expect(BatteryDetails.formatDuration(260) == "4h 20m")

    // Extended `Now` point uses live `currentWatts`, not the older sample's watts.
    let now: TimeInterval = 1_792_662_060
    let older = BatterySample(timestamp: now - 180, percent: 0.64, state: .charging, watts: 58.4)
    let extended = BatteryDetails.plottedSamples(from: [older], now: now, currentPercent: 0.64,
                                                 currentKind: .charging, currentWatts: 20.0)
    #expect(extended.count == 2 && extended[1].timestamp == now && extended[1].watts == 20.0)
    let withheldNow = BatteryDetails.plottedSamples(from: [older], now: now, currentPercent: 0.64,
                                                    currentKind: .charging, currentWatts: nil)
    #expect(withheldNow.count == 2 && withheldNow[1].watts == nil)
    let single = BatteryDetails.plottedSamples(from: [], now: now, currentPercent: 0.80,
                                               currentKind: .battery, currentWatts: -12.0)
    #expect(single.count == 1 && single[0].watts == -12.0)

    // Adapter rating stays visible while stale watts are withheld on AC, whereas battery hides an orphan "Discharge".
    let appearance = WidgetAppearance(WidgetStyle(), defaults: WidgetStyle())
    func details(fields: [String: String], values: [String: Double]) -> BatteryDetails {
        BatteryDetails(fields: fields,
                       context: BlockContext(values: values, open: { _ in }, runAction: { _, _ in }),
                       appearance: appearance)
    }

    let acWithheld = details(fields: ["state": "charging", "present": "true", "percent": "64"],
                             values: ["percent": 0.64, "adapterWatts": 96])
    #expect(acWithheld.showsRateColumn && acWithheld.rateSubtitle == "96 W adapter")

    let batteryWithheld = details(fields: ["state": "battery", "present": "true", "percent": "64"],
                                  values: ["percent": 0.64])
    #expect(!batteryWithheld.showsRateColumn && batteryWithheld.rateSubtitle == nil)

    let batteryLive = details(fields: ["state": "battery", "present": "true", "percent": "64"],
                              values: ["percent": 0.64, "batteryWatts": -12.8])
    #expect(batteryLive.showsRateColumn && batteryLive.rateSubtitle == "Discharge")
}

private final class DetailedBatteryFakeMonitor: ChangeMonitor, @unchecked Sendable {
    var readsOffMainActor: Bool { true }
    private let lock = OSAllocatedUnfairLock(initialState: (detailed: false, starts: 0, reads: 0, watts: -10.0, percent: 0.80,
                                                            changed: nil as (@Sendable () -> Void)?))

    var starts: Int { lock.withLock { $0.starts } }
    var reads: Int { lock.withLock { $0.reads } }

    func setDetailedReads(_ needed: Bool) -> Bool {
        lock.withLock { state in
            defer { state.detailed = needed }
            return needed && !state.detailed
        }
    }

    func read() throws -> ScriptOutput {
        lock.withLock { state in
            state.reads += 1
            var output = ScriptOutput(text: "\(Int((state.percent * 100).rounded()))%", value: state.percent,
                                      fields: ["percent": "\(Int((state.percent * 100).rounded()))", "state": "battery", "present": "true",
                                               "batteryWatts": PowerMonitor.formatSignedWatts(state.watts)],
                                      values: ["percent": state.percent, "batteryWatts": state.watts])
            if state.detailed {
                output.lists = ["history": [["time": "1792662060", "percent": "80", "state": "battery"]]]
            }
            return output
        }
    }

    func start(changed: @escaping @Sendable () -> Void) throws {
        lock.withLock { state in
            state.starts += 1
            state.changed = changed
        }
    }

    func stop() {
        lock.withLock { $0.changed = nil }
    }

    func emit(percent: Double, watts: Double) {
        let changed = lock.withLock { state -> (@Sendable () -> Void)? in
            state.percent = percent
            state.watts = watts
            return state.changed
        }
        changed?()
    }
}

@Test @MainActor func pushSourceSetDetailedReadsRefreshesInPlaceAndNativePushSamplesDistinctValuesOnly() async throws {
    let monitor = DetailedBatteryFakeMonitor()
    let registry = DataSourceRegistry(types: [
        DataSourceType(name: "battery", isNative: true, symbol: "battery.100percent", settings: [], continuous: true) { _, _ in
            PushSource(monitor: monitor)
        }
    ])
    let provider = try ConfigurationValue.object(["type": .string("battery")]).decoded(ProviderConfiguration.self)
    let script = ScriptWidget()
    defer { script.stop() }
    script.setDetailedReads(false)
    script.start(provider: provider, registry: registry)

    try await awaitCondition { script.output.fields?["batteryWatts"] == "-10.0 W" }
    #expect(script.output.lists?["history"] == nil)
    #expect(script.samples == [0.80])
    #expect(monitor.starts == 1)

    // Watt fluctuations at the same charge % update fields without flooding `samples`.
    monitor.emit(percent: 0.80, watts: -14.2)
    try await awaitCondition { script.output.fields?["batteryWatts"] == "-14.2 W" }
    #expect(script.samples == [0.80])

    // Changing charge % appends a graph sample as usual.
    monitor.emit(percent: 0.79, watts: -14.2)
    try await awaitCondition { script.samples == [0.80, 0.79] }

    // Opening details refreshes in place without restarting the monitor, and repeated `true` calls don't re-read.
    let readsBefore = monitor.reads
    script.setDetailedReads(true)
    try await awaitCondition { script.output.lists?["history"]?.count == 1 }
    #expect(monitor.starts == 1)
    let readsAfterOpen = monitor.reads
    #expect(readsAfterOpen == readsBefore + 1)
    script.setDetailedReads(true)
    #expect(monitor.reads == readsAfterOpen)
}
