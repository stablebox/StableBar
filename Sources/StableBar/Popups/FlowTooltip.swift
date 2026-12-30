import SwiftUI

/// The surface of a bar whose tooltips and popups grow out of it. A window behind the bar draws the bar's glass, which
/// hangs a tongue under the hovered widget, stretches it into the open popup's box and draws it back in.
@MainActor
final class FlowTooltip {
    let window = PopupPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let motion: FlowMotion
    /// The popups on the tongue: the open one last, and those fading out as the next one takes the tongue over.
    private var popups: [(panel: PopupPanel, inset: CGFloat, mask: CALayer, backgrounds: PopupBackgrounds, fade: Spring, leaving: Bool)] = []
    /// A workspace preview's window and the card's box on screen, while the tongue holds the card or draws back in from it.
    private var card: (panel: NSPanel, mask: CALayer, box: CGRect)?
    private let clock: SpringClock
    private var strip: CGFloat = 0
    /// The strip's top left corner on screen, where the springs measure from.
    private var stripOrigin = CGPoint.zero
    /// The part of the strip on screen that tooltips, popups and workspace previews hang from: where the strip reaches
    /// the screen's edge, it stops as far from it as the bar's widgets do.
    private(set) var span: (x: CGFloat, width: CGFloat) = (0, 0)

    init(clock: SpringClock = .shared) {
        self.clock = clock
        motion = FlowMotion(clock: clock)
        window.title = "Melt"
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.ignoresMouseEvents = true
        window.leavesKeyboard = true
        window.setAccessibilityElement(false)
        window.setAccessibilityChildren([])
        motion.onFrame = { [weak self] in self?.clipPopups() }
    }

    /// Spans the bar's strip, with a margin, and everything under it down to the bottom of its screen, where a popup can reach.
    /// It stops at the screen's edges, so glass past an edge the strip reaches doesn't show on the next screen.
    func place(behind bar: BarPanel, store: BarStore, settings: BarSettings) {
        let visible = bar.barGeometry!.visibleRect(width: bar.frame.width)
        let screen = bar.screen!
        let display = BarDisplay(screen: screen)
        let kind = ScreenKind(display)
        strip = visible.height
        stripOrigin = CGPoint(x: bar.frame.minX + visible.minX, y: bar.frame.maxY - visible.minY)
        let frame = CGRect(x: stripOrigin.x - FlowSurface.margin, y: screen.visibleFrame.minY, width: visible.width + FlowSurface.margin * 2,
                           height: stripOrigin.y + FlowSurface.margin - screen.visibleFrame.minY).intersection(screen.frame)
        let room = EdgeInsets(top: frame.maxY - stripOrigin.y, leading: stripOrigin.x - frame.minX, bottom: FlowSurface.margin,
                              trailing: frame.maxX - stripOrigin.x - visible.width)
        let leading = room.leading == 0 ? settings.inset : 0, trailing = room.trailing == 0 ? settings.inset : 0
        span = (stripOrigin.x + leading, visible.width - leading - trailing)
        let surface = FlowSurface(motion: motion, strip: visible.height, presentation: store.barPresentation, background: settings.background,
                                  screen: kind, room: room, animation: settings.animation.value)
        let host = NSHostingView(rootView: FlowWindowView(editing: store.barEditing, settings: settings, display: display.id, surface: surface) {
            [weak window] scheme in
            window?.appearance = scheme.flatMap { NSAppearance(named: $0 == .dark ? .darkAqua : .aqua) }
        })
        host.sizingOptions = []
        window.contentView = host
        window.setFrame(frame, display: true)
        window.level = bar.level
        window.collectionBehavior = bar.collectionBehavior
        window.screenKind = kind
        if window.parent !== bar { bar.addChildWindow(window, ordered: .below) }
    }

    func show(_ text: String, anchor: NSView) {
        release()
        motion.show(text, from: widget(anchor), within: (span.x - stripOrigin.x, span.width))
    }

