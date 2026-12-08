import AppKit
import SwiftUI

/// The bar theme's popup style, which the command palette wears as the bar's popups do.
struct PaletteLook {
    /// `popupDefaults` over the bar's `defaults`, as a popup resolves them.
    var style = WidgetStyle()
    var glass = GlassSettings()
    var appearance: BarAppearance?

    init() {}

    init(_ configuration: Configuration?, on kind: ScreenKind) {
        guard let configuration else { return }
        let look = configuration.look(on: kind)
        style = look.popupDefaults.popupStyle(over: look.defaults).resolved(for: StyleStates())
        glass = look.bar.glass
        appearance = look.bar.appearance
    }

    var resolved: WidgetAppearance { WidgetAppearance(style, defaults: WidgetStyle()) }
    var accent: Color { resolved.accent }
    var foreground: Color { resolved.foreground }
    var cornerRadius: CGFloat { CGFloat(resolved.cornerRadius) }
    /// The theme's border, or nil when it draws none and the card keeps its own lit edge.
    var border: (color: Color, width: Double)? {
        guard style.borderColor != nil else { return nil }
        return (resolved.borderColor, resolved.borderWidth)
    }

    var windowAppearance: NSAppearance? {
        appearance.flatMap { NSAppearance(named: $0 == .dark ? .darkAqua : .aqua) }
    }

    /// The theme's typeface at the palette's own size and weight.
    func font(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        guard let name = style.fontName, name != "system" else { return .system(size: size, weight: weight) }
        return .custom(name, size: size).weight(weight)
    }
}
