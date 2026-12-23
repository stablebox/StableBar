import AppKit
import Testing
@testable import StableBar

// An app such as PowerPoint presents in an ordinary window over a whole display, with the menu bar and Dock hidden,
// rather than on a full-screen Space, so the bar's Space behavior leaves it on top of the slides (#1072).

@Test func anAppHidingTheMenuBarReadsTheWindowList() {
    var machine = AppFullScreenStateMachine()
    #expect(machine.handle(.changed(hidesMenuBar: true)) == [.cancelRead, .read(after: 0)])
    #expect(machine.covered.isEmpty)
}

@Test func theBarsStepAsideOnTheDisplaysTheReadFindsCovered() {
    var machine = AppFullScreenStateMachine()
    _ = machine.handle(.changed(hidesMenuBar: true))
    #expect(machine.handle(.read([2], of: 1)) == [.cover([2])] + [.read(after: AppFullScreenStateMachine.refreshDelay)])
    #expect(machine.covered == [2])
}

@Test func anEmptyReadTriesAgainWhileTheAppsWindowShowsUp() {
    var machine = AppFullScreenStateMachine()
    _ = machine.handle(.changed(hidesMenuBar: true))
    for _ in 1..<AppFullScreenStateMachine.attempts {
        #expect(machine.handle(.read([], of: 1)) == [.read(after: AppFullScreenStateMachine.retryDelay)])
    }
    #expect(machine.handle(.read([], of: 1)) == [.read(after: AppFullScreenStateMachine.refreshDelay)])
    #expect(machine.covered.isEmpty)
    #expect(machine.handle(.read([1], of: 1)) == [.cover([1])] + [.read(after: AppFullScreenStateMachine.refreshDelay)], "Then it keeps looking, for a window that shows up late.")
}

@Test func aWindowShowingUpOnALaterReadCoversItsDisplay() {
    var machine = AppFullScreenStateMachine()
    _ = machine.handle(.changed(hidesMenuBar: true))
    _ = machine.handle(.read([], of: 1))
    #expect(machine.handle(.read([1], of: 1)) == [.cover([1])] + [.read(after: AppFullScreenStateMachine.refreshDelay)])
}

@Test func theMenuBarComingBackBringsTheBarsBack() {
    var machine = AppFullScreenStateMachine()
    _ = machine.handle(.changed(hidesMenuBar: true))
    _ = machine.handle(.read([1, 2], of: 2))
    #expect(machine.handle(.changed(hidesMenuBar: false)) == [.cancelRead, .cover([])])
    #expect(machine.covered.isEmpty)
}

@Test func aReadThatEndsAfterTheMenuBarCameBackChangesNothing() {
    var machine = AppFullScreenStateMachine()
    _ = machine.handle(.changed(hidesMenuBar: true))
    #expect(machine.handle(.changed(hidesMenuBar: false)) == [.cancelRead])
    #expect(machine.handle(.read([1], of: 1)) == [])
    #expect(machine.covered.isEmpty)
}

@Test func aMenuBarThatStaysShownDoesNothing() {
    var machine = AppFullScreenStateMachine()
    #expect(machine.handle(.changed(hidesMenuBar: false)) == [])
}

@Test func theBarsStayAsideWhileAnotherReadIsOnItsWay() {
    var machine = AppFullScreenStateMachine()
    _ = machine.handle(.changed(hidesMenuBar: true))
    _ = machine.handle(.read([2], of: 1))
    #expect(machine.handle(.changed(hidesMenuBar: true)) == [.cancelRead, .read(after: 0)])
    #expect(machine.covered == [2])
    #expect(machine.handle(.read([2], of: 1)) == [.read(after: AppFullScreenStateMachine.refreshDelay)])
    _ = machine.handle(.changed(hidesMenuBar: true))
    #expect(machine.handle(.read([1], of: 1)) == [.cover([1])] + [.read(after: AppFullScreenStateMachine.refreshDelay)])
}

