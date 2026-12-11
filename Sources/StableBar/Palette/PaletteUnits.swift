import Foundation

/// Converts between units of length, mass, temperature, volume, speed, time and digital storage, as in 5 km in mi or
/// 72f to c, with Foundation's units. Customary units are defined exactly here, since Foundation rounds some, such as
/// the pound to 0.453592 kg.
enum PaletteUnits {
    enum Quantity { case length, mass, temperature, volume, speed, time, storage }

    struct Unit {
        let quantity: Quantity
        let unit: Dimension
        /// How the answer names it, such as mi or °F.
        let symbol: String
    }

    static func answer(_ query: String) -> PaletteAnswer? {
        answer(query, conversion: PaletteConversion.split(query))
    }

    static func answer(_ query: String, conversion: (source: String, target: String?)) -> PaletteAnswer? {
        let (source, target) = conversion
        guard let target, let (amount, unitText) = quantity(source) else { return nil }
        let from = candidates(unitText), to = candidates(target)
        // A symbol can name units of several kinds, such as m for meters and minutes; the other unit picks one.
        guard let (fromUnit, toUnit) = from.lazy.compactMap({ fromUnit in
            to.first { $0.quantity == fromUnit.quantity }.map { (fromUnit, $0) }
        }).first else { return nil }
        let base = fromUnit.unit.converter.baseUnitValue(fromValue: amount)
        let value = toUnit.unit.converter.value(fromBaseUnitValue: base)
        guard value.isFinite else { return nil }
        let shown = PaletteNumberFormat.string(value, significant: 7)
        return PaletteAnswer(kind: .unit, value: "\(shown) \(toUnit.symbol)",
                             detail: "\(PaletteNumberFormat.string(amount)) \(fromUnit.symbol) =", number: Double(shown) ?? value)
    }

    /// The amount and the unit's text of `text`, such as 72 and f in 72f.
    static func quantity(_ text: String) -> (Double, String)? {
        guard let first = text.utf8.first(where: { $0 != 0x20 && $0 != 0x09 }),
              (first >= 0x30 && first <= 0x39) || first == 0x2E || first == 0x2B || first == 0x2D || first >= 0x80,
              let match = text.firstMatch(of: #/^\s*(?<amount>[+\-−]?(?:\d[\d_]*(?:\.\d*)?|\.\d+)(?:[eE][+\-]?\d+)?)\s*(?<unit>\S.*?)\s*$/#)
        else { return nil }
        let amount = String(match.amount).replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "−", with: "-")
        guard let value = Double(amount), value.isFinite else { return nil }
        return (value, String(match.unit))
    }

