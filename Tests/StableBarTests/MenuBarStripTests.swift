import CoreGraphics
import Foundation
import Testing
@testable import StableBar

// Window list entries as macOS 27.2 reports them for a MacBook display beside an external one.
private let laptop = CGRect(x: -1800, y: 0, width: 1800, height: 1169)
private let external = CGRect(x: 0, y: 0, width: 2560, height: 1440)
private let displays: [CGDirectDisplayID: CGRect] = [1: laptop, 2: external]

private func window(_ owner: String, layer: Int, _ bounds: CGRect) -> [String: Any] {
    [kCGWindowOwnerName as String: owner, kCGWindowLayer as String: layer,
     kCGWindowBounds as String: bounds.dictionaryRepresentation]
}

private var strip: [String: Any] { window("MenuBarAgent", layer: 25, CGRect(x: -1800, y: 0, width: 1800, height: 39)) }
private var bar: [String: Any] { window("StableBar", layer: 3, CGRect(x: -1800, y: 0, width: 1800, height: 38)) }

private func menuBar(at y: CGFloat) -> [String: Any] {
    window("Window Server", layer: 24, CGRect(x: -1800, y: y, width: 1800, height: 39))
}

/// Whether the bar on the laptop goes above the strip once `levels` reads `windows` at `time`.
private func raisesBar(_ windows: [[String: Any]], _ levels: inout MenuBarStripLevels, at time: TimeInterval = 0) -> Bool {
    let effects = levels.handle(.read(MenuBarStripState(windows: windows, displays: displays), displays: [1, 2], at: time))
    #expect(effects.contains(.place(2, aboveStrip: false)))
    return effects.contains(.place(1, aboveStrip: true))
}

@Test func menuBarStripRaisesTheBarOnlyOnTheDisplayItCovers() {
    var levels = MenuBarStripLevels()
    let windows = [strip, bar, window("StableBar", layer: 3, CGRect(x: 0, y: 0, width: 2560, height: 38))]
    let effects = levels.handle(.read(MenuBarStripState(windows: windows, displays: displays), displays: [1, 2], at: 0))
    #expect(effects == [.place(1, aboveStrip: true), .place(2, aboveStrip: false)])
}

@Test func menuBarStripLowersTheBarWhileTheMenuBarShowsAndSlides() {
    // Pointing at the top of the desktop on macOS 27.2: the strip goes and the menu bar slides in. Pointing away,
    // the strip comes back 7 ms before the menu bar starts sliding out.
    var levels = MenuBarStripLevels()
    #expect(raisesBar([menuBar(at: -39), strip], &levels, at: 0))
    #expect(!raisesBar([menuBar(at: -20)], &levels, at: 1))
    #expect(!raisesBar([menuBar(at: 0)], &levels, at: 1.1))
    #expect(MenuBarStripState(windows: [menuBar(at: 0)], displays: displays).showsMenuBar(on: 1))
    #expect(!raisesBar([menuBar(at: 0), strip], &levels, at: 2))
    let sliding = [window("MenuBarAgent", layer: 24, CGRect(x: -1800, y: -20, width: 1800, height: 39)), strip]
    #expect(MenuBarStripState(windows: sliding, displays: displays).showsMenuBar(on: 1))
    #expect(!raisesBar(sliding, &levels, at: 2.05))
    #expect(!raisesBar([menuBar(at: -30), strip], &levels, at: 2.15))
    #expect(raisesBar([menuBar(at: -39), strip], &levels, at: 2.2))
    #expect(!MenuBarStripState(windows: [menuBar(at: -39), strip], displays: displays).showsMenuBar(on: 1))
}

