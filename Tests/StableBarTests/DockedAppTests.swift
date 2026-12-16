import CoreGraphics
import Foundation
@testable import StableBar
import Testing

private let notes = DockedAppSettings(app: "com.apple.Notes")
private let here = DockedAppPlacement(display: 1, frame: CGRect(x: 100, y: 200, width: 900, height: 600))
private let there = DockedAppPlacement(display: 2, frame: CGRect(x: 2_000, y: 200, width: 900, height: 600))

private func revealed(_ settings: DockedAppSettings = notes) -> DockedAppStateMachine {
    var machine = DockedAppStateMachine(settings: settings)
    _ = machine.handle(.toggle(here))
    _ = machine.handle(.revealFinished(succeeded: true))
    return machine
}

@Test func aClickSlidesTheAppOutAndAnotherTucksItAway() {
    var machine = DockedAppStateMachine(settings: notes)
    #expect(machine.handle(.toggle(here)) == [.reveal(here)])
    #expect(machine.mode == .revealing(here))
    #expect(machine.isOut)
    #expect(machine.handle(.revealFinished(succeeded: true)).isEmpty)
    #expect(machine.mode == .revealed(here))
    #expect(machine.handle(.toggle(here)) == [.tuck(notes, immediate: false)])
    #expect(machine.mode == .tucking(notes))
    #expect(!machine.isOut)
    #expect(machine.handle(.tuckFinished).isEmpty)
    #expect(machine.mode == .tucked)
}

@Test func aClickWhileItSlidesOutTucksItAndOneWhileItTucksSlidesItOut() {
    var machine = DockedAppStateMachine(settings: notes)
    _ = machine.handle(.toggle(here))
    #expect(machine.handle(.toggle(here)) == [.tuck(notes, immediate: false)])
    #expect(machine.handle(.revealFinished(succeeded: true)).isEmpty)
    #expect(machine.mode == .tucking(notes))
    #expect(machine.handle(.toggle(here)) == [.reveal(here)])
}

@Test func aRevealThatFailsLeavesTheAppTucked() {
    var machine = DockedAppStateMachine(settings: notes)
    _ = machine.handle(.reveal(here))
    #expect(machine.handle(.revealFinished(succeeded: false)).isEmpty)
    #expect(machine.mode == .tucked)
}

@Test func revealingAgainMovesTheWindowOnlyWhenItGoesElsewhere() {
    var machine = revealed()
    #expect(machine.handle(.reveal(here)).isEmpty)
    #expect(machine.handle(.reveal(there)) == [.reveal(there)])
    #expect(machine.handle(.reveal(here)).isEmpty)
    #expect(machine.mode == .revealing(there))
}

@Test func anAppOutThatTucksGivesWayToTheNextDockedAppComingOutOverIt() {
    var machine = DockedAppStateMachine(settings: notes)
    #expect(!machine.givesWay(to: here))
    _ = machine.handle(.toggle(here))
    #expect(!machine.givesWay(to: here))
    _ = machine.handle(.revealFinished(succeeded: true))
    #expect(machine.givesWay(to: here))
    #expect(!machine.givesWay(to: there))
    let aside = DockedAppPlacement(display: 1, frame: CGRect(x: 1_100, y: 200, width: 400, height: 600))
    #expect(!machine.givesWay(to: aside), "A window that comes out beside it leaves it to slide back.")
    #expect(!revealed(DockedAppSettings(app: "com.apple.Notes", autoTuck: false)).givesWay(to: here))
}

@Test func anAppOutTucksOnceAnotherDockedAppHasComeOut() {
    var covered = revealed()
    #expect(covered.handle(.anotherCameOut(here)) == [.tuck(notes, immediate: true)], "Its window is under the other one.")
    #expect(covered.mode == .tucking(notes))
    let aside = DockedAppPlacement(display: 1, frame: CGRect(x: 1_100, y: 200, width: 400, height: 600))
    var beside = revealed()
    #expect(beside.handle(.anotherCameOut(aside)) == [.tuck(notes, immediate: false)])
    var elsewhere = revealed()
    #expect(elsewhere.handle(.anotherCameOut(there)) == [.tuck(notes, immediate: false)])
    var kept = revealed(DockedAppSettings(app: "com.apple.Notes", autoTuck: false))
    #expect(kept.handle(.anotherCameOut(here)).isEmpty)
    var coming = DockedAppStateMachine(settings: notes)
    _ = coming.handle(.toggle(there))
    #expect(coming.handle(.anotherCameOut(here)).isEmpty, "A click since then comes out once it's ready.")
    #expect(coming.mode == .revealing(there))
    var tucked = DockedAppStateMachine(settings: notes)
    #expect(tucked.handle(.anotherCameOut(here)).isEmpty)
    var slidingBack = revealed()
    _ = slidingBack.handle(.tuck)
    #expect(slidingBack.handle(.anotherCameOut(here)).isEmpty, "It's already going.")
}