    /// Stretches the tongue into `panel`'s box and shows the popup inside it, clipped to the tongue while it grows.
    func open(_ panel: PopupPanel, inset: CGFloat, cornerRadius: CGFloat, backgrounds: PopupBackgrounds, anchor: NSView) {
        release()
        panel.level = heldLevel
        panel.appearanceSource = window
        let mask = tongueMask()
        panel.contentView!.subviews[0].layer!.mask = mask
        // Fades in as the one it takes over from fades out, even when the tongue already covers its box.
        let fade = Spring(0, role: .liquidLead, epsilon: 0.01, clock: clock, fades: true)
        fade.onUpdate = { [weak self] in self?.clipPopups() }
        popups.append((panel, inset, mask, backgrounds, fade, false))
        let box = CGRect(x: panel.frame.minX + inset - stripOrigin.x, y: 0, width: panel.frame.width - inset * 2,
                         height: depth(of: panel, inset: inset))
        motion.open(box, radius: cornerRadius, from: widget(anchor))
        clipPopups()
        fade.to(1)
        panel.size.onChange = { [weak self, weak panel] in
            guard let self, let panel, let open = self.popups.last, open.panel === panel, !open.leaving else { return }
            self.motion.resize(self.depth(of: panel, inset: inset), live: panel.size.liveMaxHeight != nil)
        }
    }

    /// Stretches the tongue to the sides of `frame`, which `panel`'s popup grows to.
    func widen(_ panel: PopupPanel, to frame: NSRect) {
        guard let open = popups.last, open.panel === panel, !open.leaving else { return }
        motion.widen(from: frame.minX + open.inset - stripOrigin.x, to: frame.maxX - open.inset - stripOrigin.x)
    }

    /// Moves the tongue's end with `panel` as fingers push it into the strip.
    func follow(_ panel: PopupPanel) {
        guard let open = popups.last, open.panel === panel, !open.leaving else { return }
        motion.resize(depth(of: panel, inset: open.inset), live: true)
    }

    /// Knocks the tongue sideways, from where it springs back.
    func bump(_ direction: Int) {
        for side in [motion.left, motion.right] { side.kick(Double(direction) * 240) }
    }

    /// Hangs the tongue under `box`, on screen, where `panel`, a workspace preview's window, draws its card, and clips the
    /// window to the tongue.
    func hold(card box: CGRect, in panel: NSPanel, cornerRadius: CGFloat, anchor: NSView) {
        if card?.panel !== panel {
            release()
            panel.level = heldLevel
            panel.appearanceSource = window
            let mask = tongueMask()
            panel.contentView!.layer!.mask = mask
            card = (panel, mask, .zero)
        }
        guard box != card!.box else { return }
        card!.box = box
        motion.open(CGRect(x: box.minX - stripOrigin.x, y: 0, width: box.width, height: stripOrigin.y - strip - box.minY),
                    radius: cornerRadius, from: widget(anchor))
        clipPopups()
    }

    /// Draws the tongue back in while it holds `panel`'s card, which stays clipped to it as it fades.
    func letGo(card panel: NSPanel) {
        guard card?.panel === panel else { return }
        card!.box = .zero
        motion.retract()
    }

    /// Draws the tongue back in from `panel`'s card, whose window is closing, and lets go of it.
    func drop(card panel: NSPanel) {
        guard card?.panel === panel else { return }
        card = nil
        motion.retract()
    }

    /// Where on screen a popup `width` wide that would start at `x` goes along the strip.
    func fit(_ x: CGFloat, width: CGFloat) -> CGFloat {
        span.x + FlowMotion.fit(x - span.x, width: width, along: span.width)
    }

    func holds(_ panel: PopupPanel?) -> Bool { popups.contains { $0.panel === panel } }

    /// Draws the tongue back into its widget; a popup on it fades as it goes.
    func retract() {
        release()
        motion.retract()
    }

    /// Fades out the popups on the tongue, which stays out for whatever takes it over next.
    func release() {
        card = nil
        var fades: [Spring] = []
        for index in popups.indices where !popups[index].leaving {
            let panel = popups[index].panel, fade = popups[index].fade
            fade.jump(Double(panel.contentView!.alphaValue))
            fade.onSettle = { [weak self, weak panel] in
                guard let self, let panel else { return }
                self.popups.removeAll { $0.panel === panel }
                panel.close()
            }
            popups[index].leaving = true
            // Closed for its owner already: its controls mustn't take a click while it fades.
            panel.ignoresMouseEvents = true
            fades.append(fade)
        }
        // Started once all are marked: a fade that jumps, as while StableBar draws stills, removes its popup at once.
        for fade in fades { fade.to(0) }
    }

    /// Lets a popup dragged off the bar go with its own background, and draws the tongue back in.
    func detach(_ panel: PopupPanel) {
        guard let index = popups.firstIndex(where: { $0.panel === panel }) else { return }
        let popup = popups.remove(at: index)
        popup.backgrounds.hidden = false
        panel.level = window.level
        panel.contentView!.subviews[0].layer!.mask = nil
        panel.contentView!.alphaValue = 1
        motion.retract()
    }

