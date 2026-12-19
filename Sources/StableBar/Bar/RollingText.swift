import AppKit
import CoreText
import QuartzCore
import SwiftUI

/// Direction a rolling digit travels when its value changes.
enum RollingDirection: Int, Equatable, Sendable {
    /// Value increased: the new digit rolls in from below and the old one leaves upward.
    case up = 1
    /// Value decreased: the new digit rolls in from above and the old one leaves downward.
    case down = -1
}

/// How a single-line text transition maps units from the previous string to the next.
/// Each ASCII digit is its own unit; contiguous non-digit runs stay together so contextual shaping
/// and ligatures are preserved.
enum RollingTextPlan: Equatable, Sendable {
    case unchanged
    case crossFade
    case rollUp
    case numeric([NumericItem])

    struct Unit: Equatable, Sendable {
        let text: String
        let start: String.Index
        let isDigit: Bool
    }

    enum NumericItem: Equatable, Sendable {
        case keep(oldIndex: Int, newIndex: Int)
        case replace(oldIndex: Int, newIndex: Int, direction: RollingDirection)
        case remove(oldIndex: Int, direction: RollingDirection)
        case insert(newIndex: Int, direction: RollingDirection)
    }

    private enum Segment: Equatable {
        case digits(unitIndices: [Int], text: String)
        case literal(unitIndex: Int, text: String)
    }

    static func units(of text: String) -> [Unit] {
        var result: [Unit] = []
        var literalStart: String.Index?
        var index = text.startIndex
        while index < text.endIndex {
            let char = text[index]
            if char.isASCII && char.isNumber {
                if let start = literalStart {
                    result.append(Unit(text: String(text[start..<index]), start: start, isDigit: false))
                    literalStart = nil
                }
                result.append(Unit(text: String(char), start: index, isDigit: true))
            } else if literalStart == nil {
                literalStart = index
            }
            index = text.index(after: index)
        }
        if let start = literalStart {
            result.append(Unit(text: String(text[start..<text.endIndex]), start: start, isDigit: false))
        }
        return result
    }

    static func plan(from old: String, to new: String, transition: WidgetTransition) -> RollingTextPlan {
        guard old != new else { return .unchanged }
        switch transition {
        case .none: return .unchanged
        case .fade: return .crossFade
        case .roll: return .rollUp
        case .numeric: return numericPlan(from: old, to: new)
        }
    }

    private static func numericPlan(from old: String, to new: String) -> RollingTextPlan {
        let oldSegments = tokenize(old)
        let newSegments = tokenize(new)
        guard oldSegments.count == newSegments.count else { return .crossFade }
        var hasDigits = false
        for (o, n) in zip(oldSegments, newSegments) {
            switch (o, n) {
            case (.digits, .digits): hasDigits = true
            case let (.literal(_, ot), .literal(_, nt)) where ot == nt: break
            default: return .crossFade
            }
        }
        guard hasDigits else { return .crossFade }

        let directions = segmentDirections(old: oldSegments, new: newSegments)
        var items: [NumericItem] = []
        for (segmentIndex, (o, n)) in zip(oldSegments, newSegments).enumerated() {
            switch (o, n) {
            case let (.literal(oldIdx, _), .literal(newIdx, _)):
                items.append(.keep(oldIndex: oldIdx, newIndex: newIdx))
            case let (.digits(oi, ot), .digits(ni, nt)):
                let direction = directions[segmentIndex] ?? .up
                let oldChars = Array(ot)
                let newChars = Array(nt)
                let count = max(oi.count, ni.count)
                let fractional = isDecimalFraction(segmentIndex, in: oldSegments)
                for k in 0..<count {
                    // Decimal fractions align left-to-right from the decimal point (tenths with tenths);
                    // integers and colon-separated components align right-to-left from the ones place.
                    let oPos = fractional ? (k < oi.count ? k : -1) : k - (count - oi.count)
                    let nPos = fractional ? (k < ni.count ? k : -1) : k - (count - ni.count)
                    if oPos >= 0, nPos >= 0 {
                        if oldChars[oPos] == newChars[nPos] {
                            items.append(.keep(oldIndex: oi[oPos], newIndex: ni[nPos]))
                        } else {
                            items.append(.replace(oldIndex: oi[oPos], newIndex: ni[nPos], direction: direction))
                        }
                    } else if oPos >= 0 {
                        items.append(.remove(oldIndex: oi[oPos], direction: direction))
                    } else {
                        items.append(.insert(newIndex: ni[nPos], direction: direction))
                    }
                }
            default:
                return .crossFade
            }
        }
        return .numeric(items)
    }

    private static func tokenize(_ text: String) -> [Segment] {
        let allUnits = units(of: text)
        var segments: [Segment] = []
        var digitIndices: [Int] = []
        var digitText = ""
        for (unitIndex, unit) in allUnits.enumerated() {
            if unit.isDigit {
                digitIndices.append(unitIndex)
                digitText.append(unit.text)
            } else {
                if !digitIndices.isEmpty {
                    segments.append(.digits(unitIndices: digitIndices, text: digitText))
                    digitIndices = []
                    digitText = ""
                }
                segments.append(.literal(unitIndex: unitIndex, text: unit.text))
            }
        }
        if !digitIndices.isEmpty {
            segments.append(.digits(unitIndices: digitIndices, text: digitText))
        }
        return segments
    }