/// A slide show and its presenter view can show up on their displays a moment apart.
@Test func aReadMissingADisplayStepsAsideWhereItCanAndLooksAgain() {
    var machine = AppFullScreenStateMachine()
    _ = machine.handle(.changed(hidesMenuBar: true))
    #expect(machine.handle(.read([1], of: 2)) == [.cover([1]), .read(after: AppFullScreenStateMachine.retryDelay)])
    #expect(machine.handle(.read([1, 2], of: 2)) == [.cover([1, 2])] + [.read(after: AppFullScreenStateMachine.refreshDelay)])
    #expect(machine.mode == .read)
}

@Test func onlyTheLastReadBringsABarBack() {
    var machine = AppFullScreenStateMachine()
    _ = machine.handle(.changed(hidesMenuBar: true))
    _ = machine.handle(.read([1, 2], of: 2))
    _ = machine.handle(.changed(hidesMenuBar: true))
    for _ in 1..<AppFullScreenStateMachine.attempts {
        #expect(machine.handle(.read([1], of: 2)) == [.read(after: AppFullScreenStateMachine.retryDelay)])
        #expect(machine.covered == [1, 2])
    }
    #expect(machine.handle(.read([1], of: 2)) == [.cover([1])] + [.read(after: AppFullScreenStateMachine.refreshDelay)])
}

/// The app can move or close its window without showing the menu bar, as a game leaving full screen can.
@Test func whileTheAppHidesTheMenuBarItsWindowsAreReadAgain() {
    var machine = AppFullScreenStateMachine()
    _ = machine.handle(.changed(hidesMenuBar: true))
    _ = machine.handle(.read([1], of: 1))
    #expect(machine.handle(.read([], of: 1)) == [.cover([])] + [.read(after: AppFullScreenStateMachine.refreshDelay)])
    #expect(machine.handle(.read([1], of: 1)) == [.cover([1])] + [.read(after: AppFullScreenStateMachine.refreshDelay)])
    #expect(machine.handle(.changed(hidesMenuBar: false)) == [.cancelRead, .cover([])])
    #expect(machine.handle(.read([1], of: 1)) == [], "A read on its way when the menu bar came back changes nothing.")
}

@Test func anAppHidesTheMenuBarWhenItHidesItOrHidesTheDockToo() {
    #expect(AppFullScreen.hidesMenuBar([.hideDock, .hideMenuBar]))
    #expect(AppFullScreen.hidesMenuBar([.hideMenuBar]))
    #expect(AppFullScreen.hidesMenuBar([.autoHideMenuBar, .autoHideDock]))
    #expect(AppFullScreen.hidesMenuBar([.autoHideMenuBar, .hideDock]))
    #expect(!AppFullScreen.hidesMenuBar([.autoHideDock]))
    #expect(!AppFullScreen.hidesMenuBar([]))
}

/// With "Automatically hide and show the menu bar" on, every app reports `autoHideMenuBar` alone, Dock auto-hide or not.
@Test func theMenuBarHidingOnItsOwnIsNoApp() {
    #expect(!AppFullScreen.hidesMenuBar([.autoHideMenuBar]))
}

private func window(pid: pid_t, _ bounds: CGRect, layer: Int = 0, alpha: Double = 1) -> [String: Any] {
    [kCGWindowOwnerPID as String: NSNumber(value: pid), kCGWindowLayer as String: NSNumber(value: layer),
     kCGWindowAlpha as String: NSNumber(value: alpha), kCGWindowBounds as String: bounds.dictionaryRepresentation]
}

private let displays: [CGDirectDisplayID: CGRect] = [1: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                                     2: CGRect(x: 1440, y: 0, width: 1920, height: 1080)]

/// Mirroring can list one display twice for a moment.
@Test func aDisplayListedTwiceCountsOnce() {
    #expect(AppFullScreen.displays([1, 2, 1]).count == 2)
}

