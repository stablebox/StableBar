@testable import StableBar
import AppKit
import Testing

@Test func liveItemsAreCopiedOneRefreshAtATimeAndPublished() {
    var refresh = MenuBarMirrorRefresh()
    #expect(refresh.handle(.itemsChanged(live: true)) == [.startTimer])
    #expect(refresh.handle(.due(displayAwake: true)) == [.copy])
    #expect(refresh.copiesCurrentItems)
    #expect(refresh.handle(.due(displayAwake: true)) == [])
    #expect(refresh.handle(.copied) == [.publish])
    #expect(!refresh.copiesCurrentItems)
    #expect(refresh.handle(.due(displayAwake: true)) == [.copy])
}

@Test func nothingIsCopiedWhileTheDisplaySleepsOrNoItemIsLive() {
    var refresh = MenuBarMirrorRefresh()
    #expect(refresh.handle(.due(displayAwake: true)) == [])
    _ = refresh.handle(.itemsChanged(live: true))
    #expect(refresh.handle(.due(displayAwake: false)) == [])
    #expect(refresh.handle(.itemsChanged(live: false)) == [.stopTimer])
    #expect(refresh.handle(.due(displayAwake: true)) == [])
}

@Test func aCopyOfItemsNoLongerLiveIsDropped() {
    var refresh = MenuBarMirrorRefresh()
    _ = refresh.handle(.itemsChanged(live: true))
    _ = refresh.handle(.due(displayAwake: true))
    #expect(refresh.handle(.itemsChanged(live: false)) == [.stopTimer])
    #expect(!refresh.copiesCurrentItems)
    #expect(refresh.handle(.copied) == [])
    #expect(refresh.handle(.due(displayAwake: true)) == [])
}

@Test func itemsTurnedOffAndOnRetryAfterTheCurrentCopy() {
    var refresh = MenuBarMirrorRefresh()
    _ = refresh.handle(.itemsChanged(live: true))
    _ = refresh.handle(.due(displayAwake: true))
    _ = refresh.handle(.itemsChanged(live: false))
    #expect(refresh.handle(.itemsChanged(live: true)) == [.startTimer])
    // The old copy still runs, so the new items don't start a second one beside it.
    #expect(refresh.handle(.due(displayAwake: true)) == [])
    #expect(!refresh.copiesCurrentItems)
    #expect(refresh.handle(.copied) == [.retry])
    #expect(refresh.handle(.due(displayAwake: true)) == [.copy])
    #expect(refresh.handle(.copied) == [.publish])
}

@Test func otherLiveItemsDropTheCopyOfTheFormerOnes() {
    var refresh = MenuBarMirrorRefresh()
    _ = refresh.handle(.itemsChanged(live: true))
    _ = refresh.handle(.due(displayAwake: true))
    #expect(refresh.handle(.itemsChanged(live: true)) == [.startTimer])
    #expect(refresh.handle(.copied) == [.retry])
    #expect(refresh.handle(.due(displayAwake: true)) == [.copy])
}

@Test func missedFramesExpireIndependentlyAndRemovedItemsDisappearImmediately() {
    var history = MenuBarMirrorHistory()
    let items: Set<String> = ["clock", "speed", "removed"]
    _ = history.update(requested: items, received: items, at: 0)
    #expect(history.update(requested: ["clock", "speed"], received: ["clock", "removed"], at: 2) == ["clock", "speed"])
    #expect(history.update(requested: ["clock", "speed"], received: [], at: 5) == ["clock"])
}

@Test func anEmptyMenuReadRetriesOnceAndKeepsItsOriginalDeadline() {
    var gap = MenuBarSnapshotGap()
    #expect(gap.handle(.read(empty: true, at: 0)) == [.retry])
    #expect(gap.handle(.read(empty: true, at: 1)) == [])
    #expect(gap.waiting)
    #expect(gap.handle(.read(empty: false, at: 2)) == [.publish])
    #expect(!gap.waiting)
    #expect(gap.handle(.read(empty: true, at: 3)) == [.retry])
    #expect(gap.handle(.read(empty: true, at: 7)) == [])
    #expect(gap.handle(.read(empty: true, at: 8)) == [.publish])
    #expect(!gap.waiting)
}

@MainActor @Test func unrelatedSlotsDoNotClearTheLiveRowDuringAWindowSwitch() {
    let pid = ProcessInfo.processInfo.processIdentifier
    let entry = AppMenuEntry(title: "meter", element: AXUIElementCreateApplication(pid),
                             isEnabled: true, isChecked: false, hasSubmenu: false)
    let meter = MenuBarItem(entry: entry, bundleID: "example.meter", appName: "Meter", identifier: nil)
    let other = MenuBarItem(entry: entry, bundleID: "example.clock", appName: "Clock", identifier: nil)
    let mirror = MenuBarItemMirror(readAttribute: { _, _ in nil })
    var retries = 0
    mirror.requestRead = { retries += 1 }
    mirror.items = { [meter] }
    mirror.row = [meter.key]
    defer { mirror.row = [] }
    let running: (pid_t) -> Bool = { $0 == pid }
    #expect(!mirror.acceptsSnapshot([], isRunning: running))
    #expect(!mirror.acceptsSnapshot([other], isRunning: running))
    #expect(retries == 1)
    #expect(mirror.acceptsSnapshot([meter], isRunning: running))
    #expect(mirror.acceptsSnapshot([other], isRunning: { _ in false }))
}
