import AppKit
import SwiftUI

/// A `dockedApp` widget's station: a bay set into the bar, holding each docked app's icon. An app that's open has a dot
/// under it, which grows into a latch while its window is out; an app starting to come out pulses over an accent dot.
/// Empty, it offers to dock an app; while another app's window is dragged, it shows where the window drops.
struct DockStationView: View {
    let widget: WidgetConfiguration
    let apps: [DockedAppSettings]
    let appearance: WidgetAppearance
    let barHeight: Double
    let display: Int
    let store: BarStore
    /// Shows or hides the tooltip naming an app, under its icon.
    let hover: (Bool, String, NSView) -> Void
    @State private var bay = NSView()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.barPreview) private var preview
    @Environment(\.measuringBarWidths) private var measuring

    private var station: DockStation { .shared }

    var body: some View {
        let metrics = DockStationMetrics(barHeight: barHeight, cornerRadius: appearance.cornerRadius)
        let hovered = station.hovered == widget.id
        // A window whose app the station already docks has nowhere to go here.
        let dragging = station.isDragging && !station.declining.contains(widget.id)
        let shape = RoundedRectangle(cornerRadius: metrics.radius, style: .continuous)
        let accent = appearance.accent
        let foreground = appearance.foreground
        HStack(spacing: 4) {
            if apps.isEmpty {
                emptyPrompt(dragging: dragging, hovered: hovered, metrics: metrics)
            } else {
                ForEach(apps, id: \.app) { settings in
                    DockStationTile(station: widget, apps: apps, settings: settings, appearance: appearance, metrics: metrics, display: display,
                                    store: store, hover: hover)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.72).combined(with: .opacity))
                }
                if dragging {
                    slot(hovered: hovered, metrics: metrics)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.6)))
                }
            }
        }
        .padding(.horizontal, apps.isEmpty ? 9 : 6)
        .frame(height: metrics.height)
        .background {
            shape.fill(hovered ? accent.opacity(0.17) : dragging ? accent.opacity(0.08) : foreground.opacity(apps.isEmpty ? 0.025 : 0.06))
        }
        .overlay {
            if !apps.isEmpty && !dragging && metrics.radius > 0 {
                // Set into the bar: shaded along the top, caught by the light along the bottom.
                shape.inset(by: 1).pixelBorder(LinearGradient(colors: [recessShade, .clear, catchLight], startPoint: .top, endPoint: .bottom))
            }
        }
        .overlay {
            if hovered {
                shape.pixelBorder(accent, width: 1.5)
            } else if dragging {
                shape.pixelBorder(accent.opacity(0.68), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            } else if apps.isEmpty {
                shape.pixelBorder(foreground.opacity(0.26), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            } else {
                shape.pixelBorder(foreground.opacity(0.14), width: 1)
            }
        }
        // Only the live bar's station takes a dragged window: a copy in Settings or measuring widths isn't on the bar.
        .background { if !preview && !measuring { RegisteredView(view: bay) { DockStation.shared.register(bay: $0, for: widget.id) } } }
        .animation(measuring ? nil : (reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.18)), value: dragging)
        .animation(measuring ? nil : (reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.18)), value: hovered)
        .animation(measuring ? nil : (reduceMotion ? .easeOut(duration: 0.18) : .spring(response: 0.28, dampingFraction: 0.78)), value: apps.map(\.app))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Docked apps")
    }

    private var recessShade: Color { colorScheme == .dark ? .black.opacity(0.35) : appearance.foreground.opacity(0.10) }
    private var catchLight: Color { colorScheme == .dark ? appearance.foreground.opacity(0.07) : .white.opacity(0.7) }

    private func emptyPrompt(dragging: Bool, hovered: Bool, metrics: DockStationMetrics) -> some View {
        let tint = dragging ? appearance.accent : appearance.foreground
        return Button {
            if store.barEditing.allowsWidgetActions { station.chooseApp(for: widget.id) }
        } label: {
            HStack(spacing: 4) {
                Text("+").foregroundStyle(tint.opacity(dragging ? 1 : 0.5))
                Text("Dock").foregroundStyle(tint.opacity(dragging ? 0.9 : 0.56))
            }
            .font(.system(size: 11, weight: .medium))
            .frame(height: metrics.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Drag a window here, or click to choose an app")
        .accessibilityLabel("Dock an app")
        .accessibilityHint("Drag a window onto the station, or choose an app")
    }

    /// Where a dragged window's app will go: dashed while the window is on its way, filled once it's over the station.
    private func slot(hovered: Bool, metrics: DockStationMetrics) -> some View {
        let size = metrics.tile - 2
        let shape = RoundedRectangle(cornerRadius: min(5, metrics.tileRadius), style: .continuous)
        return Text("+")
            .font(.system(size: 13, weight: hovered ? .bold : .regular))
            .foregroundStyle(hovered ? appearance.accentText : appearance.accent.opacity(0.9))
            .frame(width: size, height: size)
            .background { if hovered { shape.fill(appearance.accent) } }
            .overlay { if !hovered { shape.pixelBorder(appearance.accent.opacity(0.72), style: StrokeStyle(lineWidth: 1, dash: [3, 3])) } }
            .accessibilityHidden(true)
    }
}

/// A docked app's icon in a station, which slides its window out or tucks it away. Dragged out, it stretches toward
/// the pointer, held in place, until it tears loose and leaves its place empty; let go there, its app leaves the
/// station.
private struct DockStationTile: View {
    let station: WidgetConfiguration
    let apps: [DockedAppSettings]
    let settings: DockedAppSettings
    let appearance: WidgetAppearance
    let metrics: DockStationMetrics
    let display: Int
    let store: BarStore
    let hover: (Bool, String, NSView) -> Void
    @State private var anchor = NSView()
    @State private var hovered = false
    @State private var trackpadController = DockStationTrackpadController()
    /// Resets however the drag ends, unlike `onEnded`, which a cancelled drag skips.
    @GestureState private var dragging = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.barPreview) private var preview
    @Environment(\.measuringBarWidths) private var measuring
    @Environment(\.offscreenSnapshot) private var offscreen
    @Environment(\.screenKind) private var screenKind
    @Environment(\.trackpadSettings) private var trackpadSettings

    private var docked: DockedApps { .shared }
    private var entry: String { DockedApps.entryID(station: station.id, app: settings.app) }

    var body: some View {
        let starting = docked.isRevealing(entry)
        // While it's starting, a click tucks it as it does once it's out.
        let tucksOnClick = docked.isRevealed(entry)
        let out = tucksOnClick && !starting
        let open = tucksOnClick || docked.isOpen(settings)
        let name = DockedApps.name(settings)
        let justDocked = DockStation.shared.justDocked == entry
        let drag = DockStation.shared.iconDrag.flatMap { $0.entry == entry && $0.display == display ? $0 : nil }
        let gone = drag?.torn == true || DockStation.shared.leaving == entry
        let pull = drag.map { DockedAppDragStateMachine.pull(distance: hypot($0.translation.width, $0.translation.height)) } ?? 0
        let badges = store.configuration?.dockedAppBadges(on: screenKind)
        let badge = badges == nil ? nil : DockedApps.bundleID(settings).flatMap { store.workspaceStore.dockBadges.label(for: $0) }
        let icon = DockedApps.icon(settings)
        Button {
            if store.barEditing.allowsWidgetActions { docked.toggle(entry, anchor: anchor) }
        } label: {
            Group {
                // Launching an app and handing its window over can take seconds, so the icon pulses on its way.
                if starting && !reduceMotion && !measuring && !offscreen {
                    PulsingIcon(image: icon)
                } else {
                    Image(nsImage: icon).resizable().interpolation(.high)
                }
            }
            .frame(width: metrics.icon, height: metrics.icon)
            .saturation(open ? 1 : 0.75)
            .opacity(starting ? 0.75 : open ? 1 : 0.46)
            .animation(measuring ? nil : .easeOut(duration: 0.15), value: starting)
            .overlay(alignment: .topTrailing) {
                if let badges, let badge {
                    DockBadge(style: badges, label: badge, iconHeight: metrics.icon).offset(x: 2, y: -2)
                }
            }
            .frame(width: metrics.tile, height: metrics.tile)
        }
        .buttonStyle(DockStationTileStyle(out: out, hovered: hovered && drag == nil, appearance: appearance, metrics: metrics,
                                          reduceMotion: reduceMotion, measuring: measuring))
        .overlay {
            RoundedRectangle(cornerRadius: metrics.tileRadius, style: .continuous)
                .pixelBorder(appearance.accent.opacity(justDocked ? 0.6 : 0), width: 1.5)
                .animation(measuring ? nil : .easeOut(duration: justDocked ? 0.05 : 0.42), value: justDocked)
                .allowsHitTesting(false)
        }
        .modifier(DockStationTilePull(translation: reduceMotion ? nil : drag?.translation, pull: pull))
        .opacity(gone ? 0 : 1)
        .background {
            // The place the icon is pulled from, which empties once it tears loose.
            RoundedRectangle(cornerRadius: metrics.tileRadius, style: .continuous)
                .pixelBorder(appearance.foreground.opacity(gone ? 0.42 : 0.3), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .frame(width: metrics.tile - 2, height: metrics.tile - 2)
                .opacity(gone ? 1 : drag == nil ? 0 : 0.25 + 0.75 * pull)
        }
        .animation(measuring ? nil : (reduceMotion ? .easeOut(duration: 0.1) : .snappy(duration: 0.14)), value: gone)
        .frame(height: metrics.height)
        .overlay(alignment: .bottom) {
            // The dot of an open app grows into the latch the window hangs from.
            Capsule()
                .fill(out || starting ? appearance.accent : appearance.foreground.opacity(0.42))
                .frame(width: out ? 10 : 3, height: out ? 2 : 1.5)
                .opacity(open && drag == nil && !gone ? 1 : 0)
                .animation(reduceMotion || measuring ? nil : .spring(response: 0.26, dampingFraction: 0.86), value: out)
                .animation(measuring ? nil : .easeOut(duration: 0.15), value: starting)
                .allowsHitTesting(false)
        }
        .background {
            if !preview && !measuring { RegisteredView(view: anchor, identifier: entry) { DockedApps.shared.register(anchor: $0, for: entry) } }
        }
        // SwiftUI's own shapes come before a view in the background.
        .overlay {
            if !preview && !measuring && store.barEditing.allowsWidgetActions && trackpadSettings.enabled && trackpadSettings.widgetScroll {
                TrackpadScrollCapture(
                    accepts: { trackpadController.accepts($0, hasSiblings: apps.count >= 2) },
                    onScroll: { event in
                        trackpadController.handle(
                            event,
                            stationID: station.id,
                            apps: apps,
                            currentEntry: entry,
                            anchor: anchor,
                            sensitivity: trackpadSettings.sensitivity
                        )
                    }
                )
            }
        }
        .contentShape(Rectangle())
        .highPriorityGesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .updating($dragging) { _, active, _ in active = true }
            .onChanged { value in
                if DockStation.shared.iconDrag == nil { hover(false, name, anchor) }
                DockStation.shared.dragIcon(settings, in: station.id, display: display, translation: value.translation, from: anchor)
            }
            .onEnded { value in
                // The release can land somewhere the last change didn't, such as back over the station.
                DockStation.shared.dragIcon(settings, in: station.id, display: display, translation: value.translation, from: anchor)
                DockStation.shared.endIconDrag()
            },
            including: store.barEditing.allowsWidgetActions ? .all : .subviews)
        // A drag that ended without `onEnded` was cancelled: put the icon back rather than undock its app.
        .onChange(of: dragging) { _, active in if !active { DockStation.shared.cancelIconDrag(entry) } }
        .onDisappear { DockStation.shared.cancelIconDrag(entry) }
        .onHover { inside in
            hovered = inside
            if !inside || DockStation.shared.iconDrag == nil { hover(inside, name, anchor) }
        }
        .contextMenu {
            if store.barEditing.allowsWidgetActions {
                Button(tucksOnClick ? "Tuck \(name) Away" : "Slide \(name) Out") { docked.toggle(entry, anchor: anchor) }
                Button("Undock \(name)") { DockStation.shared.undock(settings.app, from: station.id) }
            }
            WidgetContextMenu(widget: station, store: store, display: display, dividerAbove: store.barEditing.allowsWidgetActions)
        }
        .accessibilityLabel(name)
        .accessibilityValue([out ? "Out" : starting ? "Coming out" : open ? "Tucked away" : "Not open", badge.map { "Badge \($0)" }].compactMap(\.self)
            .joined(separator: ", "))
        .accessibilityHint(tucksOnClick ? "Tucks the window away" : "Slides the window out")
        .accessibilityAction(named: "Undock \(name)") {
            if store.barEditing.allowsWidgetActions { DockStation.shared.undock(settings.app, from: station.id) }
        }
    }
}

