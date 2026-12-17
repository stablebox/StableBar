import Foundation

/// Exchange rates for fiat and crypto currencies, as Coinbase's public API gives them: how much of each currency one
/// unit of `base` buys.
struct PaletteRates: Equatable, Sendable {
    let base: String
    let rates: [String: Double]
    let fetched: Date

    static let service = URL(string: "https://api.coinbase.com/v2/exchange-rates?currency=USD")!

    /// Coinbase's answer, `{"data":{"currency":"USD","rates":{"EUR":"0.92",…}}}`, with each rate as a string.
    private struct Answer: Decodable {
        struct Rates: Decodable {
            let currency: String
            let rates: [String: String]
        }

        let data: Rates
    }

    static func load() async throws -> PaletteRates {
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: service, timeoutInterval: 5))
        if let response = response as? HTTPURLResponse, response.statusCode != 200 {
            throw URLError(.badServerResponse)
        }
        return try PaletteRates(json: data, fetched: .now)
    }
}

extension PaletteRates {
    init(json: Data, fetched: Date) throws {
        let answer = try JSONDecoder().decode(Answer.self, from: json).data
        self.init(base: answer.currency, rates: answer.rates.compactMapValues(Double.init), fetched: fetched)
    }
}

/// Converts between currencies, as in 100 usd in chf, $100 to € or 1 btc in usd, with rates loaded from the internet.
enum PaletteCurrency {
    /// Whether `query` reads as a currency conversion, so the palette knows to load rates.
    static func isConversion(_ query: String) -> Bool {
        conversion(PaletteConversion.split(query.trimmingCharacters(in: .whitespacesAndNewlines))) != nil
    }

    static func answer(_ query: String, conversion split: (source: String, target: String?), rates: PaletteRates) -> PaletteAnswer? {
        guard let (amount, from, to) = conversion(split), let fromRate = rates.rates[from], let toRate = rates.rates[to] else { return nil }
        let value = amount / fromRate * toRate
        let shown = crypto.contains(to)
            ? PaletteNumberFormat.string(value, significant: 6)
            : String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
        return PaletteAnswer(kind: .currency, value: "\(shown) \(to)",
                             detail: "\(PaletteNumberFormat.string(amount)) \(from) = \(shown) \(to)", number: Double(shown))
    }

    /// The amount and the codes of the currencies it converts between, such as 100, USD and EUR for $100 to €.
    private static func conversion(_ split: (source: String, target: String?)) -> (Double, String, String)? {
        guard let target = split.target, let to = currency(target),
              let match = split.source.firstMatch(of: #/^(?<before>\D*?)\s*(?<amount>\d+(?:\.\d+)?|\.\d+)\s*(?<after>\D*)$/#),
              match.before.isEmpty || match.after.isEmpty,
              let from = currency(String(match.before.isEmpty ? match.after : match.before)),
              let amount = Double(match.amount) else { return nil }
        return (amount, from, to)
    }

    /// The code of the currency `text` names by its code, symbol or name, in any case and singular or plural.
    private static func currency(_ text: String) -> String? {
        let key = text.trimmingCharacters(in: .whitespaces).lowercased()
        if let code = names[key] { return code }
        if key.hasSuffix("s"), let code = names[String(key.dropLast())] { return code }
        let code = key.uppercased()
        return isoCodes.contains(code) || crypto.contains(code) ? code : nil
    }

    private static let isoCodes = Set(Locale.commonISOCurrencyCodes)

    /// The crypto currencies known by code, whose amounts show more digits than cents.
    private static let crypto: Set<String> = ["BTC", "ETH", "SOL", "DOGE", "USDC", "USDT"]

    private static let names: [String: String] = [
        "$": "USD", "€": "EUR", "£": "GBP", "¥": "JPY", "₿": "BTC", "fr.": "CHF", "fr": "CHF",
        "dollar": "USD", "euro": "EUR", "pound": "GBP", "yen": "JPY", "franc": "CHF", "yuan": "CNY", "rupee": "INR",
        "bitcoin": "BTC", "ether": "ETH", "ethereum": "ETH",
    ]
}
