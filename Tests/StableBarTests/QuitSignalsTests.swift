import Foundation
import Testing
@testable import StableBar

/// The function the process runs for `signal`, or nil for the default action.
private func handler(_ signal: Int32) -> (@convention(c) (Int32) -> Void)? {
    var action = sigaction()
    sigaction(signal, nil, &action)
    return action.__sigaction_u.__sa_handler
}

private func isIgnored(_ signal: Int32) -> Bool {
    handler(signal).map { unsafeBitCast($0, to: Int.self) } == unsafeBitCast(SIG_IGN, to: Int.self)
}

/// Sends only SIGWINCH, which the system ignores by default, so a missed handler fails the test instead of ending the run.
@Test @MainActor func theFirstSignalAsksForAQuitAndLetsOnlyKillAndControlCForceIt() async throws {
    let used = [SIGWINCH, SIGTERM, SIGINT, SIGHUP]
    defer { for each in used { signal(each, SIG_DFL) } }
    var asked: [Int32] = []
    let signals = QuitSignals(used) { asked.append($0) }
    kill(getpid(), SIGWINCH)
    try await awaitCondition { !asked.isEmpty }
    #expect(handler(SIGTERM) == nil && handler(SIGINT) == nil)
    #expect(isIgnored(SIGHUP))
    kill(getpid(), SIGWINCH)
    try await Task.sleep(for: .milliseconds(50))
    #expect(asked == [SIGWINCH])

    // The kernel may run a signal handler on any thread.
    let others = QuitSignals([SIGWINCH]) { _ in }
    let installed = try #require(handler(SIGWINCH))
    Thread.detachNewThread { installed(SIGWINCH) }
    try await awaitCondition { handler(SIGWINCH) == nil }
    withExtendedLifetime((signals, others)) {}
}