    /// Groups digit runs joined by `:` or `.` (such as `1:59` or `4.9`) so compound values roll in one direction.
    private static func segmentDirections(old: [Segment], new: [Segment]) -> [Int: RollingDirection] {
        var groups: [[Int]] = []
        var currentGroup: [Int] = []
        for (index, segment) in old.enumerated() {
            switch segment {
            case .digits:
                currentGroup.append(index)
            case let .literal(_, text):
                if !currentGroup.isEmpty, text != ":" && text != "." {
                    groups.append(currentGroup)
                    currentGroup = []
                }
            }
        }
        if !currentGroup.isEmpty { groups.append(currentGroup) }

        var directions: [Int: RollingDirection] = [:]
        for group in groups {
            let negative: Bool = if let first = group.first, first > 0, case let .literal(_, prefix) = old[first - 1] {
                prefix.hasSuffix("-") || prefix.hasSuffix("−")
            } else {
                false
            }
            var comparison = ComparisonResult.orderedSame
            for index in group {
                guard case let .digits(_, oldText) = old[index], case let .digits(_, newText) = new[index] else { continue }
                let step = isDecimalFraction(index, in: old)
                    ? compareFractional(oldText, newText)
                    : compareUnsigned(oldText, newText)
                if step != .orderedSame {
                    comparison = step
                    break
                }
            }
            if negative {
                comparison = switch comparison {
                case .orderedAscending: .orderedDescending
                case .orderedDescending: .orderedAscending
                case .orderedSame: .orderedSame
                }
            }
            let direction: RollingDirection = comparison == .orderedDescending ? .down : .up
            for index in group { directions[index] = direction }
        }
        return directions
    }

    /// True when `index` is the fractional part of a decimal number (`0.9`, `0.9.`), not a multi-dot version (`1.2.9`).
    private static func isDecimalFraction(_ index: Int, in segments: [Segment]) -> Bool {
        guard index >= 2,
              case .literal(_, ".") = segments[index - 1],
              case .digits = segments[index - 2] else { return false }
        if index >= 4, case .literal(_, ".") = segments[index - 3], case .digits = segments[index - 4] { return false }
        if index + 2 < segments.count, case .literal(_, ".") = segments[index + 1], case .digits = segments[index + 2] { return false }
        return true
    }

    private static func compareFractional(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = Array(lhs)
        let b = Array(rhs)
        let count = max(a.count, b.count)
        for i in 0..<count {
            let ca: Character = i < a.count ? a[i] : "0"
            let cb: Character = i < b.count ? b[i] : "0"
            if ca != cb { return ca < cb ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    private static func compareUnsigned(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = lhs.drop { $0 == "0" }
        let b = rhs.drop { $0 == "0" }
        if a.count != b.count { return a.count < b.count ? .orderedAscending : .orderedDescending }
        if a != b { return a < b ? .orderedAscending : .orderedDescending }
        return .orderedSame
    }
}

/// Font attributes needed to match SwiftUI `Text` inside a Core Animation layer.
struct RollingFontSpec: Hashable, Sendable {
    let name: String
    let size: Double
    let weight: String
    let monospacedDigits: Bool

    init(style: WidgetStyle, monospacedDigits: Bool) {
        name = style.fontName ?? "system"
        size = style.fontSize ?? 13
        weight = style.fontWeight ?? "regular"
        self.monospacedDigits = monospacedDigits
    }

    init(name: String = "system", size: Double = 13, weight: String = "regular", monospacedDigits: Bool = true) {
        self.name = name
        self.size = size
        self.weight = weight
        self.monospacedDigits = monospacedDigits
    }

    static func nsWeight(_ name: String) -> NSFont.Weight {
        switch name {
        case "ultralight": .ultraLight
        case "thin": .thin
        case "light": .light
        case "regular": .regular
        case "medium": .medium
        case "semibold": .semibold
        case "bold": .bold
        default: .regular
        }
    }

    func makeNSFont() -> NSFont {
        let nsWeight = Self.nsWeight(weight)
        let cgSize = CGFloat(size)
        guard name != "system", let named = NSFont(name: name, size: cgSize) else {
            return monospacedDigits
                ? NSFont.monospacedDigitSystemFont(ofSize: cgSize, weight: nsWeight)
                : NSFont.systemFont(ofSize: cgSize, weight: nsWeight)
        }
        // A weight picks another face of the family, as SwiftUI's `.weight` does. Added to the named face's own
        // descriptor, which names that face, it changes nothing.
        let base = named.familyName.flatMap { family in
            NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: family, .traits: [
                NSFontDescriptor.TraitKey.weight: nsWeight, NSFontDescriptor.TraitKey.slant: 0
            ]]), size: cgSize)
        } ?? named
        var attributes: [NSFontDescriptor.AttributeName: Any] = [:]
        if monospacedDigits {
            attributes[.featureSettings] = [[
                NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector
            ]]
        }
        guard !attributes.isEmpty else { return base }
        let descriptor = base.fontDescriptor.addingAttributes(attributes)
        return NSFont(descriptor: descriptor, size: cgSize) ?? base
    }
}

/// Single-line text whose transitions (`numeric`, `roll`, `fade`) animate in Core Animation on the GPU
/// instead of ticking SwiftUI's `ViewGraph` and re-rasterizing blurred glyphs on the CPU every frame.
///
/// The backing SwiftUI `Text` sizes the view and provides VoiceOver text, and stays visible for
/// `ImageRenderer` and offscreen snapshots where `NSViewRepresentable` isn't live.
struct RollingText: View {
    let text: String
    let fontSpec: RollingFontSpec
    let foreground: Color
    let alignment: Alignment
    let transition: WidgetTransition
    let animation: WidgetAnimation
    // `ImageRenderer` evaluates views synchronously without running async `.task`s and draws a
    // placeholder for any `NSViewRepresentable` in its tree, so mount the layer only once live.
    @State private var live = false
    @Environment(\.offscreenSnapshot) private var offscreen

    var body: some View {
        let base = Group {
            if fontSpec.monospacedDigits {
                Text(text).lineLimit(1).monospacedDigit()
            } else {
                Text(text).lineLimit(1)
            }
        }
        if transition == .none || offscreen {
            base
        } else {
            base
                // Sized with the font it draws: for a name macOS doesn't know, SwiftUI falls back to another font.
                .transformEnvironment(\.font) { font in
                    if fontSpec.name != "system" { font = Font(RollingGlyphCache.shared.font(for: fontSpec)) }
                }
                .opacity(live ? 0 : 1)
                .overlay {
                    if live {
                        RollingTextLayer(text: text, fontSpec: fontSpec, foreground: foreground, alignment: alignment,
                                         transition: transition, animation: animation)
                    }
                }
                // `base` drops out of the accessibility tree once its opacity is 0; keep exposing `text`.
                .accessibilityRepresentation { Text(text) }
                .task {
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    live = true
                }
        }
    }
}

