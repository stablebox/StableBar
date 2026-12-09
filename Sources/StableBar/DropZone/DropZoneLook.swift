import SwiftUI

/// The surface the drop zone draws in, from the theme: the bar's own, so the zone grows out of the bar, or, when the bar
/// is see-through, the popups', since a tongue of an invisible bar would be invisible too.
struct DropZoneLook: Equatable {
    var barFill: BackgroundFill?
    var glass: GlassSettings
    /// The popups' style over the bar's defaults.
    var popup: WidgetStyle
    /// The bar's own light or dark, when it doesn't wear the system's.
    var colorScheme: ColorScheme? = nil

    /// `menuBar` is the scheme macOS last gave the display's menu bar, which a bar that follows the wallpaper wears.
    @MainActor
    static func resolve(store: BarStore, kind: ScreenKind, menuBar: ColorScheme?) -> DropZoneLook? {
        guard let configuration = store.configuration else { return nil }
        let look = configuration.look(on: kind)
        return DropZoneLook(barFill: store.barPresentation.barStyle(on: kind).background ?? look.bar.background, glass: look.bar.glass,
                            popup: look.popupDefaults.popupStyle(over: look.defaults), colorScheme: look.bar.ownColorScheme(menuBar: menuBar))
    }

    /// Whether the bar shows a surface to grow out of: a fill that isn't clear. Liquid Glass over a clear fill draws
    /// nothing either, as the bar's own glass does.
    static func attached(barFill: BackgroundFill?, dark: Bool) -> Bool {
        guard let color = barFill?.firstColor else { return false }
        return (dark ? color.dark : color.light) & 0xff > 0
    }

    /// Whether the bar is filled where the zone meets it, `position` along the bar as for `edgeFill`.
    func attached(dark: Bool, upward: Bool, at position: Double, barSize: CGSize) -> Bool {
        Self.attached(barFill: edgeFill(upward: upward, at: position, barSize: barSize), dark: dark)
    }

    /// The bar's fill where the zone meets it, `position` along the bar from its left end (0) to its right (1): a
    /// gradient's color at that point of the bar's edge, so the seam doesn't show.
    func edgeFill(upward: Bool, at position: Double, barSize: CGSize) -> BackgroundFill? {
        guard case let .gradient(gradient)? = barFill else { return barFill }
        return .color(gradient.color(at: UnitPoint(x: position, y: upward ? 0 : 1), in: barSize))
    }
}

extension BackgroundGradient {
    /// The color `linearGradient` draws at `point` of a rect `size` big.
    func color(at point: UnitPoint, in size: CGSize) -> HexColor {
        let (start, end) = points
        let dx = (end.x - start.x) * size.width, dy = (end.y - start.y) * size.height
        let length = dx * dx + dy * dy
        let along = length > 0 ? ((point.x - start.x) * size.width * dx + (point.y - start.y) * size.height * dy) / length : 0
        let spread = colors.count > 1 ? colors.indices.map { Double($0) / Double(colors.count - 1) } : [0]
        let stops = Array(zip(colors, locations ?? spread))
        guard let first = stops.first, let last = stops.last else { return HexColor(0) }
        guard along > first.1 else { return first.0 }
        guard let next = stops.firstIndex(where: { $0.1 >= along }) else { return last.0 }
        let (from, to) = (stops[next - 1], stops[next])
        let fraction = to.1 > from.1 ? (along - from.1) / (to.1 - from.1) : 1
        return HexColor(light: Self.mix(from.0.light, to.0.light, fraction), dark: Self.mix(from.0.dark, to.0.dark, fraction))
    }

    private static func mix(_ a: UInt32, _ b: UInt32, _ fraction: Double) -> UInt32 {
        (0..<4).reduce(UInt32(0)) { mixed, byte in
            let shift = UInt32(byte * 8)
            let x = Double(a >> shift & 0xff), y = Double(b >> shift & 0xff)
            return mixed | UInt32((x + (y - x) * fraction).rounded()) << shift
        }
    }
}
