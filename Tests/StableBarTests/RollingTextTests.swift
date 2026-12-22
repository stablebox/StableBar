import AppKit
import QuartzCore
import SwiftUI
import Testing
@testable import StableBar

@Test func rollingTextPlanDiffsDigitsAndDirection() {
    // Single changed digit counting up: only the changed digit rolls, prefix and suffix stay put.
    #expect(RollingTextPlan.plan(from: "24%", to: "25%", transition: .numeric) == .numeric([
        .keep(oldIndex: 0, newIndex: 0),
        .replace(oldIndex: 1, newIndex: 1, direction: .up),
        .keep(oldIndex: 2, newIndex: 2)
    ]))

    // Single changed digit counting down.
    #expect(RollingTextPlan.plan(from: "25%", to: "24%", transition: .numeric) == .numeric([
        .keep(oldIndex: 0, newIndex: 0),
        .replace(oldIndex: 1, newIndex: 1, direction: .down),
        .keep(oldIndex: 2, newIndex: 2)
    ]))

    // Growing digit count aligns from the ones place so `%` stays anchored and `1` rolls in.
    #expect(RollingTextPlan.plan(from: "9%", to: "10%", transition: .numeric) == .numeric([
        .insert(newIndex: 0, direction: .up),
        .replace(oldIndex: 0, newIndex: 1, direction: .up),
        .keep(oldIndex: 1, newIndex: 2)
    ]))

    // Shrinking digit count rolls out the leading digit downward.
    #expect(RollingTextPlan.plan(from: "100%", to: "99%", transition: .numeric) == .numeric([
        .remove(oldIndex: 0, direction: .down),
        .replace(oldIndex: 1, newIndex: 0, direction: .down),
        .replace(oldIndex: 2, newIndex: 1, direction: .down),
        .keep(oldIndex: 3, newIndex: 2)
    ]))

    // Compound colon-joined clock/elapsed time rolls coherently in the overall direction.
    #expect(RollingTextPlan.plan(from: "1:59", to: "2:00", transition: .numeric) == .numeric([
        .replace(oldIndex: 0, newIndex: 0, direction: .up),
        .keep(oldIndex: 1, newIndex: 1),
        .replace(oldIndex: 2, newIndex: 2, direction: .up),
        .replace(oldIndex: 3, newIndex: 3, direction: .up)
    ]))
    #expect(RollingTextPlan.plan(from: "2:00", to: "1:59", transition: .numeric) == .numeric([
        .replace(oldIndex: 0, newIndex: 0, direction: .down),
        .keep(oldIndex: 1, newIndex: 1),
        .replace(oldIndex: 2, newIndex: 2, direction: .down),
        .replace(oldIndex: 3, newIndex: 3, direction: .down)
    ]))

    // Negative numbers invert unsigned comparison so -4 -> -3 rolls up.
    #expect(RollingTextPlan.plan(from: "-4°", to: "-3°", transition: .numeric) == .numeric([
        .keep(oldIndex: 0, newIndex: 0),
        .replace(oldIndex: 1, newIndex: 1, direction: .up),
        .keep(oldIndex: 2, newIndex: 2)
    ]))

    // Independent numbers in one string each take their own direction (" ↑" stays one shaped literal unit).
    #expect(RollingTextPlan.plan(from: "↓12 ↑5", to: "↓10 ↑8", transition: .numeric) == .numeric([
        .keep(oldIndex: 0, newIndex: 0),
        .keep(oldIndex: 1, newIndex: 1),
        .replace(oldIndex: 2, newIndex: 2, direction: .down),
        .keep(oldIndex: 3, newIndex: 3),
        .replace(oldIndex: 4, newIndex: 4, direction: .up)
    ]))

    // Decimal fractions compare by place value (0.9 > 0.10) and align left-to-right from the decimal point.
    #expect(RollingTextPlan.plan(from: "0.9", to: "0.10", transition: .numeric) == .numeric([
        .keep(oldIndex: 0, newIndex: 0),
        .keep(oldIndex: 1, newIndex: 1),
        .replace(oldIndex: 2, newIndex: 2, direction: .down),
        .insert(newIndex: 3, direction: .down)
    ]))
    #expect(RollingTextPlan.plan(from: "0.10", to: "0.9", transition: .numeric) == .numeric([
        .keep(oldIndex: 0, newIndex: 0),
        .keep(oldIndex: 1, newIndex: 1),
        .replace(oldIndex: 2, newIndex: 2, direction: .up),
        .remove(oldIndex: 3, direction: .up)
    ]))
    // Trailing punctuation does not turn a decimal fraction into a multi-dot version.
    #expect(RollingTextPlan.plan(from: "0.9.", to: "0.10.", transition: .numeric) == .numeric([
        .keep(oldIndex: 0, newIndex: 0),
        .keep(oldIndex: 1, newIndex: 1),
        .replace(oldIndex: 2, newIndex: 2, direction: .down),
        .insert(newIndex: 3, direction: .down),
        .keep(oldIndex: 3, newIndex: 4)
    ]))
    // Multi-dot version strings keep integer right-alignment (1.2.9 < 1.2.10 rolls up).
    #expect(RollingTextPlan.plan(from: "1.2.9", to: "1.2.10", transition: .numeric) == .numeric([
        .keep(oldIndex: 0, newIndex: 0),
        .keep(oldIndex: 1, newIndex: 1),
        .keep(oldIndex: 2, newIndex: 2),
        .keep(oldIndex: 3, newIndex: 3),
        .insert(newIndex: 4, direction: .up),
        .replace(oldIndex: 4, newIndex: 5, direction: .up)
    ]))

    // Non-numeric text and structural changes cross-fade; equal text is unchanged.
    #expect(RollingTextPlan.plan(from: "64", to: "64", transition: .numeric) == .unchanged)
    #expect(RollingTextPlan.plan(from: "Safari", to: "Finder", transition: .numeric) == .crossFade)
    #expect(RollingTextPlan.plan(from: "—", to: "14%", transition: .numeric) == .crossFade)
    #expect(RollingTextPlan.plan(from: "12:34", to: "12:35", transition: .roll) == .rollUp)
    #expect(RollingTextPlan.plan(from: "12:34", to: "12:35", transition: .fade) == .crossFade)
    #expect(RollingTextPlan.plan(from: "12:34", to: "12:35", transition: .none) == .unchanged)
}