@Test func aTuckedAppMacOSBringsBackStaysHidden() {
    var tucked = DockedAppStateMachine(settings: notes)
    #expect(tucked.handle(.broughtBack) == [.tuck(notes, immediate: true)])
    #expect(tucked.mode == .tucked)
    var out = revealed()
    #expect(out.handle(.broughtBack).isEmpty)
    var coming = DockedAppStateMachine(settings: notes)
    _ = coming.handle(.toggle(here))
    #expect(coming.handle(.broughtBack).isEmpty, "StableBar is bringing it out.")
    var slidingBack = revealed()
    _ = slidingBack.handle(.tuck)
    #expect(slidingBack.handle(.broughtBack).isEmpty, "Its slide back hides it.")
}

@Test func aDockedAppMacOSBringsBackAsTheOneOutGoesAwayStaysHidden() {
    let start = Date(timeIntervalSinceReferenceDate: 0)
    var machine = BroughtBackStateMachine()
    #expect(machine.handle(.outWentAway(now: start)).isEmpty)
    #expect(machine.handle(.unhid(7, now: start.addingTimeInterval(0.07))).isEmpty)
    #expect(machine.handle(.activated(7, tucked: true, now: start.addingTimeInterval(0.08))) == [.keepHidden(7)])
    #expect(machine.mode == .watching)
    #expect(machine.handle(.activated(7, tucked: true, now: start.addingTimeInterval(0.09))).isEmpty, "Once.")
}

@Test func aDockedAppMacOSActivatesBeforeUnhidingItIsHiddenOnceItShows() {
    let start = Date(timeIntervalSinceReferenceDate: 0)
    var machine = BroughtBackStateMachine()
    _ = machine.handle(.outWentAway(now: start))
    #expect(machine.handle(.activated(7, tucked: true, now: start.addingTimeInterval(0.05))) == [.keepHidden(7)])
    #expect(machine.handle(.unhid(7, now: start.addingTimeInterval(0.06))) == [.keepHidden(7)],
            "Hiding it before it unhid did nothing.")
    #expect(machine.mode == .watching)
    #expect(machine.handle(.unhid(7, now: start.addingTimeInterval(0.07))).isEmpty)
}

@Test func switchingToAHiddenDockedAppStillShowsIt() {
    let start = Date(timeIntervalSinceReferenceDate: 0)
    var later = BroughtBackStateMachine()
    _ = later.handle(.outWentAway(now: start))
    _ = later.handle(.unhid(7, now: start.addingTimeInterval(5)))
    #expect(later.handle(.activated(7, tucked: true, now: start.addingTimeInterval(5))).isEmpty, "A switch long after is the user's.")
    var activatedLater = BroughtBackStateMachine()
    _ = activatedLater.handle(.outWentAway(now: start))
    #expect(activatedLater.handle(.activated(7, tucked: true, now: start.addingTimeInterval(5))).isEmpty)
    #expect(activatedLater.handle(.unhid(7, now: start.addingTimeInterval(5))).isEmpty)
    var nothingWentAway = BroughtBackStateMachine()
    #expect(nothingWentAway.handle(.unhid(7, now: start)).isEmpty)
    #expect(nothingWentAway.handle(.activated(7, tucked: true, now: start)).isEmpty)
    var another = BroughtBackStateMachine()
    _ = another.handle(.outWentAway(now: start))
    _ = another.handle(.unhid(8, now: start))
    #expect(another.handle(.activated(7, tucked: true, now: start)).isEmpty, "Only the app macOS unhid.")
    var finderFirst = BroughtBackStateMachine()
    _ = finderFirst.handle(.outWentAway(now: start))
    #expect(finderFirst.handle(.activated(9, tucked: false, now: start)).isEmpty)
    _ = finderFirst.handle(.unhid(7, now: start.addingTimeInterval(0.1)))
    #expect(finderFirst.handle(.activated(7, tucked: true, now: start.addingTimeInterval(0.2))).isEmpty,
            "Only the first app to come forward.")
    var shown = BroughtBackStateMachine()
    _ = shown.handle(.outWentAway(now: start))
    #expect(shown.handle(.activated(7, tucked: false, now: start)).isEmpty, "A docked app out stays.")
    var otherWindowLeft = BroughtBackStateMachine()
    _ = otherWindowLeft.handle(.outWentAway(now: start))
    #expect(otherWindowLeft.handle(.outStayed).isEmpty)
    _ = otherWindowLeft.handle(.unhid(7, now: start.addingTimeInterval(0.3)))
    #expect(otherWindowLeft.handle(.activated(7, tucked: true, now: start.addingTimeInterval(0.3))).isEmpty,
            "An app with another window stays in front, so the next one is the user's.")
}

