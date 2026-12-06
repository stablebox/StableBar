import CoreGraphics
@testable import StableBar
import Testing

private let here = DockedAppPlacement(display: 1, frame: CGRect(x: 100, y: 200, width: 900, height: 600))
private let there = DockedAppPlacement(display: 2, frame: CGRect(x: 2_000, y: 200, width: 900, height: 600))

private func started() -> DockedAppSwitchStateMachine {
    var machine = DockedAppSwitchStateMachine()
    _ = machine.handle(.start(from: "a", to: "b"))
    return machine
}

private func morphing(_ path: DockedAppSwitchStateMachine.Path) -> DockedAppSwitchStateMachine {
    var machine = started()
    _ = machine.handle(.prepared(path))
    return machine
}

@Test func aSwitchPreparesBeginsAndLandsOnTheNewApp() {
    var machine = DockedAppSwitchStateMachine()
    #expect(machine.apps.isEmpty)
    #expect(machine.handle(.start(from: "a", to: "b")) == [.prepare(from: "a", to: "b")])
    #expect(machine.apps == ["a", "b"])
    #expect(machine.handle(.prepared(.frame)) == [.begin(from: "a", to: "b", path: .frame)])
    #expect(machine.handle(.settled) == [.finish(shown: "b", hidden: ["a"], path: .frame)])
    #expect(machine.apps == ["a", "b"] && machine.steered.isEmpty)
    #expect(machine.handle(.landed).isEmpty)
    #expect(machine.mode == .idle)
    #expect(machine.apps.isEmpty)
}

@Test func aSwitchKnowsWhichAppItHeadsFor() {
    var machine = started()
    #expect(machine.target == "b" && machine.steered == ["a", "b"])
    _ = machine.handle(.tuck("b"))
    #expect(machine.target == nil)
    _ = machine.handle(.reveal("a"))
    #expect(machine.target == "a")
    _ = machine.handle(.prepared(.picture))
    #expect(machine.target == nil && machine.mode == .idle)
    var landing = morphing(.picture)
    _ = landing.handle(.settled)
    #expect(landing.target == "b")
}

@Test func aRevealOrAnotherAppCutsALandingShort() {
    var landing = morphing(.picture)
    _ = landing.handle(.settled)
    #expect(landing.handle(.overtaken(by: "b")).isEmpty)
    #expect(landing.handle(.overtaken(by: "a")) == [.interrupt(shown: "b")])
    #expect(landing.mode == .idle)
    var moving = morphing(.frame)
    #expect(moving.handle(.overtaken(by: "c")).isEmpty)
    #expect(moving.handle(.landed).isEmpty)
    #expect(moving.apps == ["a", "b"])
}

@Test func aSwitchThatCantPlaceTheWindowFallsBackBeforeAnythingMoves() {
    var machine = started()
    #expect(machine.handle(.prepared(nil)) == [.fallBack(from: "a", to: "b")])
    #expect(machine.mode == .idle)
}

@Test func aClickOnTheFirstAppTurnsTheShapeAround() {
    var machine = morphing(.picture)
    #expect(machine.handle(.reveal("a")) == [.aim(at: "a")])
    #expect(machine.handle(.reveal("a")).isEmpty)
    #expect(machine.handle(.reveal("b")) == [.aim(at: "b")])
    #expect(machine.handle(.reveal("a")) == [.aim(at: "a")])
    #expect(machine.handle(.settled) == [.finish(shown: "a", hidden: ["b"], path: .picture)])
}

@Test func tuckingTheNewAppSendsTheShapeTowardTheBar() {
    var machine = morphing(.picture)
    #expect(machine.handle(.tuck("b")) == [.aim(at: nil)])
    #expect(machine.handle(.tuck("a")).isEmpty)
    #expect(machine.handle(.settled) == [.finish(shown: nil, hidden: ["a", "b"], path: .picture)])
}

@Test func clicksBeforeTheShapeShowsDecideWhereItEnds() {
    var tucked = started()
    #expect(tucked.handle(.tuck("b")).isEmpty)
    #expect(tucked.handle(.prepared(.frame)) == [.finish(shown: nil, hidden: ["a", "b"], path: nil)])
    var back = started()
    #expect(back.handle(.reveal("a")).isEmpty)
    #expect(back.handle(.prepared(.picture)) == [.finish(shown: "a", hidden: ["b"], path: nil)])
}

@Test func cancellingClearsBothApps() {
    var preparing = started()
    #expect(preparing.handle(.cancel) == [.clear(["a", "b"], path: nil)])
    #expect(preparing.mode == .idle)
    var moving = morphing(.frame)
    #expect(moving.handle(.cancel) == [.clear(["a", "b"], path: .frame)])
    var landing = morphing(.picture)
    _ = landing.handle(.settled)
    #expect(landing.handle(.cancel) == [.clear(["a", "b"], path: .picture)])
    #expect(landing.mode == .idle)
    var idle = DockedAppSwitchStateMachine()
    #expect(idle.handle(.cancel).isEmpty)
}

@Test func onlyOneSwitchRunsAndIdleIgnoresTheRest() {
    var preparing = started()
    #expect(preparing.handle(.start(from: "c", to: "d")).isEmpty)
    #expect(preparing.apps == ["a", "b"])
    var moving = morphing(.frame)
    #expect(moving.handle(.reveal("c")).isEmpty)
    var idle = DockedAppSwitchStateMachine()
    #expect(idle.handle(.settled).isEmpty)
    #expect(idle.handle(.reveal("a")).isEmpty)
    #expect(idle.handle(.prepared(.frame)).isEmpty)
    #expect(idle.mode == .idle)
}

