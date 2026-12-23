import Foundation
@testable import StableBar
import Testing

@MainActor
private final class Calls {
    var checks = 0
    var refreshes = 0
    var checksBeforeRefresh: Int?
    var task: Task<Void, Never>?
}

@MainActor @Test func theProfilesFollowTheFrontAppOnceDockedAppsStopMoving() async {
    let calls = Calls()
    let refresh = AppWatcher.whenStill(moving: { calls.checks += 1; return calls.checks < 3 }, polls: 10, interval: .milliseconds(1)) {
        calls.refreshes += 1
        calls.checksBeforeRefresh = calls.checks
    }
    await refresh.value
    #expect(calls.checksBeforeRefresh == 3 && calls.refreshes == 1)
}

@MainActor @Test func theProfilesStopWaitingForDockedAppsThatKeepMoving() async {
    let calls = Calls()
    let refresh = AppWatcher.whenStill(moving: { calls.checks += 1; return true }, polls: 4, interval: .milliseconds(1)) {
        calls.refreshes += 1
        calls.checksBeforeRefresh = calls.checks
    }
    await refresh.value
    #expect(calls.checksBeforeRefresh == 4 && calls.refreshes == 1)
}

@MainActor @Test func aNewerFrontAppCancelsTheWaitingRefresh() async {
    let calls = Calls()
    let refresh = AppWatcher.whenStill(moving: { true }, polls: 1_000, interval: .milliseconds(1)) { calls.refreshes += 1 }
    refresh.cancel()
    await refresh.value
    #expect(calls.refreshes == 0)
}

@MainActor @Test func aNewerFrontAppStopsARefreshAlreadyWaiting() async {
    let calls = Calls()
    calls.task = AppWatcher.whenStill(moving: {
        calls.checks += 1
        if calls.checks == 2 { calls.task?.cancel() }
        return true
    }, polls: 1_000, interval: .milliseconds(1)) { calls.refreshes += 1 }
    await calls.task?.value
    #expect(calls.checks == 2 && calls.refreshes == 0)
}

@MainActor @Test func itemsOnTheBarAreReadAgainWhenAnAppStartsOrQuits() async throws {
    let fixture = try ThemeGalleryFixture(#"{"widgets":[{"id":"items","type":"menuBarItems","position":"left","shown":[{"app":"com.apple.dock"}]}]}"#)
    defer { fixture.close() }
    let calls = Calls()
    let store = try fixture.store(appMenu: AppMenu(checkAccess: { calls.checks += 1; return false }))
    var appsChanged: (@MainActor () -> Void)?
    store.appWatcher.observeRunningApps = { changed in
        appsChanged = changed
        return NSObject()
    }
    store.appWatcher.start()
    defer { store.stop() }
    let before = calls.checks
    let change = try #require(appsChanged)
    change()
    try await awaitCondition { calls.checks > before }
}

@Test func theProfilesFollowTheFrontAppAtOnceOrOnceDockedAppsSettle() {
    var machine = FrontAppRefreshStateMachine()
    #expect(machine.handle(.activated("Notes", moving: false)) == [.refresh("Notes")])
    #expect(machine.handle(.activated("Maps", moving: true)) == [.wait])
    #expect(machine.handle(.activated("Notes", moving: true)) == [.cancelWait, .wait], "The newer front app replaces the wait.")
    #expect(machine.handle(.settled(prompt: false)) == [.refresh("Notes")])
    #expect(machine.handle(.settled(prompt: false)).isEmpty)
    #expect(machine.handle(.returned(moving: false)).isEmpty, "Nothing was put off.")
}

@Test func aPermissionPromptPutsTheRefreshOffUntilTheAppComesBack() {
    var machine = FrontAppRefreshStateMachine()
    _ = machine.handle(.activated("Maps", moving: true))
    #expect(machine.handle(.settled(prompt: true)).isEmpty, "The profiles would read the prompt as the front app.")
    #expect(machine.mode == .behindPrompt("Maps"))
    #expect(machine.handle(.returned(moving: true)) == [.wait], "Back from the prompt, it still waits for docked apps.")
    #expect(machine.handle(.settled(prompt: false)) == [.refresh("Maps")])
    _ = machine.handle(.activated("Maps", moving: true))
    _ = machine.handle(.settled(prompt: true))
    #expect(machine.handle(.activated("Notes", moving: false)) == [.refresh("Notes")], "Another app drops the one put off.")
    #expect(machine.handle(.returned(moving: false)).isEmpty)
}