    /// Closes the surface and the popups still fading out on it, whose fades would otherwise outlive it.
    func close() {
        for popup in popups { popup.panel.close() }
        window.close()
    }

    /// Above the bar's level for the windows the tongue holds: the surface moves with the bar's windows, which a click or a
    /// context menu on the bar brings to the front, and would draw over them at the same level.
    private var heldLevel: NSWindow.Level { NSWindow.Level(rawValue: window.level.rawValue + 1) }

    /// Clips a window to the tongue's body, its top corners square where the tongue meets the strip. It goes on a hosting
    /// view, which is flipped: its layer's maxY corners are the lower ones, and it stays put when the window's height changes.
    private func tongueMask() -> CALayer {
        let mask = CALayer()
        mask.backgroundColor = .black
        mask.anchorPoint = .zero
        mask.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        mask.cornerCurve = .continuous
        return mask
    }

    /// The widget under `anchor`, from the strip's left end.
    private func widget(_ anchor: NSView) -> CGRect {
        let frame = anchor.window!.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        return CGRect(x: frame.minX - stripOrigin.x, y: 0, width: frame.width, height: frame.height)
    }

    /// How far `panel`'s popup hangs below the strip, from where its window has it and how tall it is now.
    private func depth(of panel: PopupPanel, inset: CGFloat) -> CGFloat {
        let height = panel.size.height ?? panel.frame.height - inset * 2
        return stripOrigin.y - strip - (panel.frame.maxY - inset - height)
    }

    /// Clips each popup to the tongue where the springs have it, and fades the open one in as the tongue reaches its box.
    /// Once in, it stays in while its box grows.
    private func clipPopups() {
        guard !popups.isEmpty || card != nil else { return }
        let tongue = motion.tongue
        let top = stripOrigin.y - strip
        let body = CGRect(x: stripOrigin.x + tongue.minX, y: top - tongue.height, width: tongue.width, height: tongue.height)
        let radius = min(motion.radius.value, tongue.width / 2, tongue.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let card {
            card.mask.frame = card.panel.contentView!.convert(card.panel.convertFromScreen(body), from: nil)
            card.mask.cornerRadius = radius
        }
        for popup in popups {
            let view = popup.panel.contentView!
            popup.mask.frame = view.subviews[0].convert(popup.panel.convertFromScreen(body), from: nil)
            popup.mask.cornerRadius = radius
            view.alphaValue = popup.leaving ? popup.fade.value : min(popup.fade.value, max(view.alphaValue, motion.coverage))
        }
        CATransaction.commit()
    }
}

/// Where the flow surface's tongue is: four springs for its sides, depth and corners, and two for the tooltip's text.
@Observable @MainActor
final class FlowMotion {
    /// The tongue drawn in, for a strip that nothing hangs from.
    static let still = FlowMotion()
    let left: Spring
    let right: Spring
    /// How far the tongue hangs below the strip.
    let depth: Spring
    let radius: Spring
    /// How far the tooltip's text has gone from `previous` to `text`.
    let swap: Spring
    /// 1 while the tongue shows a tooltip, 0 while it holds a popup or goes back in.
    let label: Spring
    private(set) var text = ""
    private(set) var previous = ""
    /// Which way the tongue last travelled along the bar: 1 to the right, -1 to the left.
    private(set) var direction: CGFloat = 1
    /// The widget the tongue grew from, where it goes back in.
    @ObservationIgnored private var source = CGRect.zero
    @ObservationIgnored private let clock: SpringClock
    /// Runs once a frame while the tongue moves, after all its springs have.
    @ObservationIgnored var onFrame: (() -> Void)?

    init(clock: SpringClock = .shared) {
        self.clock = clock
        left = Spring(0, role: .liquidTrail, epsilon: 0.1, clock: clock)
        right = Spring(0, role: .liquidTrail, epsilon: 0.1, clock: clock)
        depth = Spring(Self.inside, role: .liquidDrop, epsilon: 0.1, clock: clock)
        radius = Spring(13, role: .liquidLead, epsilon: 0.05, clock: clock)
        swap = Spring(1, role: .liquidLead, epsilon: 0.002, clock: clock, fades: true)
        label = Spring(0, role: .liquidLead, epsilon: 0.002, clock: clock, fades: true)
        for spring in [left, right, depth, radius] {
            spring.onUpdate = { [weak self] in
                guard let self else { return }
                self.clock.afterSprings(of: self) { [weak self] in self?.onFrame?() }
            }
        }
    }