@Test @MainActor func rollingTextNSViewAnimatesOnlyChangedDigitsInDirection() throws {
    let view = RollingTextNSView(frame: NSRect(x: 0, y: 0, width: 60, height: 18))
    let spec = RollingFontSpec(name: "system", size: 13, weight: "regular", monospacedDigits: true)
    let color = Color.white.resolve(in: EnvironmentValues())
    let animation = WidgetAnimation(curve: .smooth, duration: 0.35)

    view.configure(text: "24%", fontSpec: spec, color: color, alignment: .trailing,
                   transition: .numeric, animation: animation, scale: 2)
    view.layoutSubtreeIfNeeded()
    try #require(view.activeLayers.count == 3)
    let layerTwo = view.activeLayers[0]
    let layerFour = view.activeLayers[1]
    let layerPercent = view.activeLayers[2]
    #expect(layerTwo.animationKeys() == nil)
    #expect(layerFour.animationKeys() == nil)
    #expect(layerPercent.animationKeys() == nil)

    // Roll up 24% -> 25%: '2' and '%' reuse their layers with no animations, only '4' -> '5' animates up.
    view.configure(text: "25%", fontSpec: spec, color: color, alignment: .trailing,
                   transition: .numeric, animation: animation, scale: 2)
    view.layoutSubtreeIfNeeded()
    try #require(view.activeLayers.count == 3)
    #expect(view.activeLayers[0] === layerTwo)
    #expect(view.activeLayers[2] === layerPercent)
    #expect(view.activeLayers[1] !== layerFour)
    #expect(layerTwo.animationKeys() == nil)
    #expect(layerPercent.animationKeys() == nil)

    let enteringUp = try #require(view.activeLayers[1].animation(forKey: "position.y") as? CABasicAnimation)
    let enterUpFrom = try #require(enteringUp.fromValue as? CGFloat)
    let enterUpTo = try #require(enteringUp.toValue as? CGFloat)
    #expect(enterUpFrom > enterUpTo, "Counting up enters from below in flipped coordinates")

    let exitingUp = try #require(layerFour.animation(forKey: "position.y") as? CABasicAnimation)
    let exitUpFrom = try #require(exitingUp.fromValue as? CGFloat)
    let exitUpTo = try #require(exitingUp.toValue as? CGFloat)
    #expect(exitUpTo < exitUpFrom, "Counting up exits upward in flipped coordinates")

    // Roll down 25% -> 24%: new digit enters from above and old digit exits downward.
    let layerFive = view.activeLayers[1]
    view.configure(text: "24%", fontSpec: spec, color: color, alignment: .trailing,
                   transition: .numeric, animation: animation, scale: 2)
    view.layoutSubtreeIfNeeded()
    try #require(view.activeLayers.count == 3)
    let enteringDown = try #require(view.activeLayers[1].animation(forKey: "position.y") as? CABasicAnimation)
    let enterDownFrom = try #require(enteringDown.fromValue as? CGFloat)
    let enterDownTo = try #require(enteringDown.toValue as? CGFloat)
    #expect(enterDownFrom < enterDownTo, "Counting down enters from above in flipped coordinates")

    let exitingDown = try #require(layerFive.animation(forKey: "position.y") as? CABasicAnimation)
    let exitDownFrom = try #require(exitingDown.fromValue as? CGFloat)
    let exitDownTo = try #require(exitingDown.toValue as? CGFloat)
    #expect(exitDownTo > exitDownFrom, "Counting down exits downward in flipped coordinates")
}