@Test func anAppStillComingOutGoesBackWhenAnotherStartsOnTheSameDisplay() {
    var machine = DockedAppStateMachine(settings: notes)
    #expect(!machine.isOvertaken(by: here))
    _ = machine.handle(.toggle(here))
    #expect(machine.isOvertaken(by: here) && !machine.isOvertaken(by: there))
    #expect(machine.handle(.tuck) == [.tuck(notes, immediate: false)])
    #expect(!machine.isOvertaken(by: here))
    #expect(!revealed().isOvertaken(by: here))
    var stays = DockedAppStateMachine(settings: DockedAppSettings(app: "com.apple.Notes", autoTuck: false))
    _ = stays.handle(.toggle(here))
    #expect(!stays.isOvertaken(by: here))
}

@Test func anotherAppInFrontTucksTheAppUnlessAutoTuckIsOff() {
    var machine = revealed()
    #expect(machine.handle(.appActivated(isDockedApp: true)).isEmpty)
    #expect(machine.handle(.appActivated(isDockedApp: false)) == [.tuck(notes, immediate: false, checkDetached: true)])
    let keptSettings = DockedAppSettings(app: "com.apple.Notes", autoTuck: false)
    var kept = revealed(keptSettings)
    #expect(kept.handle(.appActivated(isDockedApp: false)).isEmpty)
    #expect(kept.mode == .revealed(here))
    #expect(kept.handle(.forceTuck) == [.tuck(keptSettings, immediate: true)])
}

@Test func anotherAppInFrontWhileTheWindowSlidesOutLeavesItOut() {
    var machine = DockedAppStateMachine(settings: notes)
    _ = machine.handle(.toggle(here))
    #expect(machine.handle(.appActivated(isDockedApp: false)).isEmpty)
    #expect(machine.handle(.revealFinished(succeeded: true)).isEmpty)
    #expect(machine.mode == .revealed(here))
    #expect(machine.handle(.appActivated(isDockedApp: false)) == [.tuck(notes, immediate: false, checkDetached: true)], "Once out, it tucks.")
}

@Test func minimizingOrDetachingARevealedWindowMarksItTuckedWithoutHiding() {
    var minimized = revealed()
    #expect(minimized.handle(.windowMinimized).isEmpty)
    #expect(minimized.mode == .tucked)
    #expect(minimized.handle(.toggle(here)) == [.reveal(here)], "A single click reveals it again.")

    var minimizedPinned = revealed(DockedAppSettings(app: "com.apple.Notes", autoTuck: false))
    #expect(minimizedPinned.handle(.windowMinimized).isEmpty)
    #expect(minimizedPinned.mode == .tucked)

    var detached = revealed()
    #expect(detached.handle(.windowDetached).isEmpty)
    #expect(detached.mode == .tucked)
    #expect(detached.handle(.windowDetached).isEmpty)
}