    /// How far through a swap the leaving text has faded out, and the arriving text starts to show.
    static let leaves = 0.55
    static let arrives = 0.3

    /// Where the depth rests while the tongue is drawn in: inside the strip, far enough from its edge that the glass joins
    /// nothing to it there.
    static let inside: CGFloat = -10

    /// How far the tongue hangs below the strip, below 0 while it's inside: travelling fast along the bar flattens it a little.
    var hang: CGFloat {
        let speed = abs(left.velocity + right.velocity) / 2
        return depth.value * (1 - min(0.12, speed / 8000) * label.value)
    }

    /// The part of the tongue below the strip, its top on the strip's lower edge.
    var tongue: CGRect {
        CGRect(x: left.value, y: 0, width: max(0, right.value - left.value), height: max(0, hang))
    }

    /// Where a tongue `width` wide goes near `x` on a strip `length` long: flush with an end of the strip, or far enough from
    /// it for the glass to curve into the strip between them.
    nonisolated static func fit(_ x: CGFloat, width: CGFloat, along length: CGFloat) -> CGFloat {
        let x = min(length - width, max(0, x))
        return x < 22 ? 0 : x > length - width - 22 ? length - width : x
    }

    /// How much of the open popup's box the tongue covers, eased: the popup's content fades in with it.
    var coverage: Double {
        guard depth.target > 0, right.target > left.target else { return 0 }
        let deep = min(1, depth.value / depth.target)
        let wide = min(1, (right.value - left.value) / (right.target - left.target))
        return smoothstep((deep * wide - 0.35) / 0.5)
    }

    /// Hangs the tooltip's tongue under `widget`, within `span` along the strip.
    func show(_ text: String, from widget: CGRect, within span: (x: CGFloat, width: CGFloat)) {
        let size = (text as NSString).boundingRect(with: CGSize(width: TooltipWidth.widgetMaxWidth - 32, height: .infinity),
                                                   options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                   attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).size
        let w = ceil(size.width) + 32
        let h = max(32, ceil(size.height) + 16)
        let x = span.x + Self.fit(widget.midX - w / 2 - span.x, width: w, along: span.width)
        let switching = label.target == 1 && depth.target > 0
        if !switching {
            previous = ""
            swap.jump(1)
        } else if swap.value >= Self.arrives {
            // The text arriving becomes the one leaving, as faint as it is now, so the crossfade carries on rather than
            // restarting. Before it shows, the new text simply takes its place.
            previous = self.text
            swap.jump(Self.leaves * (1 - (swap.value - Self.arrives) / (1 - Self.arrives)))
        }
        self.text = text
        if switching { swap.to(1) }
        label.to(1)
        go(to: CGRect(x: x, y: 0, width: w, height: h), radius: min(h / 2, 16), from: widget)
    }

    func open(_ box: CGRect, radius: CGFloat, from widget: CGRect) {
        label.to(0)
        go(to: box, radius: radius, from: widget)
    }

    /// Keeps the tongue as tall as the open popup. While the popup's content is `live`, on springs of its own, the tongue
    /// moves with it: a spring here would trail behind.
    func resize(_ height: CGFloat, live: Bool) {
        guard !live else { return depth.shift(by: height - depth.target) }
        depth.role = .liquidLead
        depth.to(height)
    }

    func widen(from left: CGFloat, to right: CGFloat) {
        self.left.to(left)
        self.right.to(right)
    }

    func retract() {
        label.to(0)
        left.role = .liquidLead
        right.role = .liquidLead
        left.to(source.minX)
        right.to(source.maxX)
        depth.role = .liquidRetract
        depth.to(Self.inside)
        radius.to(source.height / 2)
    }

    /// Sends the tongue to `box`. One that's gone back in drips out of `widget` first; one that's out, or already on its way
    /// out, travels from where it is, its leading side ahead of the other so it stretches on the way.
    private func go(to box: CGRect, radius r: CGFloat, from widget: CGRect) {
        source = widget
        let dripping = depth.value < 0.5 && depth.target <= 0
        if dripping {
            left.jump(widget.minX)
            right.jump(widget.maxX)
            depth.jump(Self.inside)
            radius.jump(widget.height / 2)
        }
        direction = box.midX >= (left.value + right.value) / 2 ? 1 : -1
        let (leading, trailing) = direction > 0 ? (right, left) : (left, right)
        leading.role = dripping ? .liquidTrail : .liquidLead
        trailing.role = .liquidTrail
        left.to(box.minX)
        right.to(box.maxX)
        depth.role = dripping ? .liquidDrop : .liquidLead
        depth.to(box.height)
        radius.to(r)
    }
}

/// The strip and the tongue's body as one shape, joined by curves like the ones the glass draws between them.
private struct FlowShape: Shape {
    let strip: CGFloat
    let cornerRadius: CGFloat
    let body: CGRect
    let radius: CGFloat
    /// How far the strip runs on past each end and its top.
    let past: EdgeInsets

