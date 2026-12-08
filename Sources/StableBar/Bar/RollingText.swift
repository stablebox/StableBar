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

/// How a single-line text transition maps characters from the previous string to the next.
enum RollingTextPlan: Equatable, Sendable {
    case unchanged
    case crossFade
    case rollUp
    case numeric([NumericItem])

    enum NumericItem: Equatable, Sendable {
        case keep(oldIndex: Int, newIndex: Int)
        case replace(oldIndex: Int, newIndex: Int, direction: RollingDirection)
        case remove(oldIndex: Int, direction: RollingDirection)
        case insert(newIndex: Int, direction: RollingDirection)
    }

    private enum Segment: Equatable {
        case digits(indices: [Int], text: String)
        case literal(indices: [Int], text: String)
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
            case let (.literal(oi, _), .literal(ni, _)):
                for (oldIdx, newIdx) in zip(oi, ni) {
                    items.append(.keep(oldIndex: oldIdx, newIndex: newIdx))
                }
            case let (.digits(oi, ot), .digits(ni, nt)):
                let direction = directions[segmentIndex] ?? .up
                let oldChars = Array(ot)
                let newChars = Array(nt)
                let count = max(oi.count, ni.count)
                for k in 0..<count {
                    let oPos = k - (count - oi.count)
                    let nPos = k - (count - ni.count)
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
        var segments: [Segment] = []
        var indices: [Int] = []
        var buffer = ""
        var inDigits: Bool?
        for (index, char) in text.enumerated() {
            let isDigit = char.isASCII && char.isNumber
            if let current = inDigits, current != isDigit {
                segments.append(current ? .digits(indices: indices, text: buffer) : .literal(indices: indices, text: buffer))
                indices = []
                buffer = ""
            }
            inDigits = isDigit
            indices.append(index)
            buffer.append(char)
        }
        if let current = inDigits {
            segments.append(current ? .digits(indices: indices, text: buffer) : .literal(indices: indices, text: buffer))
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
                let step = compareUnsigned(oldText, newText)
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
        if name == "system" {
            return monospacedDigits
                ? NSFont.monospacedDigitSystemFont(ofSize: cgSize, weight: nsWeight)
                : NSFont.systemFont(ofSize: cgSize, weight: nsWeight)
        }
        let base = NSFont(name: name, size: cgSize) ?? NSFont.systemFont(ofSize: cgSize, weight: nsWeight)
        var attributes: [NSFontDescriptor.AttributeName: Any] = [:]
        if weight != "regular" {
            attributes[.traits] = [NSFontDescriptor.TraitKey.weight: nsWeight]
        }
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
                .opacity(live ? 0 : 1)
                .overlay {
                    if live {
                        RollingTextLayer(text: text, fontSpec: fontSpec, foreground: foreground, alignment: alignment,
                                         transition: transition, animation: animation)
                    }
                }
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

    static func renderLine(_ line: CTLine, font: NSFont, scale: CGFloat) -> Entry? {
        let padX: CGFloat = 2
        let padY: CGFloat = 2
        let ascent = ceil(font.ascender)
        let descent = ceil(-font.descender)
        let contentHeight = max(ascent + descent, 1)
        let advance = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let imageBounds = CTLineGetImageBounds(line, nil)
        let minX = min(0, imageBounds.isNull ? 0 : floor(imageBounds.minX))
        let maxX = max(ceil(advance), imageBounds.isNull ? 0 : ceil(imageBounds.maxX))
        let width = max(maxX - minX, 1) + padX * 2
        let height = contentHeight + padY * 2
        let pixelWidth = max(Int(ceil(width * scale)), 1)
        let pixelHeight = max(Int(ceil(height * scale)), 1)
        guard let context = CGContext(data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        context.setAllowsFontSmoothing(false)
        context.setShouldSmoothFonts(false)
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

    private struct CharacterLayout {
        let character: String
        let x: CGFloat
    }

    private struct LineLayout {
        let characters: [CharacterLayout]
        let originX: CGFloat
        let truncatedLine: CTLine?
    }

    private let clipLayer = CALayer()
    private var pending: Configuration?
    private var rendered: Configuration?
    private var renderedSize: CGSize = .zero
    private var renderedTruncated = false
    private(set) var activeLayers: [CALayer] = []
    private var exitingLayers: Set<CALayer> = []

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
        let previous = rendered
        let previousSize = renderedSize
        rendered = next
        renderedSize = bounds.size

        guard bounds.width > 0, bounds.height > 0 else { return }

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
            rebuildImmediately(next, layout: layout, clearExiting: previous == nil)
            return
        }

        let oldText = previous!.text
        let oldLayers = activeLayers
        let plan: RollingTextPlan = if renderedTruncated || layout.truncatedLine != nil {
            next.transition == .roll ? .rollUp : .crossFade
        } else {
            RollingTextPlan.plan(from: oldText, to: next.text, transition: next.transition)
        }

        if plan == .unchanged {
            if styleChanged || sizeChanged { rebuildImmediately(next, layout: layout, clearExiting: false) }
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
        let fullLine = RollingGlyphCache.ctLine(for: config.text, font: font, color: config.color.cgColor)
        let fullWidth = CGFloat(CTLineGetTypographicBounds(fullLine, nil, nil, nil))
        if fullWidth > bounds.width + 1.0 {
            let ellipsis = RollingGlyphCache.ctLine(for: "…", font: font, color: config.color.cgColor)
            let truncated = CTLineCreateTruncatedLine(fullLine, Double(bounds.width), .end, ellipsis) ?? fullLine
            let truncatedWidth = CGFloat(CTLineGetTypographicBounds(truncated, nil, nil, nil))
            return LineLayout(characters: [], originX: alignedOriginX(contentWidth: truncatedWidth, alignment: config.alignment),
                              truncatedLine: truncated)
        }
        let originX = alignedOriginX(contentWidth: fullWidth, alignment: config.alignment)
        var characters: [CharacterLayout] = []
        characters.reserveCapacity(config.text.count)
        let utf16 = config.text.utf16
        var index = config.text.startIndex
        while index < config.text.endIndex {
            let offset = utf16.distance(from: config.text.startIndex, to: index)
            let x = CTLineGetOffsetForStringIndex(fullLine, offset, nil)
            characters.append(CharacterLayout(character: String(config.text[index]), x: x))
            index = config.text.index(after: index)
        }
        return LineLayout(characters: characters, originX: originX, truncatedLine: nil)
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

    private func rebuildImmediately(_ config: Configuration, layout: LineLayout, clearExiting: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if clearExiting { clearExitingLayers() }
        for layer in activeLayers { layer.removeFromSuperlayer() }
        activeLayers = buildLayers(for: config, layout: layout)
        for layer in activeLayers { clipLayer.addSublayer(layer) }
        renderedTruncated = layout.truncatedLine != nil
        CATransaction.commit()
    }

    private func buildLayers(for config: Configuration, layout: LineLayout) -> [CALayer] {
        if let truncated = layout.truncatedLine {
            let font = RollingGlyphCache.shared.font(for: config.fontSpec)
            guard let entry = RollingGlyphCache.renderLine(truncated, font: font, scale: config.scale) else { return [] }
            return [makeLayer(entry: entry, x: layout.originX, scale: config.scale)]
        }
        return layout.characters.compactMap { item in
            guard let entry = RollingGlyphCache.shared.glyph(for: item.character, fontSpec: config.fontSpec,
                                                             color: config.color, scale: config.scale) else { return nil }
            return makeLayer(entry: entry, x: layout.originX + item.x, scale: config.scale)
        }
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

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Register completion before adding animations so it fires once this batch finishes.
        CATransaction.setCompletionBlock { [weak self] in
            for layer in batchExiting {
                layer.removeFromSuperlayer()
                self?.exitingLayers.remove(layer)
            }
        }

        var nextActive: [CALayer] = []
        switch plan {
        case .unchanged:
            nextActive = oldLayers
        case .crossFade:
            for old in oldLayers {
                let live = (old.presentation() ?? old).position
                let from = CGPoint(x: live.x + shiftX, y: live.y)
                retire(old, fromPosition: from, toPosition: from, scale: 1, animation: motionAnimation)
                batchExiting.append(old)
            }
            nextActive = buildLayers(for: config, layout: layout)
            for layer in nextActive {
                clipLayer.addSublayer(layer)
                enter(layer, fromPosition: layer.position, fromScale: 1, animation: motionAnimation)
            }
        case .rollUp:
            let rollTravel = max(bounds.height, travel)
            for old in oldLayers {
                let live = (old.presentation() ?? old).position
                let from = CGPoint(x: live.x + shiftX, y: live.y)
                retire(old, fromPosition: from, toPosition: CGPoint(x: from.x, y: from.y - rollTravel), scale: 0.92, animation: motionAnimation)
                batchExiting.append(old)
            }
            nextActive = buildLayers(for: config, layout: layout)
            for layer in nextActive {
                clipLayer.addSublayer(layer)
                let start = CGPoint(x: layer.position.x, y: layer.position.y + rollTravel)
                enter(layer, fromPosition: start, fromScale: 0.92, animation: motionAnimation)
            }
        case let .numeric(items):
            var slots = [CALayer?](repeating: nil, count: layout.characters.count)
            for item in items {
                switch item {
                case let .keep(oldIndex, newIndex):
                    guard oldIndex < oldLayers.count, newIndex < layout.characters.count else { continue }
                    let charItem = layout.characters[newIndex]
                    guard let entry = RollingGlyphCache.shared.glyph(for: charItem.character, fontSpec: config.fontSpec,
                                                                     color: config.color, scale: config.scale) else { continue }
                    let layer = oldLayers[oldIndex]
                    let live = (layer.presentation() ?? layer).position
                    let livePos = CGPoint(x: live.x + shiftX, y: live.y)
                    let target = targetPosition(entry: entry, x: layout.originX + charItem.x)
                    if styleChanged {
                        layer.contents = entry.image
                        layer.contentsScale = config.scale
                        layer.bounds = CGRect(origin: .zero, size: entry.size)
                    }
                    layer.removeAllAnimations()
                    layer.position = target
                    layer.opacity = 1
                    layer.transform = CATransform3DIdentity
                    if hypot(livePos.x - target.x, livePos.y - target.y) > 0.25 {
                        addPositionAnimation(to: layer, from: livePos, to: target, animation: motionAnimation)
                    }
                    slots[newIndex] = layer

                case let .replace(oldIndex, newIndex, direction):
                    let dy = CGFloat(direction.rawValue) * travel
                    if oldIndex < oldLayers.count {
                        let old = oldLayers[oldIndex]
                        let live = (old.presentation() ?? old).position
                        let from = CGPoint(x: live.x + shiftX, y: live.y)
                        retire(old, fromPosition: from, toPosition: CGPoint(x: from.x, y: from.y - dy), scale: 0.85, animation: motionAnimation)
                        batchExiting.append(old)
                    }
                    if newIndex < layout.characters.count {
                        let charItem = layout.characters[newIndex]
                        if let entry = RollingGlyphCache.shared.glyph(for: charItem.character, fontSpec: config.fontSpec,
                                                                      color: config.color, scale: config.scale) {
                            let layer = makeLayer(entry: entry, x: layout.originX + charItem.x, scale: config.scale)
                            clipLayer.addSublayer(layer)
                            let start = CGPoint(x: layer.position.x, y: layer.position.y + dy)
                            enter(layer, fromPosition: start, fromScale: 0.85, animation: motionAnimation)
                            slots[newIndex] = layer
                        }
                    }

                case let .remove(oldIndex, direction):
                    guard oldIndex < oldLayers.count else { continue }
                    let dy = CGFloat(direction.rawValue) * travel
                    let old = oldLayers[oldIndex]
                    let live = (old.presentation() ?? old).position
                    let from = CGPoint(x: live.x + shiftX, y: live.y)
                    retire(old, fromPosition: from, toPosition: CGPoint(x: from.x, y: from.y - dy), scale: 0.85, animation: motionAnimation)
                    batchExiting.append(old)

                case let .insert(newIndex, direction):
                    guard newIndex < layout.characters.count else { continue }
                    let dy = CGFloat(direction.rawValue) * travel
                    let charItem = layout.characters[newIndex]
                    guard let entry = RollingGlyphCache.shared.glyph(for: charItem.character, fontSpec: config.fontSpec,
                                                                     color: config.color, scale: config.scale) else { continue }
                    let layer = makeLayer(entry: entry, x: layout.originX + charItem.x, scale: config.scale)
                    clipLayer.addSublayer(layer)
                    let start = CGPoint(x: layer.position.x, y: layer.position.y + dy)
                    enter(layer, fromPosition: start, fromScale: 0.85, animation: motionAnimation)
                    slots[newIndex] = layer
                }
            }
            nextActive = slots.compactMap { $0 }
        }

        exitingLayers.formUnion(batchExiting)
        activeLayers = nextActive
        renderedTruncated = layout.truncatedLine != nil
        CATransaction.commit()
    }

    private func retire(_ layer: CALayer, fromPosition: CGPoint, toPosition target: CGPoint, scale: CGFloat, animation: WidgetAnimation) {
        let presentation = layer.presentation() ?? layer
        let fromOpacity = presentation.opacity
        let fromScale = presentation.transform.m11
        layer.removeAllAnimations()
        layer.position = target
        layer.opacity = 0
        layer.transform = scale == 1 ? CATransform3DIdentity : CATransform3DMakeScale(scale, scale, 1)
        if hypot(fromPosition.x - target.x, fromPosition.y - target.y) > 0.25 {
            addPositionAnimation(to: layer, from: fromPosition, to: target, animation: animation)
        }
        if abs(fromScale - scale) > 0.005 {
            addScaleAnimation(to: layer, from: fromScale, to: scale, animation: animation)
        }
        addOpacityAnimation(to: layer, from: fromOpacity, to: 0, duration: animation.duration * 0.85)
    }

    private func enter(_ layer: CALayer, fromPosition start: CGPoint, fromScale: CGFloat, animation: WidgetAnimation) {
        let target = layer.position
        layer.opacity = 1
        layer.transform = CATransform3DIdentity
        if hypot(start.x - target.x, start.y - target.y) > 0.25 {
            addPositionAnimation(to: layer, from: start, to: target, animation: animation)
        }
        if abs(fromScale - 1) > 0.005 {
            addScaleAnimation(to: layer, from: fromScale, to: 1, animation: animation)
        }
        addOpacityAnimation(to: layer, from: 0, to: 1, duration: animation.duration * 0.85)
    }

    private func addPositionAnimation(to layer: CALayer, from: CGPoint, to: CGPoint, animation: WidgetAnimation) {
        let anim = motionAnimation(keyPath: "position", animation: animation)
        anim.fromValue = NSValue(point: from)
        anim.toValue = NSValue(point: to)
        layer.add(anim, forKey: "position")
    }

    private func addScaleAnimation(to layer: CALayer, from: CGFloat, to: CGFloat, animation: WidgetAnimation) {
        let anim = motionAnimation(keyPath: "transform.scale", animation: animation)
        anim.fromValue = from
        anim.toValue = to
        layer.add(anim, forKey: "scale")
    }

    private func addOpacityAnimation(to layer: CALayer, from: Float, to: Float, duration: Double) {
        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = from
        anim.toValue = to
        anim.duration = max(duration, 0.05)
        anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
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
            layer.removeAllAnimations()
            layer.removeFromSuperlayer()
        }
        exitingLayers.removeAll()
    }
}
