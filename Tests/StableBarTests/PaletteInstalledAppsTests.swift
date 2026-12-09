import AppKit
@testable import StableBar
import Testing

// MARK: Installed apps

/// A folder of fake apps, each an `.app` folder with only an Info.plist.
private struct AppFolder {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "palette-apps-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    @discardableResult
    func add(_ path: String, bundleID: String?, info: [String: Any] = [:]) throws -> URL {
        let app = root.appending(path: path)
        let contents = app.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        var plist = info
        if let bundleID { plist["CFBundleIdentifier"] = bundleID }
        try (plist as NSDictionary).write(to: contents.appending(path: "Info.plist"))
        return app
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

@Test func theScanFindsAppsAtTheTopAndOneFolderDownOnly() throws {
    let folder = try AppFolder(), other = try AppFolder()
    defer { folder.remove(); other.remove() }
    try folder.add("Notes.app", bundleID: "com.example.notes")
    try folder.add("Utilities/Console.app", bundleID: "com.example.console")
    try folder.add("Vendor/Deep/Buried.app", bundleID: "com.example.buried")
    try folder.add("Notes.app/Contents/Helpers/Helper.app", bundleID: "com.example.helper")
    try folder.add(".Secret.app", bundleID: "com.example.secret")
    try folder.add("Agent.app", bundleID: "com.example.agent", info: ["LSBackgroundOnly": true])
    try folder.add("LegacyAgent.app", bundleID: "com.example.legacyagent", info: ["LSBackgroundOnly": "1"])
    try folder.add("Menu Bar Tool.app", bundleID: "com.example.menubar", info: ["LSUIElement": true])
    try folder.add("StableBar.app", bundleID: "com.example.stablebar")
    try folder.add("Plain.app", bundleID: nil)
    try other.add("Notes Copy.app", bundleID: "com.example.notes")
    try other.add("Atlas.app", bundleID: "com.example.atlas")

    let apps = InstalledApps.scan([folder.root, other.root], excluding: "com.example.stablebar")
    #expect(apps.map(\.name) == ["Atlas", "Console", "Menu Bar Tool", "Notes", "Plain"])
    #expect(apps.first { $0.name == "Notes" }?.url == folder.root.appending(path: "Notes.app").standardizedFileURL)
}

@Test func anAppIsFoundByItsOtherNamesAndKeepsItsIDWhileRunningOrNot() throws {
    let folder = try AppFolder()
    defer { folder.remove() }
    let url = try folder.add("Visual Studio Code.app", bundleID: "com.microsoft.VSCode",
                             info: ["CFBundleName": "Code", "CFBundleDisplayName": "Code"])
    let plain = try folder.add("Tool.app", bundleID: nil)
    let app = try #require(InstalledApp.read(url))
    #expect(app.name == "Visual Studio Code")
    #expect(app.otherNames == ["Code"])
    #expect(app.commandID == "app:com.microsoft.VSCode")
    let plainApp = try #require(InstalledApp.read(plain))
    #expect(plainApp.commandID == "app:\(plain.standardizedFileURL.path)")
    #expect(InstalledApp.commandID(bundleID: nil, url: plain, pid: 42) == plainApp.commandID)
    #expect(InstalledApp.commandID(bundleID: nil, url: nil, pid: 42) == "app:42")
    #expect(InstalledApp.read(folder.root.appending(path: "Missing.app")) == nil)
}

@MainActor @Test func theCatalogReadsTheFoldersAgainOnlyOnceTheyChange() async throws {
    let folder = try AppFolder()
    defer { folder.remove() }
    try folder.add("First.app", bundleID: "com.example.first")
    let catalog = InstalledApps(folders: [folder.root], excluded: nil)
    #expect(await catalog.refresh())
    #expect(catalog.apps.map(\.name) == ["First"])
    #expect(await catalog.refresh() == false)

    try folder.add("Utilities/Second.app", bundleID: "com.example.second")
    #expect(await catalog.refresh())
    #expect(catalog.apps.map(\.name) == ["First", "Second"])

    try FileManager.default.removeItem(at: folder.root.appending(path: "First.app"))
    #expect(await catalog.refresh())
    #expect(catalog.apps.map(\.name) == ["Second"])
}

private func installed(_ name: String, _ bundleID: String?, path: String? = nil) -> InstalledApp {
    InstalledApp(url: URL(filePath: path ?? "/Applications/\(name).app"), bundleID: bundleID, name: name, otherNames: [])
}

@Test func anInstalledAppThatRunsOrIsDockedIsListedOnlyThere() {
    let apps = [installed("Mail", "com.apple.mail"), installed("Notes", "com.apple.Notes"), installed("Tool", nil),
                installed("Script", nil, path: "/Users/me/Applications/Script.app"), installed("Maps", "com.apple.Maps"),
                installed("Docked", "com.example.docked")]
    let left = PaletteSources.notRunning(apps, running: [(bundleID: "com.apple.mail", url: nil),
                                                         (bundleID: nil, url: URL(filePath: "/Applications/Utilities/../Tool.app"))],
                                         docked: ["com.example.docked"],
                                         dockedURLs: [URL(filePath: "/Users/me/Applications/Script.app")])
    #expect(left.map(\.name) == ["Notes", "Maps"])
}

@MainActor @Test func anAppThatIsntRunningOpensAndIsListedOnlyWhenSearched() throws {
    let app = InstalledApp(url: URL(filePath: "/Applications/Système.app"), bundleID: "com.example.systeme", name: "Système",
                           otherNames: ["System"])
    var opened: [InstalledApp] = []
    let entries = PaletteSources.installedApps([app]) { opened.append($0) }
    let command = try #require(entries.first?.command)
    #expect(command.id == "app:com.example.systeme")
    #expect(command.kind == .app && command.action == "Open" && command.subtitle == "Open app")
    #expect(command.appIcon == "/Applications/Système.app")
    entries[0].run()
    #expect(opened == [app])

    let running = PaletteCommand(id: "app:com.example.running", title: "Runner", kind: .app)
    #expect(PaletteRanking.rank([running, command], query: "", recents: [], limit: 10).map(\.command.id) == [running.id])
    #expect(PaletteRanking.rank([running, command], query: "", recents: [command.id], limit: 10).map(\.command.id)
            == [command.id, running.id])
    #expect(PaletteRanking.rank([running, command], query: "syst", recents: [], limit: 10).map(\.command.id) == [command.id])
    #expect(PaletteRanking.rank([running, command], query: "systeme", recents: [], limit: 10).first?.titleMatches == Array(0..<7))
}

@MainActor @Test func anAppThatCantOpenSaysWhyOnScreen() async throws {
    let missing = InstalledApp(url: FileManager.default.temporaryDirectory.appending(path: "Missing-\(UUID().uuidString).app"),
                               bundleID: nil, name: "Missing", otherNames: [])
    let report: (title: String, detail: String) = await withCheckedContinuation { continuation in
        PaletteSources.openApp(missing) { continuation.resume(returning: ($0, $1)) }
    }
    #expect(report.title == "Couldn’t open Missing")
    #expect(!report.detail.isEmpty)
}

@MainActor @Test func appIconsLoadByPathToo() throws {
    let folder = try AppFolder()
    defer { folder.remove() }
    let url = try folder.add("Iconic.app", bundleID: "com.example.not-registered-\(UUID().uuidString)")
    let icons = WorkspaceAppIcons()
    let icon = icons.image(for: url.path, size: NSSize(width: 24, height: 24))
    #expect(icon != nil)
    #expect(icons.image(for: url.path, size: NSSize(width: 24, height: 24)) === icon)
    #expect(icons.image(for: folder.root.appending(path: "Gone.app").path) == nil)
}

// MARK: Matching and moving

@Test func aQueryIgnoresAccentsEitherWay() throws {
    #expect(try #require(FuzzyMatcher.match("cafe", in: "Café")).indices == [0, 1, 2, 3])
    #expect(FuzzyMatcher.match("café", in: "Cafe Menu") != nil)
    #expect(FuzzyMatcher.match("einstellungen", in: "Systemeinstellungen") != nil)
    #expect(FuzzyMatcher.match("uber", in: "Über StableBar") != nil)
    #expect(FuzzyMatcher.match("cafx", in: "Café") == nil)
}

@Test func returnSaysWhatItDoesToEachKindOfCommand() {
    #expect(PaletteCommand(id: "a", title: "Mail", kind: .app).action == "Switch")
    #expect(PaletteCommand(id: "w", title: "Inbox", kind: .window).action == "Switch")
    #expect(PaletteCommand(id: "p", title: "Open Clock", kind: .popup).action == "Open")
    #expect(PaletteCommand(id: "m", title: "Export…", kind: .menu).action == "Run")
    var docked = PaletteCommand(id: "d", title: "Notes", kind: .dockedApp)
    docked.verb = "Tuck"
    #expect(docked.action == "Tuck")
}

@Test func pagingStopsAtEitherEndOfTheList() {
    var machine = CommandPaletteStateMachine()
    _ = machine.handle(.open(.everything))
    _ = machine.handle(.commandsLoaded((0..<12).map { PaletteCommand(id: "\($0)", title: "Item \($0)", kind: .menu) }, finished: true))
    #expect(machine.selection == 0)
    _ = machine.handle(.page(5))
    #expect(machine.selection == 5)
    _ = machine.handle(.page(5))
    _ = machine.handle(.page(5))
    #expect(machine.selection == 11)
    _ = machine.handle(.page(-5))
    #expect(machine.selection == 6)
    _ = machine.handle(.page(.min))
    #expect(machine.selection == 0)
    _ = machine.handle(.page(-5))
    #expect(machine.selection == 0)
    _ = machine.handle(.page(.max))
    #expect(machine.selection == 11)
}

@Test func pagingWithNothingSelectedStartsAtTheEndItMovesFrom() {
    let items = [PaletteCommand(id: "b", title: "B", kind: .menu),
                 PaletteCommand(id: "c", title: "C", kind: .menu),
                 PaletteCommand(id: "d", title: "D", kind: .menu)]
    func unselected() -> CommandPaletteStateMachine {
        var machine = CommandPaletteStateMachine()
        _ = machine.handle(.open(.everything))
        _ = machine.handle(.commandsLoaded([PaletteCommand(id: "a", title: "A", kind: .menu)], finished: false))
        _ = machine.handle(.commandsLoaded(items, finished: true))
        return machine
    }
    var empty = CommandPaletteStateMachine()
    _ = empty.handle(.open(.everything))
    #expect(empty.handle(.page(5)).isEmpty && empty.selection == nil)

    var down = unselected()
    #expect(down.selection == nil)
    _ = down.handle(.page(5))
    #expect(down.selection == 0)

    var up = unselected()
    _ = up.handle(.page(-5))
    #expect(up.selection == 2)

    var home = unselected()
    _ = home.handle(.page(.min))
    #expect(home.selection == 0)

    var end = unselected()
    _ = end.handle(.page(.max))
    #expect(end.selection == 2)
}

@MainActor @Test func aPageKeepsARowOfTheLastInView() {
    #expect(CommandPalette.pageRows == 5)
}

@Test func quittingIsListedOnlyOnceSomethingIsTyped() {
    var quit = PaletteCommand(id: "stablebar:quit", title: "Quit StableBar", kind: .stableBar)
    quit.listedBeforeTyping = .never
    let settings = PaletteCommand(id: "stablebar:settings", title: "StableBar Settings", kind: .stableBar)
    #expect(PaletteRanking.rank([quit, settings], query: "", recents: [quit.id], limit: 10).map(\.command.id) == [settings.id])
    #expect(PaletteRanking.rank([quit, settings], query: "quit", recents: [], limit: 10).map(\.command.id) == [quit.id])
}