private struct RollingTextLayer: NSViewRepresentable {
    let text: String
    let fontSpec: RollingFontSpec
    let foreground: Color
    let alignment: Alignment
    let transition: WidgetTransition
    let animation: WidgetAnimation

    func makeNSView(context: Context) -> RollingTextNSView {
        RollingTextNSView()
    }

    func updateNSView(_ view: RollingTextNSView, context: Context) {
        let resolved = foreground.resolve(in: context.environment)
        let scale = max(context.environment.displayScale, 1)
        view.configure(text: text, fontSpec: fontSpec, color: resolved, alignment: alignment,
                       transition: transition, animation: animation, scale: scale)
    }
}

/// Caches rendered character bitmaps and `NSFont` instances so repeated digit rolls do no font rasterization.
@MainActor
final class RollingGlyphCache {
    struct Entry {
        let image: CGImage
        let size: CGSize
        let drawOffsetX: CGFloat
        let contentHeight: CGFloat
        let padY: CGFloat
    }

    private struct GlyphKey: Hashable {
        let character: String
        let font: RollingFontSpec
        let color: Color.Resolved
        let scale: CGFloat
    }

    static let shared = RollingGlyphCache()
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private var fonts: [RollingFontSpec: NSFont] = [:]
    private var glyphs: [GlyphKey: Entry] = [:]

    func font(for spec: RollingFontSpec) -> NSFont {
        if let cached = fonts[spec] { return cached }
        if fonts.count >= 64 { fonts.removeAll(keepingCapacity: true) }
        let created = spec.makeNSFont()
        fonts[spec] = created
        return created
    }

    func glyph(for character: String, fontSpec: RollingFontSpec, color: Color.Resolved, scale: CGFloat) -> Entry? {
        let key = GlyphKey(character: character, font: fontSpec, color: color, scale: scale)
        if let cached = glyphs[key] { return cached }
        if glyphs.count >= 512 { glyphs.removeAll(keepingCapacity: true) }
        let nsFont = font(for: fontSpec)
        guard let entry = Self.renderLine(Self.ctLine(for: character, font: nsFont, color: color.cgColor),
                                          font: nsFont, scale: scale) else { return nil }
        glyphs[key] = entry
        return entry
    }

    static func ctLine(for string: String, font: NSFont, color: CGColor) -> CTLine {
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color
        ]
        let attributed = CFAttributedStringCreate(nil, string as CFString, attributes as CFDictionary)!
        return CTLineCreateWithAttributedString(attributed)
    }

    static func renderLine(_ line: CTLine, font: NSFont, scale: CGFloat, maxWidth: CGFloat? = nil) -> Entry? {
        let padX: CGFloat = 2
        let padY: CGFloat = 2
        let ascent = ceil(font.ascender)
        let descent = ceil(-font.descender)
        let contentHeight = max(ascent + descent, 1)
        let advance = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let imageBounds = CTLineGetImageBounds(line, nil)
        let minX = min(0, imageBounds.isNull ? 0 : floor(imageBounds.minX))
        let maxX = max(ceil(advance), imageBounds.isNull ? 0 : ceil(imageBounds.maxX))
        let rawWidth = max(maxX - minX, 1)
        let boundedWidth = maxWidth.map { min(rawWidth, max(ceil($0), 1)) } ?? rawWidth
        let width = boundedWidth + padX * 2
        let height = contentHeight + padY * 2
        let pixelWidth = max(Int(ceil(width * scale)), 1)
        let pixelHeight = max(Int(ceil(height * scale)), 1)
        guard let context = CGContext(data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        context.setAllowsFontSmoothing(true)
        context.setShouldSmoothFonts(true)
        context.setAllowsFontSubpixelPositioning(true)
        context.setShouldSubpixelPositionFonts(true)
        let drawOffsetX = padX - minX
        context.textPosition = CGPoint(x: drawOffsetX, y: padY + descent)
        CTLineDraw(line, context)
        guard let image = context.makeImage() else { return nil }
        return Entry(image: image, size: CGSize(width: width, height: height),
                     drawOffsetX: drawOffsetX, contentHeight: contentHeight, padY: padY)
    }
}

/// Pure Core Animation host for `RollingText`. Transitions run in WindowServer without waking SwiftUI.
@MainActor
final class RollingTextNSView: NSView {
    struct Configuration: Equatable {
        let text: String
        let fontSpec: RollingFontSpec
        let color: Color.Resolved
        let alignment: Alignment
        let transition: WidgetTransition
        let animation: WidgetAnimation
        let scale: CGFloat
    }

    private struct UnitLayout {
        let text: String
        let x: CGFloat
    }

    private struct LineLayout {
        let units: [UnitLayout]
        let originX: CGFloat
        /// Set when the whole shaped `CTLine` should be drawn as one layer (truncation, non-numeric
        /// transitions, text without digits, or complex/RTL shaping).
        let wholeLine: CTLine?
        /// Caps the bitmap width when drawing a truncated `wholeLine` inside a very narrow field.
        let maxWidth: CGFloat?
    }

