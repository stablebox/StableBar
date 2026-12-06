@testable import StableBar
import Testing

@MainActor
private final class Calls {
    var checks = 0
    var refreshes = 0
}

@MainActor @Test func theProfilesFollowTheFrontAppOnceDockedAppsStopMoving() async {
    let calls = Calls()
    let refresh = AppWatcher.whenStill(moving: { calls.checks += 1; return calls.checks < 3 }, polls: 10, interval: .milliseconds(1)) {
        calls.refreshes += 1
    }
    #expect(calls.refreshes == 0)
    await refresh.value
    #expect(calls.checks == 3 && calls.refreshes == 1)
}

@MainActor @Test func theProfilesStopWaitingForDockedAppsThatKeepMoving() async {
    let calls = Calls()
    let refresh = AppWatcher.whenStill(moving: { calls.checks += 1; return true }, polls: 4, interval: .milliseconds(1)) {
        calls.refreshes += 1
    }
    await refresh.value
    #expect(calls.checks == 4 && calls.refreshes == 1)
}

@MainActor @Test func aNewerFrontAppCancelsTheWaitingRefresh() async {
    let calls = Calls()
    let refresh = AppWatcher.whenStill(moving: { true }, polls: 1_000, interval: .milliseconds(1)) { calls.refreshes += 1 }
    refresh.cancel()
    await refresh.value
    #expect(calls.refreshes == 0)
}
