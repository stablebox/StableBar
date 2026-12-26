import AppKit
import SwiftUI
import Testing
@testable import StableBar

/// An icon drawn by `draw` in a square of 100 points whose y axis runs down.
private func icon(_ draw: @escaping (CGRect) -> Void) -> NSImage {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 100, pixelsHigh: 100, bitsPerSample: 8, samplesPerPixel: 4,
                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.translateBy(x: 0, y: 100)
    context.cgContext.scaleBy(x: 1, y: -1)
    draw(CGRect(x: 0, y: 0, width: 100, height: 100))
    NSGraphicsContext.restoreGraphicsState()
    let image = NSImage(size: NSSize(width: 100, height: 100))
    image.addRepresentation(bitmap)
    return image
}

private func fill(_ gray: CGFloat, _ rect: CGRect) {
    NSColor(srgbRed: gray, green: gray, blue: gray, alpha: 1).setFill()
    rect.fill()
}

/// Counts how often its pixels are read.
private final class CountedImage: NSImage {
    nonisolated(unsafe) var reads = 0

    override func cgImage(forProposedRect rect: UnsafeMutablePointer<NSRect>?, context: NSGraphicsContext?,
                          hints: [NSImageRep.HintKey: Any]?) -> CGImage? {
        reads += 1
        return super.cgImage(forProposedRect: rect, context: context, hints: hints)
    }
}