@Test @MainActor func rollingTextRendersRightSideUpAndCachesGlyphs() throws {
    let spec = RollingFontSpec(name: "system", size: 16, weight: "bold", monospacedDigits: true)
    let color = Color.white.resolve(in: EnvironmentValues())

    // Repeated lookups hit the cache and return the same CGImage.
    let first = try #require(RollingGlyphCache.shared.glyph(for: "7", fontSpec: spec, color: color, scale: 2))
    let second = try #require(RollingGlyphCache.shared.glyph(for: "7", fontSpec: spec, color: color, scale: 2))
    #expect(first.image === second.image)

    // Render "7" in a real offscreen window to verify Core Animation draws it right-side-up:
    // the horizontal bar of "7" puts much more ink in the top half than the bottom half.
    let size = NSSize(width: 24, height: 24)
    let view = RollingTextNSView(frame: NSRect(origin: .zero, size: size))
    let window = NSWindow(contentRect: NSRect(x: -9000, y: -6000, width: size.width, height: size.height),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.isOpaque = false
    window.backgroundColor = .clear
    window.contentView = view
    window.orderFrontRegardless()
    defer { window.orderOut(nil) }

    view.configure(text: "7", fontSpec: spec, color: color, alignment: .center,
                   transition: .numeric, animation: WidgetAnimation(), scale: 2)
    view.layoutSubtreeIfNeeded()

    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 48, pixelsHigh: 48,
                                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    bitmap.size = size
    view.cacheDisplay(in: view.bounds, to: bitmap)

    let data = try #require(bitmap.bitmapData)
    var topInk = 0
    var bottomInk = 0
    for y in 0..<bitmap.pixelsHigh {
        for x in 0..<bitmap.pixelsWide {
            let alpha = Int(data[y * bitmap.bytesPerRow + x * 4 + 3])
            if y < bitmap.pixelsHigh / 2 { topInk += alpha } else { bottomInk += alpha }
        }
    }
    #expect(topInk > 0 && bottomInk > 0, "Glyph must actually paint into the bitmap")
    #expect(topInk > bottomInk, "Digit '7' has its crossbar in the top half, proving right-side-up orientation (top=\(topInk), bottom=\(bottomInk))")
}

/// Text whose frame comes from one font and whose glyphs come from another clips, or draws in the wrong weight.
@Test(arguments: ["system", "Georgia", "Georgia-Italic", "Futura-CondensedMedium", "Menlo", "Helvetica Neue", "System"],
      ["regular", "medium", "bold"])
@MainActor func rollingTextIsAsWideAsTextThatDoesntRoll(name: String, weight: String) throws {
    let style = WidgetStyle(fontName: name, fontSize: 40, fontWeight: weight)
    let text = "Wed 1048%"
    let line = RollingGlyphCache.ctLine(for: text, font: RollingFontSpec(style: style, monospacedDigits: true).makeNSFont(), color: .black)
    let still = NSHostingView(rootView: Text(text).monospacedDigit().font(WidgetAppearance(style, defaults: WidgetStyle()).font).fixedSize())
    #expect(abs(still.fittingSize.width - CTLineGetTypographicBounds(line, nil, nil, nil)) <= 1.5)
}

@Test func aFontNameKeepsItsOwnFace() {
    func face(_ name: String, _ weight: String) -> String? { WidgetFont.installed(name: name, size: 13, weight: weight)?.fontName }
    #expect(face("Georgia", "bold") == "Georgia-Bold")
    #expect(face("Georgia-Italic", "regular") == "Georgia-Italic")
    #expect(face("Georgia-Italic", "bold") == "Georgia-BoldItalic")
    #expect(face("Futura-CondensedMedium", "regular") == "Futura-CondensedMedium")
    #expect(face("System", "bold") == nil)
}

/// The bar measures a widget in a hidden copy whose text doesn't roll, then gives the rolling text that width.
@Test(arguments: ["Georgia", "Georgia-Italic", "Futura-CondensedMedium", "System"], ["regular", "bold"])
@MainActor func rollingTextFitsTheWidthTheBarMeasures(name: String, weight: String) async throws {
    let configuration = try JSONDecoder().decode(Configuration.self, from: Data(#"""
    {"bar":{"height":36,"motion":"smooth"},"defaults":{"fontName":"\#(name)","fontSize":13.5,"fontWeight":"\#(weight)"},
     "widgets":[{"id":"level","type":"text","position":"left","text":"100%","layout":{"type":"field","field":"text"}}]}
    """#.utf8))
    let bar = OffscreenBar(configuration: configuration, display: BarDisplay(id: 1, isBuiltIn: false, isMain: true, notch: nil),
                           width: 400, reduceMotion: false)
    defer { bar.close() }
    try await awaitCondition {
        bar.host.layoutSubtreeIfNeeded()
        return findRollingNSView(in: bar.host)?.activeLayers.isEmpty == false
    }
    await bar.settle()
    let view = try #require(findRollingNSView(in: bar.host))
    let font = RollingFontSpec(style: WidgetStyle(fontName: name, fontSize: 13.5, fontWeight: weight), monospacedDigits: false).makeNSFont()
    let drawn = CTLineGetTypographicBounds(RollingGlyphCache.ctLine(for: "100%", font: font, color: .black), nil, nil, nil)
    #expect(view.bounds.width + 1 >= drawn, "The text is \(drawn) points wide, its view \(view.bounds.width)")
}

@Test @MainActor func rollingTextTruncatesWhenNarrowerThanContent() throws {
    let view = RollingTextNSView(frame: NSRect(x: 0, y: 0, width: 32, height: 18))
    let spec = RollingFontSpec(name: "system", size: 13, weight: "regular", monospacedDigits: false)
    let color = Color.white.resolve(in: EnvironmentValues())

    view.configure(text: "A very long meeting title", fontSpec: spec, color: color, alignment: .leading,
                   transition: .numeric, animation: WidgetAnimation(), scale: 2)
    view.layoutSubtreeIfNeeded()
    #expect(view.activeLayers.count == 1, "Truncated lines draw as a single ellipsized layer")

    // When the field is narrower than even the ellipsis, the raster bitmap must still stay bounded.
    let narrow = RollingTextNSView(frame: NSRect(x: 0, y: 0, width: 4, height: 18))
    narrow.configure(text: String(repeating: "W", count: 1000), fontSpec: spec, color: color, alignment: .leading,
                     transition: .numeric, animation: WidgetAnimation(), scale: 2)
    narrow.layoutSubtreeIfNeeded()
    #expect(narrow.activeLayers.count == 1)
    let layer = try #require(narrow.activeLayers.first)
    let contents = try #require(layer.contents)
    let image = contents as! CGImage
    #expect(layer.bounds.width <= 12, "Narrow field layer width must stay bounded (got \(layer.bounds.width))")
    #expect(image.width <= 24, "Narrow field bitmap width at 2x must stay bounded (got \(image.width))")
}

@Test @MainActor func trailingAlignedGrowthKeepsSuffixAnchored() throws {
    let view = RollingTextNSView(frame: NSRect(x: 0, y: 0, width: 22, height: 18))
    let spec = RollingFontSpec(name: "system", size: 13, weight: "regular", monospacedDigits: true)
    let color = Color.white.resolve(in: EnvironmentValues())
    let animation = WidgetAnimation(curve: .smooth, duration: 0.35)

    view.configure(text: "9%", fontSpec: spec, color: color, alignment: .trailing,
                   transition: .numeric, animation: animation, scale: 2)
    view.layoutSubtreeIfNeeded()
    try #require(view.activeLayers.count == 2)
    let percentLayer = view.activeLayers[1]

    // Simulate SwiftUI widening the trailing-aligned view when "9%" grows to "10%".
    view.frame = NSRect(x: 0, y: 0, width: 30, height: 18)
    view.configure(text: "10%", fontSpec: spec, color: color, alignment: .trailing,
                   transition: .numeric, animation: animation, scale: 2)
    view.layoutSubtreeIfNeeded()

    try #require(view.activeLayers.count == 3)
    #expect(view.activeLayers[2] === percentLayer)
    #expect(percentLayer.animation(forKey: "position.x") == nil && percentLayer.animation(forKey: "position.y") == nil,
            "Trailing-aligned '%' stays locked to its screen position without horizontal drift")
}

@Test @MainActor func adaptiveHexColorResolvesDifferentlyAcrossColorSchemes() {
    let adaptive = HexColor(light: 0x112233ff, dark: 0xeeffccff).color
    var lightEnv = EnvironmentValues()
    lightEnv.colorScheme = .light
    var darkEnv = EnvironmentValues()
    darkEnv.colorScheme = .dark
    #expect(adaptive.resolve(in: lightEnv) != adaptive.resolve(in: darkEnv))
    #expect(Color.primary.resolve(in: lightEnv) != Color.primary.resolve(in: darkEnv))
}

@Test @MainActor func rollingTextMatchesSwiftUITextInkPlacementInWindow() async throws {
    func inkStats(of view: NSView, size: NSSize) throws -> (bounds: CGRect, totalAlpha: Int) {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let data = try #require(bitmap.bitmapData)
        var minX = bitmap.pixelsWide, maxX = -1, minY = bitmap.pixelsHigh, maxY = -1
        var totalAlpha = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                let alpha = Int(data[y * bitmap.bytesPerRow + x * 4 + 3])
                totalAlpha += alpha
                if alpha > 20 {
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        let bounds = maxX >= minX ? CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1) : .zero
        return (bounds, totalAlpha)
    }

    let size = NSSize(width: 60, height: 22)
    let spec = RollingFontSpec(name: "system", size: 13, weight: "regular", monospacedDigits: true)
    let style = WidgetStyle(foreground: HexColor(0xffffffff), fontSize: 13)
    let appearance = WidgetAppearance(style, defaults: WidgetStyle())

    let swiftUIHost = NSHostingView(rootView: Text("24%").font(appearance.font).foregroundStyle(appearance.foreground).monospacedDigit().lineLimit(1).frame(width: size.width, height: size.height, alignment: .trailing))
    let rollingHost = NSHostingView(rootView: RollingText(text: "24%", fontSpec: spec, foreground: appearance.foreground, alignment: .trailing, transition: .numeric, animation: WidgetAnimation()).font(appearance.font).foregroundStyle(appearance.foreground).frame(width: size.width, height: size.height, alignment: .trailing))

    func makeWindow(_ content: NSView) -> NSWindow {
        content.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(x: -9000, y: -6000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = content
        window.orderFrontRegardless()
        return window
    }

    let w1 = makeWindow(swiftUIHost)
    let w2 = makeWindow(rollingHost)
    defer { w1.orderOut(nil); w2.orderOut(nil) }

    // Wait until RollingText's async `.task` mounts its native layer.
    try await awaitCondition {
        rollingHost.layoutSubtreeIfNeeded()
        return findRollingNSView(in: rollingHost)?.activeLayers.count == 3
    }
    swiftUIHost.layoutSubtreeIfNeeded()
    rollingHost.layoutSubtreeIfNeeded()

    let expected = try inkStats(of: swiftUIHost, size: size)
    let actual = try inkStats(of: rollingHost, size: size)
    #expect(!expected.bounds.isEmpty && !actual.bounds.isEmpty)
    // At 2x scale, 3 pixels = 1.5 pt tolerance for CoreText vs SwiftUI subpixel rasterization.
    #expect(abs(actual.bounds.minX - expected.bounds.minX) <= 3, "minX actual=\(actual.bounds.minX) expected=\(expected.bounds.minX)")
    #expect(abs(actual.bounds.maxX - expected.bounds.maxX) <= 3, "maxX actual=\(actual.bounds.maxX) expected=\(expected.bounds.maxX)")
    #expect(abs(actual.bounds.minY - expected.bounds.minY) <= 3, "minY actual=\(actual.bounds.minY) expected=\(expected.bounds.minY)")
    #expect(abs(actual.bounds.maxY - expected.bounds.maxY) <= 3, "maxY actual=\(actual.bounds.maxY) expected=\(expected.bounds.maxY)")
    let alphaRatio = Double(actual.totalAlpha) / Double(max(expected.totalAlpha, 1))
    #expect(abs(alphaRatio - 1.0) <= 0.1,
            "Glyph ink coverage should match SwiftUI text (actual=\(actual.totalAlpha), expected=\(expected.totalAlpha), ratio=\(alphaRatio))")
}

@MainActor @Observable private final class CounterModel {
    var text = "24%"
}

private struct CounterHostContent: View {
    let model: CounterModel
    let spec = RollingFontSpec(name: "system", size: 13, weight: "regular", monospacedDigits: true)

    var body: some View {
        RollingText(text: model.text, fontSpec: spec, foreground: .white, alignment: .trailing,
                    transition: .numeric, animation: WidgetAnimation(curve: .smooth, duration: 0.35))
            .font(.system(size: 13))
            .foregroundStyle(.white)
            .frame(width: 60, height: 22, alignment: .trailing)
    }
}

private final class LayoutCountingHostingView<Content: View>: NSHostingView<Content> {
    var layoutCalls = 0
    override func layout() {
        layoutCalls += 1
        super.layout()
    }
}

@Test @MainActor func rollingTextDoesNotTickSwiftUILayoutDuringAnimation() async throws {
    let model = CounterModel()
    let host = LayoutCountingHostingView(rootView: CounterHostContent(model: model))
    host.frame = NSRect(x: 0, y: 0, width: 60, height: 22)
    let window = NSWindow(contentRect: NSRect(x: -9000, y: -6000, width: 60, height: 22),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFrontRegardless()
    defer { window.orderOut(nil) }

    try await awaitCondition {
        host.layoutSubtreeIfNeeded()
        return findRollingNSView(in: host)?.activeLayers.count == 3
    }
    let rollingView = try #require(findRollingNSView(in: host))

    // Trigger a digit roll and verify Core Animation runs it without waking NSHostingView per frame.
    host.layoutCalls = 0
    model.text = "25%"
    try await awaitCondition {
        rollingView.transitionCount == 1
    }
    let layoutsAtStart = host.layoutCalls
    // Check that nothing wakes SwiftUI while the 350ms Core Animation roll plays.
    try await Task.sleep(for: .milliseconds(250))
    #expect(host.layoutCalls == layoutsAtStart,
            "SwiftUI layout must stay quiet while Core Animation rolls digits (before=\(layoutsAtStart), after=\(host.layoutCalls))")
}

@MainActor private func findRollingNSView(in view: NSView) -> RollingTextNSView? {
    if let match = view as? RollingTextNSView { return match }
    for child in view.subviews {
        if let match = findRollingNSView(in: child) { return match }
    }
    return nil
}

@Test @MainActor func immediateRebuildClearsInFlightExitingLayers() throws {
    let view = RollingTextNSView(frame: NSRect(x: 0, y: 0, width: 60, height: 18))
    let spec = RollingFontSpec(name: "system", size: 13, weight: "regular", monospacedDigits: true)
    let white = Color.white.resolve(in: EnvironmentValues())
    let red = Color.red.resolve(in: EnvironmentValues())
    let animation = WidgetAnimation(curve: .smooth, duration: 0.35)

    view.configure(text: "24%", fontSpec: spec, color: white, alignment: .trailing,
                   transition: .numeric, animation: animation, scale: 2)
    view.layoutSubtreeIfNeeded()
    view.configure(text: "25%", fontSpec: spec, color: white, alignment: .trailing,
                   transition: .numeric, animation: animation, scale: 2)
    view.layoutSubtreeIfNeeded()
    let staleOutgoing = try #require(view.exitingLayers.first)

    // A color change mid-roll triggers an immediate rebuild and must detach stale outgoing layers.
    view.configure(text: "25%", fontSpec: spec, color: red, alignment: .trailing,
                   transition: .numeric, animation: animation, scale: 2)
    view.layoutSubtreeIfNeeded()
    #expect(view.exitingLayers.isEmpty)
    #expect(staleOutgoing.superlayer == nil)
}

@Test @MainActor func zeroBoundsUpdateDoesNotAdvanceRenderedBaseline() throws {
    let view = RollingTextNSView(frame: NSRect(x: 0, y: 0, width: 40, height: 18))
    let spec = RollingFontSpec(name: "system", size: 13, weight: "regular", monospacedDigits: true)
    let color = Color.white.resolve(in: EnvironmentValues())
    let animation = WidgetAnimation(curve: .smooth, duration: 0.35)

    view.configure(text: "12", fontSpec: spec, color: color, alignment: .trailing,
                   transition: .numeric, animation: animation, scale: 2)
    view.layoutSubtreeIfNeeded()
    try #require(view.activeLayers.count == 2)
    let originalFirst = view.activeLayers[0]

    // Receiving "34" while collapsed to zero width must not advance the rendered baseline.
    view.frame = .zero
    view.configure(text: "34", fontSpec: spec, color: color, alignment: .trailing,
                   transition: .numeric, animation: animation, scale: 2)
    view.layoutSubtreeIfNeeded()

    // Returning to positive bounds with "35" diffs against the still-drawn "12", replacing both digits.
    view.frame = NSRect(x: 0, y: 0, width: 40, height: 18)
    view.configure(text: "35", fontSpec: spec, color: color, alignment: .trailing,
                   transition: .numeric, animation: animation, scale: 2)
    view.layoutSubtreeIfNeeded()
    try #require(view.activeLayers.count == 2)
    #expect(view.activeLayers[0] !== originalFirst, "First digit must update to '3' instead of keeping stale '1'")
    let expectedThree = try #require(RollingGlyphCache.shared.glyph(for: "3", fontSpec: spec, color: color, scale: 2))
    let renderedContents = try #require(view.activeLayers[0].contents)
    #expect((renderedContents as! CGImage) === expectedThree.image)
}

@Test @MainActor func contextualShapingPreservesWholeShapedLinesAndLiteralRuns() {
    let view = RollingTextNSView(frame: NSRect(x: 0, y: 0, width: 120, height: 22))
    let spec = RollingFontSpec(name: "system", size: 13, weight: "regular", monospacedDigits: false)
    let color = Color.white.resolve(in: EnvironmentValues())
    let animation = WidgetAnimation(curve: .smooth, duration: 0.35)

    // Arabic text (and RTL text mixed with digits) renders as a single shaped Core Text line.
    for sample in ["سلام", "سلام 12"] {
        view.configure(text: sample, fontSpec: spec, color: color, alignment: .leading,
                       transition: .numeric, animation: animation, scale: 2)
        view.layoutSubtreeIfNeeded()
        #expect(view.activeLayers.count == 1, "Shaped/RTL text '\(sample)' must stay in one whole Core Text line")
    }

    // LTR text with ligatures and digits keeps the literal run shaped together while rolling digits individually.
    view.configure(text: "office 12", fontSpec: spec, color: color, alignment: .leading,
                   transition: .numeric, animation: animation, scale: 2)
    view.layoutSubtreeIfNeeded()
    #expect(view.activeLayers.count == 3, "'office ' stays one shaped literal layer alongside digits '1' and '2'")
}

@Test @MainActor func interruptedDigitRollPreservesSpringVelocity() throws {
    var clock: CFTimeInterval = 100
    let view = RollingTextNSView(frame: NSRect(x: 0, y: 0, width: 60, height: 18))
    view.now = { clock }
    let spec = RollingFontSpec(name: "system", size: 13, weight: "regular", monospacedDigits: true)
    let color = Color.white.resolve(in: EnvironmentValues())
    let animation = WidgetAnimation(curve: .smooth, duration: 0.35)

    view.configure(text: "24%", fontSpec: spec, color: color, alignment: .trailing,
                   transition: .numeric, animation: animation, scale: 2)
    view.layoutSubtreeIfNeeded()

    // Start rolling '4' -> '5' upward.
    view.configure(text: "25%", fontSpec: spec, color: color, alignment: .trailing,
                   transition: .numeric, animation: animation, scale: 2)
    view.layoutSubtreeIfNeeded()
    try #require(view.activeLayers.count == 3)
    let layerFive = view.activeLayers[1]

    // Advance 50ms into the upward roll, then interrupt by rolling to '6'.
    clock += 0.05
    view.configure(text: "26%", fontSpec: spec, color: color, alignment: .trailing,
                   transition: .numeric, animation: animation, scale: 2)
    view.layoutSubtreeIfNeeded()

    let retargeted = try #require(layerFive.animation(forKey: "position.y") as? CASpringAnimation)
    #expect(retargeted.initialVelocity > 0,
            "Interrupting an upward-moving digit to keep exiting upward must preserve positive spring velocity (got \(retargeted.initialVelocity))")

    // Reversing direction mid-roll (26% -> 25%) carries negative normalized velocity so the spring arcs smoothly.
    try #require(view.activeLayers.count == 3)
    let layerSix = view.activeLayers[1]
    clock += 0.05
    view.configure(text: "25%", fontSpec: spec, color: color, alignment: .trailing,
                   transition: .numeric, animation: animation, scale: 2)
    view.layoutSubtreeIfNeeded()
    let reversed = try #require(layerSix.animation(forKey: "position.y") as? CASpringAnimation)
    #expect(reversed.initialVelocity < 0,
            "Reversing an upward-moving digit downward must carry negative normalized velocity (got \(reversed.initialVelocity))")
}

@Test @MainActor func rollingTextKeepsAccessibilityValueWhenLiveStandaloneAndInButton() async throws {
    let endAccessibility = beginEnhancedAccessibility()
    defer { endAccessibility() }

    let model = CounterModel()
    struct Probe: View {
        let model: CounterModel
        let inButton: Bool
        let spec = RollingFontSpec(name: "system", size: 13, weight: "regular", monospacedDigits: true)
        var body: some View {
            let label = RollingText(text: model.text, fontSpec: spec, foreground: .white, alignment: .trailing,
                                    transition: .numeric, animation: WidgetAnimation())
                .font(.system(size: 13))
            if inButton {
                Button {} label: { label }
            } else {
                label
            }
        }
    }

    for inButton in [false, true] {
        model.text = "24%"
        let host = NSHostingView(rootView: Probe(model: model, inButton: inButton).frame(width: 80, height: 24))
        host.frame = NSRect(x: 0, y: 0, width: 80, height: 24)
        let window = NSWindow(contentRect: NSRect(x: -9000, y: -6000, width: 80, height: 24),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        try await awaitCondition {
            host.layoutSubtreeIfNeeded()
            return findRollingNSView(in: host)?.activeLayers.count == 3
        }
        try await awaitCondition {
            host.layoutSubtreeIfNeeded()
            return visibleText(host).contains("24%")
        }

        model.text = "25%"
        try await awaitCondition {
            host.layoutSubtreeIfNeeded()
            let text = visibleText(host)
            return text.contains("25%") && !text.contains("24%")
        }
    }
}

@Test @MainActor func widthChangeRebasesAlreadyExitingDigitsInScreenSpace() throws {
    var clock: CFTimeInterval = 10
    // Place the trailing-aligned view inside a fixed container so right edge stays at x = 60.
    let container = NSView(frame: NSRect(x: 0, y: 0, width: 60, height: 18))
    let view = RollingTextNSView(frame: NSRect(x: 38, y: 0, width: 22, height: 18))
    view.now = { clock }
    container.addSubview(view)

    let spec = RollingFontSpec(name: "system", size: 13, weight: "regular", monospacedDigits: true)
    let color = Color.white.resolve(in: EnvironmentValues())
    let animation = WidgetAnimation(curve: .smooth, duration: 0.35)

    view.configure(text: "8%", fontSpec: spec, color: color, alignment: .trailing,
                   transition: .numeric, animation: animation, scale: 2)
    view.layoutSubtreeIfNeeded()
    try #require(view.activeLayers.count == 2)
    let layerEight = view.activeLayers[0]

    // 8% -> 9%: '8' begins rolling out.
    clock += 0.05
    view.configure(text: "9%", fontSpec: spec, color: color, alignment: .trailing,
                   transition: .numeric, animation: animation, scale: 2)
    view.layoutSubtreeIfNeeded()
    #expect(view.exitingLayers.contains(layerEight))
    let windowXBefore = view.frame.minX + layerEight.position.x

    // 9% -> 10% while '8' is still exiting: trailing-aligned view widens left by 8pt.
    clock += 0.05
    view.frame = NSRect(x: 30, y: 0, width: 30, height: 18)
    view.configure(text: "10%", fontSpec: spec, color: color, alignment: .trailing,
                   transition: .numeric, animation: animation, scale: 2)
    view.layoutSubtreeIfNeeded()

    let windowXAfter = view.frame.minX + layerEight.position.x
    #expect(abs(windowXAfter - windowXBefore) < 0.01,
            "Already-exiting '8' must keep its window-space x when view widens (before=\(windowXBefore), after=\(windowXAfter))")
}

@Test @MainActor func explicitFadeUsesConfiguredDurationAndCurve() throws {
    let view = RollingTextNSView(frame: NSRect(x: 0, y: 0, width: 60, height: 18))
    let spec = RollingFontSpec(name: "system", size: 13, weight: "regular", monospacedDigits: false)
    let color = Color.white.resolve(in: EnvironmentValues())
    let linearOneSecond = WidgetAnimation(curve: .linear, duration: 1.0)

    view.configure(text: "Alpha", fontSpec: spec, color: color, alignment: .leading,
                   transition: .fade, animation: linearOneSecond, scale: 2)
    view.layoutSubtreeIfNeeded()
    let outgoing = try #require(view.activeLayers.first)

    view.configure(text: "Beta", fontSpec: spec, color: color, alignment: .leading,
                   transition: .fade, animation: linearOneSecond, scale: 2)
    view.layoutSubtreeIfNeeded()
    let incoming = try #require(view.activeLayers.first)

    let outAnim = try #require(outgoing.animation(forKey: "opacity") as? CABasicAnimation)
    let inAnim = try #require(incoming.animation(forKey: "opacity") as? CABasicAnimation)
    #expect(outAnim.duration == 1.0)
    #expect(inAnim.duration == 1.0)
    #expect(outAnim.timingFunction == CAMediaTimingFunction(name: .linear))
    #expect(inAnim.timingFunction == CAMediaTimingFunction(name: .linear))

    // Explicit fades below 50 ms honor their configured positive duration instead of clamping to 0.05s.
    let shortLinear = WidgetAnimation(curve: .linear, duration: 0.02)
    view.configure(text: "Gamma", fontSpec: spec, color: color, alignment: .leading,
                   transition: .fade, animation: shortLinear, scale: 2)
    view.layoutSubtreeIfNeeded()
    let shortIncoming = try #require(view.activeLayers.first)
    let shortOut = try #require(incoming.animation(forKey: "opacity") as? CABasicAnimation)
    let shortIn = try #require(shortIncoming.animation(forKey: "opacity") as? CABasicAnimation)
    #expect(abs(shortOut.duration - 0.02) < 1e-6)
    #expect(abs(shortIn.duration - 0.02) < 1e-6)
    #expect(shortOut.timingFunction == CAMediaTimingFunction(name: .linear))
    #expect(shortIn.timingFunction == CAMediaTimingFunction(name: .linear))
}

@Test @MainActor func newlineFieldsStayOnFirstLineAndKeepTransitionAcrossBoundaries() async throws {
    let model = CounterModel()
    model.text = "Ready"
    struct Probe: View {
        let model: CounterModel
        let spec = RollingFontSpec(name: "system", size: 13, weight: "regular", monospacedDigits: false)
        var body: some View {
            RollingText(text: model.text, fontSpec: spec, foreground: .white, alignment: .leading,
                        transition: .roll, animation: WidgetAnimation(curve: .smooth, duration: 0.25))
                .font(.system(size: 13))
                .frame(width: 120, height: 20, alignment: .leading)
        }
    }

    let host = NSHostingView(rootView: Probe(model: model))
    host.frame = NSRect(x: 0, y: 0, width: 120, height: 20)
    let window = NSWindow(contentRect: NSRect(x: -9000, y: -6000, width: 120, height: 20),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFrontRegardless()
    defer { window.orderOut(nil) }

    try await awaitCondition {
        host.layoutSubtreeIfNeeded()
        return findRollingNSView(in: host)?.activeLayers.count == 1
    }
    let rollingView = try #require(findRollingNSView(in: host))

    // Crossing into and back out of a newline value keeps the same view identity and animates both updates.
    model.text = "A\nWideSecondLine"
    try await awaitCondition {
        host.layoutSubtreeIfNeeded()
        return rollingView.transitionCount == 1
    }
    #expect(findRollingNSView(in: host) === rollingView)
    let multilineLayer = try #require(rollingView.activeLayers.first)
    #expect(multilineLayer.bounds.width < 40, "Second line must not be laid out on line one (width=\(multilineLayer.bounds.width))")

    model.text = "Done"
    try await awaitCondition {
        host.layoutSubtreeIfNeeded()
        return rollingView.transitionCount == 2
    }
    #expect(findRollingNSView(in: host) === rollingView)
}

@Test func bezierAxisMotionTracksEasedVelocity() {
    let easeOut = SpringAxisMotion.bezierControlPoints(from: CAMediaTimingFunction(name: .easeOut))
    let track = SpringAxisMotion(from: 0, to: 100, initialVelocity: 0, startTime: 0, duration: 1.0, curve: easeOut)
    let early = track.velocity(at: 0.1)
    let late = track.velocity(at: 0.9)
    #expect(early > 100, "Ease-out moves faster than average speed early on (got \(early))")
    #expect(late < 100 && late > 0, "Ease-out decelerates below average speed near the end (got \(late))")
}