    var now: () -> CFTimeInterval = CACurrentMediaTime
    private let clipLayer = CALayer()
    private var pending: Configuration?
    private var rendered: Configuration?
    private var renderedSize: CGSize = .zero
    private var renderedWholeLine = false
    private(set) var activeLayers: [CALayer] = []
    private(set) var exitingLayers: Set<CALayer> = []
    private(set) var transitionCount = 0
    private var positionTracks: [ObjectIdentifier: (x: SpringAxisMotion?, y: SpringAxisMotion?)] = [:]

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipLayer.masksToBounds = true
        layer?.addSublayer(clipLayer)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { clearExitingLayers() }
    }

    func configure(text: String, fontSpec: RollingFontSpec, color: Color.Resolved, alignment: Alignment,
                   transition: WidgetTransition, animation: WidgetAnimation, scale: CGFloat) {
        let next = Configuration(text: text, fontSpec: fontSpec, color: color, alignment: alignment,
                                 transition: transition, animation: animation, scale: scale)
        guard next != pending else { return }
        pending = next
        // Defer committing layers until `layout()` so a width change (e.g. `9%` → `10%`) has its final bounds.
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clipLayer.frame = bounds.insetBy(dx: -2, dy: 0)
        CATransaction.commit()
        guard let next = pending else { return }
        let sizeChanged = bounds.size != renderedSize
        guard next != rendered || sizeChanged else { return }
        apply(next, sizeChanged: sizeChanged)
    }

    private func apply(_ next: Configuration, sizeChanged: Bool) {
        // Don't advance the rendered baseline before the view has non-zero bounds, otherwise a
        // subsequent update at positive bounds would diff against text that was never drawn.
        guard bounds.width > 0, bounds.height > 0 else { return }

        let previous = rendered
        let previousSize = renderedSize
        rendered = next
        renderedSize = bounds.size

        let layout = computeLayout(for: next)
        let textChanged = previous != nil && previous?.text != next.text
        let styleChanged = previous == nil
            || previous?.fontSpec != next.fontSpec
            || previous?.color != next.color
            || previous?.scale != next.scale
            || previous?.alignment != next.alignment
        let shouldAnimate = textChanged
            && next.transition != .none
            && next.animation.duration > 0

        if !shouldAnimate {
            rebuildImmediately(next, layout: layout)
            return
        }

        let oldText = previous!.text
        let oldLayers = activeLayers
        let plan: RollingTextPlan = if renderedWholeLine || layout.wholeLine != nil
            || oldLayers.count != RollingTextPlan.units(of: oldText).count {
            next.transition == .roll ? .rollUp : .crossFade
        } else {
            RollingTextPlan.plan(from: oldText, to: next.text, transition: next.transition)
        }

        if plan == .unchanged {
            if styleChanged || sizeChanged { rebuildImmediately(next, layout: layout) }
            return
        }

        // When width changes (e.g. `9%` → `10%`), SwiftUI keeps the aligned edge fixed on screen,
        // so shift previous layers' local x into the new bounds to keep anchored glyphs still.
        let deltaWidth = previousSize.width > 0 ? bounds.width - previousSize.width : 0
        let shiftX: CGFloat = switch next.alignment.horizontal {
        case .trailing: deltaWidth
        case .center: deltaWidth / 2
        default: 0
        }

        animateTransition(from: oldLayers, to: next, layout: layout, plan: plan, styleChanged: styleChanged, shiftX: shiftX)
    }

    private func computeLayout(for config: Configuration) -> LineLayout {
        let font = RollingGlyphCache.shared.font(for: config.fontSpec)
        let displayText: String
        let forceWholeLine: Bool
        if let breakIndex = config.text.firstIndex(where: \.isNewline) {
            let remainder = config.text[config.text.index(after: breakIndex)...]
            displayText = remainder.isEmpty ? String(config.text[..<breakIndex]) : String(config.text[..<breakIndex]) + "…"
            forceWholeLine = true
        } else {
            displayText = config.text
            forceWholeLine = false
        }
        let fullLine = RollingGlyphCache.ctLine(for: displayText, font: font, color: config.color.cgColor)
        let fullWidth = CGFloat(CTLineGetTypographicBounds(fullLine, nil, nil, nil))
        if fullWidth > bounds.width + 1.0 {
            let ellipsis = RollingGlyphCache.ctLine(for: "…", font: font, color: config.color.cgColor)
            let truncated = CTLineCreateTruncatedLine(fullLine, Double(bounds.width), .end, ellipsis) ?? ellipsis
            let truncatedWidth = min(CGFloat(CTLineGetTypographicBounds(truncated, nil, nil, nil)), bounds.width)
            return LineLayout(units: [], originX: alignedOriginX(contentWidth: truncatedWidth, alignment: config.alignment),
                              wholeLine: truncated, maxWidth: bounds.width)
        }
        let originX = alignedOriginX(contentWidth: fullWidth, alignment: config.alignment)
        let hasDigits = displayText.contains { $0.isASCII && $0.isNumber }
        if forceWholeLine || config.transition != .numeric || !hasDigits || Self.hasComplexShaping(fullLine) {
            return LineLayout(units: [], originX: originX, wholeLine: fullLine, maxWidth: nil)
        }
        let planUnits = RollingTextPlan.units(of: displayText)
        let utf16 = displayText.utf16
        let units = planUnits.map { unit in
            let offset = utf16.distance(from: displayText.startIndex, to: unit.start)
            let x = CTLineGetOffsetForStringIndex(fullLine, offset, nil)
            return UnitLayout(text: unit.text, x: x)
        }
        return LineLayout(units: units, originX: originX, wholeLine: nil, maxWidth: nil)
    }

    private static func hasComplexShaping(_ line: CTLine) -> Bool {
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        return runs.contains { run in
            let status = CTRunGetStatus(run)
            return status.contains(.rightToLeft) || status.contains(.nonMonotonic)
        }
    }

    private func alignedOriginX(contentWidth: CGFloat, alignment: Alignment) -> CGFloat {
        // Clip layer is inset by -2 on x, so shift coordinates by +2 into clipLayer space.
        let clipInset: CGFloat = 2
        switch alignment.horizontal {
        case .trailing: return clipInset + max(bounds.width - contentWidth, 0)
        case .center: return clipInset + max(bounds.width - contentWidth, 0) / 2
        default: return clipInset
        }
    }

    private func rebuildImmediately(_ config: Configuration, layout: LineLayout) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clearExitingLayers()
        for layer in activeLayers {
            positionTracks.removeValue(forKey: ObjectIdentifier(layer))
            layer.removeFromSuperlayer()
        }
        if let built = buildLayers(for: config, layout: layout) {
            activeLayers = built
            for layer in activeLayers { clipLayer.addSublayer(layer) }
            renderedWholeLine = layout.wholeLine != nil
        } else {
            activeLayers = []
            rendered = nil
            renderedSize = .zero
            renderedWholeLine = false
        }
        CATransaction.commit()
    }

    private func buildLayers(for config: Configuration, layout: LineLayout) -> [CALayer]? {
        if let wholeLine = layout.wholeLine {
            let font = RollingGlyphCache.shared.font(for: config.fontSpec)
            guard let entry = RollingGlyphCache.renderLine(wholeLine, font: font, scale: config.scale,
                                                           maxWidth: layout.maxWidth) else { return nil }
            return [makeLayer(entry: entry, x: layout.originX, scale: config.scale)]
        }
        var layers: [CALayer] = []
        layers.reserveCapacity(layout.units.count)
        for item in layout.units {
            guard let entry = RollingGlyphCache.shared.glyph(for: item.text, fontSpec: config.fontSpec,
                                                             color: config.color, scale: config.scale) else { return nil }
            layers.append(makeLayer(entry: entry, x: layout.originX + item.x, scale: config.scale))
        }
        return layers
    }

    private func makeLayer(entry: RollingGlyphCache.Entry, x: CGFloat, scale: CGFloat) -> CALayer {
        let layer = CALayer()
        // CGImages render right-side-up in Core Animation regardless of `isGeometryFlipped` on ancestors.
        layer.contents = entry.image
        layer.contentsScale = scale
        layer.contentsGravity = .resize
        layer.bounds = CGRect(origin: .zero, size: entry.size)
        layer.position = targetPosition(entry: entry, x: x)
        return layer
    }

    private func targetPosition(entry: RollingGlyphCache.Entry, x: CGFloat) -> CGPoint {
        let originX = x - entry.drawOffsetX
        let originY = (bounds.height - entry.contentHeight) / 2 - entry.padY
        return CGPoint(x: originX + entry.size.width / 2, y: originY + entry.size.height / 2)
    }

    private func animateTransition(from oldLayers: [CALayer], to config: Configuration, layout: LineLayout,
                                   plan: RollingTextPlan, styleChanged: Bool, shiftX: CGFloat) {
        if exitingLayers.count > 24 { clearExitingLayers() }
        var batchExiting: [CALayer] = []
        let travel = max(bounds.height * 0.72, CGFloat(config.fontSpec.size) * 0.85)
        let motionAnimation = config.animation
        let now = self.now()
        transitionCount += 1

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if abs(shiftX) > 0.01 {
            rebaseExitingLayers(by: shiftX)
        }
        // Register completion before adding animations so it fires once this batch finishes.
        CATransaction.setCompletionBlock { [weak self] in
            for layer in batchExiting {
                layer.removeFromSuperlayer()
                self?.exitingLayers.remove(layer)
                self?.positionTracks.removeValue(forKey: ObjectIdentifier(layer))
            }
        }

        var nextActive: [CALayer] = []
        var baselineComplete = true
        switch plan {
        case .unchanged:
            nextActive = oldLayers
        case .crossFade:
            for old in oldLayers {
                let (live, velocity) = livePositionAndVelocity(of: old, at: now)
                let from = CGPoint(x: live.x + shiftX, y: live.y)
                retire(old, fromPosition: from, toPosition: from, velocity: velocity, scale: 1,
                       animation: motionAnimation, fullFade: true, at: now)
                batchExiting.append(old)
            }
            if let built = buildLayers(for: config, layout: layout) {
                nextActive = built
                for layer in nextActive {
                    clipLayer.addSublayer(layer)
                    enter(layer, fromPosition: layer.position, fromScale: 1, animation: motionAnimation, fullFade: true, at: now)
                }
            } else {
                baselineComplete = false
            }
        case .rollUp:
            let rollTravel = max(bounds.height, travel)
            for old in oldLayers {
                let (live, velocity) = livePositionAndVelocity(of: old, at: now)
                let from = CGPoint(x: live.x + shiftX, y: live.y)
                retire(old, fromPosition: from, toPosition: CGPoint(x: from.x, y: from.y - rollTravel),
                       velocity: velocity, scale: 0.92, animation: motionAnimation, at: now)
                batchExiting.append(old)
            }
            if let built = buildLayers(for: config, layout: layout) {
                nextActive = built
                for layer in nextActive {
                    clipLayer.addSublayer(layer)
                    let start = CGPoint(x: layer.position.x, y: layer.position.y + rollTravel)
                    enter(layer, fromPosition: start, fromScale: 0.92, animation: motionAnimation, at: now)
                }
            } else {
                baselineComplete = false
            }
        case let .numeric(items):
            var slots = [CALayer?](repeating: nil, count: layout.units.count)
            for item in items {
                switch item {
                case let .keep(oldIndex, newIndex):
                    guard oldIndex < oldLayers.count, newIndex < layout.units.count else { continue }
                    let unitItem = layout.units[newIndex]
                    guard let entry = RollingGlyphCache.shared.glyph(for: unitItem.text, fontSpec: config.fontSpec,
                                                                     color: config.color, scale: config.scale) else { continue }
                    let layer = oldLayers[oldIndex]
                    let presentation = layer.presentation() ?? layer
                    let (live, velocity) = livePositionAndVelocity(of: layer, at: now)
                    let livePos = CGPoint(x: live.x + shiftX, y: live.y)
                    let liveOpacity = presentation.opacity
                    let liveScale = presentation.transform.m11
                    let target = targetPosition(entry: entry, x: layout.originX + unitItem.x)
                    if styleChanged {
                        layer.contents = entry.image
                        layer.contentsScale = config.scale
                        layer.bounds = CGRect(origin: .zero, size: entry.size)
                    }
                    layer.removeAllAnimations()
                    layer.position = target
                    layer.opacity = 1
                    layer.transform = CATransform3DIdentity
                    addPositionAnimation(to: layer, from: livePos, to: target, velocity: velocity, animation: motionAnimation, at: now)
                    if abs(liveScale - 1) > 0.005 {
                        addScaleAnimation(to: layer, from: liveScale, to: 1, animation: motionAnimation)
                    }
                    if abs(liveOpacity - 1) > 0.005 {
                        addOpacityAnimation(to: layer, from: liveOpacity, to: 1, duration: max(motionAnimation.duration * 0.85, 0.05))
                    }
                    slots[newIndex] = layer

                case let .replace(oldIndex, newIndex, direction):
                    let dy = CGFloat(direction.rawValue) * travel
                    if oldIndex < oldLayers.count {
                        let old = oldLayers[oldIndex]
                        let (live, velocity) = livePositionAndVelocity(of: old, at: now)
                        let from = CGPoint(x: live.x + shiftX, y: live.y)
                        retire(old, fromPosition: from, toPosition: CGPoint(x: from.x, y: from.y - dy),
                               velocity: velocity, scale: 0.85, animation: motionAnimation, at: now)
                        batchExiting.append(old)
                    }
                    if newIndex < layout.units.count {
                        let unitItem = layout.units[newIndex]
                        if let entry = RollingGlyphCache.shared.glyph(for: unitItem.text, fontSpec: config.fontSpec,
                                                                      color: config.color, scale: config.scale) {
                            let layer = makeLayer(entry: entry, x: layout.originX + unitItem.x, scale: config.scale)
                            clipLayer.addSublayer(layer)
                            let start = CGPoint(x: layer.position.x, y: layer.position.y + dy)
                            enter(layer, fromPosition: start, fromScale: 0.85, animation: motionAnimation, at: now)
                            slots[newIndex] = layer
                        }
                    }

                case let .remove(oldIndex, direction):
                    guard oldIndex < oldLayers.count else { continue }
                    let dy = CGFloat(direction.rawValue) * travel
                    let old = oldLayers[oldIndex]
                    let (live, velocity) = livePositionAndVelocity(of: old, at: now)
                    let from = CGPoint(x: live.x + shiftX, y: live.y)
                    retire(old, fromPosition: from, toPosition: CGPoint(x: from.x, y: from.y - dy),
                           velocity: velocity, scale: 0.85, animation: motionAnimation, at: now)
                    batchExiting.append(old)

                case let .insert(newIndex, direction):
                    guard newIndex < layout.units.count else { continue }
                    let dy = CGFloat(direction.rawValue) * travel
                    let unitItem = layout.units[newIndex]
                    guard let entry = RollingGlyphCache.shared.glyph(for: unitItem.text, fontSpec: config.fontSpec,
                                                                     color: config.color, scale: config.scale) else { continue }
                    let layer = makeLayer(entry: entry, x: layout.originX + unitItem.x, scale: config.scale)
                    clipLayer.addSublayer(layer)
                    let start = CGPoint(x: layer.position.x, y: layer.position.y + dy)
                    enter(layer, fromPosition: start, fromScale: 0.85, animation: motionAnimation, at: now)
                    slots[newIndex] = layer
                }
            }
            if slots.contains(where: { $0 == nil }) {
                let exiting = Set(batchExiting)
                for layer in slots.compactMap({ $0 }) + oldLayers.filter({ !exiting.contains($0) }) {
                    positionTracks.removeValue(forKey: ObjectIdentifier(layer))
                    layer.removeAllAnimations()
                    layer.removeFromSuperlayer()
                }
                baselineComplete = false
            } else {
                nextActive = slots.compactMap { $0 }
            }
        }

        exitingLayers.formUnion(batchExiting)
        if baselineComplete {
            activeLayers = nextActive
            renderedWholeLine = layout.wholeLine != nil
        } else {
            activeLayers = []
            rendered = nil
            renderedSize = .zero
            renderedWholeLine = false
        }
        CATransaction.commit()
    }

    /// Shifts already-exiting layers into the resized coordinate space without disturbing their
    /// running vertical roll, scale, or opacity animations.
    private func rebaseExitingLayers(by shiftX: CGFloat) {
        for layer in exitingLayers {
            let id = ObjectIdentifier(layer)
            layer.position = CGPoint(x: layer.position.x + shiftX, y: layer.position.y)
            if var track = positionTracks[id], let xTrack = track.x {
                let shifted = xTrack.shifted(by: shiftX)
                track.x = shifted
                positionTracks[id] = track
                if let existing = layer.animation(forKey: "position.x") as? CABasicAnimation,
                   let copy = existing.copy() as? CABasicAnimation {
                    if let from = copy.fromValue as? CGFloat { copy.fromValue = from + shiftX }
                    if let to = copy.toValue as? CGFloat { copy.toValue = to + shiftX }
                    copy.beginTime = layer.convertTime(shifted.startTime, from: nil)
                    layer.add(copy, forKey: "position.x")
                }
            }
        }
    }

    private func livePositionAndVelocity(of layer: CALayer, at now: CFTimeInterval) -> (CGPoint, CGVector) {
        let track = positionTracks[ObjectIdentifier(layer)]
        let vx = track?.x?.velocity(at: now) ?? 0
        let vy = track?.y?.velocity(at: now) ?? 0
        if let presentation = layer.presentation() {
            return (presentation.position, CGVector(dx: vx, dy: vy))
        }
        let x = track?.x?.position(at: now) ?? layer.position.x
        let y = track?.y?.position(at: now) ?? layer.position.y
        return (CGPoint(x: x, y: y), CGVector(dx: vx, dy: vy))
    }

    private func retire(_ layer: CALayer, fromPosition: CGPoint, toPosition target: CGPoint, velocity: CGVector,
                        scale: CGFloat, animation: WidgetAnimation, fullFade: Bool = false, at now: CFTimeInterval) {
        let presentation = layer.presentation() ?? layer
        let fromOpacity = presentation.opacity
        let fromScale = presentation.transform.m11
        layer.removeAllAnimations()
        layer.position = target
        layer.opacity = 0
        layer.transform = scale == 1 ? CATransform3DIdentity : CATransform3DMakeScale(scale, scale, 1)
        addPositionAnimation(to: layer, from: fromPosition, to: target, velocity: velocity, animation: animation, at: now)
        if abs(fromScale - scale) > 0.005 {
            addScaleAnimation(to: layer, from: fromScale, to: scale, animation: animation)
        }
        addOpacityAnimation(to: layer, from: fromOpacity, to: 0,
                            duration: fullFade ? animation.duration : max(animation.duration * 0.85, 0.05),
                            timingFunction: fullFade ? animation.timingFunction : CAMediaTimingFunction(name: .easeOut))
    }

    private func enter(_ layer: CALayer, fromPosition start: CGPoint, fromScale: CGFloat, animation: WidgetAnimation,
                       fullFade: Bool = false, at now: CFTimeInterval) {
        let target = layer.position
        layer.opacity = 1
        layer.transform = CATransform3DIdentity
        addPositionAnimation(to: layer, from: start, to: target, velocity: .zero, animation: animation, at: now)
        if abs(fromScale - 1) > 0.005 {
            addScaleAnimation(to: layer, from: fromScale, to: 1, animation: animation)
        }
        addOpacityAnimation(to: layer, from: 0, to: 1,
                            duration: fullFade ? animation.duration : max(animation.duration * 0.85, 0.05),
                            timingFunction: fullFade ? animation.timingFunction : CAMediaTimingFunction(name: .easeOut))
    }

    private func addPositionAnimation(to layer: CALayer, from: CGPoint, to: CGPoint, velocity: CGVector,
                                      animation: WidgetAnimation, at now: CFTimeInterval) {
        let xTrack = addAxisAnimation(to: layer, keyPath: "position.x", from: from.x, to: to.x,
                                      pixelVelocity: velocity.dx, animation: animation, at: now)
        let yTrack = addAxisAnimation(to: layer, keyPath: "position.y", from: from.y, to: to.y,
                                      pixelVelocity: velocity.dy, animation: animation, at: now)
        if xTrack != nil || yTrack != nil {
            positionTracks[ObjectIdentifier(layer)] = (x: xTrack, y: yTrack)
        } else {
            positionTracks.removeValue(forKey: ObjectIdentifier(layer))
        }
    }

    private func addAxisAnimation(to layer: CALayer, keyPath: String, from: CGFloat, to: CGFloat,
                                  pixelVelocity: CGFloat, animation: WidgetAnimation, at now: CFTimeInterval) -> SpringAxisMotion? {
        guard abs(from - to) > 0.25 else { return nil }
        let anim = motionAnimation(keyPath: keyPath, animation: animation)
        anim.fromValue = from
        anim.toValue = to
        if let spring = anim as? CASpringAnimation {
            let clamped = SpringAxisMotion.normalizedInitialVelocity(pixelVelocity: pixelVelocity, from: from, to: to)
            spring.initialVelocity = clamped
            spring.duration = spring.settlingDuration
            layer.add(spring, forKey: keyPath)
            // Store the effective velocity Core Animation actually received after clamping.
            let effectiveVelocity = clamped * (to - from)
            return SpringAxisMotion(from: from, to: to, initialVelocity: effectiveVelocity, startTime: now,
                                    duration: spring.duration,
                                    curve: .spring(mass: spring.mass, stiffness: spring.stiffness, damping: spring.damping))
        }
        layer.add(anim, forKey: keyPath)
        let bezier = SpringAxisMotion.bezierControlPoints(from: anim.timingFunction ?? animation.timingFunction)
        return SpringAxisMotion(from: from, to: to, initialVelocity: 0, startTime: now,
                                duration: anim.duration, curve: bezier)
    }

    private func addScaleAnimation(to layer: CALayer, from: CGFloat, to: CGFloat, animation: WidgetAnimation) {
        let anim = motionAnimation(keyPath: "transform.scale", animation: animation)
        anim.fromValue = from
        anim.toValue = to
        layer.add(anim, forKey: "scale")
    }

    private func addOpacityAnimation(to layer: CALayer, from: Float, to: Float, duration: Double,
                                     timingFunction: CAMediaTimingFunction = CAMediaTimingFunction(name: .easeOut)) {
        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = from
        anim.toValue = to
        anim.duration = duration
        anim.timingFunction = timingFunction
        layer.add(anim, forKey: "opacity")
    }

    private func motionAnimation(keyPath: String, animation: WidgetAnimation) -> CABasicAnimation {
        switch animation.curve {
        case .smooth, .spring:
            let spring = CASpringAnimation(perceptualDuration: animation.duration, bounce: 0)
            spring.keyPath = keyPath
            spring.duration = spring.settlingDuration
            return spring
        default:
            return animation.layerAnimation(keyPath: keyPath)
        }
    }

    private func clearExitingLayers() {
        for layer in exitingLayers {
            positionTracks.removeValue(forKey: ObjectIdentifier(layer))
            layer.removeAllAnimations()
            layer.removeFromSuperlayer()
        }
        exitingLayers.removeAll()
    }
}