@Test func movingARevealedWindowKeepsItDockedAtItsNewDisplayAndFrame() {
    var machine = revealed()
    #expect(machine.handle(.windowMoved(there)).isEmpty)
    #expect(machine.mode == .revealed(there))
    #expect(machine.handle(.displaysChanged([2])).isEmpty, "Now follows the display it moved to.")
    #expect(machine.handle(.displaysChanged([1])) == [.tuck(notes, immediate: false)])

    var moved = revealed()
    _ = moved.handle(.windowMoved(there))
    #expect(moved.handle(.appActivated(isDockedApp: false)) == [.tuck(notes, immediate: false, checkDetached: true)],
            "autoTuck stays armed after a drag.")
    var movedReveal = revealed()
    _ = movedReveal.handle(.windowMoved(there))
    #expect(movedReveal.handle(.reveal(here)) == [.reveal(here)], "Explicit reveal snaps it back to the bar.")
}

@Test func switchingAwayFromTheWorkspaceTucksAutoTuckImmediatelyAndDetachesPinned() {
    var autoTuck = revealed()
    #expect(autoTuck.handle(.workspaceChanged(canHide: true)) == [.tuck(notes, immediate: true)])
    #expect(autoTuck.mode == .tucking(notes))

    var emptyWorkspace = revealed()
    #expect(emptyWorkspace.handle(.workspaceChanged(canHide: false)).isEmpty,
            "Hiding the still-active app on an empty workspace would yank focus back to another workspace.")
    #expect(emptyWorkspace.mode == .tucked)

    var pinned = revealed(DockedAppSettings(app: "com.apple.Notes", autoTuck: false))
    #expect(pinned.handle(.workspaceChanged(canHide: true)).isEmpty)
    #expect(pinned.mode == .tucked)
}

@Test func reactivatingATuckingAppReturnsItToRevealed() {
    var machine = revealed()
    #expect(machine.handle(.appActivated(isDockedApp: false)) == [.tuck(notes, immediate: false, checkDetached: true)])
    #expect(machine.mode == .tucking(notes))
    #expect(machine.handle(.reactivated(here)).isEmpty)
    #expect(machine.mode == .revealed(here))
    #expect(machine.handle(.tuckFinished).isEmpty, "A stale tuck completion doesn't tuck the reactivated app.")
    #expect(machine.mode == .revealed(here))

    var tucked = DockedAppStateMachine(settings: notes)
    #expect(tucked.handle(.reactivated(here)).isEmpty)
    #expect(tucked.mode == .tucked, "Reactivating only applies while tucking.")
}

@Test func escapeTucksOnlyWhenAsked() {
    var machine = revealed()
    #expect(machine.handle(.escape).isEmpty)
    let escapeSettings = DockedAppSettings(app: "com.apple.Notes", tuckOnEscape: true)
    var escaping = revealed(escapeSettings)
    #expect(escaping.handle(.escape) == [.tuck(escapeSettings, immediate: false)])
    var sliding = DockedAppStateMachine(settings: escapeSettings)
    _ = sliding.handle(.toggle(here))
    #expect(sliding.handle(.escape) == [.tuck(escapeSettings, immediate: false)], "Escape also sends back an app still coming out.")
}

@Test func aForcedTuckHidesAnAppStillSlidingBackAtOnce() {
    var machine = revealed()
    #expect(machine.handle(.tuck) == [.tuck(notes, immediate: false)])
    let terminal = DockedAppSettings(app: "com.apple.Terminal")
    #expect(machine.handle(.configure(terminal)).isEmpty)
    #expect(machine.handle(.forceTuck) == [.tuck(notes, immediate: true)], "The app sliding back, not the one configured since.")
    #expect(machine.handle(.tuckFinished).isEmpty)
    #expect(machine.handle(.forceTuck).isEmpty)
}

@Test func anAppReplacingAnotherCoversItOnlyWithAWindowOverTheDockedSpot() {
    func window(_ pid: pid_t, _ frame: CGRect, layer: Int = 0) -> [String: Any] {
        [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer, kCGWindowBounds as String: frame.dictionaryRepresentation]
    }
    let spot = CGRect(x: 100, y: 40, width: 900, height: 600)
    let elsewhere = window(7, CGRect(x: 2000, y: 40, width: 800, height: 600))
    #expect(!DockedApps.showsWindow(of: 7, over: spot, in: [elsewhere]), "A window on another display covers nothing here.")
    #expect(DockedApps.showsWindow(of: 7, over: nil, in: [elsewhere]))
    #expect(DockedApps.showsWindow(of: 7, over: spot, in: [elsewhere, window(7, spot.offsetBy(dx: 0, dy: -22))]),
            "The window starting its slide already covers the spot.")
    #expect(!DockedApps.showsWindow(of: 7, over: spot, in: [window(8, spot), window(7, spot, layer: 3)]))
    var invisible = window(7, spot)
    invisible[kCGWindowAlpha as String] = 0.0
    #expect(!DockedApps.showsWindow(of: 7, over: spot, in: [invisible]), "A transparent window covers nothing.")
}

