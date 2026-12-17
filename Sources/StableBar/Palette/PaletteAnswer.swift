import Foundation

/// What the palette works out from the query itself, shown above the commands: a sum, a conversion, a number in other
/// bases, a color in other notations, a time elsewhere, a date or an amount in another currency.
struct PaletteAnswer: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        case math, unit, base, color, time, date, currency

        var symbol: String {
            switch self {
            case .math: "equal"
            case .unit: "arrow.left.arrow.right"
            case .base: "number"
            case .color: "paintpalette"
            case .time: "clock"
            case .date: "calendar"
            case .currency: "banknote"
            }
        }
    }

    /// An sRGB color, each part from 0 to 1.
    struct Swatch: Equatable, Sendable {
        var red: Double, green: Double, blue: Double, alpha: Double = 1
    }

    let kind: Kind
    /// What the row shows and Return copies, such as 42 or 3.106856 mi.
    let value: String
    /// How it was worked out, or the same value in other notations.
    let detail: String
    /// The number `ans` stands for once the answer is copied or pasted.
    var number: Double?
    var swatch: Swatch?

    /// The command the palette lists for it, which a source never offers.
    var command: PaletteCommand {
        var command = PaletteCommand(id: Self.commandID, title: value, kind: .answer, subtitle: detail, symbol: kind.symbol)
        command.answer = self
        return command
    }

    static let commandID = "answer:live"

    /// What the north arm offers to copy: the value, then for a number in other bases or a color, each other notation
    /// the detail lists.
    var choices: [String] {
        guard kind == .base || kind == .color else { return [value] }
        return [value] + detail.components(separatedBy: " · ").filter { !$0.isEmpty }
    }

    /// The short name of a choice's notation, as its chip shows it, such as HEX or RGB.
    static func label(of choice: String, kind: Kind) -> String {
        let lower = choice.lowercased().drop { $0 == "-" }
        switch kind {
        case .base:
            if lower.hasPrefix("0x") { return "HEX" }
            if lower.hasPrefix("0b") { return "BIN" }
            if lower.hasPrefix("0o") { return "OCT" }
            return "DEC"
        case .color:
            if lower.hasPrefix("#") { return "HEX" }
            return lower.prefix { $0 != "(" }.uppercased()
        case .math, .unit, .time, .date, .currency:
            return choice
        }
    }

    /// The answer with the choice at `index` as its value, which Return copies; itself for an index it doesn't offer.
    func choosing(_ index: Int) -> PaletteAnswer {
        let choices = self.choices
        guard index != 0, choices.indices.contains(index) else { return self }
        return PaletteAnswer(kind: kind, value: choices[index], detail: detail, number: number, swatch: swatch)
    }
}

enum PaletteAnswers {
    /// The longest query worked out; anything longer is a search.
    static let maximumLength = 200

    /// The answer `query` asks for, or nil for a search, an unfinished expression or one that has no finite answer.
    /// `ans` is the number of the answer last copied or pasted, and `rates` the exchange rates loaded, if any.
    static func evaluate(_ query: String, ans: Double? = nil, rates: PaletteRates? = nil, now: Date = .now,
                         here: TimeZone = .autoupdatingCurrent) -> PaletteAnswer? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maximumLength else { return nil }
        let conversion = PaletteConversion.split(trimmed)
        return PaletteColors.answer(trimmed, conversion: conversion)
            ?? PaletteBases.answer(trimmed, conversion: conversion)
            ?? PaletteUnits.answer(trimmed, conversion: conversion)
            ?? rates.flatMap { PaletteCurrency.answer(trimmed, conversion: conversion, rates: $0) }
            ?? PaletteTimeZones.answer(trimmed, conversion: conversion, now: now, here: here)
            ?? PaletteDates.answer(trimmed, now: now, here: here)
            ?? PaletteMath.answer(trimmed, ans: ans)
    }
}

enum PaletteNumberFormat {
    /// `value` without floating-point noise, such as 0.3 for 0.1 + 0.2, whole numbers without a decimal point and no
    /// digit grouping, so it can be pasted into another calculation. Very large or small values use an exponent.
    static func string(_ value: Double, significant: Int = 12) -> String {
        guard value.isFinite else { return value.isNaN ? "NaN" : value < 0 ? "-∞" : "∞" }
        if value == 0 { return "0" }
        // A Double holds every whole number up to 2^53 exactly; past it, the last digits would be noise.
        if value.rounded() == value, abs(value) <= 9_007_199_254_740_992 { return String(Int64(value)) }
        let magnitude = abs(value)
        if magnitude >= 1e15 || magnitude < 1e-6 {
            let text = String(format: "%.\(max(significant - 1, 0))e", locale: Locale(identifier: "en_US_POSIX"), value).lowercased()
            return trimmedExponent(text)
        }
        let rounded = Double(String(format: "%.\(significant)g", locale: Locale(identifier: "en_US_POSIX"), value)) ?? value
        if rounded.rounded() == rounded, abs(rounded) < pow(10, Double(significant)) { return String(Int64(rounded)) }
        var text = String(format: "%.\(significant)g", locale: Locale(identifier: "en_US_POSIX"), value).lowercased()
        if text.contains("e") { return trimmedExponent(text) }
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text == "-0" ? "0" : text
    }

    /// 1.500000e+20 as 1.5e20.
    private static func trimmedExponent(_ text: String) -> String {
        guard let e = text.firstIndex(of: "e") else { return text }
        var mantissa = String(text[..<e])
        if mantissa.contains(".") {
            while mantissa.hasSuffix("0") { mantissa.removeLast() }
            if mantissa.hasSuffix(".") { mantissa.removeLast() }
        }
        var exponent = String(text[text.index(after: e)...])
        let negative = exponent.hasPrefix("-")
        exponent = String(exponent.drop { $0 == "+" || $0 == "-" || $0 == "0" })
        return mantissa + "e" + (negative ? "-" : "") + (exponent.isEmpty ? "0" : exponent)
    }
}