/// A docked app's icon pulsing while it starts to come out. Core Animation runs the pulse, so the bar's views don't update
/// every frame.
private struct PulsingIcon: NSViewRepresentable {
    let image: NSImage

    func makeNSView(context: Context) -> PulsingIconView { PulsingIconView(image: image) }

    func updateNSView(_ view: PulsingIconView, context: Context) { view.image = image }
}

private final class PulsingIconView: NSView {
    var image: NSImage {
        didSet { if image !== oldValue { needsDisplay = true } }
    }

    init(image: NSImage) {
        self.image = image
        super.init(frame: .zero)
        wantsLayer = true
        layer?.contentsGravity = .resizeAspect
        layer?.minificationFilter = .trilinear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.contents = image.layerContents(forContentsScale: layer?.contentsScale ?? 2)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        layer?.contentsScale = window?.backingScaleFactor ?? 2
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let layer, window != nil, layer.animation(forKey: "pulse") == nil else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = 0.5
        pulse.duration = 0.55
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(pulse, forKey: "pulse")
    }
}

/// An icon held in its station while the pointer pulls it `translation` away: lifted, it gives toward the pointer and
/// stretches along the pull, more as `pull` nears 1, where it tears loose.
private struct DockStationTilePull: ViewModifier {
    let translation: CGSize?
    let pull: Double