@Test func theSameAppComingOutFromAnotherStationTakesItsWindow() {
    var out = revealed()
    #expect(out.handle(.shownElsewhere).isEmpty, "The window moves to the other station, so nothing hides.")
    #expect(out.mode == .tucked)
    var slidingBack = revealed()
    _ = slidingBack.handle(.tuck)
    #expect(slidingBack.handle(.shownElsewhere).isEmpty)
    #expect(slidingBack.mode == .tucked)
}

@Test func theAppTucksWhenItsDisplayGoes() {
    var machine = revealed()
    #expect(machine.handle(.displaysChanged([1, 2])).isEmpty)
    #expect(machine.handle(.displaysChanged([2])) == [.tuck(notes, immediate: false)])
}

@Test func anAppThatQuitsIsTuckedWithoutHidingIt() {
    var machine = revealed()
    #expect(machine.handle(.appTerminated).isEmpty)
    #expect(machine.mode == .tucked)
    #expect(machine.handle(.tuck).isEmpty)
    #expect(machine.handle(.forceTuck).isEmpty)
}

@Test func newSettingsApplyToTheNextFocusChange() {
    var machine = revealed()
    #expect(machine.handle(.configure(DockedAppSettings(app: "com.apple.Notes", autoTuck: false))).isEmpty)
    #expect(machine.handle(.appActivated(isDockedApp: false)).isEmpty)
}

@Test func retargetingARevealedWidgetTucksTheOldAppImmediately() {
    var machine = revealed(notes)
    let terminal = DockedAppSettings(app: "com.apple.Terminal")
    #expect(machine.handle(.configure(terminal)) == [.tuck(notes, immediate: true)])
    #expect(machine.mode == .tucking(notes))
    #expect(machine.settings == terminal)
}

// MARK: Layout

private let screen = CGRect(x: 0, y: 0, width: 1_512, height: 944)

@Test func theWindowHangsUnderItsPillWithinTheScreen() {
    let frame = DockedAppLayout.frame(for: notes, icon: CGRect(x: 700, y: 912, width: 40, height: 32), edge: .below(912), visible: screen)
    #expect(frame == CGRect(x: 270, y: 340, width: 900, height: 566))
    let atEdge = DockedAppLayout.frame(for: notes, icon: CGRect(x: 1_480, y: 912, width: 30, height: 32), edge: .below(912), visible: screen)
    #expect(atEdge.maxX == screen.maxX - DockedAppLayout.gap)
    #expect(atEdge.maxY == 912 - DockedAppLayout.gap)
}

@Test func aCenteredWindowIgnoresItsPillAndASizeTooLargeShrinks() {
    let settings = DockedAppSettings(app: "com.apple.Notes", width: 3_000, height: 3_000, placement: .center)
    let frame = DockedAppLayout.frame(for: settings, icon: CGRect(x: 10, y: 912, width: 30, height: 32), edge: .below(912), visible: screen)
    #expect(frame.width == screen.width - 2 * DockedAppLayout.gap)
    #expect(frame.minY == screen.minY + DockedAppLayout.gap)
    #expect(frame.maxY == 912 - DockedAppLayout.gap)
    let pill = CGRect(x: 1_200, y: 912, width: 30, height: 32)
    let centered = DockedAppSettings(app: "com.apple.Notes", width: 600, height: 400, placement: .center)
    #expect(DockedAppLayout.frame(for: centered, icon: pill, edge: .below(912), visible: screen).midX == screen.midX)
    #expect(DockedAppLayout.frame(for: DockedAppSettings(app: "com.apple.Notes", width: 600, height: 400), icon: pill, edge: .below(912),
                                  visible: screen).midX > screen.midX)
}

@Test func aBarAtTheBottomPutsTheWindowAboveIt() {
    let settings = DockedAppSettings(app: "com.apple.Notes", width: 600, height: 400)
    let frame = DockedAppLayout.frame(for: settings, icon: CGRect(x: 700, y: 0, width: 40, height: 32), edge: .above(32), visible: screen)
    #expect(frame == CGRect(x: 420, y: 38, width: 600, height: 400))
}

