import AppKit
import SwiftUI

/// The bar theme's popup style, which the command palette wears as the bar's popups do.
struct PaletteLook: Equatable {
    /// `popupDefaults` over the bar's `defaults`, as a popup resolves them.
    var style = WidgetStyle()
    var glass = GlassSettings()
    var appearance: BarAppearance?

    init() {}

    /// `mode` is the bar's mode on that screen, whose `mode` states restyle popups.
    init(_ configuration: Configuration?, on kind: ScreenKind, mode: ModePresentation = ModePresentation()) {
        guard let configuration else { return }
        let look = configuration.look(on: kind)
        style = look.popupDefaults.popupStyle(over: look.defaults).resolved(for: StyleStates(mode: mode))
        glass = look.bar.glass
        appearance = look.bar.appearance
    }

    var resolved: WidgetAppearance { WidgetAppearance(style, defaults: WidgetStyle()) }
    var accent: Color { resolved.accent }
    var foreground: Color { resolved.foreground }
    var cornerRadius: CGFloat { CGFloat(resolved.cornerRadius) }
    /// The theme's border, or nil when it draws none and the card keeps its own lit edge.
    var border: (color: Color, width: Double)? {
        guard style.borderColor != nil, resolved.borderWidth > 0 else { return nil }
        return (resolved.borderColor, resolved.borderWidth)
    }

    var windowAppearance: NSAppearance? {
        appearance.flatMap { NSAppearance(named: $0 == .dark ? .darkAqua : .aqua) }
    }

    /// The theme's typeface at the palette's own size and weight.
    func font(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        guard let name = style.fontName, name != "system" else { return .system(size: size, weight: weight) }
        return .custom(name, size: PackageFonts.size(size, in: name).size).weight(weight)
    }
}