/// Analytical 1D spring or cubic-Bezier motion state used to preserve presentation velocity across
/// mid-flight Core Animation interruptions.
struct SpringAxisMotion: Equatable, Sendable {
    enum Curve: Equatable, Sendable {
        case spring(mass: CGFloat, stiffness: CGFloat, damping: CGFloat)
        case bezier(c1x: CGFloat, c1y: CGFloat, c2x: CGFloat, c2y: CGFloat)
    }

    let from: CGFloat
    let to: CGFloat
    let initialVelocity: CGFloat
    let startTime: CFTimeInterval
    let duration: CFTimeInterval
    let curve: Curve

    func shifted(by delta: CGFloat) -> SpringAxisMotion {
        SpringAxisMotion(from: from + delta, to: to + delta, initialVelocity: initialVelocity,
                         startTime: startTime, duration: duration, curve: curve)
    }

    func position(at time: CFTimeInterval) -> CGFloat {
        let t = time - startTime
        guard t > 0 else { return from }
        guard t < duration else { return to }
        switch curve {
        case let .spring(mass, stiffness, damping):
            return to + springOffset(at: t, mass: mass, stiffness: stiffness, damping: damping)
        case let .bezier(c1x, c1y, c2x, c2y):
            let p = CGFloat(t / max(duration, 1e-6))
            let u = solveBezierParameter(x: p, c1x: c1x, c2x: c2x)
            return from + (to - from) * cubicBezier(u, p1: c1y, p2: c2y)
        }
    }