    func path(in rect: CGRect) -> Path {
        let band = CGRect(x: -past.leading, y: -past.top, width: rect.width + past.leading + past.trailing, height: strip + past.top)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).path(in: band)
            .union(UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius, style: .continuous).path(in: body))
        // About the size of the curves the glass draws.
        let flare: CGFloat = 12
        let fall = min(flare, (body.maxY - strip) * 0.45)
        guard fall > 0 else { return shape }
        // The distance from a quarter circle's ends to its Bézier control points, per point of radius.
        let k = 0.5523
        let left = min(flare, body.minX), right = min(flare, rect.width - body.maxX)
        var curves = Path()
        curves.move(to: CGPoint(x: body.minX - left, y: strip))
        curves.addCurve(to: CGPoint(x: body.minX, y: strip + fall), control1: CGPoint(x: body.minX - left + left * k, y: strip),
                        control2: CGPoint(x: body.minX, y: strip + fall - fall * k))
        curves.addLine(to: CGPoint(x: body.minX, y: strip))
        curves.closeSubpath()
        curves.move(to: CGPoint(x: body.maxX + right, y: strip))
        curves.addCurve(to: CGPoint(x: body.maxX, y: strip + fall), control1: CGPoint(x: body.maxX + right - right * k, y: strip),
                        control2: CGPoint(x: body.maxX, y: strip + fall - fall * k))
        curves.addLine(to: CGPoint(x: body.maxX, y: strip))
        curves.closeSubpath()
        return shape.union(curves)
    }
}

/// The tongue's body for the glass. Liquid Glass sizes the lensing of all the shapes it joins by the smallest one, so a
/// tongue smaller than the strip would change the glass of the whole bar as it grew: a line, which encloses no glass,
/// keeps its bounds at least as tall and wide as the strip.
private struct TongueBody: Shape {
    let radius: CGFloat
    let strip: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius, style: .continuous).path(in: rect)
        path.move(to: CGPoint(x: rect.midX - strip / 2, y: rect.maxY - strip))
        path.addLine(to: CGPoint(x: rect.midX + strip / 2, y: rect.maxY - strip))
        return path
    }
}

/// The bar's surface in its window, which draws nothing while setup covers the bar, as the bar itself.
private struct FlowWindowView: View {
    let editing: BarEditing
    let settings: BarSettings
    let display: Int
    let surface: FlowSurface
    /// Gives the window, and what opens on it, the bar's own appearance, or the system's for nil.
    let recolor: (ColorScheme?) -> Void
    @Environment(\.colorScheme) private var system

    var body: some View {
        if editing.setupCoversDisplay != display {
            let menuBar = MenuBarAppearance.shared.schemes[display]
            surface.environment(\.colorScheme, settings.colorScheme(menuBar: menuBar, system: system))
                .onChange(of: settings.ownColorScheme(menuBar: menuBar), initial: true) { recolor($1) }
        }
    }
}

struct FlowSurface: View {
    /// Room around the strip for the glass's edge, which the window would otherwise cut off.
    static let margin: CGFloat = 24

