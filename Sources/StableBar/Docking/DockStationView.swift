import AppKit
import SwiftUI

/// A `dockedApp` widget's station: a bay set into the bar, holding each docked app's icon. An app that's open has a dot
/// under it, which grows into a latch while its window is out. Empty, it offers to dock an app; while another app's
/// window is dragged, it shows where the window drops.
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
                    DockStationTile(station: widget, settings: settings, appearance: appearance, metrics: metrics, display: display,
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
        .background { RegisteredView(view: bay) { DockStation.shared.register(bay: $0, for: widget.id) } }
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.18), value: dragging)
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.18), value: hovered)
        .animation(reduceMotion ? .easeOut(duration: 0.18) : .spring(response: 0.28, dampingFraction: 0.78), value: apps.map(\.app))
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

/// A docked app's icon in a station, which slides its window out or tucks it away.
private struct DockStationTile: View {
    let station: WidgetConfiguration
    let settings: DockedAppSettings
    let appearance: WidgetAppearance
    let metrics: DockStationMetrics
    let display: Int
    let store: BarStore
    let hover: (Bool, String, NSView) -> Void
    @State private var anchor = NSView()
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var docked: DockedApps { .shared }
    private var entry: String { DockedApps.entryID(station: station.id, app: settings.app) }

    var body: some View {
        let out = docked.isRevealed(entry)
        let open = out || docked.isOpen(settings)
        let name = DockedApps.name(settings)
        let justDocked = DockStation.shared.justDocked == entry
        Button {
            if store.barEditing.allowsWidgetActions { docked.toggle(entry, anchor: anchor) }
        } label: {
            Image(nsImage: DockedApps.icon(settings))
                .resizable()
                .interpolation(.high)
                .frame(width: metrics.icon, height: metrics.icon)
                .saturation(open ? 1 : 0.75)
                .opacity(open ? 1 : 0.46)
                .frame(width: metrics.tile, height: metrics.tile)
        }
        .buttonStyle(DockStationTileStyle(out: out, hovered: hovered, appearance: appearance, metrics: metrics, reduceMotion: reduceMotion))
        .overlay {
            RoundedRectangle(cornerRadius: metrics.tileRadius, style: .continuous)
                .pixelBorder(appearance.accent.opacity(justDocked ? 0.6 : 0), width: 1.5)
                .animation(.easeOut(duration: justDocked ? 0.05 : 0.42), value: justDocked)
                .allowsHitTesting(false)
        }
        .frame(height: metrics.height)
        .overlay(alignment: .bottom) {
            // The dot of an open app grows into the latch the window hangs from.
            Capsule()
                .fill(out ? appearance.accent : appearance.foreground.opacity(0.42))
                .frame(width: out ? 10 : 3, height: out ? 2 : 1.5)
                .opacity(open ? 1 : 0)
                .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.86), value: out)
                .allowsHitTesting(false)
        }
        .background { RegisteredView(view: anchor, identifier: entry) { DockedApps.shared.register(anchor: $0, for: entry) } }
        .onHover { inside in
            hovered = inside
            hover(inside, name, anchor)
        }
        .contextMenu {
            if store.barEditing.allowsWidgetActions {
                Button(out ? "Tuck \(name) Away" : "Slide \(name) Out") { docked.toggle(entry, anchor: anchor) }
                Button("Undock \(name)") { DockStation.shared.undock(settings.app, from: station.id) }
            }
            WidgetContextMenu(widget: station, store: store, display: display, dividerAbove: store.barEditing.allowsWidgetActions)
        }
        .accessibilityLabel(name)
        .accessibilityValue(out ? "Out" : open ? "Tucked away" : "Not open")
        .accessibilityHint(out ? "Tucks the window away" : "Slides the window out")
    }
}

/// A station icon's tile: tinted with the accent while its window is out, lit on hover and pressed in on a click.
private struct DockStationTileStyle: ButtonStyle {
    let out: Bool
    let hovered: Bool
    let appearance: WidgetAppearance
    let metrics: DockStationMetrics
    let reduceMotion: Bool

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
            .animation(reduceMotion ? .easeOut(duration: 0.1) : .snappy(duration: pressed ? 0.09 : 0.14), value: pressed)
            .animation(reduceMotion ? .easeOut(duration: 0.1) : .snappy(duration: 0.14), value: hovered)
            .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.26, dampingFraction: 0.86), value: out)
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

/// Hands `view` to `register` once SwiftUI places it, so StableBar can find where it is on screen.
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