    func velocity(at time: CFTimeInterval) -> CGFloat {
        let t = time - startTime
        guard t >= 0, t < duration else { return 0 }
        let x0 = from - to
        guard abs(x0) > 1e-4 || abs(initialVelocity) > 1e-4 else { return 0 }
        switch curve {
        case let .spring(mass, stiffness, damping):
            let m = max(mass, 1e-4)
            let k = max(stiffness, 1e-4)
            let c = max(damping, 0)
            let w0 = sqrt(k / m)
            let zeta = c / (2 * sqrt(k * m))
            let v0 = initialVelocity
            if abs(zeta - 1) < 1e-4 {
                let a = x0
                let b = v0 + w0 * x0
                return (b - w0 * (a + b * t)) * exp(-w0 * t)
            } else if zeta < 1 {
                let wd = w0 * sqrt(1 - zeta * zeta)
                let a = x0
                let b = (v0 + zeta * w0 * x0) / wd
                let decay = exp(-zeta * w0 * t)
                return decay * ((b * wd - zeta * w0 * a) * cos(wd * t) - (a * wd + zeta * w0 * b) * sin(wd * t))
            } else {
                let root = sqrt(zeta * zeta - 1)
                let r1 = -w0 * (zeta - root)
                let r2 = -w0 * (zeta + root)
                let c1 = (v0 - r2 * x0) / (r1 - r2)
                let c2 = x0 - c1
                return c1 * r1 * exp(r1 * t) + c2 * r2 * exp(r2 * t)
            }
        case let .bezier(c1x, c1y, c2x, c2y):
            guard duration > 0 else { return 0 }
            let p = CGFloat(t / duration)
            let u = solveBezierParameter(x: p, c1x: c1x, c2x: c2x)
            let dx = cubicBezierDerivative(u, p1: c1x, p2: c2x)
            let dy = cubicBezierDerivative(u, p1: c1y, p2: c2y)
            guard abs(dx) > 1e-5 else { return (to - from) / duration }
            return (to - from) * (dy / dx) / duration
        }
    }