    let motion: FlowMotion
    let strip: CGFloat
    let presentation: BarPresentation
    /// The bar's `background`, for a style without one.
    let background: BackgroundFill?
    let screen: ScreenKind
    /// The window's room around the strip: none on a side where the strip reaches the screen's edge, or under a strip
    /// whose window ends there, which casts no shadow.
    let room: EdgeInsets
    /// How the strip's fill changes color, such as when another theme replaces it while the sheet fades out.
    let animation: Animation
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        // The glass lights its rim all around, so where the strip reaches the screen's edge it runs on past it out of sight.
        let past = EdgeInsets(top: room.top == 0 ? Self.margin : 0, leading: room.leading == 0 ? Self.margin : 0, bottom: 0,
                              trailing: room.trailing == 0 ? Self.margin : 0)
        let style = presentation.barStyle(on: screen)
        let cornerRadius = min(strip / 2, style.cornerRadius.map { CGFloat($0) } ?? strip / 2)
        let sheet = scheme == .dark ? Color.black : .white
        // The strip's fill takes the bar's background color, the first of a gradient's.
        let color = (style.background ?? background)?.firstColor.color ?? .clear
        let tongue = motion.tongue
        // The tongue's body starts where the strip's lower corners do: one flush with an end of the strip continues its side.
        let body = CGRect(x: tongue.minX, y: strip - cornerRadius, width: tongue.width, height: max(0, cornerRadius + motion.hang))
        let r = min(motion.radius.value, body.width / 2, body.height)
        let shape = FlowShape(strip: strip, cornerRadius: cornerRadius, body: body, radius: r, past: past)
        // Copies of the shape lifted further and further add up to cover all of it but a band along its lower edges, the
        // strip's and the tongue's alike, and nothing along its sides: the fill clears only toward where the shape ends below.
        let steps = 8
        let cover = ZStack {
            ForEach(0..<steps, id: \.self) { step in
                shape.offset(y: -(3 + 14 * CGFloat(step) / CGFloat(steps - 1)))
                    .opacity(1 / Double(steps))
                    .blendMode(.plusLighter)
            }
        }
        .compositingGroup()
        .blur(radius: 1.5)
        // Over the glass, stopping short of its lit edge: glass over the fill would bend it into its lower edge, which
        // would then stay grey instead of clearing.
        let fill = shape.fill(color.opacity(0.93))
            .animation(animation, value: color)
            .mask { cover }
            .mask {
                shape.overlay { shape.stroke(lineWidth: 3).blendMode(.destinationOut) }
                    .compositingGroup()
                    .blur(radius: 0.75)
            }
        // Clear glass casts no shadow, and without one its lower edge melts into a white page.
        let shadow = ZStack {
            shape.fill(.black).shadow(color: .black.opacity(0.25), radius: 12, y: 6)
            shape.blendMode(.destinationOut)
        }
        .compositingGroup()
        ZStack(alignment: .topLeading) {
            if room.bottom > 0 { shadow }
            if #available(macOS 26, *), !solid {
                // Two shapes the system joins into one, rather than one shape: growing a single shape bends the light across
                // all of its glass, while these leave the strip's glass alone and curve into each other like liquid.
                GlassEffectContainer(spacing: 16) {
                    ZStack(alignment: .topLeading) {
                        Color.clear.frame(height: strip + past.top)
                            .glassEffect(.clear.tint(sheet.opacity(0.35)), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                            .padding(EdgeInsets(top: -past.top, leading: -past.leading, bottom: 0, trailing: -past.trailing))
                        Color.clear.frame(width: body.width, height: body.height)
                            .glassEffect(.clear.tint(sheet.opacity(0.35)), in: TongueBody(radius: r, strip: strip))
                            .offset(x: body.minX, y: body.minY)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            } else {
                shape.fill(sheet)
            }
            fill
            if tongue.height > 1, motion.label.value > 0.001 {
                label(in: tongue.offsetBy(dx: 0, dy: strip))
                    .clipShape(shape)
            }
        }
        .frame(height: strip + tongue.height + 30, alignment: .topLeading)
        .padding(room)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The tooltip's text riding in the tongue: it settles out of a blur as the tongue drops, and slides through from the
    /// previous tooltip's text the way the tongue travels.
    private func label(in tongue: CGRect) -> some View {
        let grown = smoothstep((tongue.height / max(1, motion.depth.target) - 0.5) / 0.45) * motion.label.value
        let swap = motion.swap.value, direction = motion.direction
        return ZStack {
            Text(motion.previous)
                .opacity(1 - smoothstep(swap / FlowMotion.leaves))
                .blur(radius: 4 * swap)
                .offset(x: direction * 10 * swap)
            Text(motion.text)
                .opacity(smoothstep((swap - FlowMotion.arrives) / (1 - FlowMotion.arrives)))
                .blur(radius: 4 * (1 - swap))
                .offset(x: -direction * 10 * (1 - swap))
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(scheme == .dark ? .white : .black)
        .multilineTextAlignment(.center)
        .frame(width: TooltipWidth.widgetMaxWidth - 32)
        .fixedSize(horizontal: false, vertical: true)
        .scaleEffect(0.94 + 0.06 * grown, anchor: .top)
        .blur(radius: 3 * (1 - grown))
        .opacity(grown)
        .position(x: tongue.midX, y: tongue.midY)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