@Test func aRevealSwitchesFromTheAppOutOnTheSameDisplayThatTucksAndIsInFront() {
    typealias Candidate = DockedAppSwitchStateMachine.Candidate
    func source(_ candidates: [Candidate], at placement: DockedAppPlacement = here, running: Bool = true) -> String? {
        DockedAppSwitchStateMachine.source(for: "b", at: placement, targetRunning: running, among: candidates)
    }
    let a = Candidate(id: "a", mode: .revealed(here), autoTuck: true, isActive: true)
    #expect(source([a]) == "a")
    #expect(source([Candidate(id: "a", mode: .revealed(here), autoTuck: false, isActive: true)]) == nil)
    #expect(source([Candidate(id: "a", mode: .revealed(here), autoTuck: true, isActive: false)]) == nil)
    #expect(source([Candidate(id: "a", mode: .revealing(here), autoTuck: true, isActive: true)]) == nil)
    #expect(source([a], at: there) == nil)
    #expect(source([a], running: false) == nil)
    #expect(source([a, Candidate(id: "b", mode: .revealed(here), autoTuck: true, isActive: false)]) == nil)
}

@Test func picturesPlayOnlyWhenAskedForAndAllowed() {
    #expect(DockedAppSwitchPath.choose(morph: .picture, capturesAllowed: true) == .picture)
    #expect(DockedAppSwitchPath.choose(morph: .picture, capturesAllowed: false) == .frame)
    #expect(DockedAppSwitchPath.choose(morph: .frame, capturesAllowed: true) == .frame)
}

@Test func theCapturedWindowIsTheAppsWindowWhereItWasPlaced() {
    let frame = CGRect(x: 100, y: 40, width: 900, height: 600)
    let windows = [DockedWindowPicture.Candidate(id: 1, pid: 7, layer: 0, frame: CGRect(x: 0, y: 0, width: 300, height: 200)),
                   DockedWindowPicture.Candidate(id: 2, pid: 8, layer: 0, frame: frame),
                   DockedWindowPicture.Candidate(id: 3, pid: 7, layer: 3, frame: frame),
                   DockedWindowPicture.Candidate(id: 4, pid: 7, layer: 0, frame: frame.offsetBy(dx: 1, dy: 1))]
    #expect(DockedWindowPicture.pick(windows, pid: 7, frame: frame) == 4)
    #expect(DockedWindowPicture.pick(windows, pid: 9, frame: frame) == nil)
}

@Test func theFirstWindowHidesWhereBothWindowsOverlap() {
    let a = CGRect(x: 0, y: 0, width: 900, height: 600)
    #expect(DockedAppSwitchPath.cover(from: a, to: CGRect(x: 300, y: 100, width: 800, height: 700)) == CGRect(x: 300, y: 100, width: 600, height: 500))
    #expect(DockedAppSwitchPath.cover(from: a, to: CGRect(x: 1_000, y: 0, width: 800, height: 600)) == nil)
    #expect(DockedAppSwitchPath.cover(from: a, to: CGRect(x: 850, y: 0, width: 800, height: 600)) == nil)
}

@Test func aWindowThatRoundsItsSizeUpIsAskedAgainSmallerFromTheSameCorner() {
    let cover = CGRect(x: 6, y: 300, width: 640, height: 420)
    let rounded = CGRect(x: 6, y: 296, width: 639, height: 424)
    #expect(DockedAppSwitchPath.refit(cover, placed: rounded) == CGRect(x: 6, y: 304, width: 640, height: 416))
    #expect(DockedAppSwitchPath.refit(cover, placed: cover) == cover)
}

@Test func aWindowShownByComingForwardIsRaisedUnlessItsAppWasHiddenMeanwhile() {
    #expect(DockedWindow.raises(cameForward: true, hidden: false))
    #expect(!DockedWindow.raises(cameForward: true, hidden: true))
    #expect(DockedWindow.raises(cameForward: false, hidden: true))
}

@Test func theFrontAppOwnsTheFirstOrdinaryWindowOnScreen() {
    let windows: [[String: Any]] = [[kCGWindowOwnerPID as String: pid_t(1), kCGWindowLayer as String: 25],
                                    [kCGWindowOwnerPID as String: pid_t(2), kCGWindowLayer as String: 0],
                                    [kCGWindowOwnerPID as String: pid_t(3), kCGWindowLayer as String: 0]]
    #expect(DockedWindow.frontOwner(in: windows) == 2)
    #expect(DockedWindow.frontOwner(in: Array(windows.prefix(1))) == nil)
}

@Test func anotherAppComingForwardTucksTheTargetOrEndsTheLanding() {
    var preparing = started()
    #expect(preparing.handle(.anotherAppCameForward(tucks: true)) == [.handOff("b")])
    #expect(preparing.target == nil)
    #expect(preparing.handle(.anotherAppCameForward(tucks: true)).isEmpty)
    var staying = morphing(.frame)
    #expect(staying.handle(.anotherAppCameForward(tucks: false)).isEmpty)
    #expect(staying.target == "b")
    var moving = morphing(.picture)
    #expect(moving.handle(.anotherAppCameForward(tucks: true)) == [.handOff("b"), .aim(at: nil)])
    var landing = morphing(.picture)
    _ = landing.handle(.settled)
    #expect(landing.handle(.anotherAppCameForward(tucks: false)) == [.interrupt(shown: "b")])
    #expect(landing.mode == .idle)
    var idle = DockedAppSwitchStateMachine()
    #expect(idle.handle(.anotherAppCameForward(tucks: true)).isEmpty)
}
