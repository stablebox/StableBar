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
    #expect(machine.handle(.read([2])) == [.cover([2])])
    #expect(machine.covered == [2])
}

@Test func anEmptyReadTriesAgainWhileTheAppsWindowShowsUp() {
    var machine = AppFullScreenStateMachine()
    _ = machine.handle(.changed(hidesMenuBar: true))
    for _ in 1..<AppFullScreenStateMachine.attempts {
        #expect(machine.handle(.read([])) == [.read(after: AppFullScreenStateMachine.retryDelay)])
    }
    #expect(machine.handle(.read([])) == [])
    #expect(machine.handle(.read([1])) == [], "Once its reads are spent, the machine waits for the next change.")
    #expect(machine.covered.isEmpty)
}

@Test func aWindowShowingUpOnALaterReadCoversItsDisplay() {
    var machine = AppFullScreenStateMachine()
    _ = machine.handle(.changed(hidesMenuBar: true))
    _ = machine.handle(.read([]))
    #expect(machine.handle(.read([1])) == [.cover([1])])
}

@Test func theMenuBarComingBackBringsTheBarsBack() {
    var machine = AppFullScreenStateMachine()
    _ = machine.handle(.changed(hidesMenuBar: true))
    _ = machine.handle(.read([1, 2]))
    #expect(machine.handle(.changed(hidesMenuBar: false)) == [.cancelRead, .cover([])])
    #expect(machine.covered.isEmpty)
}

@Test func aReadThatEndsAfterTheMenuBarCameBackChangesNothing() {
    var machine = AppFullScreenStateMachine()
    _ = machine.handle(.changed(hidesMenuBar: true))
    #expect(machine.handle(.changed(hidesMenuBar: false)) == [.cancelRead])
    #expect(machine.handle(.read([1])) == [])
    #expect(machine.covered.isEmpty)
}

@Test func aMenuBarThatStaysShownDoesNothing() {
    var machine = AppFullScreenStateMachine()
    #expect(machine.handle(.changed(hidesMenuBar: false)) == [])
}

@Test func theBarsStayAsideWhileAnotherReadIsOnItsWay() {
    var machine = AppFullScreenStateMachine()
    _ = machine.handle(.changed(hidesMenuBar: true))
    _ = machine.handle(.read([2]))
    #expect(machine.handle(.changed(hidesMenuBar: true)) == [.cancelRead, .read(after: 0)])
    #expect(machine.covered == [2])
    #expect(machine.handle(.read([2])) == [])
    _ = machine.handle(.changed(hidesMenuBar: true))
    #expect(machine.handle(.read([1])) == [.cover([1])])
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
