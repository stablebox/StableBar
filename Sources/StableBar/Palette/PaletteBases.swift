import Foundation

/// Whole numbers in other bases: a literal such as 0xff on its own, or a conversion such as 255 in hex.
enum PaletteBases {
    enum Base: Int, CaseIterable {
        case binary = 2, octal = 8, decimal = 10, hexadecimal = 16

        var prefix: String {
            switch self {
            case .binary: "0b"
            case .octal: "0o"
            case .decimal: ""
            case .hexadecimal: "0x"
            }
        }

        static let names: [String: Base] = [
            "hex": .hexadecimal, "hexadecimal": .hexadecimal, "bin": .binary, "binary": .binary, "oct": .octal, "octal": .octal,
            "dec": .decimal, "decimal": .decimal,
        ]
    }

    /// A whole number with its sign apart, so every Int64 and UInt64 fits without overflow.
    struct Integer: Equatable {
        var negative: Bool
        var magnitude: UInt64

        func text(_ base: Base) -> String {
            let digits = String(magnitude, radix: base.rawValue)
            return (negative ? "-" : "") + base.prefix + (base == .hexadecimal ? digits.uppercased() : digits)
        }
    }

    static func answer(_ query: String) -> PaletteAnswer? {
        answer(query, conversion: PaletteConversion.split(query))
    }

    static func answer(_ query: String, conversion: (source: String, target: String?)) -> PaletteAnswer? {
        let (source, target) = conversion
        if let target {
            guard let base = Base.names[target.lowercased()],
                  let integer = literal(source) ?? decimal(source) else { return nil }
            let others = Base.allCases.filter { $0 != base }.map { integer.text($0) }
            return PaletteAnswer(kind: .base, value: integer.text(base), detail: others.joined(separator: " · "), number: number(integer))
        }
        guard let integer = literal(query) else { return nil }
        let others = [Base.hexadecimal, .binary, .octal].map { integer.text($0) }
        return PaletteAnswer(kind: .base, value: integer.text(.decimal), detail: others.joined(separator: " · "), number: number(integer))
    }

    /// A 0x, 0b or 0o literal, with an optional sign and underscores between digits, or nil past 64 bits.
    static func literal(_ text: String) -> Integer? {
        guard let first = text.utf8.first(where: { $0 != 0x20 && $0 != 0x09 }),
              first == 0x30 || first == 0x2D || first == 0x2B else { return nil }
        var body = Substring(text.trimmingCharacters(in: .whitespaces))
        let negative = body.first == "-"
        if body.first == "-" || body.first == "+" { body = body.dropFirst() }
        guard body.count > 2, body.first == "0", let base = ["x": Base.hexadecimal, "b": .binary, "o": .octal][body.dropFirst().first!.lowercased()]
        else { return nil }
        let digits = body.dropFirst(2)
        guard !digits.hasPrefix("_"), !digits.hasSuffix("_"), digits.allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == "_") }) else { return nil }
        guard let magnitude = UInt64(digits.replacingOccurrences(of: "_", with: ""), radix: base.rawValue) else { return nil }
        return Integer(negative: negative && magnitude != 0, magnitude: magnitude)
    }

    /// A whole decimal number, with an optional sign and underscores between digits, or nil past 64 bits.
    static func decimal(_ text: String) -> Integer? {
        var body = Substring(text.trimmingCharacters(in: .whitespaces))
        let negative = body.first == "-"
        if body.first == "-" || body.first == "+" { body = body.dropFirst() }
        guard !body.isEmpty, !body.hasPrefix("_"), !body.hasSuffix("_") else { return nil }
        let digits = body.replacingOccurrences(of: "_", with: "")
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }), let magnitude = UInt64(digits) else { return nil }
        return Integer(negative: negative && magnitude != 0, magnitude: magnitude)
    }

    private static func number(_ integer: Integer) -> Double {
        integer.negative ? -Double(integer.magnitude) : Double(integer.magnitude)
    }
}

/// Splits a conversion such as 5 km in mi at its last `in`, `to`, `as`, `->` or `→`.
enum PaletteConversion {
    static func split(_ query: String) -> (source: String, target: String?) {
        // A conversion separator always has whitespace, `->`, `=>` or non-ASCII `→`.
        let maySplit = query.utf8.contains {
            $0 == 0x20 || ($0 >= 0x09 && $0 <= 0x0D) || $0 == 0x2D || $0 == 0x3D || $0 >= 0x80
        }
        guard maySplit else { return (query, nil) }
        let pattern = #/^(?<source>.+)\s*(?:\s(?:in|to|as|into)\s|->|→|=>)\s*(?<target>[^\s].*?)\s*$/#.ignoresCase()
        guard let match = query.firstMatch(of: pattern) else { return (query, nil) }
        return (String(match.source).trimmingCharacters(in: .whitespaces), String(match.target))
    }
}
