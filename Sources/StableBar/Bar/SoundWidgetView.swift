import SwiftUI

/// The Sound widget without a `layout` of its own, while hover controls open inline: its icon, with the volume for a
/// moment after a change, as its default layout draws them. Hovering it opens a volume slider beside the icon that
/// sets the volume as it moves. On the right of the bar the widget grows to the left, so the slider opens there and the
/// icon stays under the pointer; elsewhere it opens to the right.
struct SoundWidgetView: View {
    let widget: WidgetConfiguration
    let store: BarStore
    let monitor: Int
    let style: LayoutStyle
    /// The widget's block states, so a themed slider follows its role's hover and mode states.
    var sliderStates = StyleStates()
    let hovered: Bool
    let motion: BlockMotion
    let runAction: (BlockAction, [String: String]) -> Void
    @State private var dragging = false
    @Environment(\.measuringBarWidths) private var measuring
    @Environment(\.moreWidgetsAnchor) private var moreWidgetsAnchor
    @Environment(\.barExpansion) private var barExpansion
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The icon alone, drawn like the default layout's, while the slider shows the volume.
    private static let icon = PopupBlock(content: .row([PopupBlock(content: .symbol(name: "", source: "icon"), widestSymbol: AudioMonitor.widestIcon)]),
                                         keepsLineHeight: true)

    /// Whether the slider opens before the icon: on the right of the bar, which grows to the left.
    static func opensBeforeIcon(_ position: WidgetPosition) -> Bool { position == .right }

    var body: some View {
        let volume = store.widgetScripts.scripts[widget.id]?.value("volume")
        let expanded = volume != nil && (barExpansion.map { $0 == .granted } ?? (store.barPresentation.presentations[widget.id]?.expandedDisplays.contains(monitor) == true))
        let appearance = WidgetAppearance(style.inherited, defaults: WidgetStyle())
        Group {
            if volume != nil {
                HoverExpansionLayout(expansion: expanded ? 1 : 0, spacing: appearance.spacing, controlsBefore: Self.opensBeforeIcon(widget.position)) {
                    VolumeSlider(widget: widget, store: store,
                                 style: LayoutStyle(inherited: style.inherited, states: sliderStates, tracksHover: true),
                                 width: 72, inline: true)
                        .controlSize(.mini)
                        .allowsHitTesting(expanded)
                        .accessibilityHidden(!expanded)
                        .hoverExpansionControls()
                    WidgetBlocks(widget: widget, store: store, style: style, block: expanded ? Self.icon : nil, motion: motion, runAction: runAction)
                }
                .clipped()
            } else {
                WidgetBlocks(widget: widget, store: store, style: style, motion: motion, runAction: runAction)
            }
        }
        .onPreferenceChange(ControlEditingPreference.self) { dragging = $0 }
        .onChange(of: hovered || dragging) { _, open in expand(open) }
        .onDisappear { expand(false) }
    }

    private func expand(_ open: Bool) {
        guard !measuring, moreWidgetsAnchor == nil else { return }
        store.barPresentation.presentations[widget.id]?.setExpanded(open, on: monitor, animation: reduceMotion ? nil : motion.animation)
    }
}

/// The Sound widget's volume slider, which sets the volume as it moves, with the volume beside it.
struct VolumeSlider: View {
    let widget: WidgetConfiguration
    let store: BarStore
    let style: LayoutStyle
    let width: CGFloat
    /// Beside the icon on the bar; otherwise in a tooltip under the widget.
    var inline = false
    /// The slider's value while it is dragged, ahead of the volume the source reads back.
    @State private var level: Double?
    @State private var dragging = false
    @Environment(\.screenKind) private var screenKind
    @Environment(ControlsScrub.self) private var scrub: ControlsScrub?

    var body: some View {
        if let volume = store.widgetScripts.scripts[widget.id]?.value("volume") {
            let shown = level ?? scrub?.level ?? volume
            LevelSlider(title: "Volume", level: shown, readout: "\(Int((shown * 100).rounded()))%", style: style,
                        roles: store.configuration?.look(on: screenKind).roles ?? [:], width: width, inline: inline, onChange: set) { editing in
                dragging = editing
                if !editing { level = nil }
            }
            // Keyboard and VoiceOver changes set the volume without a drag, so only a drag keeps its value over the source's.
            .onChange(of: volume) { if !dragging { level = nil } }
            .preference(key: ControlEditingPreference.self, value: dragging)
        }
    }

