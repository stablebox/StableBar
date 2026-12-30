@testable import StableBar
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
    #expect(history.update(requested: ["clock", "speed"], received: ["clock"], at: 2) == ["clock", "speed"])
    #expect(history.update(requested: ["clock", "speed"], received: [], at: 5) == ["clock"])
}
