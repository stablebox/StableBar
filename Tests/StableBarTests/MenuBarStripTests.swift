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

// The pointer at the laptop's top edge, lower on the band of a full-screen Space, and in the middle of the laptop.
private let topEdge = CGPoint(x: -900, y: 0)
private let onBand = CGPoint(x: -900, y: 20)
private let away = CGPoint(x: -900, y: 600)

/// Whether the bar on the laptop goes above the strip once `levels` reads `windows` at `time`.
private func raisesBar(_ windows: [[String: Any]], _ levels: inout MenuBarStripLevels, pointer: CGPoint = away,
                       at time: TimeInterval = 0) -> Bool {
    let state = MenuBarStripState(windows: windows, displays: displays, pointer: pointer)
    let effects = levels.handle(.read(state, displays: [1, 2], at: time))
    #expect(effects.contains(.place(2, aboveStrip: false)))
    return effects.contains(.place(1, aboveStrip: true))
}

private func checkInterval(_ levels: MenuBarStripLevels) -> TimeInterval? {
    MenuBarStripState.checkInterval(strips: levels.strips, notched: [1], readsClosely: levels.readsClosely, hovering: false)
}

@Test func menuBarStripRaisesTheBarOnlyOnTheDisplayItCovers() {
    var levels = MenuBarStripLevels()
    let windows = [strip, bar, window("StableBar", layer: 3, CGRect(x: 0, y: 0, width: 2560, height: 38))]
    let state = MenuBarStripState(windows: windows, displays: displays)
    let effects = levels.handle(.read(state, displays: [1, 2], at: 0))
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

@Test func menuBarStripLowersTheBarUnderAMenuBarShownOnTheDesktop() {
    // A menu bar shown from the keyboard comes over the bar wherever the pointer is.
    var levels = MenuBarStripLevels()
    #expect(raisesBar([menuBar(at: -39), strip], &levels, at: 0))
    #expect(!raisesBar([menuBar(at: 0)], &levels, at: 1))
}

@Test func menuBarStripRaisesTheBarAboveTheBandOfAFullScreenSpace() {
    // On a full-screen Space of a display with a notch, the hidden menu bar's window stays at the top as a black band.
    var levels = MenuBarStripLevels()
    #expect(raisesBar([menuBar(at: -39), strip], &levels, at: 0))
    #expect(raisesBar([menuBar(at: 0), strip], &levels, at: 1))
    #expect(levels.places[1] == .aboveBand)
    #expect(checkInterval(levels) == 2)
    #expect(!levels.reads(withPointerAtTopOf: nil))
    #expect(levels.reads(withPointerAtTopOf: 1))
    // Pointing at the top edge shows the menu bar over the bar until it hides again.
    #expect(!raisesBar([menuBar(at: 0)], &levels, pointer: topEdge, at: 2))
    #expect(checkInterval(levels) == 1.0 / 30)
    #expect(!raisesBar([menuBar(at: 0)], &levels, pointer: onBand, at: 2.5))
    #expect(!raisesBar([menuBar(at: 0), strip], &levels, at: 3))
    #expect(checkInterval(levels) == 1.0 / 30)
    #expect(!raisesBar([menuBar(at: 0), strip], &levels, at: 3 + MenuBarStripLevels.settleTime / 2))
    #expect(raisesBar([menuBar(at: 0), strip], &levels, at: 3 + MenuBarStripLevels.settleTime * 2))
}

@Test func menuBarStripKeepsTheBarAboveTheMenuBarOfAFullScreenSpaceUntilThePointerReachesTheTop() {
    // macOS shows the menu bar of a full-screen Space while the pointer rests anywhere on the band, so also on the bar.
    var levels = MenuBarStripLevels()
    #expect(raisesBar([menuBar(at: -39), strip], &levels, at: 0))
    #expect(raisesBar([menuBar(at: 0), strip], &levels, at: 1))
    #expect(raisesBar([menuBar(at: 0)], &levels, pointer: onBand, at: 2))
    #expect(levels.places[1] == .aboveShownMenuBar)
    #expect(checkInterval(levels) == 1.0 / 30)
    // Moving off the band keeps the bar above the menu bar until it hides.
    #expect(raisesBar([menuBar(at: 0)], &levels, pointer: away, at: 2.1))
    #expect(raisesBar([menuBar(at: 0), strip], &levels, at: 3))
    #expect(checkInterval(levels) == 2)
    #expect(raisesBar([menuBar(at: 0)], &levels, pointer: onBand, at: 4))
    #expect(!raisesBar([menuBar(at: 0)], &levels, pointer: topEdge, at: 4.5))
    #expect(!raisesBar([menuBar(at: 0)], &levels, pointer: onBand, at: 5))
}

@Test func menuBarStripKeepsTheBarAboveAFullScreenMenuBarShownWhileTheBandSettles() {
    // Right after a full-screen Space slides in, a pointer resting on the band can show the menu bar within 0.1 s.
    var levels = MenuBarStripLevels()
    #expect(!raisesBar([menuBar(at: 0), strip], &levels, pointer: onBand, at: 0))
    #expect(raisesBar([menuBar(at: 0)], &levels, pointer: onBand, at: MenuBarStripLevels.settleTime / 2))
}

@Test func menuBarStripLowersTheBarUnderAFullScreenMenuBarShownWithThePointerOffTheBand() {
    // Away from the band, macOS shows the menu bar only when asked to, such as from the keyboard.
    var levels = MenuBarStripLevels()
    #expect(raisesBar([menuBar(at: -39), strip], &levels, at: 0))
    #expect(raisesBar([menuBar(at: 0), strip], &levels, at: 1))
    #expect(!raisesBar([menuBar(at: 0)], &levels, pointer: away, at: 2))
}

@Test func menuBarStripStopsReadingCloselyOnceAMenuBarStaysShown() {
    // With automatic hiding turned off, the strip goes and the menu bar shows for good.
    var levels = MenuBarStripLevels()
    #expect(raisesBar([menuBar(at: -39), strip], &levels, at: 0))
    #expect(!raisesBar([menuBar(at: 0)], &levels, at: 1))
    #expect(levels.readsClosely)
    #expect(!raisesBar([menuBar(at: 0)], &levels, at: 1 + MenuBarStripLevels.shownTime / 2))
    #expect(levels.readsClosely)
    #expect(!raisesBar([menuBar(at: 0)], &levels, at: 1 + MenuBarStripLevels.shownTime * 2))
    #expect(!levels.readsClosely)
    #expect(checkInterval(levels) == 2)
    // A pointer parked at the top edge of the bar, which already sits under the menu bar, needs no reading either.
    #expect(!levels.reads(withPointerAtTopOf: 1))
    // Once it hides again, the bar goes back above the strip, settling as soon as the strip returns.
    #expect(!raisesBar([menuBar(at: 0), strip], &levels, at: 100))
    #expect(levels.readsClosely)
    #expect(!raisesBar([menuBar(at: -30), strip], &levels, at: 100.05))
    #expect(raisesBar([menuBar(at: -39), strip], &levels, at: 100.2))
}

@Test func menuBarStripReadsCloselyWhileTheStripIsAwayBetweenSpaces() {
    // While a full-screen Space slides in, no window spans the display's top, and the strip comes back last.
    var levels = MenuBarStripLevels()
    #expect(raisesBar([menuBar(at: -39), strip], &levels, at: 0))
    #expect(!raisesBar([], &levels, at: 1))
    #expect(checkInterval(levels) == 1.0 / 30)
    #expect(!raisesBar([menuBar(at: 0)], &levels, at: 1.4))
    #expect(checkInterval(levels) == 1.0 / 30)
    #expect(!raisesBar([menuBar(at: 0), strip], &levels, at: 1.6))
    #expect(raisesBar([menuBar(at: 0), strip], &levels, at: 1.6 + MenuBarStripLevels.settleTime * 2))
    #expect(checkInterval(levels) == 2)
}

@Test func menuBarStripStopsReadingCloselyWhenTheStripStaysAway() {
    // The strip stays away while the lock screen shows, or once the menu bar no longer hides.
    var levels = MenuBarStripLevels()
    #expect(raisesBar([menuBar(at: -39), strip], &levels, at: 0))
    #expect(!raisesBar([], &levels, at: 1))
    #expect(!raisesBar([], &levels, at: 1 + MenuBarStripLevels.returnTime / 2))
    #expect(levels.readsClosely)
    #expect(!raisesBar([], &levels, at: 1 + MenuBarStripLevels.returnTime * 2))
    #expect(!levels.readsClosely)
    #expect(checkInterval(levels) == 2)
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
    #expect(MenuBarStripState.checkInterval(strips: [], notched: [1], readsClosely: false, hovering: false) == 2)
    #expect(MenuBarStripState.checkInterval(strips: [], notched: [], readsClosely: false, hovering: false) == nil)
    #expect(MenuBarStripState.checkInterval(strips: [1], notched: [1], readsClosely: false, hovering: false) == 2)
    #expect(MenuBarStripState.checkInterval(strips: [1], notched: [1], readsClosely: false, hovering: true) == 1.0 / 30)
    #expect(MenuBarStripState.checkInterval(strips: [1], notched: [1], readsClosely: true, hovering: false) == 1.0 / 30)
    // A menu bar that shows on a display without a strip, such as with automatic hiding off, needs no close reading.
    var levels = MenuBarStripLevels()
    #expect(!raisesBar([menuBar(at: 0)], &levels))
    #expect(!levels.readsClosely)
}

@Test func menuBarStripWatchesThePointerOnlyWhereMacOSRevealsTheMenuBar() {
    #expect(MenuBarStripState.nearsTop(CGPoint(x: -900, y: 0), of: laptop))
    #expect(MenuBarStripState.nearsTop(CGPoint(x: -900, y: 5), of: laptop))
    #expect(!MenuBarStripState.nearsTop(CGPoint(x: -900, y: 6), of: laptop))
    #expect(!MenuBarStripState.nearsTop(CGPoint(x: 100, y: 0), of: laptop))
    // On a display above the laptop.
    #expect(!MenuBarStripState.nearsTop(CGPoint(x: -900, y: -500), of: laptop))
    #expect(!MenuBarStripState.nearsTop(CGPoint(x: -900, y: -1), of: laptop))
}

@Test func menuBarStripStateFindsThePointerOnTheMenuBarOfItsOwnDisplay() {
    let above = CGRect(x: -1800, y: -1080, width: 1920, height: 1080)
    let stacked: [CGDirectDisplayID: CGRect] = [1: laptop, 3: above]
    let windows = [menuBar(at: 0), strip]
    #expect(MenuBarStripState(windows: windows, displays: stacked, pointer: CGPoint(x: -900, y: -1080)).pointerAtTop == 3)
    #expect(MenuBarStripState(windows: windows, displays: stacked, pointer: CGPoint(x: -900, y: -500)).pointerAtTop == nil)
    #expect(MenuBarStripState(windows: windows, displays: stacked, pointer: topEdge).pointerAtTop == 1)
    #expect(MenuBarStripState(windows: windows, displays: stacked, pointer: topEdge).pointerOnMenuBar == nil)
    #expect(MenuBarStripState(windows: windows, displays: stacked, pointer: onBand).pointerOnMenuBar == 1)
    #expect(MenuBarStripState(windows: windows, displays: stacked, pointer: CGPoint(x: -900, y: 50)).pointerOnMenuBar == nil)
}

@Test func menuBarStripSeparatesPersistentRowsUntilTheMenuHides() {
    var levels = MenuBarStripLevels()
    let shown = [menuBar(at: 0), bar]
    _ = raisesBar(shown, &levels)
    _ = raisesBar(shown, &levels, pointer: onBand, at: 9)
    _ = raisesBar(shown, &levels, at: 10)
    _ = raisesBar(shown, &levels, at: 19)
    #expect(levels.reservedDepths.isEmpty)
    _ = raisesBar(shown, &levels, at: 20)
    #expect(levels.reservedDepths == [1: 39])
    _ = raisesBar(shown, &levels, pointer: topEdge, at: 21)
    #expect(levels.reservedDepths == [1: 39])
    _ = raisesBar([strip, bar], &levels, at: 22)
    #expect(levels.reservedDepths.isEmpty)
}

@Test func menuBarStripDoesNotReserveSlidingMenusOrFullScreenBands() {
    var levels = MenuBarStripLevels()
    for time in [0.0, 11, 22] {
        _ = raisesBar([menuBar(at: -10)], &levels, at: time)
        #expect(levels.reservedDepths.isEmpty)
    }
    for time in [23.0, 34, 45] {
        _ = raisesBar([menuBar(at: 0), strip], &levels, at: time)
        #expect(levels.reservedDepths.isEmpty)
    }
}

@Test func persistentMenuUsesItsActualDepthOnlyForOverlappingTopBars() {
    var settings = BarSettings()
    let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    func frame() -> CGRect { settings.frame(height: 40, on: screen, menuBar: 32, reservedDepth: 33) }
    #expect(frame().maxY == 1084)
    settings.offset = 50
    #expect(frame().maxY == 1067)
    settings.belowMenuBar = true
    #expect(frame().maxY == 1035)
    settings.belowMenuBar = false
    settings.offset = 0
    settings.hideMenuBar = true
    #expect(frame().maxY == 1117)
    settings.hideMenuBar = false
    settings.position = .bottom
    #expect(frame().minY == 0)
}

@Test func persistentMenuReadsTheSameDepthFromWindowServerAndClearsOnDisconnect() {
    let windows = [menuBar(at: 0), bar]
    let state = MenuBarStripState(rawWindows: windows as CFArray, displays: displays, pointer: away)
    #expect(state == MenuBarStripState(windows: windows, displays: displays, pointer: away))
    var levels = MenuBarStripLevels()
    _ = levels.handle(.read(state, displays: [1, 2], at: 0))
    _ = levels.handle(.read(state, displays: [1, 2], at: 10))
    #expect(levels.reservedDepths == [1: 39])
    _ = levels.handle(.read(state, displays: [2], at: 11))
    #expect(levels.reservedDepths.isEmpty)
}

@Test func anotherAppsMenuLevelWindowCannotMoveTheBar() {
    var levels = MenuBarStripLevels()
    let overlay = window("Overlay", layer: 24, CGRect(x: -1800, y: 0, width: 1800, height: 39))
    _ = raisesBar([overlay], &levels)
    _ = raisesBar([overlay], &levels, at: 12)
    #expect(levels.reservedDepths.isEmpty)
    _ = raisesBar([menuBar(at: 0)], &levels, at: 13)
    #expect(levels.reservedDepths.isEmpty)
}

@Test func menuBarStripKeepsAnElapsedReservationWhenTheNextPollFindsThePointerBack() {
    var levels = MenuBarStripLevels()
    let shown = [menuBar(at: 0), bar]
    _ = raisesBar(shown, &levels)
    _ = raisesBar(shown, &levels, at: 9)
    _ = raisesBar(shown, &levels, pointer: onBand, at: 11)
    #expect(levels.reservedDepths == [1: 39])
}