    /// The units `text` can name: an exact symbol first, such as Mb for megabits, then ignoring case and spaces.
    static func candidates(_ text: String) -> [Unit] {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if let exact = caseSensitive[trimmed] { return exact }
        let key = trimmed.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "º", with: "°")
        // A bare letter can name a temperature too, as c does in 72f in c.
        return (units[key] ?? []) + (key.hasPrefix("°") ? [] : units["°" + key] ?? [])
    }

    private static func unit(_ quantity: Quantity, _ unit: Dimension, _ symbol: String) -> [Unit] {
        [Unit(quantity: quantity, unit: unit, symbol: symbol)]
    }

    /// A unit `coefficient` times its quantity's base unit: meters, kilograms, liters, meters per second or seconds.
    private static func exactly(_ coefficient: Double) -> Dimension {
        Dimension(symbol: "", converter: UnitConverterLinear(coefficient: coefficient))
    }

    /// Symbols whose case tells units apart.
    private static let caseSensitive: [String: [Unit]] = [
        "B": unit(.storage, UnitInformationStorage.bytes, "B"), "b": unit(.storage, UnitInformationStorage.bits, "bit"),
        "Kb": unit(.storage, UnitInformationStorage.kilobits, "kbit"), "Mb": unit(.storage, UnitInformationStorage.megabits, "Mbit"),
        "Gb": unit(.storage, UnitInformationStorage.gigabits, "Gbit"), "Tb": unit(.storage, UnitInformationStorage.terabits, "Tbit"),
    ]

    private static let units: [String: [Unit]] = {
        var table: [String: [Unit]] = [:]
        var quantity = Quantity.length
        func add(_ dimension: Dimension, _ symbol: String, _ names: [String]) {
            for name in names { table[name, default: []].append(Unit(quantity: quantity, unit: dimension, symbol: symbol)) }
        }
        // Length.
        quantity = .length
        add(UnitLength.millimeters, "mm", ["mm", "millimeter", "millimeters", "millimetre", "millimetres"])
        add(UnitLength.centimeters, "cm", ["cm", "centimeter", "centimeters", "centimetre", "centimetres"])
        add(UnitLength.meters, "m", ["m", "meter", "meters", "metre", "metres"])
        add(UnitLength.kilometers, "km", ["km", "kilometer", "kilometers", "kilometre", "kilometres"])
        add(exactly(0.0254), "in", ["in", "inch", "inches", "\""])
        add(exactly(0.3048), "ft", ["ft", "foot", "feet", "'"])
        add(exactly(0.9144), "yd", ["yd", "yard", "yards"])
        add(exactly(1609.344), "mi", ["mi", "mile", "miles"])
        add(exactly(1852), "nmi", ["nmi", "nauticalmile", "nauticalmiles"])
        // Mass.
        quantity = .mass
        add(UnitMass.milligrams, "mg", ["mg", "milligram", "milligrams"])
        add(UnitMass.grams, "g", ["g", "gram", "grams"])
        add(UnitMass.kilograms, "kg", ["kg", "kilo", "kilos", "kilogram", "kilograms"])
        add(UnitMass.metricTons, "t", ["t", "tonne", "tonnes"])
        add(exactly(0.028349523125), "oz", ["oz", "ounce", "ounces"])
        add(exactly(0.45359237), "lb", ["lb", "lbs", "pound", "pounds"])
        add(exactly(6.35029318), "st", ["st", "stone", "stones"])
        // Temperature.
        quantity = .temperature
        add(UnitTemperature.celsius, "°C", ["°c", "celsius"])
        add(UnitTemperature.fahrenheit, "°F", ["°f", "fahrenheit"])
        add(UnitTemperature.kelvin, "K", ["k", "kelvin", "kelvins"])
        // Volume.
        quantity = .volume
        add(UnitVolume.milliliters, "ml", ["ml", "milliliter", "milliliters", "millilitre", "millilitres"])
        add(UnitVolume.liters, "l", ["l", "liter", "liters", "litre", "litres"])
        add(exactly(0.00492892159375), "tsp", ["tsp", "teaspoon", "teaspoons"])
        add(exactly(0.01478676478125), "tbsp", ["tbsp", "tablespoon", "tablespoons"])
        add(exactly(0.0295735295625), "fl oz", ["floz", "fluidounce", "fluidounces"])
        add(exactly(0.2365882365), "cups", ["c", "cup", "cups"])
        add(exactly(0.473176473), "pt", ["pt", "pint", "pints"])
        add(exactly(0.946352946), "qt", ["qt", "quart", "quarts"])
        add(exactly(3.785411784), "gal", ["gal", "gallon", "gallons"])
        // Speed.
        quantity = .speed
        add(UnitSpeed.metersPerSecond, "m/s", ["m/s", "mps"])
        add(exactly(1 / 3.6), "km/h", ["km/h", "kmh", "kph", "kmph"])
        add(UnitSpeed.milesPerHour, "mph", ["mph", "mi/h"])
        add(exactly(1852.0 / 3600), "kn", ["kn", "kt", "knot", "knots"])
        // Time; m is also minutes, picked when the other unit is a time.
        quantity = .time
        add(UnitDuration.milliseconds, "ms", ["ms", "millisecond", "milliseconds"])
        add(UnitDuration.seconds, "s", ["s", "sec", "secs", "second", "seconds"])
        add(UnitDuration.minutes, "min", ["m", "min", "mins", "minute", "minutes"])
        add(UnitDuration.hours, "h", ["h", "hr", "hrs", "hour", "hours"])
        add(exactly(86_400), "d", ["d", "day", "days"])
        add(exactly(604_800), "wk", ["wk", "wks", "week", "weeks"])
        add(exactly(31_557_600), "yr", ["yr", "yrs", "year", "years"])
        // Digital storage, with SI and IEC prefixes. Bits are told apart by case above, as in Mb, or by name.
        quantity = .storage
        add(UnitInformationStorage.bits, "bit", ["bit", "bits"])
        add(UnitInformationStorage.bytes, "B", ["byte", "bytes"])
        add(UnitInformationStorage.kilobytes, "KB", ["kb", "kilobyte", "kilobytes"])
        add(UnitInformationStorage.megabytes, "MB", ["mb", "megabyte", "megabytes"])
        add(UnitInformationStorage.gigabytes, "GB", ["gb", "gigabyte", "gigabytes"])
        add(UnitInformationStorage.terabytes, "TB", ["tb", "terabyte", "terabytes"])
        add(UnitInformationStorage.petabytes, "PB", ["pb", "petabyte", "petabytes"])
        add(UnitInformationStorage.kibibytes, "KiB", ["kib", "kibibyte", "kibibytes"])
        add(UnitInformationStorage.mebibytes, "MiB", ["mib", "mebibyte", "mebibytes"])
        add(UnitInformationStorage.gibibytes, "GiB", ["gib", "gibibyte", "gibibytes"])
        add(UnitInformationStorage.tebibytes, "TiB", ["tib", "tebibyte", "tebibytes"])
        add(UnitInformationStorage.kilobits, "kbit", ["kbit", "kbits", "kilobit", "kilobits"])
        add(UnitInformationStorage.megabits, "Mbit", ["mbit", "mbits", "megabit", "megabits"])
        add(UnitInformationStorage.gigabits, "Gbit", ["gbit", "gbits", "gigabit", "gigabits"])
        add(UnitInformationStorage.terabits, "Tbit", ["tbit", "tbits", "terabit", "terabits"])
        return table
    }()
}