@Test func aWindowOfTheAppInFrontOverAWholeDisplayCoversIt() {
    let show = window(pid: 42, CGRect(x: 0, y: 0, width: 1440, height: 900))
    #expect(AppFullScreen.coveredDisplays(windows: [show], frontApp: 42, displays: displays) == [1])
    let second = window(pid: 42, CGRect(x: 1440, y: 0, width: 1920, height: 1080))
    #expect(AppFullScreen.coveredDisplays(windows: [show, second], frontApp: 42, displays: displays) == [1, 2])
}

@Test func otherWindowsCoverNoDisplay() {
    let others = [
        window(pid: 7, CGRect(x: 0, y: 0, width: 1440, height: 900)),
        window(pid: 42, CGRect(x: 0, y: 30, width: 1440, height: 870)),
        window(pid: 42, CGRect(x: 0, y: 0, width: 1440, height: 900), layer: -2147483624),
        window(pid: 42, CGRect(x: 0, y: 0, width: 1440, height: 900), alpha: 0),
    ]
    #expect(AppFullScreen.coveredDisplays(windows: others, frontApp: 42, displays: displays).isEmpty)
}

@Test func theBarNeverStepsAsideForStableBarsOwnWindows() {
    let own = ProcessInfo.processInfo.processIdentifier
    let cover = window(pid: own, CGRect(x: 0, y: 0, width: 1440, height: 900))
    #expect(AppFullScreen.coveredDisplays(windows: [cover], frontApp: own, displays: displays).isEmpty)
    #expect(AppFullScreen.coveredDisplays(windows: [cover], frontApp: nil, displays: displays).isEmpty)
}

@Test func aBarThatShowsOnFullScreenAppsStaysOverTheApp() {
    #expect(AppFullScreen.barsAside(covered: [1, 2], showsOnFullScreen: { $0 == 2 }) == [1])
    #expect(AppFullScreen.barsAside(covered: [], showsOnFullScreen: { _ in false }).isEmpty)
}

/// Two pinned popups, `left` and `right`, from an offscreen bar, shown and hidden at once.
@MainActor private final class PinnedPopups {
    let popup = WidgetPopup(present: { _, _ in })
    let store: BarStore
    let bar: OffscreenBar
    let left: PopupPanel
    let right: PopupPanel