@Test func accessibilityCountsFromTheTopOfTheMainScreen() {
    let appKit = CGRect(x: 10, y: 100, width: 300, height: 200)
    let ax = DockedAppLayout.accessibilityFrame(appKit, mainHeight: 944)
    #expect(ax == CGRect(x: 10, y: 644, width: 300, height: 200))
    #expect(DockedAppLayout.appKitFrame(from: ax, mainHeight: 944) == appKit)

    let visible = CGRect(x: 0, y: 40, width: 1_440, height: 860)
    // A window whose minimum width (900) exceeds requested (640) shifts left so it stays inside the screen.
    #expect(DockedAppLayout.clampedOrigin(for: CGPoint(x: 794, y: 46), size: CGSize(width: 900, height: 680), within: visible)
            == CGPoint(x: 534, y: 46))
    // A near-full-width window that fits only without gaps clamps to the visible edges instead of overflowing right/bottom.
    #expect(DockedAppLayout.clampedOrigin(for: CGPoint(x: 100, y: 50), size: CGSize(width: 1_439, height: 858), within: visible)
            == CGPoint(x: 1, y: 42))
}

// MARK: Configuration

@Test func aDockedAppDecodesHowItsWindowSlidesOut() throws {
    let configuration = try JSONDecoder().decode(Configuration.self, from: Data(#"""
    {"widgets":[{"id":"notes","type":"dockedApp","position":"right",
                 "apps":[{"app":"com.apple.Notes","width":800,"autoTuck":false,"placement":"center"}]}]}
    """#.utf8))
    let settings = try #require(configuration.widgets[0].dockedApps?.first)
    #expect(settings.app == "com.apple.Notes")
    #expect(settings.width == 800 && settings.height == nil)
    #expect(!settings.autoTuck && !settings.tuckOnEscape)
    #expect(settings.placement == .center)
}

@Test func aDockedAppNeedsAnAppAndASensibleSize() {
    for dock in [#"{}"#, #"{"app":"  "}"#, #"{"app":"com.apple.Notes","width":50}"#, #"{"app":"com.apple.Notes","color":"red"}"#,
                 #"{"app":"com.apple.Notes","placement":"left"}"#] {
        #expect(throws: (any Error).self, "\(dock)") {
            try JSONDecoder().decode(Configuration.self, from: Data(#"{"widgets":[{"id":"d","type":"dockedApp","position":"right","apps":[\#(dock)]}]}"#.utf8))
        }
    }
}

@Test func aPathNamesAnAppByItsFile() {
    #expect(DockedAppSettings(app: "/Applications/Obsidian.app").isPath)
    #expect(DockedAppSettings(app: "~/Applications/Linear.app").isPath)
    #expect(!DockedAppSettings(app: "com.apple.Terminal").isPath)
}

@Test func theAddMenuMakesAValidDockedApp() throws {
    let choice = try #require(WidgetAddCatalog.builtIns.first { $0.id == "dockedApp" })
    var properties = try #require(choice.properties)
    properties["id"] = .string("notes")
    properties["position"] = .string("right")
    let document = ConfigurationValue.object(["widgets": .array([.object(properties)])])
    let configuration = try JSONDecoder().decode(Configuration.self, from: JSONEncoder().encode(document))
    #expect(configuration.widgets[0].dockedApps == [])
}

@Test func theCommandLineTogglesRevealsAndTucksDockedApps() throws {
    func request(_ arguments: [String]) throws -> RuntimeRequest? {
        guard case let .control(_, request) = try LaunchCommand(arguments: arguments) else { return nil }
        return request
    }
    let toggle = try #require(try request(["--dock", "notes"]))
    #expect(toggle.action == .dock && toggle.id == "notes" && toggle.mode == nil)
    #expect(try request(["--dock", "notes", "--reveal"])?.mode == "reveal")
    #expect(try request(["--dock", "notes", "--tuck"])?.mode == "tuck")
    let all = try #require(try request(["--dock", "--tuck"]))
    #expect(all.id == nil && all.mode == "tuck")
    let list = try #require(try request(["--dock"]))
    #expect(list.id == nil && list.mode == nil)
    for arguments in [["--dock", "--reveal"], ["--dock", "a", "b"], ["--dock", "a", "--open"], ["--dock", "--list"]] {
        #expect(throws: CommandFailure.self, "\(arguments)") { try LaunchCommand(arguments: arguments) }
    }
}

@Test func aPackageListsTheAppsItsDockedAppsOpenBeforeItInstalls() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = directory.appending(path: "source")
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    try Data(#"{"id":"notes","name":"Notes","version":"1.0.0","entry":"config.json"}"#.utf8).write(to: source.appending(path: "package.json"))
    try Data(#"""
    {"widgets":[{"id":"notes","type":"dockedApp","position":"right","apps":[{"app":"/Applications/Tool.app"},{"app":"com.apple.Notes"}]},
                {"id":"old","type":"dockedApp","position":"right","dock":{"app":"/Applications/Old.app"}}]}
    """#.utf8).write(to: source.appending(path: "config.json"))
    let store = WidgetPackageStore(directory: directory.appending(path: "packages"))
    #expect(try store.inspect(source).commands == ["Opens app /Applications/Old.app", "Opens app /Applications/Tool.app", "Opens app com.apple.Notes"])
}

@Test func aWidgetsPackageCannotDockAnApp() {
    for apps in ["dock": ConfigurationValue.object(["app": .string("com.apple.Notes")]),
                 "apps": .array([.object(["app": .string("com.apple.Notes")])])] {
        let document: [String: ConfigurationValue] = ["widgets": .array([.object([
            "id": .string("notes"), "type": .string("dockedApp"), "position": .string("right"), apps.key: apps.value,
        ])])]
        #expect(throws: WidgetPackageError.self, "\(apps.key)") { try validateWidgetsDocument(document) }
    }
}

@Test func aeroSpaceHandsOverTheWindowAccessibilityDocksFloatingOnTheScreensWorkspace() {
    let list = "14325\t8\th_tiles\tNotes – 27 notes\n14326\t3\tfloating\tNote Preview"
    #expect(AeroSpaceDocking.Window.pick(in: list, title: "Note Preview") == .init(id: 14326, workspace: "3", layout: "floating", title: "Note Preview"))
    #expect(AeroSpaceDocking.Window.pick(in: list, title: "Gone") == nil, "Another of several windows may be the one.")
    #expect(AeroSpaceDocking.Window.pick(in: list, title: nil) == nil, "Without a title, either window may be the one.")
    #expect(AeroSpaceDocking.Window.pick(in: "14325\t8\th_tiles\tNotes", title: "Notes – 27 notes")?.id == 14325,
            "An app's only window is the one, whatever its title.")
    #expect(AeroSpaceDocking.Window.pick(in: "", title: nil) == nil)
    #expect(AeroSpaceDocking.Window.pick(in: "1\t8\tfloating\tNotes\n2\t8\th_tiles\tNotes", title: "Notes") == nil,
            "Either window of two with the same title may be the one.")
    #expect(AeroSpaceDocking.Window.match(in: "1\t8\tfloating\tNotes\n2\t8\th_tiles\tNotes", title: "Notes") == .ambiguous,
            "Ambiguous multi-window title fallback must not look like a confirmed absence.")
    #expect(AeroSpaceDocking.Window.match(in: "1\t8\tfloating\tNotes\n2\t8\th_tiles\tOther", title: "Changed") == .ambiguous,
            "An unmatched title among multiple windows is ambiguous without a window ID.")
    #expect(AeroSpaceDocking.Window.match(in: "", title: "Notes") == .absent)
    #expect(AeroSpaceDocking.Window.match(in: "1\t8\tfloating\tNotes", windowID: 99, title: "Notes") == .absent,
            "A known window ID missing from the list is confirmed absent.")
    #expect(AeroSpaceDocking.Window.pick(in: "1\t8\tfloating\tNotes\n2\t8\th_tiles\tNotes", windowID: 2, title: "Notes")?.id == 2,
            "An exact window ID disambiguates windows with identical titles.")
    #expect(AeroSpaceDocking.Window.pick(in: "1\t8\tfloating\tNotes", windowID: 99, title: "Notes") == nil,
            "A known window ID doesn't match a different window of the same app.")
    #expect(AeroSpaceDocking.Window.pick(in: "1\t8\tfloating\t\n2\t8\th_tiles\t", title: "") == nil,
            "Either of two untitled windows may be the one.")
    #expect(AeroSpaceDocking.Window.pick(in: "1\t8\tfloating\tNotes\n2\t8\th_tiles\t", title: "")?.id == 2)
    #expect(AeroSpaceDocking.Window.pick(in: "1\t8\tfloating\t", title: nil)?.id == 1)
    #expect(AeroSpaceDocking.Window(id: 1, workspace: "8", layout: "h_tiles", title: "").isTiled)
    #expect(AeroSpaceDocking.Window(id: 1, workspace: "8", layout: "v_accordion", title: "").isTiled)
    #expect(!AeroSpaceDocking.Window(id: 1, workspace: "8", layout: "floating", title: "").isTiled)
    let hidden = AeroSpaceDocking.Window(id: 1, workspace: "8", layout: "macos_native_window_of_hidden_app", title: "")
    #expect(hidden.isOfHiddenApp && !hidden.canFloat)
    let minimized = AeroSpaceDocking.Window(id: 1, workspace: "8", layout: "macos_native_minimized", title: "")
    #expect(minimized.isMinimized && !minimized.canFloat && !minimized.isFloating)
    #expect(!AeroSpaceDocking.Window(id: 1, workspace: "8", layout: "macos_native_fullscreen", title: "").canFloat)
    #expect(AeroSpaceDocking.Window(id: 1, workspace: "8", layout: "v_accordion", title: "").canFloat)

    let visible = "3\t1\n8\t2"
    #expect(AeroSpaceDocking.workspace(in: visible, screen: 0) == "3")
    #expect(AeroSpaceDocking.workspace(in: visible, screen: 1) == "8")
    #expect(AeroSpaceDocking.workspace(in: visible, screen: 2) == nil)
    let visibleSet = AeroSpaceDocking.visibleWorkspaces(in: visible)
    #expect(visibleSet == ["3", "8"])
    #expect(AeroSpaceDocking.classify(.init(id: 1, workspace: "3", layout: "floating", title: ""), visibleWorkspaces: visibleSet)
            == .floatingVisible(workspace: "3"))
    #expect(AeroSpaceDocking.classify(.init(id: 1, workspace: "5", layout: "floating", title: ""), visibleWorkspaces: visibleSet)
            == .floatingHidden(workspace: "5"))
    #expect(AeroSpaceDocking.classify(.init(id: 1, workspace: "3", layout: "h_tiles", title: ""), visibleWorkspaces: visibleSet)
            == .tiled(workspace: "3"))
    #expect(AeroSpaceDocking.classify(hidden, visibleWorkspaces: visibleSet)
            == .native(workspace: "8", layout: "macos_native_window_of_hidden_app"))

    #expect(AeroSpaceDocking.commands(window: 14325, workspace: "3") == [
        ["layout", "--window-id", "14325", "floating"],
        ["move-node-to-workspace", "--window-id", "14325", "--", "3"],
    ])
    #expect(AeroSpaceDocking.commands(for: .init(id: 14325, workspace: "3", layout: "floating", title: ""), workspace: "3").isEmpty,
            "Already floating on the target workspace needs no AeroSpace command.")
    #expect(AeroSpaceDocking.commands(for: .init(id: 14325, workspace: "8", layout: "floating", title: ""), workspace: "3") == [
        ["move-node-to-workspace", "--window-id", "14325", "--", "3"],
    ])
    #expect(AeroSpaceDocking.commands(for: .init(id: 14325, workspace: "3", layout: "h_tiles", title: ""), workspace: "3") == [
        ["layout", "--window-id", "14325", "floating"],
    ])
    #expect(AeroSpaceDocking.commands(for: .init(id: 14325, workspace: "8", layout: "h_tiles", title: ""), workspace: "3") == [
        ["eval", "layout --window-id 14325 floating && move-node-to-workspace --window-id 14325 -- 3"],
    ])
    #expect(AeroSpaceDocking.commands(for: .init(id: 14325, workspace: "8", layout: "h_tiles", title: ""), workspace: "my space") == [
        ["layout", "--window-id", "14325", "floating"],
        ["move-node-to-workspace", "--window-id", "14325", "--", "my space"],
    ], "Workspace names with spaces stay separate arguments rather than shell-parsed in eval.")
}
