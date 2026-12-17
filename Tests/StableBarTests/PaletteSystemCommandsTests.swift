import AppKit
@testable import StableBar
import Testing

// MARK: Settings panes

@Test func settingsPanesAreTheExtensionsTheURLOpensOnEveryMac() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "settings-panes-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    func add(_ name: String, point: String = "com.apple.Settings.extension.ui", settings: [String: Any]) throws {
        let contents = root.appending(path: "\(name).appex/Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.example.\(name)", "CFBundleDisplayName": name, "CFBundlePackageType": "XPC!",
            "EXAppExtensionAttributes": ["EXExtensionPointIdentifier": point, "SettingsExtensionAttributes": settings],
        ]
        try (info as NSDictionary).write(to: contents.appending(path: "Info.plist"))
    }
    try add("Sound", settings: ["allowsXAppleSystemPreferencesURLScheme": true])
    try add("Displays", settings: ["allowsXAppleSystemPreferencesURLScheme": true])
    try add("Home", settings: [:])
    try add("Mouse", settings: ["allowsXAppleSystemPreferencesURLScheme": true, "providesAvailabilityCheck": true])
    try add("Widget", point: "com.apple.widgetkit-extension", settings: ["allowsXAppleSystemPreferencesURLScheme": true])
    try add("PowerPreferences", settings: [
        "allowsXAppleSystemPreferencesURLScheme": true,
        "representations": [["sidebar-name": "Energy"], ["sidebar-name": "Battery"]],
    ])

    #expect(PaletteSystemCommands.panes(in: root) == [
        SettingsPane(id: "com.example.PowerPreferences", title: "Battery", otherNames: ["Energy"]),
        SettingsPane(id: "com.example.Displays", title: "Displays", otherNames: []),
        SettingsPane(id: "com.example.Sound", title: "Sound", otherNames: []),
    ])
}

// MARK: Window geometry

private let screen = CGRect(x: 0, y: 25, width: 1500, height: 900)

@Test func arrangementsSplitTheVisibleFrameInThirds() {
    let window = CGRect(x: 100, y: 100, width: 800, height: 600)
    #expect(WindowArrangement.leftThird.frame(for: window, in: screen) == CGRect(x: 0, y: 25, width: 500, height: 900))
    #expect(WindowArrangement.centerThird.frame(for: window, in: screen) == CGRect(x: 500, y: 25, width: 500, height: 900))
    #expect(WindowArrangement.rightThird.frame(for: window, in: screen) == CGRect(x: 1000, y: 25, width: 500, height: 900))
    #expect(WindowArrangement.leftTwoThirds.frame(for: window, in: screen) == CGRect(x: 0, y: 25, width: 1000, height: 900))
    #expect(WindowArrangement.rightTwoThirds.frame(for: window, in: screen) == CGRect(x: 500, y: 25, width: 1000, height: 900))
    #expect(WindowArrangement.center.frame(for: window, in: screen) == CGRect(x: 350, y: 175, width: 800, height: 600))
    #expect(WindowArrangement.almostMaximize.frame(for: window, in: screen) == CGRect(x: 75, y: 70, width: 1350, height: 810))
}

@Test func theNextDisplayKeepsTheWindowsPlaceAndSizeRelativeToTheScreen() {
    let left = CGRect(x: 0, y: 25, width: 1000, height: 800)
    let right = CGRect(x: 1000, y: 0, width: 2000, height: 1200)
    let window = CGRect(x: 100, y: 225, width: 500, height: 400)
    #expect(PaletteWindowCommands.nextDisplayFrame(window, screens: [left, right]) == CGRect(x: 1200, y: 300, width: 1000, height: 600))
    // A window mostly on the last screen goes to the first.
    #expect(PaletteWindowCommands.nextDisplayFrame(CGRect(x: 900, y: 0, width: 600, height: 400), screens: [left, right])
        == CGRect(x: -50, y: 25, width: 300, height: 267))
}

@Test func aTypedSizeReadsWithOrWithoutSpacesAndEitherCross() {
    #expect(PaletteWindowCommands.typedSize("1280x800") == CGSize(width: 1280, height: 800))
    #expect(PaletteWindowCommands.typedSize(" 1280 x 800 ") == CGSize(width: 1280, height: 800))
    #expect(PaletteWindowCommands.typedSize("1280×800") == CGSize(width: 1280, height: 800))
    #expect(PaletteWindowCommands.typedSize("1280") == nil)
    #expect(PaletteWindowCommands.typedSize("0x800") == nil)
    #expect(PaletteWindowCommands.typedSize("wide") == nil)
}

@Test func aResizedWindowKeepsItsCornerUnlessItWouldLeaveTheScreen() {
    let window = CGRect(x: 100, y: 100, width: 400, height: 300)
    #expect(PaletteWindowCommands.resized(window, to: CGSize(width: 800, height: 600), within: screen)
        == CGRect(x: 100, y: 100, width: 800, height: 600))
    #expect(PaletteWindowCommands.resized(CGRect(x: 1200, y: 600, width: 200, height: 200), to: CGSize(width: 800, height: 600), within: screen)
        == CGRect(x: 700, y: 325, width: 800, height: 600))
    #expect(PaletteWindowCommands.resized(window, to: CGSize(width: 4000, height: 3000), within: screen) == screen)
}

// MARK: Window layouts

@Test func aSavedWindowFindsItsWindowByTitleThenByOrder() {
    #expect(PaletteWindowCommands.matches(["Inbox", "Draft", "Notes"], to: ["Notes", "Other", "Inbox"]) == [2, 1, 0])
    #expect(PaletteWindowCommands.matches(["A", "B", "C"], to: ["B"]) == [nil, 0, nil])
    #expect(PaletteWindowCommands.matches(["A", "A"], to: ["X", "A"]) == [1, 0])
}
