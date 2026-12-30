import SwiftUI

/// A position while widgets are arranged on the bar, highlighted while a drop would land in it.
struct BarZone: View {
    let surface: BarEditSurface
    let isTarget: Bool
    var fill = AnyShapeStyle(.ultraThinMaterial)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        shape.fill(fill)
            .overlay { shape.fill(isTarget ? Color.accentColor.opacity(0.16) : .clear) }
            .overlay { shape.pixelBorder(isTarget ? Color.accentColor : surface.ink.opacity(0.18), width: isTarget ? 1.5 : 0.5) }
            .environment(\.colorScheme, surface.scheme)
    }
}

/// Where the dragged widget lands.
struct BarDropGap: View {
    let width: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        shape.fill(Color.accentColor.opacity(0.22))
            .overlay { shape.pixelBorder(Color.accentColor, width: 1.5) }
            .frame(width: width, height: BarMoveLayout.slotWidth)
    }
}

/// The zones a widget can be dropped in while it's moved without edit mode. The one under it names itself, as macOS
/// shows no tooltips during a drag.
struct BarMoveZones: View {
    let store: BarStore
    let display: BarDisplay
    let config: Configuration
    let zones: [WidgetPosition: ClosedRange<CGFloat>]
    let height: CGFloat
    @State private var anchors = Dictionary(uniqueKeysWithValues: WidgetPosition.allCases.map { ($0, NSView()) })
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.offscreenSnapshot) private var offscreen

    var body: some View {
        let editing = store.barEditing
        let target = editing.insertion?.displayID == display.id ? editing.insertion?.position : nil
        let surface = BarEditSurface(barStyle: store.barPresentation.barStyle(on: ScreenKind(display)), look: BarEditLook(config), colorScheme: colorScheme)
        // Offscreen, nothing blurs what's behind a material, which then comes out opaque.
        let fill = offscreen ? AnyShapeStyle(Color(white: surface.scheme == .dark ? 0.17 : 1).opacity(0.42)) : AnyShapeStyle(.ultraThinMaterial)
        ZStack(alignment: .topLeading) {
            ForEach(WidgetPosition.allCases, id: \.self) { position in
                if let zone = zones[position] {
                    BarZone(surface: surface, isTarget: position == target, fill: fill)
                        .frame(width: zone.upperBound - zone.lowerBound + 8, height: height - 4)
                        .background { BarEditAddAnchor(view: anchors[position]!) }
                        .offset(x: zone.lowerBound - 4, y: 2)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: editing.isMovingInPlace ? target : nil) { _, position in
            guard let position, let widget = config.widgets.first(where: { $0.id == editing.dragSession.active?.widgetID }) else {
                store.popup.close()
                return
            }
            store.popup.showTooltip(position.title, widget: widget, defaults: config.popupDefaults.popupStyle(over: config.defaults),
                                    store: store, anchor: anchors[position]!)
        }
    }
}
