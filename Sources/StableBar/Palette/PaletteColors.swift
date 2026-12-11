import Foundation

/// A CSS color, #rgb, #rrggbb, #rrggbbaa, rgb() or hsl(), in hex, rgb(), hsl() and oklch(), optionally as one asked for,
/// as in #ff8800 in oklch.
enum PaletteColors {
    enum Notation: String, CaseIterable {
        case hex, rgb, hsl, oklch
    }

    static func answer(_ query: String) -> PaletteAnswer? {
        answer(query, conversion: PaletteConversion.split(query))
    }

    static func answer(_ query: String, conversion: (source: String, target: String?)) -> PaletteAnswer? {
        let (source, target) = conversion
        let notation: Notation?
        if let target {
            guard let asked = Notation(rawValue: target.lowercased()) else { return nil }
            notation = asked
        } else {
            notation = nil
        }
        guard let color = parse(target == nil ? query : source) else { return nil }
        let shown = notation ?? .hex
        let others = Notation.allCases.filter { $0 != shown }.map { text(color, $0) }
        return PaletteAnswer(kind: .color, value: text(color, shown), detail: others.joined(separator: " · "), swatch: color)
    }

    /// The color `text` names, or nil.
    static func parse(_ text: String) -> PaletteAnswer.Swatch? {
        guard let first = text.utf8.first(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D }),
              first == 0x23 || first == 0x72 || first == 0x52 || first == 0x68 || first == 0x48 else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
        if trimmed.hasPrefix("#") { return hex(String(trimmed.dropFirst())) }
        guard let open = trimmed.firstIndex(of: "("), trimmed.hasSuffix(")") else { return nil }
        let name = trimmed[..<open].trimmingCharacters(in: .whitespaces)
        let inside = trimmed[trimmed.index(after: open)..<trimmed.index(before: trimmed.endIndex)]
        // Both rgb(255, 136, 0) and rgb(255 136 0 / 50%).
        let parts = inside.replacingOccurrences(of: "/", with: " ").replacingOccurrences(of: ",", with: " ")
            .split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count == 3 || parts.count == 4 else { return nil }
        let alpha: Double
        if parts.count == 4 {
            guard let value = component(parts[3], scale: 1) else { return nil }
            alpha = value
        } else {
            alpha = 1
        }
        guard (0...1).contains(alpha) else { return nil }
        switch name {
        case "rgb", "rgba":
            guard let red = component(parts[0], scale: 255), let green = component(parts[1], scale: 255),
                  let blue = component(parts[2], scale: 255),
                  [red, green, blue].allSatisfy({ (0...255).contains($0) }) else { return nil }
            return PaletteAnswer.Swatch(red: red / 255, green: green / 255, blue: blue / 255, alpha: alpha)
        case "hsl", "hsla":
            let hueText = parts[0].hasSuffix("deg") ? String(parts[0].dropLast(3))
                : parts[0].hasSuffix("°") ? String(parts[0].dropLast()) : parts[0]
            guard let hue = Double(hueText), hue.isFinite,
                  parts[1].hasSuffix("%"), parts[2].hasSuffix("%"),
                  let saturation = component(parts[1], scale: 100), let lightness = component(parts[2], scale: 100),
                  (0...100).contains(saturation), (0...100).contains(lightness) else { return nil }
            var color = fromHSL(hue: hue, saturation: saturation / 100, lightness: lightness / 100)
            color.alpha = alpha
            return color
        default:
            return nil
        }
    }

    /// A number, or a percentage of `scale`.
    private static func component(_ text: String, scale: Double) -> Double? {
        if text.hasSuffix("%") {
            guard let value = Double(text.dropLast()), value.isFinite else { return nil }
            return value / 100 * scale
        }
        guard let value = Double(text), value.isFinite else { return nil }
        return value
    }

    private static func hex(_ digits: String) -> PaletteAnswer.Swatch? {
        // Four digits would be #rgba, left out so an issue number such as #1040 stays a search.
        // isHexDigit takes fullwidth forms too, such as ｆ, which UInt8(_:radix:) doesn't read.
        guard [3, 6, 8].contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        let full = digits.count == 3 ? digits.map { "\($0)\($0)" }.joined() : digits
        var values: [Double] = []
        var index = full.startIndex
        while index < full.endIndex {
            let next = full.index(index, offsetBy: 2)
            guard let byte = UInt8(full[index..<next], radix: 16) else { return nil }
            values.append(Double(byte) / 255)
            index = next
        }
        return PaletteAnswer.Swatch(red: values[0], green: values[1], blue: values[2], alpha: values.count == 4 ? values[3] : 1)
    }

    static func text(_ color: PaletteAnswer.Swatch, _ notation: Notation) -> String {
        let opaque = color.alpha >= 1
        let alpha = PaletteNumberFormat.string((color.alpha * 1000).rounded() / 1000)
        switch notation {
        case .hex:
            let parts = [color.red, color.green, color.blue] + (opaque ? [] : [color.alpha])
            return "#" + parts.map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
        case .rgb:
            let parts = [color.red, color.green, color.blue].map { String(Int(($0 * 255).rounded())) }.joined(separator: ", ")
            return opaque ? "rgb(\(parts))" : "rgba(\(parts), \(alpha))"
        case .hsl:
            let (hue, saturation, lightness) = hsl(color)
            let parts = "\(Int(hue.rounded()) % 360), \(Int((saturation * 100).rounded()))%, \(Int((lightness * 100).rounded()))%"
            return opaque ? "hsl(\(parts))" : "hsla(\(parts), \(alpha))"
        case .oklch:
            let (lightness, chroma, hue) = oklch(color)
            let parts = "\(fixed(lightness * 100, 1))% \(fixed(chroma, 3)) \(fixed(hue, 1))"
            return opaque ? "oklch(\(parts))" : "oklch(\(parts) / \(alpha))"
        }
    }

    private static func fixed(_ value: Double, _ digits: Int) -> String {
        let scale = pow(10, Double(digits))
        return PaletteNumberFormat.string((value * scale).rounded() / scale)
    }

    /// Hue in degrees, saturation and lightness from 0 to 1.
    static func hsl(_ color: PaletteAnswer.Swatch) -> (hue: Double, saturation: Double, lightness: Double) {
        let maximum = max(color.red, color.green, color.blue), minimum = min(color.red, color.green, color.blue)
        let lightness = (maximum + minimum) / 2
        let delta = maximum - minimum
        guard delta > 0 else { return (0, 0, lightness) }
        let saturation = delta / (1 - abs(2 * lightness - 1))
        var hue: Double
        switch maximum {
        case color.red: hue = ((color.green - color.blue) / delta).truncatingRemainder(dividingBy: 6)
        case color.green: hue = (color.blue - color.red) / delta + 2
        default: hue = (color.red - color.green) / delta + 4
        }
        hue *= 60
        if hue < 0 { hue += 360 }
        return (hue, saturation, lightness)
    }

    static func fromHSL(hue: Double, saturation: Double, lightness: Double) -> PaletteAnswer.Swatch {
        let hue = (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let chroma = (1 - abs(2 * lightness - 1)) * saturation
        let x = chroma * (1 - abs((hue / 60).truncatingRemainder(dividingBy: 2) - 1))
        let m = lightness - chroma / 2
        let (red, green, blue): (Double, Double, Double) = switch hue {
        case ..<60: (chroma, x, 0)
        case ..<120: (x, chroma, 0)
        case ..<180: (0, chroma, x)
        case ..<240: (0, x, chroma)
        case ..<300: (x, 0, chroma)
        default: (chroma, 0, x)
        }
        return PaletteAnswer.Swatch(red: red + m, green: green + m, blue: blue + m)
    }

    /// OKLCH by way of linear sRGB and OKLab, with Björn Ottosson's matrices: lightness from 0 to 1, chroma, and hue in
    /// degrees, 0 for a gray.
    static func oklch(_ color: PaletteAnswer.Swatch) -> (lightness: Double, chroma: Double, hue: Double) {
        func linear(_ value: Double) -> Double {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let r = linear(color.red), g = linear(color.green), b = linear(color.blue)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        let lightness = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        let a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let bb = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        let chroma = (a * a + bb * bb).squareRoot()
        // Rounding leaves a gray with a hint of chroma, whose hue would be noise.
        guard chroma >= 0.0002 else { return (lightness, 0, 0) }
        var hue = atan2(bb, a) * 180 / .pi
        if hue < 0 { hue += 360 }
        return (lightness, chroma, hue)
    }
}