    private func springOffset(at t: CFTimeInterval, mass: CGFloat, stiffness: CGFloat, damping: CGFloat) -> CGFloat {
        let x0 = from - to
        let m = max(mass, 1e-4)
        let k = max(stiffness, 1e-4)
        let c = max(damping, 0)
        let w0 = sqrt(k / m)
        let zeta = c / (2 * sqrt(k * m))
        let v0 = initialVelocity
        if abs(zeta - 1) < 1e-4 {
            let a = x0
            let b = v0 + w0 * x0
            return (a + b * t) * exp(-w0 * t)
        } else if zeta < 1 {
            let wd = w0 * sqrt(1 - zeta * zeta)
            let a = x0
            let b = (v0 + zeta * w0 * x0) / wd
            return exp(-zeta * w0 * t) * (a * cos(wd * t) + b * sin(wd * t))
        } else {
            let root = sqrt(zeta * zeta - 1)
            let r1 = -w0 * (zeta - root)
            let r2 = -w0 * (zeta + root)
            let c1 = (v0 - r2 * x0) / (r1 - r2)
            let c2 = x0 - c1
            return c1 * exp(r1 * t) + c2 * exp(r2 * t)
        }
    }

    static func bezierControlPoints(from timingFunction: CAMediaTimingFunction) -> Curve {
        var c1 = [Float](repeating: 0, count: 2)
        var c2 = [Float](repeating: 0, count: 2)
        timingFunction.getControlPoint(at: 1, values: &c1)
        timingFunction.getControlPoint(at: 2, values: &c2)
        return .bezier(c1x: CGFloat(c1[0]), c1y: CGFloat(c1[1]), c2x: CGFloat(c2[0]), c2y: CGFloat(c2[1]))
    }

