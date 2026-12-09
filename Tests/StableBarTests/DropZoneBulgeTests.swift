import AppKit
import Foundation
@testable import StableBar
import SwiftUI
import Testing

// MARK: Distance

@Test func aDragBelowATopBarIsItsDistanceFromTheBarsEdge() {
    let bar = CGRect(x: 0, y: 1000, width: 1512, height: 32)
    #expect(DropZone.approachDistance(pointer: CGPoint(x: 700, y: 900), barFrame: bar, atBottom: false) == 100)
    #expect(DropZone.approachDistance(pointer: CGPoint(x: 700, y: 1010), barFrame: bar, atBottom: false) == -10)
}

@Test func aDragAboveABottomBarMeasuresUpward() {
    let bar = CGRect(x: 0, y: 0, width: 1512, height: 32)
    #expect(DropZone.approachDistance(pointer: CGPoint(x: 700, y: 100), barFrame: bar, atBottom: true) == 68)
}

@Test func aDragPastTheBarsEndsIsNotApproaching() {
    let bar = CGRect(x: 100, y: 1000, width: 1000, height: 32)
    #expect(DropZone.approachDistance(pointer: CGPoint(x: 1110, y: 900), barFrame: bar, atBottom: false) == nil)
    #expect(DropZone.approachDistance(pointer: CGPoint(x: 90, y: 900), barFrame: bar, atBottom: false) == nil)
}

// MARK: Look

private var liquidGlass: GlassSettings {
    var glass = GlassSettings()
    glass.enabled = true
    return glass
}

@Test func anOpaqueOrTintedGlassBarAttachesTheBulge() {
    #expect(DropZoneLook.attached(barFill: .color(HexColor(0x202020ff)), dark: true))
    #expect(DropZoneLook(barFill: .color(HexColor(0x3d455650)), glass: liquidGlass, popup: WidgetStyle()).attached(dark: true, upward: false, at: 0.5, barSize: barSize))
}

@Test func aClearGlassBarGetsADetachedDroplet() {
    // Liquid Glass over a clear fill draws nothing, as the bar's own glass does.
    #expect(!DropZoneLook(barFill: .color(HexColor(0x00000000)), glass: liquidGlass, popup: WidgetStyle()).attached(dark: true, upward: false, at: 0.5, barSize: barSize))
    #expect(!DropZoneLook(barFill: nil, glass: liquidGlass, popup: WidgetStyle()).attached(dark: true, upward: false, at: 0.5, barSize: barSize))
}

@Test func aSeeThroughBarGetsADetachedDroplet() {
    #expect(!DropZoneLook.attached(barFill: .color(HexColor(0x00000000)), dark: true))
    #expect(!DropZoneLook.attached(barFill: nil, dark: false))
}

// MARK: Shape

@Test func theTongueKeepsItsFlaresAndCornersInBounds() {
    let tongue = TongueShape(width: 60, depth: 30, flare: 10, radius: 12, upward: false)
    let bounds = tongue.path(in: CGRect(x: 0, y: 0, width: 80, height: 30)).boundingRect
    #expect(abs(bounds.minX) < 0.01 && abs(bounds.maxX - 80) < 0.01)
    #expect(abs(bounds.minY) < 0.01 && abs(bounds.maxY - 30) < 0.01)
}

@Test func aShallowTongueClampsItsFlareAndRadius() {
    let tongue = TongueShape(width: 40, depth: 6, flare: 10, radius: 12, upward: false)
    let bounds = tongue.path(in: CGRect(x: 0, y: 0, width: 60, height: 6)).boundingRect
    #expect(abs(bounds.width - (40 + 2 * 2.7)) < 0.01)
    #expect(bounds.height <= 6.001)
}

@Test func anUpwardTongueMirrors() {
    let rect = CGRect(x: 0, y: 0, width: 80, height: 30)
    let down = TongueShape(width: 60, depth: 30, flare: 10, radius: 12, upward: false).path(in: rect)
    let up = TongueShape(width: 60, depth: 30, flare: 10, radius: 12, upward: true).path(in: rect)
    // Just outside the body's left side: inside the flare at the edge it hangs from, outside at the far end.
    #expect(down.contains(CGPoint(x: 9, y: 1)))
    #expect(!down.contains(CGPoint(x: 9, y: 29)))
    #expect(up.contains(CGPoint(x: 9, y: 29)))
    #expect(!up.contains(CGPoint(x: 9, y: 1)))
}

// MARK: Springs

@Test @MainActor func theBulgeGrowsTowardItsProximity() {
    let clock = SpringClock(manual: true)
    let bulge = DropZoneBulge(clock: clock)
    bulge.approach(proximity: 0.5, x: 300)
    #expect(bulge.isShowing)
    clock.advance(1)
    #expect(abs(bulge.width.value - (30 + 58 * 0.5)) < 0.5)
    #expect(abs(bulge.depth.value - (4 + 28 * pow(0.5, 1.4))) < 0.5)
    #expect(abs(bulge.centre.value - 300) < 0.5)
    #expect(abs(bulge.opacity.value - 1) < 0.01)
}

@Test @MainActor func underReduceMotionOnlyItsOpacityFollows() {
    let clock = SpringClock(manual: true)
    clock.reduceMotion = true
    let bulge = DropZoneBulge(clock: clock)
    bulge.approach(proximity: 0.5, x: 300)
    #expect(bulge.width.value == 88)
    #expect(bulge.depth.value == 32)
    clock.advance(1)
    #expect(abs(bulge.opacity.value - 0.5) < 0.01)
}