    func body(content: Content) -> some View {
        let translation = translation ?? .zero
        let distance = hypot(translation.width, translation.height)
        let across = distance > 0 ? abs(translation.width) / distance : 0
        let along = distance > 0 ? abs(translation.height) / distance : 0
        let lift = self.translation == nil ? 1 : 1.05
        let stretch = DockedAppDragStateMachine.stretch(translation)
        // Anchored on the side away from the pointer, so the icon reaches toward it.
        let anchor = distance > 0
            ? UnitPoint(x: 0.5 - 0.5 * translation.width / distance, y: 0.5 - 0.5 * translation.height / distance)
            : .center
        content
            .scaleEffect(x: lift * (1 + 0.1 * pull * across - 0.05 * pull * along),
                         y: lift * (1 + 0.1 * pull * along - 0.05 * pull * across), anchor: anchor)
            .offset(stretch)
    }
}

/// A station icon's tile: tinted with the accent while its window is out, lit on hover and pressed in on a click.
private struct DockStationTileStyle: ButtonStyle {
    let out: Bool
    let hovered: Bool
    let appearance: WidgetAppearance
    let metrics: DockStationMetrics
    let reduceMotion: Bool
    let measuring: Bool

    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        let pressed = configuration.isPressed
        let shape = RoundedRectangle(cornerRadius: metrics.tileRadius, style: .continuous)
        let fill: Color = if out {
            appearance.accent.opacity(hovered || pressed ? 0.28 : 0.2)
        } else {
            appearance.foreground.opacity(pressed ? 0.18 : hovered ? 0.11 : 0)
        }
        configuration.label
            .scaleEffect(reduceMotion ? 1 : pressed ? 0.92 : hovered ? 1.04 : 1)
            .background { shape.fill(fill) }
            .overlay { if out { shape.pixelBorder(appearance.accent.opacity(hovered ? 0.8 : 0.65), width: 1) } }
            .contentShape(shape)
            .animation(measuring ? nil : (reduceMotion ? .easeOut(duration: 0.1) : .snappy(duration: pressed ? 0.09 : 0.14)), value: pressed)
            .animation(measuring ? nil : (reduceMotion ? .easeOut(duration: 0.1) : .snappy(duration: 0.14)), value: hovered)
            .animation(measuring ? nil : (reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.26, dampingFraction: 0.86)), value: out)
    }
}

/// A station's sizes for the bar's height: the bay is 8 points shorter than the bar, from 20 to 30 points, and its
/// icons shrink on a bar too short for 22-point tiles.
struct DockStationMetrics: Equatable {
    let height: CGFloat
    let tile: CGFloat
    let icon: CGFloat
    let radius: CGFloat
    let tileRadius: CGFloat

    init(barHeight: Double, cornerRadius: CGFloat) {
        height = min(max(CGFloat(barHeight) - 8, 20), 30)
        tile = min(22, height - 4)
        icon = tile - 5
        radius = min(max(0, cornerRadius - 4), 9)
        tileRadius = max(0, radius - 3)
    }
}

/// Hands `view` to `register` as SwiftUI makes and updates it, so StableBar can find where it is on screen later.
private struct RegisteredView: NSViewRepresentable {
    let view: NSView
    var identifier: String?
    let register: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        view.identifier = identifier.map { NSUserInterfaceItemIdentifier($0) }
        register(view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        nsView.identifier = identifier.map { NSUserInterfaceItemIdentifier($0) }
        register(nsView)
    }
}