@Test func menuBarStripRaisesTheBarAboveTheBandOfAFullScreenSpace() {
    // On a full-screen Space of a display with a notch, the hidden menu bar's window stays at the top as a black band.
    var levels = MenuBarStripLevels()
    #expect(raisesBar([menuBar(at: -39), strip], &levels, at: 0))
    #expect(raisesBar([menuBar(at: 0), strip], &levels, at: 1))
    #expect(levels.shownMenuBars.isEmpty)
    #expect(MenuBarStripState.checkInterval(strips: levels.strips, notched: [1], shownMenuBars: levels.shownMenuBars, hovering: false) == 2)
    // Pointing at the top shows the menu bar in the band, and pointing away hides it again.
    #expect(!raisesBar([menuBar(at: 0)], &levels, at: 2))
    #expect(!raisesBar([menuBar(at: 0), strip], &levels, at: 3))
    #expect(MenuBarStripState.checkInterval(strips: levels.strips, notched: [1], shownMenuBars: levels.shownMenuBars, hovering: false) == 1.0 / 30)
    #expect(!raisesBar([menuBar(at: 0), strip], &levels, at: 3 + MenuBarStripLevels.settleTime / 2))
    #expect(raisesBar([menuBar(at: 0), strip], &levels, at: 3 + MenuBarStripLevels.settleTime * 2))
}

@Test func menuBarStripRaisesTheBarAboveTheBandOnceItLastsWhenStartingOnAFullScreenSpace() {
    var levels = MenuBarStripLevels()
    #expect(!raisesBar([menuBar(at: 0), strip], &levels, at: 10))
    #expect(!raisesBar([menuBar(at: 0), strip], &levels, at: 10 + MenuBarStripLevels.settleTime / 2))
    #expect(raisesBar([menuBar(at: 0), strip], &levels, at: 10 + MenuBarStripLevels.settleTime * 2))
}

@Test func menuBarStripIgnoresOtherWindowsAtTheStatusLevel() {
    var levels = MenuBarStripLevels()
    #expect(!raisesBar([window("Some App", layer: 25, CGRect(x: -1800, y: 0, width: 1800, height: 39)),
                        window("MenuBarAgent", layer: 25, CGRect(x: -1500, y: 40, width: 300, height: 400)),
                        window("MenuBarAgent", layer: 25, CGRect(x: -1800, y: 0, width: 1800, height: 1169))], &levels))
}

@Test func menuBarStripRaisesTheBarAboveAFullScreenWindowAtTheMenuBarLevel() {
    // screencaptureui can leave a window covering the whole display at the main menu level.
    let windows = [window("screencaptureui", layer: 24, laptop), menuBar(at: -39), strip]
    var levels = MenuBarStripLevels()
    #expect(raisesBar(windows, &levels))
    #expect(!MenuBarStripState(windows: windows, displays: displays).showsMenuBar(on: 1))
}

@Test func menuBarStripKeepsCheckingABarOnANotchedDisplayBeforeTheStripShows() {
    // Right after a wake, an unlock or a display change, a check can run before MenuBarAgent puts its strip back.
    #expect(MenuBarStripState.checkInterval(strips: [], notched: [1], shownMenuBars: [], hovering: false) == 2)
    #expect(MenuBarStripState.checkInterval(strips: [], notched: [], shownMenuBars: [], hovering: false) == nil)
    #expect(MenuBarStripState.checkInterval(strips: [1], notched: [1], shownMenuBars: [], hovering: false) == 2)
    #expect(MenuBarStripState.checkInterval(strips: [1], notched: [1], shownMenuBars: [], hovering: true) == 1.0 / 30)
    #expect(MenuBarStripState.checkInterval(strips: [1], notched: [1], shownMenuBars: [1], hovering: false) == 1.0 / 30)
    #expect(MenuBarStripState.checkInterval(strips: [], notched: [1], shownMenuBars: [1], hovering: false) == 2)
}

@Test func menuBarStripWatchesThePointerOnlyWhereMacOSRevealsTheMenuBar() {
    #expect(MenuBarStripState.nearsTop(CGPoint(x: -900, y: 0), of: laptop))
    #expect(MenuBarStripState.nearsTop(CGPoint(x: -900, y: 5), of: laptop))
    #expect(!MenuBarStripState.nearsTop(CGPoint(x: -900, y: 6), of: laptop))
    #expect(!MenuBarStripState.nearsTop(CGPoint(x: 100, y: 0), of: laptop))
}