@Test @MainActor func flatteningRetractsTheBulgeThenHidesIt() {
    let clock = SpringClock(manual: true)
    let bulge = DropZoneBulge(clock: clock)
    var hidden = 0
    bulge.onHidden = { hidden += 1 }
    bulge.approach(proximity: 1, x: 300)
    clock.advance(1)
    bulge.flatten()
    clock.advance(1)
    #expect(abs(bulge.depth.value) < 0.5)
    #expect(abs(bulge.opacity.value) < 0.01)
    #expect(!bulge.isShowing)
    #expect(hidden == 1)
}

private let barSize = CGSize(width: 1000, height: 32)

@Test func theBulgeTakesAVerticalGradientsColorAtTheEdgeItGrowsFrom() throws {
    let top = HexColor(0x3d4556c7), bottom = HexColor(0x1a1e26a3)
    let gradient = try JSONDecoder().decode(BackgroundFill.self,
                                            from: Data(##"{"gradient": {"colors": ["#3d4556c7", "#1a1e26a3"], "angle": 180}}"##.utf8))
    let look = DropZoneLook(barFill: gradient, glass: GlassSettings(), popup: WidgetStyle())
    #expect(look.edgeFill(upward: false, at: 0.3, barSize: barSize) == .color(bottom))
    #expect(look.edgeFill(upward: true, at: 0.3, barSize: barSize) == .color(top))
    let plain = DropZoneLook(barFill: .color(top), glass: GlassSettings(), popup: WidgetStyle())
    #expect(plain.edgeFill(upward: false, at: 0.3, barSize: barSize) == .color(top))
}

@Test func aGradientThatFadesInAttachesTheBulgeWhereTheBarIsFilled() throws {
    let gradient = try JSONDecoder().decode(BackgroundFill.self,
                                            from: Data(##"{"gradient": {"colors": ["#00000000", "#3d4556ff"]}}"##.utf8))
    let look = DropZoneLook(barFill: gradient, glass: GlassSettings(), popup: WidgetStyle())
    #expect(look.attached(dark: true, upward: false, at: 0.75, barSize: barSize))
    #expect(!look.attached(dark: true, upward: false, at: 0, barSize: barSize))
}

@Test func theBulgeTakesAHorizontalGradientsColorWhereItMeetsTheBar() throws {
    let gradient = try JSONDecoder().decode(BackgroundFill.self,
                                            from: Data(##"{"gradient": {"colors": ["#000000ff", "#00ff00ff", "#0000ffff"]}}"##.utf8))
    let look = DropZoneLook(barFill: gradient, glass: GlassSettings(), popup: WidgetStyle())
    #expect(look.edgeFill(upward: false, at: 0, barSize: barSize) == .color(HexColor(0x000000ff)))
    #expect(look.edgeFill(upward: false, at: 0.125, barSize: barSize) == .color(HexColor(0x004000ff)))
    #expect(look.edgeFill(upward: true, at: 0.625, barSize: barSize) == .color(HexColor(0x00bf40ff)))
    #expect(look.edgeFill(upward: false, at: 1, barSize: barSize) == .color(HexColor(0x0000ffff)))
}

@MainActor private func lookStore(_ json: String) throws -> BarStore {
    let store = BarStore(configurationURL: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json"))
    store.configuration = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))
    store.barPresentation.preparePresentations()
    return store
}

@Test @MainActor func theBulgeWearsTheBarsOwnAppearance() throws {
    let dark = try lookStore(##"{"bar": {"appearance": "dark"}, "widgets": []}"##)
    #expect(DropZoneLook.resolve(store: dark, kind: .monitor, menuBar: .light)?.colorScheme == .dark)
    let wallpaper = try lookStore(##"{"bar": {"followsWallpaper": true}, "widgets": []}"##)
    #expect(DropZoneLook.resolve(store: wallpaper, kind: .monitor, menuBar: .light)?.colorScheme == .light)
    let system = try lookStore(##"{"bar": {}, "widgets": []}"##)
    #expect(DropZoneLook.resolve(store: system, kind: .monitor, menuBar: .light)?.colorScheme == nil)
}

@Test @MainActor func theBulgesLookChangesWithTheBarsFill() throws {
    let plain = try lookStore(##"{"bar": {"background": "#202020ff"}, "widgets": []}"##)
    let tinted = try lookStore(##"{"bar": {"background": "#3d4556ff"}, "widgets": []}"##)
    let look = try #require(DropZoneLook.resolve(store: plain, kind: .monitor, menuBar: nil))
    #expect(DropZoneLook.resolve(store: plain, kind: .monitor, menuBar: nil) == look)
    #expect(DropZoneLook.resolve(store: tinted, kind: .monitor, menuBar: nil) != look)
}

@Test @MainActor func theBulgeStaysAlongTheBar() {
    let bar = CGRect(x: 100, y: 950, width: 800, height: 32)
    let reach = CGFloat(DropZoneBulge.width(1) / 2 + 20)
    #expect(DropZoneBulge.centre(for: 100, along: bar) == 100 + reach)
    #expect(DropZoneBulge.centre(for: 900, along: bar) == 900 - reach)
    #expect(DropZoneBulge.centre(for: 420, along: bar) == 420)
    #expect(DropZoneBulge.centre(for: 110, along: CGRect(x: 100, y: 950, width: 100, height: 32)) == 150)
}

@Test @MainActor func theBulgeJoinsSpacesAsItsBarDoes() {
    let panel = DropZoneBulgePanel()
    let behavior = NSWindow.CollectionBehavior.bar(showOnFullScreen: false)
    let frame = panel.place(edge: CGRect(x: 100, y: 950, width: 800, height: 32), upward: false, level: .statusBar, behavior: behavior)
    #expect(panel.collectionBehavior == behavior)
    #expect(frame == CGRect(x: 60, y: 886, width: 880, height: 64))
}
