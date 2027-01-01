import Testing
@testable import StableBar

private let customModes = """
Battery Power:
 powermode 0
 sleep 1
AC Power:
 powermode 2
 sleep 10
"""

@Test func energyModeReadsAndChangesOnlyTheActivePowerSource() throws {
    let adapter = try #require(EnergyModeSettings.parse(custom: customModes, capabilities: """
    Capabilities for AC Power:
     sleep
     lowpowermode
     highpowermode
    """))
    #expect(adapter.selected == .highPower)
    #expect(adapter.supported == [.lowPower, .automatic, .highPower])
    #expect(adapter.command(selecting: .automatic) == "/usr/bin/pmset -c powermode 0")
    let battery = try #require(EnergyModeSettings.parse(custom: customModes, capabilities: """
    Capabilities for Battery Power:
     sleep
     lowpowermode
     highpowermode
    """))
    #expect(battery.selected == .automatic)
    #expect(battery.command(selecting: .lowPower) == "/usr/bin/pmset -b powermode 1")
}

@Test func energyModeHidesUnsupportedModesAndSupportsOlderLowPowerSettings() throws {
    let settings = try #require(EnergyModeSettings.parse(custom: """
    Battery Power:
     lowpowermode 1
    AC Power:
     lowpowermode 0
    """, capabilities: """
    Capabilities for Battery Power:
     lowpowermode
    """))
    #expect(settings.supported == [.lowPower, .automatic])
    #expect(settings.selected == .lowPower)
    #expect(settings.command(selecting: .automatic) == "/usr/bin/pmset -b lowpowermode 0")
    #expect(settings.command(selecting: .highPower) == nil)
    #expect(EnergyModeSettings.parse(custom: customModes, capabilities: "Capabilities for AC Power:\nsleep") == nil)
    #expect(EnergyModeSettings.parse(custom: "Battery Power:\npowermode 99", capabilities: "Capabilities for Battery Power:\nlowpowermode") == nil)
}

@Test func energyModeSelectionWaitsForApprovalAndKeepsTheActualModeOnCancellation() throws {
    let settings = try #require(EnergyModeSettings.parse(custom: customModes, capabilities: """
    Capabilities for Battery Power:
     lowpowermode
     highpowermode
    """))
    var selection = EnergyModeSelection()
    #expect(selection.handle(.loaded(settings)).isEmpty)
    #expect(selection.handle(.selected(.automatic)).isEmpty)
    #expect(selection.handle(.selected(.highPower)) == [.apply(settings, .highPower)])
    #expect(selection.isChanging)
    #expect(selection.settings?.selected == .automatic)
    #expect(selection.handle(.selected(.lowPower)).isEmpty)
    #expect(selection.handle(.loaded(nil)).isEmpty)
    #expect(selection.settings == settings)
    #expect(selection.handle(.cancelled).isEmpty)
    #expect(!selection.isChanging)
    #expect(selection.settings == settings)

    #expect(selection.handle(.selected(.lowPower)) == [.apply(settings, .lowPower)])
    let changed = EnergyModeSettings(source: .battery, setting: .powerMode, selected: .lowPower, supported: settings.supported)
    #expect(selection.handle(.applied(changed)).isEmpty)
    #expect(selection.settings == changed)
    #expect(!selection.isChanging)
}

@MainActor @Test func energyModeApprovalKeepsTheBatteryPopupOpen() {
    #expect(AppWatcher.permissionPrompts.contains("com.apple.SecurityAgent"))
}