@Suite struct PixelAppIconTests {
    @Test func anIconFillsTheGridFromTheTopLeft() throws {
        // A clear margin of 20 points around a square: black above, white below, with a white corner at the top left.
        let image = icon { _ in
            fill(0, CGRect(x: 20, y: 20, width: 60, height: 30))
            fill(1, CGRect(x: 20, y: 50, width: 60, height: 30))
            fill(1, CGRect(x: 20, y: 20, width: 15, height: 15))
        }
        let pixels = try #require(PixelIcon(image, side: 4, tones: 2))
        #expect(pixels.tones == [1, 0, 0, 0,
                                 0, 0, 0, 0,
                                 1, 1, 1, 1,
                                 1, 1, 1, 1])
    }

    @Test func clearPartsStayClear() throws {
        let image = icon { rect in
            fill(0.5, CGRect(x: 0, y: 0, width: 50, height: 100))
            fill(0.5, CGRect(x: 50, y: 50, width: 50, height: 50))
        }
        let pixels = try #require(PixelIcon(image, side: 2, tones: 3))
        #expect(pixels.tones.map { $0 == nil } == [false, true, false, false])
        #expect(PixelIcon(icon { _ in }, side: 12, tones: 4) == nil)
        #expect(PixelIcon(image, side: 0, tones: 4) == nil)
        #expect(PixelIcon(image, side: PixelIcon.widest + 1, tones: 4) == nil)
    }

    @Test func anIconTooThinForAnyPixelHasNoPixelArt() {
        // A line that covers about a third of the two columns it falls in.
        let line = icon { _ in fill(0.5, CGRect(x: 48.5, y: 0, width: 3, height: 100)) }
        #expect(PixelIcon(line, side: 12, tones: 4) == nil)
        #expect(PixelIcon(line, side: 50, tones: 4) != nil)
    }

    @Test func aRareToneWinsAPixelItCoversLessOf() throws {
        // White covers 40 % of one pixel in a black icon.
        let image = icon { rect in
            fill(0, rect)
            fill(1, CGRect(x: 40, y: 40, width: 20, height: 8))
        }
        let pixels = try #require(PixelIcon(image, side: 5, tones: 2))
        #expect(pixels.tones.enumerated().filter { $0.element == 1 }.map(\.offset) == [12])
    }

    @Test func theRimLeavesOutTheDarkestAndTheLightestColor() throws {
        let palette = [0x000000ff, 0x444444ff, 0xaaaaaaff, 0xffffffff].map { HexColor($0) }
        let image = icon { rect in
            fill(0, rect)
            fill(1, CGRect(x: 0, y: 50, width: 100, height: 50))
        }
        let pixels = try #require(PixelIcon(image, side: 4, tones: 4))
        let (black, dark, light, white) = (palette[0], palette[1], palette[2], palette[3])
        #expect(pixels.painted(with: palette) == [dark, dark, dark, dark,
                                                  dark, black, black, dark,
                                                  light, white, white, light,
                                                  light, light, light, light])
        let two = try #require(PixelIcon(image, side: 2, tones: 2))
        #expect(two.painted(with: [black, white]) == [black, black, white, white])
    }

    @Test func withoutColorsAnIconKeepsItsOwn() throws {
        let image = icon { rect in
            NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).setFill()
            rect.fill()
            fill(1, CGRect(x: 50, y: 0, width: 50, height: 100))
        }
        let colors = try #require(PixelIcon(image, side: 2, tones: PixelIcon.ownTones)).painted(with: [])
        #expect(colors.map { $0.map { $0.light >> 24 } } == [255, 255, 255, 255])
        #expect(colors[0]!.light & 0x00ffff00 < 0x00101000)
        #expect(colors[1] == HexColor(0xffffffff))
    }

    @Test @MainActor func anIconIsReadOncePerSizeAndNumberOfTones() {
        let image = CountedImage(size: NSSize(width: 100, height: 100))
        image.addRepresentation(icon { rect in
            fill(0, rect)
            fill(1, CGRect(x: 0, y: 50, width: 100, height: 50))
        }.representations[0])
        func tones(_ side: Int, _ count: Int) -> Set<Int?>? { PixelIcons.icon(for: image, side: side, tones: count).map { Set($0.tones) } }
        for _ in 1...3 { #expect(tones(12, 4) == [0, 3]) }
        #expect(image.reads == 1)
        for _ in 1...3 { #expect(tones(12, 2) == [0, 1]) }
        #expect(image.reads == 2)
        #expect(PixelIcons.icon(for: image, side: 8, tones: 4)?.side == 8)
        #expect(image.reads == 3)
        #expect(tones(12, 4) == [0, 3])
        #expect(image.reads == 3, "the first one is still kept")
        for side in 1...20 { #expect(PixelIcons.icon(for: image, side: side, tones: 4)?.side == side) }

        let clear = CountedImage(size: NSSize(width: 100, height: 100))
        clear.addRepresentation(icon { _ in }.representations[0])
        for _ in 1...3 { #expect(PixelIcons.icon(for: clear, side: 12, tones: 4) == nil) }
        #expect(clear.reads == 1, "one without pixel art is tried only once")
    }

    @Test @MainActor func aHugeOrFaintIconStillDraws() throws {
        func drawn(_ image: NSImage, _ side: CGFloat) throws -> NSColor {
            let view = NSHostingView(rootView: PixelAppIcon(image: image, palette: []).frame(width: side, height: side).environment(\.offscreenSnapshot, true))
            view.frame.size = CGSize(width: side, height: side)
            view.layoutSubtreeIfNeeded()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            return try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        }
        #expect(try drawn(icon { fill(0, $0) }, 1000).alphaComponent > 0.99, "in larger pixels, so the grid stays small")
        let faint = icon { rect in
            NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.5).setFill()
            rect.fill()
        }
        #expect(PixelIcon(faint, side: 12, tones: 4) == nil)
        #expect(abs(try drawn(faint, 24).alphaComponent - 0.5) < 0.05, "as it is")
    }

    @Test func pixelIconsAndTheirColorsDecode() throws {
        func style(_ json: String) throws -> WidgetStyle { try JSONDecoder().decode(WidgetStyle.self, from: Data(json.utf8)) }
        let base = try style(##"{"appIcons":"pixel","appIconColors":["#000000",{"light":"#777777","dark":"#888888"},"#ffffff"]}"##)
        #expect(base.appIcons == .pixel)
        #expect(base.appIconColors == [HexColor(0x000000ff), HexColor(light: 0x777777ff, dark: 0x888888ff), HexColor(0xffffffff)])
        #expect(try base.configurationValue.decoded(WidgetStyle.self) == base)
        #expect(base.inheritedByBlocks.appIconColors == base.appIconColors)
        let own = try style(##"{"appIconColors":["#111111","#eeeeee"]}"##)
        #expect(own.inheriting(base).appIconColors == own.appIconColors)
        #expect(WidgetAppearance(WidgetStyle(), defaults: base).appIconColors == base.appIconColors)
        #expect(throws: DecodingError.self) { try style(##"{"appIconColors":["#000000"]}"##) }
        #expect(throws: DecodingError.self) { try style(#"{"appIconColors":[]}"#) }
    }
}

@Suite struct WorkspaceCellShapeTests {
    @Test func cornersClimbInPixels() {
        #expect(WorkspaceCellShape.steps(radius: 0) == [])
        #expect(WorkspaceCellShape.steps(radius: 4) == [1])
        #expect(WorkspaceCellShape.steps(radius: 8) == [2, 1])
        #expect(WorkspaceCellShape.steps(radius: 10) == [3, 1, 1])
        #expect(WorkspaceCellShape.steps(radius: 1e300).count <= 128)
    }

    @Test func aSteppedOutlineCutsEachCorner() {
        let rect = CGRect(x: 10, y: 0, width: 40, height: 30)
        let shape = WorkspaceCellShape(cornerRadius: 8, corners: .stepped)
        let path = shape.path(in: rect)
        #expect(path.boundingRect == rect)
        // The same three pixels are missing from each corner, and the next one isn't.
        for (cut, x, y) in [(true, 1, 1), (true, 3, 1), (true, 1, 3), (false, 5, 1), (false, 3, 3), (false, 1, 5)] as [(Bool, CGFloat, CGFloat)] {
            for corner in [CGPoint(x: rect.minX + x, y: rect.minY + y), CGPoint(x: rect.maxX - x, y: rect.minY + y),
                           CGPoint(x: rect.minX + x, y: rect.maxY - y), CGPoint(x: rect.maxX - x, y: rect.maxY - y)] {
                #expect(path.contains(corner) != cut, "\(x), \(y)")
            }
        }
        // A border's outline keeps the steps, moved inward.
        let inner = shape.inset(by: 1).path(in: rect)
        #expect(inner.boundingRect == rect.insetBy(dx: 1, dy: 1))
        #expect(!inner.contains(CGPoint(x: 14.5, y: 1.5)) && inner.contains(CGPoint(x: 15.5, y: 1.5)))
        #expect(shape.path(in: CGRect(x: 0, y: 0, width: 4, height: 4)).boundingRect.width == 4)
        #expect(shape.path(in: .zero).isEmpty)
        // A border nearly as wide as the cell leaves less room than the steps take.
        let cell = CGRect(x: 0, y: 0, width: 40, height: 8)
        #expect(shape.inset(by: 3.5).path(in: cell).boundingRect == cell.insetBy(dx: 3.5, dy: 3.5))
    }

    @Test(arguments: WorkspaceCorners.allCases) func theCornerRadiusAndTheBorderAnimate(corners: WorkspaceCorners) {
        let rect = CGRect(x: 0, y: 0, width: 40, height: 30)
        func shape(_ radius: CGFloat, _ inset: CGFloat) -> WorkspaceCellShape {
            WorkspaceCellShape(cornerRadius: radius, corners: corners).inset(by: inset)
        }
        var moving = shape(4, 0), way = shape(12, 2).animatableData
        way -= moving.animatableData
        way.scale(by: 0.5)
        moving.animatableData += way
        #expect(moving.path(in: rect) == shape(8, 1).path(in: rect))
    }

    @Test func roundCornersDrawARoundedRectangle() {
        let rect = CGRect(x: 0, y: 0, width: 40, height: 30)
        #expect(WorkspaceCellShape(cornerRadius: 8, corners: nil).path(in: rect) == RoundedRectangle(cornerRadius: 8).path(in: rect))
        #expect(WorkspaceCellShape(cornerRadius: 8, corners: .round).inset(by: 1).path(in: rect)
            == RoundedRectangle(cornerRadius: 8).inset(by: 1).path(in: rect))
    }

    @Test func aThemeSetsTheCornersAndAWidgetSetsThemBack() throws {
        let defaults = try JSONDecoder().decode(WorkspaceDefaults.self, from: Data(#"{"corners":"stepped"}"#.utf8))
        #expect(try defaults.merging(nil)?.corners == .stepped)
        #expect(try defaults.merging(.object(["corners": .string("round")]))?.corners == .round)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(WorkspaceDefaults.self, from: Data(#"{"corners":"cut"}"#.utf8)) }
    }

    @Test func aHighlightCanFollowTheModeOnItsOwn() throws {
        let workspace = try JSONDecoder().decode(WorkspaceConfiguration.self, from: Data(#"""
            {"focusedWindowStyle":{"states":{"mode":{"appIcons":"pixel"}}}}
            """#.utf8))
        #expect(workspace.usesModeStates)
    }
}
