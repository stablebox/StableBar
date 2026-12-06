import CoreGraphics
@testable import StableBar
import Testing

private let a = CGRect(x: 100, y: 300, width: 900, height: 600)
private let b = CGRect(x: 400, y: 200, width: 700, height: 700)

@MainActor private func run(atBottom: Bool = false, reduceMotion: Bool = false) -> DockedAppSwitchRun {
    let run = DockedAppSwitchRun(from: "a", to: "b", pids: ["a": 1, "b": 2],
                                 placements: ["a": DockedAppPlacement(display: 1, frame: a), "b": DockedAppPlacement(display: 1, frame: b)],
                                 atBottom: atBottom, reduceMotion: reduceMotion)
    run.begin()
    return run
}

@MainActor @Test func aSwitchHeadsForTheNewWindowAndTurnsAround() {
    let run = run()
    #expect(run.shape.frame == a && run.shape.target == b)
    #expect(run.fade.value == 0 && run.fade.target == 1 && run.opacity.target == 1)
    run.aim(at: "a")
    #expect(run.shape.target == a && run.fade.target == 0)
    var frames = 0
    while !run.isSettled, frames < 240 {
        run.step(by: 1 / 120)
        frames += 1
    }
    #expect(run.isSettled)
    #expect(abs(run.shape.frame.minX - a.minX) < 0.5)
}

@MainActor @Test func tuckingASwitchSendsTheShapeTowardTheBarFromWhereItIsAndFadesIt() {
    let top = run()
    for _ in 0..<6 { top.step(by: 1 / 120) }
    let partway = top.shape.frame
    top.aim(at: nil)
    #expect(top.shape.target == partway.offsetBy(dx: 0, dy: 22))
    #expect(top.opacity.target == 0)
    let bottom = run(atBottom: true)
    bottom.aim(at: nil)
    #expect(bottom.shape.target == a.offsetBy(dx: 0, dy: -22))
    bottom.aim(at: "b")
    #expect(bottom.shape.target == b && bottom.opacity.target == 1)
}

@MainActor @Test func theWindowThatWasOutCanBeElsewhereThanItsPlacement() {
    let moved = run()
    moved.frames["a"] = a.offsetBy(dx: 50, dy: 0)
    moved.begin()
    #expect(moved.shape.frame == a.offsetBy(dx: 50, dy: 0))
}

@MainActor @Test func underReduceMotionOnlyTheFadeHasToSettle() {
    let run = run(reduceMotion: true)
    var frames = 0
    while !run.isSettled, frames < 240 {
        run.step(by: 1 / 120)
        frames += 1
    }
    #expect(run.isSettled && run.fade.value > 0.99)
}
