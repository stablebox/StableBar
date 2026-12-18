import Foundation

/// Works out an arithmetic expression typed into the palette, with a parser of its own: nothing typed is ever run as code.
enum PaletteMath {
    /// How deep parentheses, signs and powers may nest before the expression is left alone.
    static let maximumDepth = 32

    enum Token: Equatable {
        case number(Double, literal: Bool)
        case identifier(String)
        case op(Character)
        case open, close
    }

    static func answer(_ query: String, ans: Double?) -> PaletteAnswer? {
        if let match = query.firstMatch(of: #/^(?<part>.+?)\s+(?:as|is\s+what)\s*%\s*of\s+(?<whole>.+)$/#.ignoresCase()) {
            return percentage(of: String(match.part), in: String(match.whole), query: query, ans: ans)
        }
        // A lone word of ASCII letters parses as one identifier and can never operate on a value.
        if query.utf8.allSatisfy({ ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) }) { return nil }
        guard let tokens = tokenize(query) else { return nil }
        var parser = Parser(tokens: tokens, ans: ans)
        guard let value = parser.parse(), value.isFinite else { return nil }
        // A lone number, constant or ans is a search, such as for a port or an issue number; a base literal isn't.
        guard parser.operated || tokens.contains(where: { if case .number(_, true) = $0 { true } else { false } }) else { return nil }
        return PaletteAnswer(kind: .math, value: PaletteNumberFormat.string(value), detail: display(query), number: value)
    }

    /// What percentage `part` is of `whole`, as in 15 as % of 60.
    private static func percentage(of part: String, in whole: String, query: String, ans: Double?) -> PaletteAnswer? {
        guard let partTokens = tokenize(part), let wholeTokens = tokenize(whole) else { return nil }
        var partParser = Parser(tokens: partTokens, ans: ans), wholeParser = Parser(tokens: wholeTokens, ans: ans)
        guard let part = partParser.parse(), let whole = wholeParser.parse(), whole.isFinite, whole != 0 else { return nil }
        let percent = part / whole * 100
        guard percent.isFinite else { return nil }
        return PaletteAnswer(kind: .math, value: PaletteNumberFormat.string(percent) + "%", detail: display(query), number: percent)
    }

    /// The expression as typed, with × and ÷ for * and /, shown under its result.
    private static func display(_ query: String) -> String {
        let words = query.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.replacingOccurrences(of: "*", with: "×").replacingOccurrences(of: "/", with: "÷") + " ="
    }

    static let constants: [String: Double] = ["pi": .pi, "π": .pi, "e": M_E, "tau": 2 * .pi]

    static let functions: [String: @Sendable (Double) -> Double] = [
        "sqrt": { $0.squareRoot() }, "abs": { abs($0) }, "round": { $0.rounded() }, "floor": { $0.rounded(.down) },
        "ceil": { $0.rounded(.up) }, "sin": { sin($0) }, "cos": { cos($0) }, "tan": { tan($0) }, "ln": { log($0) },
        "log": { log10($0) }, "exp": { exp($0) },
    ]

    /// The tokens of `text`, or nil when it holds anything an expression can't. Underscores and single spaces before a
    /// group of three digits group digits, as in 1 000 000.
    static func tokenize(_ text: String) -> [Token]? {
        let characters = Array(text)
        var tokens: [Token] = []
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character.isWhitespace {
                index += 1
                continue
            }
            if character.isASCIIDigit || character == "." {
                guard let (token, next) = number(characters, from: index) else { return nil }
                tokens.append(token)
                index = next
                continue
            }
            if character.isLetter || character == "π" {
                var end = index
                while end < characters.count, characters[end].isLetter || characters[end] == "π" { end += 1 }
                let word = String(characters[index..<end]).lowercased()
                tokens.append(["x", "times"].contains(word) ? .op("*") : .identifier(word))
                index = end
                continue
            }
            switch character {
            case "(": tokens.append(.open)
            case ")": tokens.append(.close)
            case "+", "-", "*", "/", "^", "%": tokens.append(.op(character))
            case "×", "·", "∙": tokens.append(.op("*"))
            case "÷": tokens.append(.op("/"))
            case "−", "–": tokens.append(.op("-"))
            default: return nil
            }
            index += 1
        }
        return tokens.isEmpty ? nil : tokens
    }

    /// The number at `start`: a decimal with an optional exponent, or a 0x, 0b or 0o literal, and the index after it.
    private static func number(_ characters: [Character], from start: Int) -> (Token, Int)? {
        if characters[start] == "0", start + 1 < characters.count,
           let radix = ["x": 16, "b": 2, "o": 8][characters[start + 1].lowercased()] {
            var end = start + 2
            var digits = ""
            while end < characters.count, characters[end].isASCII && characters[end].isHexDigit || characters[end] == "_" {
                if characters[end] != "_" { digits.append(characters[end]) }
                end += 1
            }
            guard !digits.isEmpty, characters[end - 1] != "_", let value = UInt64(digits, radix: radix) else { return nil }
            return (.number(Double(value), literal: true), end)
        }
        var digits = ""
        var index = start
        var sawPoint = false
        var integerDigits = 0
        while index < characters.count {
            let character = characters[index]
            if character.isASCIIDigit {
                digits.append(character)
                if !sawPoint { integerDigits += 1 }
            } else if character == ".", !sawPoint {
                sawPoint = true
                digits.append(".")
            } else if character == "_", index + 1 < characters.count, characters[index + 1].isASCIIDigit, !digits.isEmpty {
                // Grouped digits, as in 1_000.
            } else if !sawPoint, integerDigits > 0, [" ", "\u{00A0}", "\u{202F}"].contains(character), groupFollows(characters, at: index + 1) {
                // A space before exactly three digits groups them.
            } else {
                break
            }
            index += 1
        }
        guard digits != "." else { return nil }
        // An exponent needs digits after it, so 2e is 2 times e.
        if index < characters.count, characters[index] == "e" || characters[index] == "E" {
            var end = index + 1
            if end < characters.count, characters[end] == "+" || characters[end] == "-" { end += 1 }
            if end < characters.count, characters[end].isASCIIDigit {
                var exponent = String(characters[(index + 1)..<end])
                while end < characters.count, characters[end].isASCIIDigit {
                    exponent.append(characters[end])
                    end += 1
                }
                digits += "e" + exponent
                index = end
            }
        }
        guard let value = Double(digits), value.isFinite else { return nil }
        return (.number(value, literal: false), index)
    }

    private static func groupFollows(_ characters: [Character], at index: Int) -> Bool {
        guard index + 3 <= characters.count, characters[index..<(index + 3)].allSatisfy(\.isASCIIDigit) else { return false }
        return index + 3 == characters.count || !characters[index + 3].isASCIIDigit && characters[index + 3] != "."
            && !characters[index + 3].isLetter
    }

    /// A value and whether it's a bare percentage, which adding or subtracting applies to the left side: 240 + 15%.
    private struct Value {
        var number: Double
        var percent = false
    }

    /// A recursive-descent parser: sums of products of signed powers. `^` is right-associative and binds tighter than a
    /// sign, so -2^2 is -4, and `%` is a percentage unless an operand follows it, as in 10 % 3.
    private struct Parser {
        let tokens: [Token]
        let ans: Double?
        var index = 0
        var depth = 0
        /// Whether anything was worked out, rather than a number given as is.
        var operated = false

        init(tokens: [Token], ans: Double?) {
            self.tokens = tokens
            self.ans = ans
        }

        mutating func parse() -> Double? {
            guard let value = sum(), index == tokens.count else { return nil }
            return value.number
        }

        private var current: Token? { index < tokens.count ? tokens[index] : nil }

        private mutating func sum() -> Value? {
            guard var left = product() else { return nil }
            while case let .op(op)? = current, op == "+" || op == "-" {
                index += 1
                guard let right = product() else { return nil }
                operated = true
                if right.percent && !left.percent {
                    left = Value(number: left.number * (1 + (op == "+" ? right.number : -right.number)))
                } else {
                    left = Value(number: op == "+" ? left.number + right.number : left.number - right.number,
                                 percent: left.percent && right.percent)
                }
            }
            return left
        }

        private mutating func product() -> Value? {
            guard var left = signed() else { return nil }
            while true {
                if case let .op(op)? = current, op == "*" || op == "/" || op == "%" {
                    index += 1
                    guard let right = signed() else { return nil }
                    operated = true
                    switch op {
                    case "*": left = Value(number: left.number * right.number)
                    case "/":
                        guard right.number != 0 else { return nil }
                        left = Value(number: left.number / right.number)
                    default:
                        guard right.number != 0 else { return nil }
                        left = Value(number: left.number.truncatingRemainder(dividingBy: right.number))
                    }
                } else if case .identifier("of")? = current, left.percent {
                    index += 1
                    guard let right = signed() else { return nil }
                    operated = true
                    left = Value(number: left.number * right.number)
                } else if case .identifier("off")? = current, left.percent {
                    index += 1
                    guard let right = signed() else { return nil }
                    operated = true
                    left = Value(number: right.number * (1 - left.number))
                } else if startsOperand(current), !isNumber(current) || !endsWithNumber() {
                    // Implicit multiplication, as in 2(3 + 4) or 2pi; two numbers in a row are no expression.
                    guard let right = power() else { return nil }
                    operated = true
                    left = Value(number: left.number * right.number)
                } else {
                    return left
                }
            }
        }

        private func isNumber(_ token: Token?) -> Bool {
            if case .number? = token { true } else { false }
        }

        private func endsWithNumber() -> Bool {
            index > 0 && isNumber(tokens[index - 1])
        }

        private func startsOperand(_ token: Token?) -> Bool {
            switch token {
            case .number?, .open?: true
            case let .identifier(name)?: !["of", "off", "tip"].contains(name)
            default: false
            }
        }

        private mutating func signed() -> Value? {
            if case let .op(op)? = current, op == "+" || op == "-" {
                index += 1
                guard let inner = nested({ $0.signed() }) else { return nil }
                return Value(number: op == "-" ? -inner.number : inner.number, percent: inner.percent)
            }
            return power()
        }

        private mutating func power() -> Value? {
            guard let base = postfix() else { return nil }
            guard case .op("^")? = current else { return base }
            index += 1
            guard let exponent = nested({ $0.signed() }) else { return nil }
            operated = true
            let value = pow(base.number, exponent.number)
            guard value.isFinite else { return nil }
            return Value(number: value)
        }

        private mutating func postfix() -> Value? {
            guard var value = primary() else { return nil }
            if case .op("%")? = current, index + 1 == tokens.count || !startsOperand(tokens[index + 1]) || tokens[index + 1] == .identifier("of") {
                index += 1
                value = Value(number: value.number / 100, percent: true)
                if case .identifier("tip")? = current { index += 1 }
            }
            return value
        }

        private mutating func primary() -> Value? {
            switch current {
            case let .number(value, _)?:
                index += 1
                return Value(number: value)
            case .open?:
                index += 1
                guard let inner = nested({ $0.sum() }), current == .close else { return nil }
                index += 1
                return Value(number: inner.number)
            case let .identifier(name)?:
                index += 1
                if let constant = PaletteMath.constants[name] {
                    operated = operated || index > 1 || index < tokens.count
                    return Value(number: constant)
                }
                if name == "ans" {
                    guard let ans else { return nil }
                    operated = operated || index > 1 || index < tokens.count
                    return Value(number: ans)
                }
                guard let function = PaletteMath.functions[name] else { return nil }
                guard let argument = nested({ $0.postfix() }) else { return nil }
                operated = true
                let value = function(argument.number)
                guard value.isFinite else { return nil }
                return Value(number: value)
            default:
                return nil
            }
        }

        private mutating func nested(_ parse: (inout Parser) -> Value?) -> Value? {
            guard depth < PaletteMath.maximumDepth else { return nil }
            depth += 1
            defer { depth -= 1 }
            return parse(&self)
        }
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