    private func cubicBezier(_ u: CGFloat, p1: CGFloat, p2: CGFloat) -> CGFloat {
        let inv = 1 - u
        return 3 * inv * inv * u * p1 + 3 * inv * u * u * p2 + u * u * u
    }

    private func cubicBezierDerivative(_ u: CGFloat, p1: CGFloat, p2: CGFloat) -> CGFloat {
        let inv = 1 - u
        return 3 * inv * inv * p1 + 6 * inv * u * (p2 - p1) + 3 * u * u * (1 - p2)
    }

    private func solveBezierParameter(x: CGFloat, c1x: CGFloat, c2x: CGFloat) -> CGFloat {
        var u = x
        for _ in 0..<6 {
            let error = cubicBezier(u, p1: c1x, p2: c2x) - x
            if abs(error) < 1e-5 { break }
            let slope = cubicBezierDerivative(u, p1: c1x, p2: c2x)
            guard abs(slope) > 1e-5 else { break }
            u = min(max(u - error / slope, 0), 1)
        }
        return u
    }

    /// Core Animation `CASpringAnimation.initialVelocity` (distance units per second) for retargeting
    /// from `current` to `nextTarget` with `pixelVelocity` in points per second.
    static func normalizedInitialVelocity(pixelVelocity: CGFloat, from current: CGFloat, to nextTarget: CGFloat) -> CGFloat {
        let delta = nextTarget - current
        guard abs(delta) > 0.25 else { return 0 }
        return min(max(pixelVelocity / delta, -25), 25)
    }
}