    init() async throws {
        let configuration = try JSONDecoder().decode(Configuration.self, from: Data(#"""
        {"widgets":[{"id":"left","type":"text","text":"Left","position":"left",
           "popup":{"animation":{"duration":0},"style":{},"layout":{"type":"text","text":"L"}}},
          {"id":"right","type":"text","text":"Right","position":"right",
           "popup":{"animation":{"duration":0},"style":{},"layout":{"type":"text","text":"R"}}}]}
        """#.utf8))
        store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), popup: popup)
        store.configuration = configuration
        store.barPresentation.preparePresentations()
        bar = OffscreenBar(configuration: configuration, display: BarDisplay(id: 1, isBuiltIn: true, isMain: true, notch: nil),
                           width: 600, sharedStore: store)
        await bar.settle()
        for id in ["left", "right"] {
            let widget = try #require(configuration.widgets.first { $0.id == id })
            popup.open(try #require(widget.popup), widget: widget, defaults: configuration.defaults, store: store,
                       anchor: try #require(bar.anchors(id).first), onHover: false)
            popup.pin()
        }
        var panels: [String: PopupPanel] = [:]
        popup.close { panels[$0.title] = $0; return false }
        left = try #require(panels["left popup"])
        right = try #require(panels["right popup"])
    }

    func close() {
        popup.closeAll()
        bar.close()
        store.stop()
    }
}

/// Pinned popups over a display an app took over fade out of its way, staying pinned, and come back with the bar.
@MainActor @Test func pinnedPopupsStepAsideWithTheirBar() async throws {
    let pinned = try await PinnedPopups()
    defer { pinned.close() }
    let (popup, left, right) = (pinned.popup, pinned.left, pinned.right)
    #expect(left.alphaValue == 1 && right.alphaValue == 1)

    popup.setAside { $0 === left }
    #expect(left.alphaValue == 0)
    #expect(left.ignoresMouseEvents)
    #expect(right.alphaValue == 1)
    #expect(!right.ignoresMouseEvents)
    #expect(popup.pins.ids == ["left", "right"])

    popup.setAside { _ in false }
    #expect(left.alphaValue == 1)
    #expect(!left.ignoresMouseEvents)
}

@MainActor @Test func aPopupUnpinnedWhileAsideComesBackUnderItsWidget() async throws {
    let pinned = try await PinnedPopups()
    defer { pinned.close() }
    pinned.popup.setAside { $0 === pinned.left }
    pinned.popup.unpin("left")
    #expect(pinned.popup.isOpen)
    #expect(pinned.left.alphaValue == 1)
    #expect(!pinned.left.ignoresMouseEvents)
}

/// One whose widget left the bar closes, and lets clicks through to the app while it goes.
@MainActor @Test func aPopupUnpinnedWhileAsideWithoutItsWidgetStaysOutOfTheWay() async throws {
    let pinned = try await PinnedPopups()
    defer { pinned.close() }
    pinned.popup.setAside { $0 === pinned.left }
    pinned.store.configuration = try JSONDecoder().decode(Configuration.self, from: Data(#"""
    {"widgets":[{"id":"right","type":"text","text":"Right","position":"right",
       "popup":{"animation":{"duration":0},"style":{},"layout":{"type":"text","text":"R"}}}]}
    """#.utf8))
    pinned.store.barPresentation.preparePresentations()
    await pinned.bar.settle()
    try #require(pinned.bar.anchors("left").isEmpty)
    pinned.popup.unpin("left")
    #expect(!pinned.popup.isOpen)
    #expect(pinned.left.ignoresMouseEvents)
    #expect(!pinned.popup.pins.ids.contains("left"))
}

/// Try Themes ends when its bar steps aside, rather than staying over the app.
@MainActor @Test func tryThemesEndsWhenItsBarCloses() throws {
    let fixture = try ThemeGalleryFixture()
    defer { fixture.close() }
    _ = NSApplication.shared
    let screen = try #require(NSScreen.screens.first)
    let store = BarStore(configurationURL: fixture.url, themesDirectory: fixture.themes)
    store.configurationStore.reloadConfiguration()
    defer { store.stop() }
    func bar() -> BarPanel {
        BarPanel(contentRect: CGRect(x: screen.frame.minX, y: screen.frame.maxY - 60, width: screen.frame.width, height: 40),
                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    }
    let trialBar = bar()
    defer { trialBar.close() }
    let other = bar()
    defer { other.close() }
    let controller = ThemeTrialPanel(present: { _ in })
    defer { controller.cancel() }
    controller.show(store: store, bar: trialBar, screen: screen)
    let panel = try #require(controller.panel)

    controller.barClosed(other)
    #expect(controller.panel === panel)
    controller.barClosed(trialBar)
    #expect(controller.panel == nil)
}

@Test func theMenuBarComesBackOnceNoDisplayShowsABar() {
    #expect(AppFullScreen.keepsMenuBarHidden(barsShown: [true, false], autoHides: false))
    #expect(!AppFullScreen.keepsMenuBarHidden(barsShown: [false, false], autoHides: false))
}

@Test func anAutomaticallyHiddenMenuBarComesBackOnceOneDisplayShowsNoBar() {
    #expect(AppFullScreen.keepsMenuBarHidden(barsShown: [true, true], autoHides: true))
    #expect(!AppFullScreen.keepsMenuBarHidden(barsShown: [true, false], autoHides: true))
}