    private func set(_ volume: Double) {
        level = volume
        do {
            try AudioMonitor.setVolume(volume)
            if store.widgetScripts.actionErrors[widget.id] != nil { store.widgetScripts.actionErrors[widget.id] = nil }
        } catch {
            store.widgetScripts.actionErrors[widget.id] = error.localizedDescription
        }
    }
}

/// A slider from 0 to 1 beside a widget or in a tooltip under it, drawn as the theme draws popup sliders, with its readout
/// after it.
struct LevelSlider: View {
    let title: String
    let level: Double
    let readout: String
    /// As wide as this at any level, so dragging doesn't move the bar.
    var widestReadout = "100%"
    /// Where a stop that catches the slider is marked.
    var detent: Double?
    let style: LayoutStyle
    let roles: [String: WidgetStyle]
    let width: CGFloat
    var inline = false
    var onChange: (Double) -> Void = { _ in }
    var onEditing: (Bool) -> Void = { _ in }
    @Environment(ControlsScrub.self) private var scrub: ControlsScrub?

    var body: some View {
        let appearance = WidgetAppearance(style.inherited, defaults: WidgetStyle())
        let block = PopupBlock(content: .slider(title: title, source: "level", minimum: 0, maximum: 1, step: 0.01, endStop: nil,
                                                action: .set(.volume)))
        HStack(spacing: appearance.spacing) {
            Group {
                if block.automaticallyFillsSlider(roles: roles) {
                    PopupBlockView(block: block, inheritedStyle: style.inherited, fields: [:],
                                   context: BlockContext(values: ["level": level], roles: roles,
                                                         inlineControlHeight: inline ? style.inherited.inlineControlHeight : nil,
                                                         tooltipLineHeight: inline ? nil : style.inherited.lineHeight,
                                                         continuousSliders: true, fillsWidth: false, open: { _ in },
                                                         states: style.states, tracksHover: style.tracksHover,
                                                         runAction: { _, values in values["VALUE"].flatMap(Double.init).map(onChange) }))
                        .frame(width: width)
                        // The caller's own preference replaces the slider's, so pass the drag on.
                        .onPreferenceChange(ControlEditingPreference.self, perform: onEditing)
                } else {
                    // A line of text tall, so opening the slider doesn't make the widget taller.
                    Text(" ").hidden().frame(width: width).overlay {
                        Slider(value: Binding(get: { level }, set: onChange), in: 0...1, onEditingChanged: onEditing)
                            .tint(appearance.accent)
                            .accessibilityLabel(title)
                            .modifier(SliderTrackpadScrub(rest: level * width, width: width) { x in
                                onEditing(true)
                                onChange(min(max(x / width, 0), 1))
                            } release: { onEditing(false) })
                    }
                }
            }
            .overlay {
                if let detent { SliderNotch(at: detent, level: level, color: level > detent ? appearance.accentText : appearance.foreground) }
            }
            .modifier(ControlsScrubStretch(scrub: scrub))
            ZStack(alignment: .trailing) {
                Text(widestReadout).hidden()
                Text(readout)
            }
            .monospacedDigit()
            .accessibilityHidden(true)
        }
        .font(appearance.font)
        .foregroundStyle(appearance.foreground)
    }
}

/// Marks a stop that catches a slider, thicker while it holds it.
private struct SliderNotch: View {
    let at: Double
    let level: Double
    let color: Color

    var body: some View {
        GeometryReader { geometry in
            let held = abs(level - at) < 0.005
            // The fill of a filled slider starts as wide as the slider is tall.
            let cap = min(geometry.size.height, geometry.size.width / 2)
            Capsule().fill(color.opacity(held ? 0.7 : 0.35))
                .frame(width: held ? 2 : 1, height: geometry.size.height * 0.6)
                .position(x: cap + at * (geometry.size.width - cap), y: geometry.size.height / 2)
                .animation(.snappy(duration: 0.15), value: held)
        }
    }
}

/// Stretches a slider while two fingers push past its end.
private struct ControlsScrubStretch: ViewModifier {
    let scrub: ControlsScrub?

    func body(content: Content) -> some View {
        let stretch = scrub?.stretch.value ?? 0
        content.visualEffect { view, geometry in
            let scale = FilledSliderTrack.stretchScale(stretch, width: geometry.size.width)
            return view.scaleEffect(x: scale.x, y: scale.y, anchor: stretch < 0 ? .trailing : .leading)
        }
    }
}
